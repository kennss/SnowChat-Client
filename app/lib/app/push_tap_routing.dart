/// @file        push_tap_routing.dart
/// @description Where a notification tap leads (SC-37). Local notification
///              taps (their launch payload included — NotificationService
///              keeps it until a handler is set) and FCM / APNs taps
///              (onMessageOpenedApp, getInitialMessage) are resolved to a
///              path here and handed to the navigation queue
///              (PendingNavigation, go), which opens it only once the app
///              is set up and unlocked. Bound to the ProviderScope it is made
///              in: an in-app restart makes a new one, the old one cancels
///              its subscription.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-01
/// @lastUpdated 2026-12-01
///
/// @functions
///  - pushTapRoutingProvider: wires the taps of this ProviderScope
///  - _PushTapRouting.openChatFromPush(): a tapped push to its chat (the room resolved on the
///    device from the opaque message id — moved here from app.dart)
///
/// Notes:
///  - Metadata-min Batch 2 (2026-08-07) dropped conversationId from 1:1
///    pushes: the push carries only the opaque per-row messageId, resolved
///    on-device through drift (MessageDao.getMessageById, fetchPending on a
///    cold tap). Local notifications pass their resolved room id directly.
///  - getInitialMessage hands a launch push out once per process (the
///    plugin clears it), so a new scope does not open it again.
library;

import 'dart:async';

import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/diagnostics/log_ref.dart';
import '../features/chat/providers/conversation_list_provider.dart';
import 'pending_navigation.dart';
import 'providers.dart';

class _PushTapRouting {
  _PushTapRouting(this._ref);

  final Ref _ref;

  void _go(String path) => _ref
      .read(pendingNavigationProvider)
      .submit(PendingNavItem(path: path, mode: PendingNavMode.go));

  /// Resolve a tapped notification to the chat room to open.
  ///
  /// convergeRoom: the recipient of a peer's first message may only have a
  /// snow-id fallback room locally until loadFromServer runs; a refresh lets
  /// any pending convergence happen (fire-and-forget).
  Future<void> openChatFromPush({
    String? conversationId,
    String? messageId,
  }) async {
    debugPrint('[DeepLink] openChatFromPush conv=${logRef(conversationId)} '
        'msg=${messageId != null}');
    _ref.read(conversationListProvider.notifier).refresh();
    if (conversationId != null && conversationId.isNotEmpty) {
      _go('/chat/$conversationId');
      return;
    }
    if (messageId == null || messageId.isEmpty) return;
    final dao = _ref.read(messageDaoProvider);
    var msg = await dao.getMessageById(messageId);
    if (msg == null) {
      // Cold tap: the row may not be drained yet — pull the queue, retry.
      try {
        await _ref.read(messageQueueProvider).fetchPending();
      } catch (_) {}
      msg = await dao.getMessageById(messageId);
    }
    // A push of the group queue (group protocol v2) carries the server row
    // id: its group is known to the local inbox.
    final room = msg?.conversationId ??
        await _ref.read(gv2RuntimeProvider)?.conversationOfPush(messageId);
    debugPrint('[DeepLink] resolved room=${room != null} for a push');
    if (room != null && room.isNotEmpty) {
      _go('/chat/$room');
      return;
    }
    // No message row: a contact notice (pushed like a message, never stored
    // as one) opens the Friends tab; anything else the chat list.
    final notice = _ref.read(messageQueueProvider).wasContactNotice(messageId);
    _go(notice ? '/friends' : '/chat');
  }

  void _openFromRemote(RemoteMessage message) {
    unawaited(openChatFromPush(
      conversationId: message.data['conversationId'] as String?,
      messageId: message.data['messageId'] as String?,
    ));
  }
}

/// Wires the notification taps of this ProviderScope to the navigation
/// queue. Read once the app has started (app.dart).
final pushTapRoutingProvider = Provider<void>((ref) {
  final routing = _PushTapRouting(ref);
  final notifications = ref.read(notificationServiceProvider);
  notifications.onNotificationTap = (conversationId) {
    debugPrint('[DeepLink] onNotificationTap conv=${logRef(conversationId)}');
    unawaited(routing.openChatFromPush(conversationId: conversationId));
  };
  // A friend notification opens the Friends tab, not a chat.
  void routeTap(String route) => routing._go(route);
  notifications.onRouteTap = routeTap;

  // Background tap → app opened from a notification.
  final opened =
      FirebaseMessaging.onMessageOpenedApp.listen(routing._openFromRemote);
  // Terminated state → app opened from a notification.
  unawaited(FirebaseMessaging.instance.getInitialMessage().then((message) {
    if (message != null) routing._openFromRemote(message);
  }).catchError((Object e) {
    debugPrint('[DeepLink] getInitialMessage failed: ${e.runtimeType}');
  }));

  ref.onDispose(() {
    unawaited(opened.cancel());
    if (notifications.onRouteTap == routeTap) notifications.onRouteTap = null;
  });
});
