/// @file        mark_read_helper.dart
/// @description Signal's MarkReadHelper pattern — mark-as-read on chat-room entry, 200ms debounce, drift DB SSoT
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-04-01
/// @lastUpdated 2026-12-22 (errors are logged by kind only). Earlier 2026-12-01 (SC-37: "viewing" is one predicate — isConversationActive is true only
///              while a ChatScreen of the conversation is mounted, its route is uncovered (only
///              popups above it — attachRoute), the app is resumed, the lock is open and the app is
///              not over the keyguard; markIfViewing() / markViewingAsRead() for the four mark-read
///              triggers: unlock, resume, the covering route popped, keyguard overlay ended).
///              Earlier 2026-11-22 (no account or conversation id in a log line — logRef). Earlier 2026-07-15 (read receipts now sealed E2EE: _markRead sends via EncryptedMessageHandler.sendSealedReadReceipt using directPeerResolver (null → group → suppressed); dropped plaintext SocketManager.sendReadReceipt). Earlier 2026-04-26 (header + inline English translation; previous: 2026-04-01)
///
/// @functions
///  - MarkReadHelper: Signal-pattern read processing (drift DB + debounce + Sticky Thread)
///  - isConversationActive(): whether a conversation is on screen and seen now (static, SC-37)
///  - markViewingAsRead(): mark-read every conversation that is seen now (static; unlock, resume,
///    keyguard overlay ended)
///  - activate(): called on chat-room entry (ChatScreen.initState)
///  - attachRoute(): the screen's "my route is uncovered" check (ChatScreen)
///  - deactivate(): called on chat-room exit (ChatScreen.dispose)
///  - markIfViewing(): mark all as read when the conversation is seen now (entry, didPopNext)
///  - markAllVisibleAsRead(): mark all as read on chat-room entry
///  - onViewportChanged(): mark visible messages as read on scroll (200ms debounce)
///  - dispose(): resource cleanup

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show AppLifecycleState, WidgetsBinding;
import '../../../core/crypto/encrypted_message_handler.dart';
import '../../../core/security/app_lock.dart';
import '../../../core/storage/daos/message_dao.dart';
import '../../../core/storage/database.dart';
import 'expiring_message_manager.dart';
import '../../../core/diagnostics/log_ref.dart';
import '../../../core/errors/device_failure.dart' show errorLabel;

/// Dart implementation of Signal's MarkReadHelper.
/// Bound to the ChatScreen Widget lifecycle (initState/dispose).
/// Operates fully independently of ChatNotifier — writes only to the drift DB.
class MarkReadHelper {
  final String conversationId;
  final MessageDao _messageDao;
  final EncryptedMessageHandler? _e2eeHandler;

  /// Resolves the peer's SnowChat ID for a DIRECT chat, or null for a group /
  /// unresolved conversation. Read receipts are 1:1 only, so a null return
  /// suppresses them — never spray per-member receipts across a group.
  final String? Function()? _directPeerResolver;

  final ExpiringMessageManager? _expiringManager;
  final String _myId;

  /// Callback when messages are marked as read (for notification cancel, etc.)
  final void Function(List<LocalMessage> markedMessages)? onMarkedRead;

  static const _debounceDelay = Duration(milliseconds: 200);

  // --- Global active conversation tracking (Sticky Thread) ---
  // The mounted chat screens' helpers, per conversation. Used by the message
  // queue, the group sink, the Chats list, MessageRepository and the banner
  // to decide read=true vs read=false, receipts, timers and banners.
  static final Map<String, Set<MarkReadHelper>> _mounted = {};

  /// Whether the app shows conversation content now: resumed, the lock
  /// open, not over the keyguard (SC-37). Replaced in tests only.
  static bool Function() _screenShowsContent = _appShowsContent;

  static bool _appShowsContent() =>
      WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed &&
      !AppLockView.contentHidden;

  @visibleForTesting
  static set screenShowsContentForTest(bool Function()? check) =>
      _screenShowsContent = check ?? _appShowsContent;

  /// Whether the user sees [id] now (SC-37): its ChatScreen is mounted, that
  /// route is uncovered (only popups above it), the app is resumed, the lock
  /// is open and the app is not over the keyguard. Anything else: the
  /// message stays unread, no read receipt, no disappearing timer.
  static bool isConversationActive(String id) {
    final helpers = _mounted[id];
    if (helpers == null || helpers.isEmpty) return false;
    if (!_screenShowsContent()) return false;
    return helpers.any((h) => h._uncovered?.call() ?? false);
  }

  /// One of the mark-read triggers fired (unlock, resume, keyguard overlay
  /// ended): every conversation seen now is marked read, with its receipts
  /// and timers.
  static void markViewingAsRead() {
    for (final helpers in _mounted.values.toList()) {
      for (final helper in helpers.toList()) {
        helper.markIfViewing();
      }
    }
  }

  /// Debug: expose active set for logging.
  static String get debugActiveSet => _mounted.keys.toString();

  /// The screen's check that its route is uncovered; null until attached
  /// (counts as covered).
  bool Function()? _uncovered;

  Timer? _debounceTimer;
  int _latestVisibleTimestamp = 0;
  bool _disposed = false;

  MarkReadHelper({
    required this.conversationId,
    required MessageDao messageDao,
    EncryptedMessageHandler? e2eeHandler,
    String? Function()? directPeerResolver,
    ExpiringMessageManager? expiringManager,
    required String myId,
    this.onMarkedRead,
  })  : _messageDao = messageDao,
        _e2eeHandler = e2eeHandler,
        _directPeerResolver = directPeerResolver,
        _expiringManager = expiringManager,
        _myId = myId;

  /// Called in ChatScreen.initState. Marks this conversation as actively viewed.
  void activate() {
    _mounted.putIfAbsent(conversationId, () => <MarkReadHelper>{}).add(this);
    debugPrint('[MarkReadHelper] Activated: ${logRef(conversationId)}');
  }

  /// Called in ChatScreen.dispose. Marks this conversation as no longer viewed.
  void deactivate() {
    final helpers = _mounted[conversationId];
    helpers?.remove(this);
    if (helpers != null && helpers.isEmpty) _mounted.remove(conversationId);
    debugPrint('[MarkReadHelper] Deactivated: ${logRef(conversationId)}');
  }

  /// The screen's "my route is uncovered" check (ChatScreen, from its
  /// ModalRoute and the root navigator's ViewingRouteObserver).
  void attachRoute(bool Function() uncovered) {
    _uncovered = uncovered;
  }

  /// Mark all as read when this conversation is seen now (entry, and the
  /// route that covered it was popped).
  void markIfViewing() {
    if (_disposed) return;
    if (isConversationActive(conversationId)) markAllVisibleAsRead();
  }

  /// Mark all messages as read on chat room entry.
  /// Uses current time to mark everything up to now.
  void markAllVisibleAsRead() {
    if (_disposed) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    _latestVisibleTimestamp = now;
    _markRead(now);
  }

  /// Called when viewport changes (scroll). 200ms debounce.
  void onViewportChanged(int latestTimestamp) {
    if (_disposed) return;
    if (latestTimestamp <= _latestVisibleTimestamp) return;
    _latestVisibleTimestamp = latestTimestamp;

    _debounceTimer?.cancel();
    _debounceTimer = Timer(_debounceDelay, () {
      if (!_disposed) _markRead(_latestVisibleTimestamp);
    });
  }

  Future<void> _markRead(int upToTimestamp) async {
    if (_disposed) return;

    try {
      final marked = await _messageDao.markAsRead(
        conversationId: conversationId,
        upToTimestamp: upToTimestamp,
      );

      if (marked.isNotEmpty && !_disposed) {
        // Sealed E2EE read receipt (2026-07-15): direct chats only. The
        // marked rows are all incoming from the peer, and their ids are the
        // server row ids the peer keyed its own outgoing rows on — so the
        // peer flips exactly those to 'read' (blue double-check). Group
        // conversations resolve to null and send nothing. Fire-and-forget:
        // a lost receipt only costs a blue check.
        final peer = _directPeerResolver?.call();
        if (peer != null && peer.isNotEmpty && _e2eeHandler != null) {
          // Exclude decryption-failed placeholders: their PKs are real server
          // row ids, so receipting them would flip the sender's bubble blue
          // for content the reader never actually saw.
          final receiptIds = marked
              .where((m) => m.outgoingStatus != 'decryption_failed')
              .map((m) => m.id)
              .toList();
          unawaited(_e2eeHandler
              .sendSealedReadReceipt(recipientId: peer, readIds: receiptIds)
              .catchError((Object e) {
            debugPrint('[MarkReadHelper] sealed read receipt failed (dropped): ${errorLabel(e)}');
          }));
        }
        debugPrint('[MarkReadHelper] Marked ${marked.length} messages as read');

        // Signal pattern: start expiry timer the moment a message is read
        if (_expiringManager != null) {
          for (final msg in marked) {
            if (msg.expiresIn > 0 && msg.expireStarted == 0) {
              _expiringManager.schedule(msg.id, msg.expiresIn);
              debugPrint('[MarkReadHelper] Started expiry timer: ${msg.id} ttl=${msg.expiresIn}s');
            }
          }
        }

        onMarkedRead?.call(marked);
      }
    } catch (e) {
      debugPrint('[MarkReadHelper] markRead failed: ${errorLabel(e)}');
    }
  }

  void dispose() {
    _disposed = true;
    deactivate();
    _debounceTimer?.cancel();
  }
}
