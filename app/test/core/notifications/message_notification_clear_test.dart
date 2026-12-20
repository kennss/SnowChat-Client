/// @file        message_notification_clear_test.dart
/// @description NotificationService.messageNotificationsIn: the app clears only message notifications when it comes
///              to the front — never a call's (flutter_native_callkit's ringing or ongoing notification, channels
///              nck_incoming_v1 / nck_ongoing_v1, posted under the same package). A package-wide cancel on resume took a
///              ringing call's notification and left the call with nothing to answer it (Galaxy, 2026-12-17).
///              D-27: every notification the app posts is in a message channel and carries kAppNotificationTag, so
///              it never shares (tag, id) with the plugin's untagged call notifications.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-17
/// @lastUpdated 2026-12-19 (call channels are flutter_native_callkit's; D-27 tag checks)
///
/// @functions
///  - main(): which active notifications are cancelled; every app notification is tagged and in a message channel
library;

import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:snowchat/core/notifications/notification_service.dart';

void main() {
  ActiveNotification n(int? id, String? channel, {String? tag}) =>
      ActiveNotification(id: id, channelId: channel, tag: tag);

  test('message channels go (the server push with its tag too); call channels and unknown ones stay', () {
    final targets = NotificationService.messageNotificationsIn([
      n(1, kMessagesChannel),
      n(0, kMessagesChannel, tag: kServerPushTag),
      n(2, kGroupMessagesChannel),
      n(3, kGroupInvitesChannel),
      n(4, kJoinRequestsChannel),
      n(5, kFriendsChannel),
      n(6, kFirebaseFallbackChannel, tag: 'FCM-Notification:1'),
      n(7100, 'nck_incoming_v1'),
      n(7101, 'nck_ongoing_v1'),
      n(9, null),
      n(null, kMessagesChannel),
      n(7100, kMessagesChannel, tag: kAppNotificationTag),
    ]);
    expect(targets, [
      (id: 1, tag: null),
      (id: 0, tag: kServerPushTag),
      (id: 2, tag: null),
      (id: 3, tag: null),
      (id: 4, tag: null),
      (id: 5, tag: null),
      (id: 6, tag: 'FCM-Notification:1'),
      (id: 7100, tag: kAppNotificationTag),
    ]);
  });

  test('D-27: every notification the app posts is tagged and in a message channel', () {
    expect(NotificationService.allAndroidDetails, hasLength(5));
    for (final d in NotificationService.allAndroidDetails) {
      expect(d.tag, kAppNotificationTag, reason: d.channelId);
      expect(kMessageNotificationChannels, contains(d.channelId));
    }
  });
}
