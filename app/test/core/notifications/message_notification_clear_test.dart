/// @file        message_notification_clear_test.dart
/// @description NotificationService.messageNotificationsIn: the app clears only message notifications when it comes
///              to the front — never a call's (flutter_callkit_incoming's ringing, ongoing or missed-call notification,
///              posted under the same package). A package-wide cancel on resume took a ringing call's notification and
///              left the call with nothing to answer it (Galaxy, 2026-12-17).
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-17
/// @lastUpdated 2026-12-17
///
/// @functions
///  - main(): which active notifications are cancelled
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
      n(259635863, 'callkit_incoming_channel_id'),
      n(7, 'callkit_ongoing_channel_id'),
      n(8, 'callkit_missed_channel_id'),
      n(9, null),
      n(null, kMessagesChannel),
    ]);
    expect(targets, [
      (id: 1, tag: null),
      (id: 0, tag: kServerPushTag),
      (id: 2, tag: null),
      (id: 3, tag: null),
      (id: 4, tag: null),
      (id: 5, tag: null),
      (id: 6, tag: 'FCM-Notification:1'),
    ]);
  });
}
