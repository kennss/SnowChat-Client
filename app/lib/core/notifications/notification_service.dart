/// @file        notification_service.dart
/// @description Local notification service. Displays local notifications based on decrypted messages, iOS permission requests, notification tap navigation handling.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-03-30
/// @lastUpdated 2026-12-19 (D-27: every notification the app posts carries the Android tag kAppNotificationTag and
///              is cancelled with it — the call plugin's untagged notifications (ids 7100–7164) can never collide
///              with a hashed message id; the Android details are static (…AndroidDetails) so a test checks them).
///              Earlier 2026-12-17 (cancelMessageNotifications() replaces cancelAll(): on Android it cancels only the
///              notifications of the message channels (kMessageNotificationChannels) — the package-wide cancelAll on
///              resume took the ringing call's notification with it and the call could not be answered).
///              Earlier 2026-12-11 (QA-16: after putting up its own notification the app takes away the server push's system notification (tag kServerPushTag, Android)). Earlier 2026-12-10 (showJoinRequestNotification(): a community join request an admin decides — the tap opens
///              the Communities tab with that community unfolded, communityPayload()). Earlier 2026-11-29 (A-16 / SC-34:
///              every notification is worded at the level the user chose —
///              name and message, name only, or nothing that names anyone (notification_content.dart);
///              contentLevel is read just before showing, and a level that cannot be read is "nothing").
///              Earlier 2026-11-22 (asks no permission: the notification prompt is askStartupPrompts only — requestPermissions() removed). Earlier 2026-11-22 (route payloads are `route:<path>` — the group invite notification opens the chat list, where invites wait, instead of /chat/<groupId>; a tap that launched the app — getNotificationAppLaunchDetails — is
///              delivered once its callback is set, so a friend notification tapped after the app was
///              closed still opens the Friends tab (and a message one its chat); handleTapPayload()
///              routes a payload). Earlier 2026-11-22 (showFriendNotification(): a friend request
///              received or accepted while the
///              app is open — the tap opens the Friends tab (onRouteTap, payload friendsPayload) instead
///              of a chat; a friend request used to open `/chat/__friend_request__…`, a room that does
///              not exist). Earlier 2026-11-22 (showGroupInviteNotification(): an invite that arrives while the app is open — the server's push is not shown in the foreground, and nothing else told the user)
///
/// @functions
///  - NotificationService: local notification initialization and management class
///  - NotificationService.initialize(): initialize notification plugin and request permissions
///  - NotificationService.contentLevel: reads the level notifications are worded at (A-16)
///  - NotificationService.showMessageNotification(): show 1:1 message local notification
///  - NotificationService.showGroupNotification(): show group message local notification
///  - NotificationService.showGroupInviteNotification(): an invite that arrived while the app is open
///  - NotificationService.showFriendNotification(): a friend request received / accepted (tap → Friends tab)
///  - NotificationService.showJoinRequestNotification(): a join request waiting for this admin (tap → Communities)
///  - NotificationService.friendsPayload / communityPayload() / onRouteTap: a notification that opens a tab, not a chat
///  - NotificationService.messageAndroidDetails … friendAndroidDetails / allAndroidDetails: each kind's Android
///    details — a message channel and the tag kAppNotificationTag (D-27)
///  - NotificationService.cancelForConversation(): cancel a conversation's notification (with its tag)
///  - NotificationService.cancelMessageNotifications() / messageNotificationsIn(): clear the message notifications
///    only (Android: by channel, kMessageNotificationChannels) — never a call's
///  - NotificationService.handleTapPayload(): route a tapped notification's payload (a tap that
///    launched the app waits for its callback)

import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';

import 'notification_content.dart';

/// QA-16: the Android tag of the server's new-message push notification
/// (server PushNotificationService — the two change together).
const String kServerPushTag = 'snowchat_new_message';

/// D-27 (2026-12-19): the Android tag of every notification this app posts
/// itself (messages, group messages, group invites, join requests, friends),
/// and the tag it cancels them with. Android tells notifications apart by
/// (tag, id); the call plugin's notifications (flutter_native_callkit, ids
/// 7100–7164 by default) carry no tag. This app's ids are 32-bit hashes, so
/// one could fall in that range — with this tag it can never replace or
/// cancel a call's notification, whatever its id. A notification an older
/// build posted without the tag is cleared by channel on resume
/// ([NotificationService.cancelMessageNotifications]).
const String kAppNotificationTag = 'snowchat_app';

/// The Android notification channels of message notifications — the ones the
/// app clears when it comes to the front ([NotificationService.cancelMessageNotifications]).
/// The server's new-message push posts in [kMessagesChannel] (server
/// PushNotificationService — the two change together); a Firebase notification
/// without a channel lands in Firebase's fallback channel.
const String kMessagesChannel = 'snowchat_messages';
const String kGroupMessagesChannel = 'snowchat_group_messages';
const String kGroupInvitesChannel = 'snowchat_group_invites';
const String kJoinRequestsChannel = 'snowchat_join_requests';
const String kFriendsChannel = 'snowchat_friends';
const String kFirebaseFallbackChannel = 'fcm_fallback_notification_channel';
const Set<String> kMessageNotificationChannels = {
  kMessagesChannel,
  kGroupMessagesChannel,
  kGroupInvitesChannel,
  kJoinRequestsChannel,
  kFriendsChannel,
  kFirebaseFallbackChannel,
};

/// Callback type for handling notification taps.
/// Receives the conversationId to navigate to.
typedef NotificationTapCallback = void Function(String conversationId);

/// Service for displaying local notifications after E2EE message decryption.
///
/// Push notification flow (Zero-Knowledge):
/// 1. Server sends data-only push: { type: "new_message", conversationId }
/// 2. Client receives silent push / socket event while backgrounded
/// 3. Client fetches encrypted message from server
/// 4. Client decrypts locally with libsignal
/// 5. This service shows a local notification with decrypted content
///
/// The push payload NEVER contains message content.
class NotificationService {
  static final NotificationService _instance = NotificationService._internal();
  factory NotificationService() => _instance;
  NotificationService._internal();

  final FlutterLocalNotificationsPlugin _plugin =
      FlutterLocalNotificationsPlugin();

  bool _initialized = false;

  NotificationTapCallback? _onNotificationTap;
  void Function(String route)? _onRouteTap;

  /// The payload of the notification whose tap launched the app, until the
  /// callback that takes it is set.
  String? _launchPayload;

  /// A-16: reads the level the notifications are worded at (the user's
  /// choice, or the default for this device). Set by the app's provider; until
  /// it is set, or when it throws (secure storage unreadable — the device was
  /// not unlocked since boot), the level is [NotificationContent.nothing].
  Future<NotificationContent> Function()? contentLevel;

  Future<NotificationContent> _level() async {
    final read = contentLevel;
    if (read == null) return NotificationContent.nothing;
    try {
      return await read();
    } catch (e) {
      debugPrint('[NotificationService] content level not read: ${e.runtimeType}');
      return NotificationContent.nothing;
    }
  }

  /// Callback invoked when user taps a notification.
  NotificationTapCallback? get onNotificationTap => _onNotificationTap;
  set onNotificationTap(NotificationTapCallback? callback) {
    _onNotificationTap = callback;
    _deliverLaunchTap();
  }

  /// Callback invoked when the user taps a notification that opens a screen
  /// of the app rather than a chat (the route, e.g. `/friends`).
  void Function(String route)? get onRouteTap => _onRouteTap;
  set onRouteTap(void Function(String route)? callback) {
    _onRouteTap = callback;
    _deliverLaunchTap();
  }

  /// The payload of a friend notification: its tap opens the Friends tab.
  /// Never a conversation id (those are snowIds or 64-hex group ids).
  static const String _routePrefix = 'route:';
  static const String friendsPayload = '${_routePrefix}/friends';

  /// The chat list, where group invites wait for an answer.
  static const String chatListPayload = '${_routePrefix}/chat';

  /// The payload of a join-request notification: the Communities tab with [groupId] unfolded.
  static String communityPayload(String groupId) => '${_routePrefix}/contacts?expand=$groupId';

  // The Android details of every notification this app posts itself — each in
  // one of [kMessageNotificationChannels], each tagged [kAppNotificationTag]
  // (D-27). The two are checked by message_notification_clear_test.
  @visibleForTesting
  static const AndroidNotificationDetails messageAndroidDetails = AndroidNotificationDetails(
    kMessagesChannel,
    'Messages',
    channelDescription: 'New message notifications',
    importance: Importance.high,
    priority: Priority.high,
    showWhen: true,
    onlyAlertOnce: false, // Re-alert (sound+banner) on every update
    playSound: true,
    enableVibration: true,
    tag: kAppNotificationTag,
  );

  @visibleForTesting
  static const AndroidNotificationDetails groupMessageAndroidDetails = AndroidNotificationDetails(
    kGroupMessagesChannel,
    'Group Messages',
    channelDescription: 'New group message notifications',
    importance: Importance.high,
    priority: Priority.high,
    showWhen: true,
    onlyAlertOnce: false,
    playSound: true,
    enableVibration: true,
    tag: kAppNotificationTag,
  );

  @visibleForTesting
  static const AndroidNotificationDetails groupInviteAndroidDetails = AndroidNotificationDetails(
    kGroupInvitesChannel,
    'Group Invitations',
    channelDescription: 'Invitations to join a group',
    importance: Importance.high,
    priority: Priority.high,
    showWhen: true,
    playSound: true,
    enableVibration: true,
    tag: kAppNotificationTag,
  );

  @visibleForTesting
  static const AndroidNotificationDetails joinRequestAndroidDetails = AndroidNotificationDetails(
    kJoinRequestsChannel,
    'Join Requests',
    channelDescription: 'Requests to join a community you manage',
    importance: Importance.high,
    priority: Priority.high,
    showWhen: true,
    playSound: true,
    enableVibration: true,
    tag: kAppNotificationTag,
  );

  @visibleForTesting
  static const AndroidNotificationDetails friendAndroidDetails = AndroidNotificationDetails(
    kFriendsChannel,
    'Friends',
    channelDescription: 'Friend requests and acceptances',
    importance: Importance.high,
    priority: Priority.high,
    showWhen: true,
    playSound: true,
    enableVibration: true,
    tag: kAppNotificationTag,
  );

  /// Every notification kind above, for tests.
  @visibleForTesting
  static const List<AndroidNotificationDetails> allAndroidDetails = [
    messageAndroidDetails,
    groupMessageAndroidDetails,
    groupInviteAndroidDetails,
    joinRequestAndroidDetails,
    friendAndroidDetails,
  ];

  /// Initialize the local notification plugin and request permissions.
  Future<void> initialize() async {
    if (_initialized) return;

    const androidSettings =
        AndroidInitializationSettings('@mipmap/ic_launcher');

    // No prompt here: the notification prompt is asked in one place,
    // askStartupPrompts (core/permissions/microphone_permission.dart) — two
    // requests at once make Android answer the second "denied" unseen.
    const iosSettings = DarwinInitializationSettings(
      requestAlertPermission: false,
      requestBadgePermission: false,
      requestSoundPermission: false,
    );

    const initSettings = InitializationSettings(
      android: androidSettings,
      iOS: iosSettings,
    );

    await _plugin.initialize(
      initSettings,
      onDidReceiveNotificationResponse: _onNotificationResponse,
    );

    // A tap on one of this app's notifications after the app was closed
    // launches it without a response event: its payload is taken here and
    // delivered once the app set the callback for it.
    try {
      final launch = await _plugin.getNotificationAppLaunchDetails();
      final payload = launch?.notificationResponse?.payload;
      if ((launch?.didNotificationLaunchApp ?? false) &&
          payload != null &&
          payload.isNotEmpty) {
        _launchPayload = payload;
        _deliverLaunchTap();
      }
    } catch (e) {
      debugPrint('[NotificationService] launch details not read: ${e.runtimeType}');
    }

    _initialized = true;
    debugPrint('[NotificationService] Initialized');
  }

  /// Show a local notification for a 1:1 message.
  ///
  /// Called after the client has decrypted the message locally.
  /// [senderName] — display name of the sender.
  /// [preview] — decrypted message preview text.
  /// [conversationId] — used for navigation on tap.
  Future<void> showMessageNotification({
    required String senderName,
    required String preview,
    required String conversationId,
  }) async {
    if (!_initialized) {
      debugPrint('[NotificationService] Not initialized, skipping notification');
      return;
    }


    const iosDetails = DarwinNotificationDetails(
      presentAlert: true,
      presentBanner: true,
      presentList: true,
      presentBadge: true,
      presentSound: true,
    );

    const details = NotificationDetails(
      android: messageAndroidDetails,
      iOS: iosDetails,
    );

    // Android: fixed ID per conversation (update in place, re-alert via onlyAlertOnce:false)
    // iOS: unique ID per message (iOS silently updates same-ID notifications without re-alerting)
    final notificationId = Platform.isAndroid
        ? conversationId.hashCode
        : DateTime.now().millisecondsSinceEpoch % 0x7FFFFFFF;

    final text = messageNotificationText(
      await _level(),
      senderName: senderName,
      preview: preview,
    );
    await _plugin.show(
      notificationId,
      text.title,
      text.body,
      details,
      payload: conversationId,
    );
    await _clearServerPush();
  }


  /// QA-16: the system notification the server's push put up while the app
  /// was in the background ("SnowChat / New message" — Android shows the push's
  /// own notification block, which wakes a stopped app). Once this app has put
  /// up its own notification for what arrived, that one only repeats it: it
  /// goes. The server tags it [kServerPushTag] (PushNotificationService); a
  /// server without the tag leaves nothing to find here. Android only. Never
  /// throws.
  Future<void> _clearServerPush() async {
    if (!Platform.isAndroid) return;
    try {
      await _plugin.cancel(0, tag: kServerPushTag);
    } catch (e) {
      debugPrint('[Notification] server push not cleared: ${e.runtimeType}');
    }
  }

  /// Show a local notification for a group message.
  ///
  /// [groupName] — display name of the group.
  /// [senderName] — display name of the message sender.
  /// [preview] — decrypted message preview text.
  /// [conversationId] — used for navigation on tap.
  Future<void> showGroupNotification({
    required String groupName,
    required String senderName,
    required String preview,
    required String conversationId,
  }) async {
    if (!_initialized) {
      debugPrint('[NotificationService] Not initialized, skipping notification');
      return;
    }


    const iosDetails = DarwinNotificationDetails(
      presentAlert: true,
      presentBanner: true,
      presentList: true,
      presentBadge: true,
      presentSound: true,
    );

    const details = NotificationDetails(
      android: groupMessageAndroidDetails,
      iOS: iosDetails,
    );

    final notificationId = Platform.isAndroid
        ? conversationId.hashCode
        : DateTime.now().millisecondsSinceEpoch % 0x7FFFFFFF;

    final text = groupMessageNotificationText(
      await _level(),
      groupName: groupName,
      senderName: senderName,
      preview: preview,
    );
    await _plugin.show(
      notificationId,
      text.title,
      text.body,
      details,
      payload: conversationId,
    );
    await _clearServerPush();
  }

  /// An invite to a group, shown while the app is open (in the background
  /// the server's push covers it). The tap opens the chat list, where the
  /// invite waits for an answer ([groupId] names no conversation yet).
  Future<void> showGroupInviteNotification({
    required String inviterName,
    required String? groupTitle,
    required String groupId,
  }) async {
    if (!_initialized) {
      debugPrint('[NotificationService] Not initialized, skipping notification');
      return;
    }

    const iosDetails = DarwinNotificationDetails(
      presentAlert: true,
      presentBanner: true,
      presentList: true,
      presentBadge: false,
      presentSound: true,
    );
    const details = NotificationDetails(android: groupInviteAndroidDetails, iOS: iosDetails);

    final text = groupInviteNotificationText(
      await _level(),
      inviterName: inviterName,
      groupTitle: groupTitle,
    );
    await _plugin.show(
      groupId.hashCode,
      text.title,
      text.body,
      details,
      payload: chatListPayload,
    );
    await _clearServerPush();
  }

  /// A join request waiting for this admin's answer: [requesterName] asked to join [communityTitle]. Raised by
  /// the request becoming one an admin decides (gv2JoinRequestNotifierProvider) — in the background the
  /// request is taken in when the app next runs, and notified then. The tap opens the Communities tab with the
  /// community unfolded. One notification per request ([requestId]).
  Future<void> showJoinRequestNotification({
    required String requesterName,
    required String? communityTitle,
    required String groupId,
    required int requestId,
  }) async {
    if (!_initialized) {
      debugPrint('[NotificationService] Not initialized, skipping notification');
      return;
    }

    const iosDetails = DarwinNotificationDetails(
      presentAlert: true,
      presentBanner: true,
      presentList: true,
      presentBadge: false,
      presentSound: true,
    );
    const details = NotificationDetails(android: joinRequestAndroidDetails, iOS: iosDetails);

    final text = joinRequestNotificationText(
      await _level(),
      requesterName: requesterName,
      communityTitle: communityTitle,
    );
    await _plugin.show(
      Object.hash('join_request', requestId),
      text.title,
      text.body,
      details,
      payload: communityPayload(groupId),
    );
    await _clearServerPush();
  }

  /// A friend request received ([accepted] false: "[name] sent you a friend
  /// request") or this user's request accepted ("[name] accepted your
  /// friend request"), shown while the app is open (in the background the
  /// server's "New message" push covers it — the two cannot be told apart
  /// there, by design). The tap opens the Friends tab. One notification per
  /// account ([peer]): a newer one replaces it.
  Future<void> showFriendNotification({
    required String name,
    required String peer,
    required bool accepted,
  }) async {
    if (!_initialized) {
      debugPrint('[NotificationService] Not initialized, skipping notification');
      return;
    }
    const iosDetails = DarwinNotificationDetails(
      presentAlert: true,
      presentBanner: true,
      presentList: true,
      presentBadge: false,
      presentSound: true,
    );
    const details = NotificationDetails(android: friendAndroidDetails, iOS: iosDetails);
    final text = friendNotificationText(
      await _level(),
      name: name,
      accepted: accepted,
    );
    await _plugin.show(
      'friend:$peer'.hashCode,
      text.title,
      text.body,
      details,
      payload: friendsPayload,
    );
    await _clearServerPush();
  }

  /// Handle notification tap — open the screen it names, or the
  /// conversation.
  void _onNotificationResponse(NotificationResponse response) =>
      handleTapPayload(response.payload);

  /// Route the payload of a tapped notification: the Friends tab for a
  /// friend notification ([friendsPayload]), else the conversation it names.
  void handleTapPayload(String? payload) {
    if (payload == null || payload.isEmpty) return;
    if (payload.startsWith(_routePrefix)) {
      _onRouteTap?.call(payload.substring(_routePrefix.length));
      return;
    }
    debugPrint('[NotificationService] Notification tapped');
    _onNotificationTap?.call(payload);
  }

  /// Hand the launching tap's payload to its callback once that is set.
  void _deliverLaunchTap() {
    final payload = _launchPayload;
    if (payload == null) return;
    final ready = payload.startsWith(_routePrefix)
        ? _onRouteTap != null
        : _onNotificationTap != null;
    if (!ready) return;
    _launchPayload = null;
    // Not inside the caller's frame: the callbacks are set while the app's
    // widget tree builds, and a tap navigates.
    scheduleMicrotask(() => handleTapPayload(payload));
  }

  /// Cancel the message notifications (2026-12-17). Never the plugin's
  /// cancelAll: on Android that is NotificationManager.cancelAll for the whole
  /// package, and the ringing call's notification (then flutter_callkit_incoming;
  /// now flutter_native_callkit, channel nck_incoming_v1) is one of the package's — it went
  /// with the messages, and the Telecom call rang on with nothing to answer
  /// it (Galaxy, 2026-12-17: a touch on the heads-up pulled the shade, the app
  /// resumed, the notification was gone 3 ms later). On Android only the
  /// notifications in [kMessageNotificationChannels] go, whoever posted them
  /// (the Firebase SDK's under our package too). iOS has no call notification
  /// — CallKit is not one — so everything delivered goes.
  Future<void> cancelMessageNotifications() async {
    if (!Platform.isAndroid) {
      await _plugin.cancelAll();
      return;
    }
    final List<ActiveNotification> active;
    try {
      active = await _plugin.getActiveNotifications();
    } catch (e) {
      // Leave them: better a stale message notification than a lost call.
      debugPrint('[NotificationService] active notifications unreadable (${e.runtimeType})');
      return;
    }
    for (final target in messageNotificationsIn(active)) {
      await _plugin.cancel(target.id, tag: target.tag);
    }
  }

  /// Of [active], the message notifications ([kMessageNotificationChannels])
  /// as (id, tag) to cancel. Anything else — a call, a channel this list does
  /// not know — stays.
  @visibleForTesting
  static List<({int id, String? tag})> messageNotificationsIn(List<ActiveNotification> active) => [
        for (final a in active)
          if (a.id != null && kMessageNotificationChannels.contains(a.channelId)) (id: a.id!, tag: a.tag),
      ];

  /// Cancel notifications for a specific conversation.
  /// The tag is the one it was posted with ([kAppNotificationTag], Android;
  /// ignored elsewhere): an untagged cancel could take a call's notification
  /// whose id the hash happens to equal (D-27).
  Future<void> cancelForConversation(String conversationId) async {
    await _plugin.cancel(conversationId.hashCode, tag: kAppNotificationTag);
  }
}
