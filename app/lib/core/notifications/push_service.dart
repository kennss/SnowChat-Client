/// @file        push_service.dart
/// @description Push notification service. FCM token management + background notification trigger based on Socket.IO events.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-03-30
/// @lastUpdated 2026-12-20 (registerFcmToken logs the token's length only — no prefix of it; a failure by type only —
///              design Documentation/TO-DO/2026-12-19-account-switch-isolation-design.md §3.6). Earlier 2026-12-17 (clearNotificationShade() cancels the message notifications only —
///              NotificationService.cancelMessageNotifications; the package-wide cancelAll took a ringing call's
///              notification and the call could not be answered). Earlier 2026-12-01 (comments translated to English). Earlier 2026-12-01 (SC-41: no ai_task_completed branch — the AI task relay is gone). Earlier 2026-12-01 (clearNotificationShade(): also run when the app lock opens — the
///              notifications posted while the lock covered the app are cleared then, SC-37).
///              Earlier 2026-11-30 (PUT /devices/push-token carries no appVersion — the server stores no build number). Earlier 2026-11-22 (the notification prompt is askStartupPrompts — the one place it is asked, followed by the microphone). Earlier 2026-11-22 (unregisterPushToken() removed: nothing called it, and it sent a null token
///              the server refuses — the server clears the tokens of a device whose session ended). Earlier 2026-11-22 (friend graph off the server: no `friend_request` push type any more — a
///              friend request is a sealed message, pushed as "New message", and its notification
///              comes from the decrypt (NotificationService.showFriendNotification); the device id
///              travels in the body of PUT /devices/push-token). Earlier 2026-11-20 (v1 groups removed: no socket group-invite listener — an invite into a group protocol v2 group arrives as a sealed 1:1 message and is listed in the Chats tab). Earlier 2026-07-15 (registerFcmToken now sends appVersion so the server's UserDevice.appVersion stays fresh on every launch — fixes stale-build mis-fire of the sealed_control / VoIP version gates). Earlier 2026-06-08 (Bug B-1: clear notification shade on foreground +
///              on conversation open. Samsung One UI badge follows active-
///              notification count, not app_badge_plus, so unread badge stays
///              stuck at N until the shade is cleared. PushService now observes
///              app lifecycle → cancelAll on resume; setActiveConversation now
///              cancels that conversation's notification on open.). Earlier
///              2026-05-03 (v215: iOS APNs alert path restored. In the cert-era VoIP-only
///              focus period iOS skipped push_service entirely, but v215
///              (AppDelegate) implemented didRegisterForRemoteNotificationsWithDevice-
///              Token + Messaging.apnsToken forward → getAPNSToken() can
///              return valid hex. The iOS branch registers the raw APNs token with the server
///              (server PushNotificationService uses APNs directly,
///              not FCM-routing). The cold-launch didRegister race is covered
///              by retry. Earlier 2026-04-26: header English translation.)
///
/// @functions
///  - PushService: service that receives push notification events and triggers local notifications
///  - PushService.initialize(): obtain push token (FCM Android / APNs iOS) + lifecycle observer
///  - PushService.setActiveConversation(): track viewed conversation + cancel its lingering notification on open
///  - PushService.didChangeAppLifecycleState(): foreground → clearNotificationShade() (Samsung badge fix)
///  - PushService.clearNotificationShade(): cancel the message notifications (resume, app lock opened)
///  - PushService.registerFcmToken(): register push token with server
///  - PushService._waitForApnsToken(): iOS APNs token retry helper (v215, cover didRegister race)
///  - PushService.dispose(): resource cleanup

import 'dart:async';
import 'dart:io';

import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:snowchat/core/permissions/microphone_permission.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart'
    show WidgetsBinding, WidgetsBindingObserver, AppLifecycleState;

import '../network/api_client.dart';
import '../network/api_endpoints.dart';
import '../storage/secure_storage.dart';
import 'notification_service.dart';

/// Manages push notification triggers based on FCM + Socket.IO events.
///
/// Privacy policy (Zero-Knowledge):
/// - Push payload contains NO message content
/// - Data-only: { type: "new_message", conversationId: "..." }
/// - Client receives silent push -> fetches encrypted message -> decrypts -> shows local notification
class PushService with WidgetsBindingObserver {
  final NotificationService _notificationService;
  final ApiClient _apiClient;
  final SecureStorageService _secureStorage;

  /// Current user's SnowChat ID — used to filter out own messages.
  String? mySnowId;

  /// The conversation the user is currently viewing (null = none). Set by
  /// chat_screen on open / leave. Used to clear that conversation's lingering
  /// notification the moment it is opened.
  String? _activeConversationId;

  // Recently notified message IDs — prevents Socket.IO + FCM duplicate alerts.
  final Set<String> _recentlyNotifiedIds = {};

  StreamSubscription<String>? _tokenRefreshSubscription;

  PushService({
    required NotificationService notificationService,
    required ApiClient apiClient,
    required SecureStorageService secureStorage,
  })  : _notificationService = notificationService,
        _apiClient = apiClient,
        _secureStorage = secureStorage;

  String? _cachedFcmToken;

  /// Initialize push service: request permission, get FCM token, register listeners.
  Future<void> initialize() async {
    // Lifecycle observer — clear lingering notifications on foreground. Samsung
    // One UI derives the launcher badge from the active-notification count
    // (not app_badge_plus), so unless we cancel the shade the badge stays stuck
    // at N even after every message is read (pajooman003 "70 unread" report,
    // 2026-05-30 — measured launcher "notification listener: N, badge provider:
    // 0"). Foreground = the user is in the app → clear the message shade.
    WidgetsBinding.instance.addObserver(this);

    final fcm = FirebaseMessaging.instance;

    // The start prompts, one at a time: notifications (iOS: the dialog and
    // the APNs registration; Android 13+: the dialog), then the microphone on
    // the first run (core/permissions/microphone_permission.dart).
    await askStartupPrompts();

    // v215 (2026-05-03): platform-aware token. iOS server uses direct APNs
    // (apnsService.send) so register raw APNs hex token. Android keeps FCM.
    if (Platform.isIOS) {
      // AppDelegate.didRegisterForRemoteNotificationsWithDeviceToken (v215)
      // forwards token to Messaging.apnsToken; getAPNSToken() then returns
      // hex. cold-launch race covered by retry.
      final apnsToken = await _waitForApnsToken();
      if (apnsToken != null) {
        _cachedFcmToken = apnsToken;
        await registerFcmToken(apnsToken);
        debugPrint('[PushService] Initialized with APNs (iOS, v215)');
      } else {
        debugPrint('[PushService] iOS APNs token not available after retry — '
            'check notification permission + AppDelegate didRegister callback');
      }
      return;
    }

    // Android FCM
    _cachedFcmToken = await fcm.getToken();
    if (_cachedFcmToken != null) {
      await registerFcmToken(_cachedFcmToken!);
    }

    // Listen for token refresh
    _tokenRefreshSubscription =
        fcm.onTokenRefresh.listen(registerFcmToken);

    // Foreground FCM messages — Socket.IO handles these, so we skip
    FirebaseMessaging.onMessage.listen(_onForegroundFcm);

    debugPrint('[PushService] Initialized with FCM (Android)');
  }

  /// v215: iOS APNs token retry. getAPNSToken() returns valid hex only after
  /// the native AppDelegate's didRegisterForRemote-NotificationsWithDeviceToken
  /// callback has set Messaging.apnsToken. Covers the race between cold-launch ↔
  /// didRegister (max ~5 s wait).
  Future<String?> _waitForApnsToken({
    int retries = 10,
    Duration interval = const Duration(milliseconds: 500),
  }) async {
    for (int i = 0; i < retries; i++) {
      try {
        final token = await FirebaseMessaging.instance.getAPNSToken();
        if (token != null && token.isNotEmpty) return token;
      } catch (e) {
        debugPrint('[PushService] getAPNSToken attempt $i failed: $e');
      }
      await Future.delayed(interval);
    }
    return null;
  }

  /// Retry token registration after auth completes (device_id now available).
  /// v215: platform-aware — iOS uses APNs hex (server direct APNs), Android FCM.
  Future<void> retryTokenRegistration() async {
    _cachedFcmToken ??= Platform.isIOS
        ? await _waitForApnsToken()
        : await FirebaseMessaging.instance.getToken();
    if (_cachedFcmToken != null) {
      await registerFcmToken(_cachedFcmToken!);
    }
  }

  /// Register FCM token with the server.
  Future<void> registerFcmToken(String token) async {
    try {
      final deviceId = await _secureStorage.read('device_id');
      if (deviceId == null) {
        debugPrint('[PushService] No device_id — skipping token registration');
        return;
      }
      await _apiClient.dio.put(
        ApiEndpoints.devicePushToken,
        data: {
          'deviceId': deviceId,
          'pushToken': token,
          'platform': Platform.isIOS ? 'ios' : 'android',
        },
      );
      // Never any part of the token (design 2026-12-19-account-switch-isolation
      // §3.6) — its length only, as VoipPushService does.
      debugPrint('[PushService] FCM token registered (len=${token.length})');
    } catch (e) {
      debugPrint('[PushService] Failed to register FCM token (${e.runtimeType})');
    }
  }

  /// Handle foreground FCM message — Socket.IO already handles this, skip.
  void _onForegroundFcm(RemoteMessage message) {
    final type = message.data['type'] as String?;
    final msgId = message.data['messageId'] as String?;

    // Phase I (§25): FCM Voice Push — foreground safety belt.
    // The server `callHandler` only sends when `recipientSocketIds.length === 0`,
    // so this path itself is unreachable while in foreground + connected. Only
    // reachable in the race window where the socket briefly disconnects. In that
    // case `sealed_call_signaling` arrives again on reconnect, so skip silently
    // here (avoids duplicate CallKit).
    if (type == 'incoming_call') {
      debugPrint('[PushService] Foreground incoming_call — socket path will handle');
      return;
    }

    debugPrint('[PushService] Foreground FCM received (skipped): $msgId');
  }

  /// Deduplicate notification by message ID.
  /// Returns true if this ID was already notified recently.
  bool _isDuplicate(String? msgId) {
    if (msgId == null) return false;
    if (_recentlyNotifiedIds.contains(msgId)) return true;
    _recentlyNotifiedIds.add(msgId);
    Future.delayed(const Duration(minutes: 5),
        () => _recentlyNotifiedIds.remove(msgId));
    return false;
  }

  /// Set the currently active conversation (for notification suppression).
  ///
  /// On open we also cancel that conversation's lingering local notification
  /// immediately — the app-built notifications use `conversationId.hashCode`
  /// as their id (NotificationService.showMessageNotification), so a precise
  /// per-conversation cancel clears the one the user just opened without
  /// touching the others. The foreground clear (didChangeAppLifecycleState)
  /// covers FCM-displayed message notifications whose ids we don't own.
  void setActiveConversation(String? conversationId) {
    _activeConversationId = conversationId;
    if (conversationId != null && conversationId.isNotEmpty) {
      _notificationService.cancelForConversation(conversationId);
    }
  }

  /// Foreground transition → clear the message notification shade.
  ///
  /// Samsung One UI's launcher badge follows the active-notification count, so
  /// read messages whose notifications are never dismissed keep the badge
  /// pinned at N. The message notifications go — including FCM-displayed ones
  /// (posted by the Firebase SDK under our package), found by their channel.
  /// Never the whole package's: the ringing call's notification
  /// (flutter_callkit_incoming) is one of them, and a package-wide cancel on
  /// resume left a call ringing with nothing to answer it (2026-12-17).
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) clearNotificationShade();
  }

  /// Cancel the message notifications: on resume, and when the app lock
  /// opens (SC-37 — while the lock covered the app, messages were notified
  /// by the OS instead of the in-app banner).
  void clearNotificationShade() {
    unawaited(_notificationService.cancelMessageNotifications());
    // Re-assert active-conversation clear in case a notification raced in
    // just before resume (FG receipt path still builds one).
    final active = _activeConversationId;
    if (active != null && active.isNotEmpty) {
      _notificationService.cancelForConversation(active);
    }
  }

  /// Clean up subscriptions.
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _tokenRefreshSubscription?.cancel();
  }
}
