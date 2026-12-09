/// @file        message_banner_service.dart
/// @description Singleton service that shows [MessageBanner] in the root
///              Overlay. Mirrors Signal/WhatsApp pattern: incoming messages
///              while the user is on another screen pop a top sliding
///              in-app banner. While the user is actively viewing the
///              same conversation, the banner is silent (the message is
///              already in the chat list). OS push notifications still
///              cover the backgrounded case (separate path).
///              Visual identity / spec: see message_banner.dart header.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-04-26
/// @lastUpdated 2026-12-09 (R-02: the banner opens only a well-formed room id — chatRoutePath). Earlier 2026-12-01 (SC-37: no banner while the app lock covers the app or the app is over the
///              keyguard (AppLockView — the message queue posts the OS notification instead); a
///              tap goes to the navigation queue (PendingNavigation, push), which opens the chat only
///              while the app may show it). Earlier 2026-11-22 (showFriendRequest is gone: a friend request is a sealed contact notice
///              and its foreground notice is NotificationService.showFriendNotification).
///              Earlier 2026-04-28 (showFriendRequest — an in-app banner for a friend request)
///
/// @functions
///  - MessageBannerService.maybeShow(): incoming message banner

library;

import 'dart:async';

import 'package:flutter/material.dart';

import '../../app/chat_route.dart';
import '../../app/pending_navigation.dart';
import '../../app/router.dart' show rootNavigatorKey;
import '../../core/security/app_lock.dart';
import '../../features/chat/providers/mark_read_helper.dart';
import '../widgets/message_banner.dart';

class MessageBannerService {
  MessageBannerService._();
  static final MessageBannerService instance = MessageBannerService._();

  /// 4 second auto-dismiss — matches Signal / WhatsApp / KakaoTalk.
  static const _autoDismissDuration = Duration(seconds: 4);

  OverlayEntry? _current;
  Timer? _autoDismissTimer;

  /// Show banner for an incoming message. Caller passes the conversation /
  /// sender / preview. Service handles:
  ///  - skip while the app lock covers the app or the app is over the
  ///    keyguard (SC-37: nothing of a conversation on screen)
  ///  - skip if user is currently viewing that conversation (silent)
  ///  - skip if root navigator / overlay is unavailable (early boot,
  ///    splash, etc.)
  ///  - replace previous banner if one is already on-screen (latest wins)
  ///  - auto-dismiss after [_autoDismissDuration]
  ///  - tap → navigate to /chat/<conversationId>
  void maybeShow(BannerMessageData data) {
    // Guard 0: nothing of a conversation shows under the lock or over the
    // keyguard; the OS notification takes the banner's place.
    if (AppLockView.contentHidden) {
      _dismissCurrent();
      return;
    }
    // Guard 1: silently drop if user is in that chat (already visible).
    if (MarkReadHelper.isConversationActive(data.conversationId)) {
      return;
    }

    final overlay = rootNavigatorKey.currentState?.overlay;
    if (overlay == null) {
      // Guard 2: app not yet built / splash. Drop silently.
      debugPrint('[MessageBanner] no overlay — drop banner');
      return;
    }

    // Replace any current banner — latest message takes precedence.
    _dismissCurrent();

    final entry = OverlayEntry(
      builder: (_) => MessageBanner(
        data: data,
        onTap: () => _navigateTo(data.conversationId),
        onDismiss: _dismissCurrent,
      ),
    );
    _current = entry;
    overlay.insert(entry);

    _autoDismissTimer = Timer(_autoDismissDuration, _dismissCurrent);
  }

  void _dismissCurrent() {
    _autoDismissTimer?.cancel();
    _autoDismissTimer = null;
    _current?.remove();
    _current = null;
  }

  void _navigateTo(String conversationId) {
    _dismissCurrent();
    // R-02: only a well-formed room id becomes a path (chat_route.dart).
    final path = chatRoutePath(conversationId);
    if (path == null) return;
    PendingNavigation.submitExternal(PendingNavItem(
      path: path,
      mode: PendingNavMode.push,
    ));
  }
}
