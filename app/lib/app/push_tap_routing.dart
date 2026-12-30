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
/// @lastUpdated 2026-12-30 (F-28: a notification opens only the screens notificationRoutePath lists). Earlier 2026-12-09 (R-02 / F-05: a remote push's data names no room — only its messageId is read; every
///              room id is checked by chatRoutePath before it becomes a path). Earlier 2026-12-01
///
/// @functions
///  - pushTapRoutingProvider: wires the taps of this ProviderScope
///  - PushTapRouting.openRoute(): the screen a notification of this app names (F-28)
///  - PushTapRouting.openChatFromPush(): a tapped push to its chat (the room resolved on the
///    device from the opaque message id — moved here from app.dart)
///
/// Notes:
///  - Metadata-min Batch 2 (2026-08-07) dropped conversationId from 1:1
///    pushes: the push carries only the opaque per-row messageId, resolved
///    on-device through drift (MessageDao.getMessageById, fetchPending on a
///    cold tap). Local notifications pass their resolved room id directly.
///  - R-02 (F-05): the room of a remote push comes only from this device
///    (drift, the group inbox); a conversationId in the push's data is never
///    read. Every room id, local ones included, goes through chatRoutePath.
///  - getInitialMessage hands a launch push out once per process (the
///    plugin clears it), so a new scope does not open it again.
library;

import 'dart:async';

import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/diagnostics/log_ref.dart';
import '../features/chat/providers/conversation_list_provider.dart';
import 'chat_route.dart';
import 'pending_navigation.dart';
import 'providers.dart';

class PushTapRouting {
  PushTapRouting(this._ref);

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
      _go(chatRoutePath(conversationId) ?? '/chat');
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
    final path = chatRoutePath(room);
    if (path != null) {
      _go(path);
      return;
    }
    // No message row: a contact notice (pushed like a message, never stored
    // as one) opens the Friends tab; anything else the chat list.
    final notice = _ref.read(messageQueueProvider).wasContactNotice(messageId);
    _go(notice ? '/friends' : '/chat');
  }

  /// A notification that opens a screen, not a chat (a friend request opens
  /// the Friends tab). F-28: only the screens this app's notifications open —
  /// the payload may be another app's.
  void openRoute(String route) {
    final path = notificationRoutePath(route);
    if (path == null) {
      debugPrint('[DeepLink] notification route refused');
      return;
    }
    _go(path);
  }

  /// A remote push names its message only (an opaque per-row id); the room
  /// is resolved on this device. Nothing else in its data is read.
  void _openFromRemote(RemoteMessage message) {
    final messageId = message.data['messageId'];
    unawaited(openChatFromPush(
      messageId: messageId is String ? messageId : null,
    ));
  }
}

/// Wires the notification taps of this ProviderScope to the navigation
/// queue. Read once the app has started (app.dart).
final pushTapRoutingProvider = Provider<void>((ref) {
  final routing = PushTapRouting(ref);
  final notifications = ref.read(notificationServiceProvider);
  notifications.onNotificationTap = (conversationId) {
    debugPrint('[DeepLink] onNotificationTap conv=${logRef(conversationId)}');
    unawaited(routing.openChatFromPush(conversationId: conversationId));
  };
  final routeTap = routing.openRoute;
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
