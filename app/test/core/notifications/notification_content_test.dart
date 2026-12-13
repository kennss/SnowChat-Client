/// @file        notification_content_test.dart
/// @description A-16 / SC-34: the wording of each local notification at each
///              level — name and message, name only (no message), nothing
///              (no name, no message) — the default (name only with an app
///              passcode) and the stored values.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-11-29
/// @lastUpdated 2026-12-10 (join requests — joinRequestNotificationText). Earlier 2026-12-08 (the default is name only for everyone). Earlier 2026-11-29
///
/// @functions
///  - main(): the cases above
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:snowchat/core/notifications/notification_content.dart';

void main() {
  const name = 'Alice';
  const secret = 'meet at 7, the code is 4821';

  bool leaks(NotificationText t, String s) =>
      t.title.contains(s) || t.body.contains(s);

  test('1:1 message at each level', () {
    final full = messageNotificationText(NotificationContent.nameAndMessage,
        senderName: name, preview: secret);
    expect(full, (title: name, body: secret));

    final nameOnly = messageNotificationText(NotificationContent.nameOnly,
        senderName: name, preview: secret);
    expect(nameOnly.title, name);
    expect(leaks(nameOnly, secret), isFalse);

    final nothing = messageNotificationText(NotificationContent.nothing,
        senderName: name, preview: secret);
    expect(leaks(nothing, name), isFalse);
    expect(leaks(nothing, secret), isFalse);
  });

  test('group message at each level', () {
    const group = 'Climbing club';
    final full = groupMessageNotificationText(NotificationContent.nameAndMessage,
        groupName: group, senderName: name, preview: secret);
    expect(full, (title: group, body: '$name: $secret'));

    final nameOnly = groupMessageNotificationText(NotificationContent.nameOnly,
        groupName: group, senderName: name, preview: secret);
    expect(nameOnly.title, group);
    expect(nameOnly.body.contains(name), isTrue);
    expect(leaks(nameOnly, secret), isFalse);

    final nothing = groupMessageNotificationText(NotificationContent.nothing,
        groupName: group, senderName: name, preview: secret);
    for (final s in [group, name, secret]) {
      expect(leaks(nothing, s), isFalse);
    }
  });

  test('group invitations and friend notices name no one at "nothing"', () {
    const group = 'Climbing club';
    for (final level in [
      NotificationContent.nameAndMessage,
      NotificationContent.nameOnly,
    ]) {
      final invite = groupInviteNotificationText(level,
          inviterName: name, groupTitle: group);
      expect(invite.body, '$name invited you to $group');
      expect(friendNotificationText(level, name: name, accepted: true).body,
          '$name accepted your friend request');
    }
    expect(
        groupInviteNotificationText(NotificationContent.nameOnly,
                inviterName: name, groupTitle: null)
            .body,
        '$name invited you to a group');

    final invite = groupInviteNotificationText(NotificationContent.nothing,
        inviterName: name, groupTitle: group);
    expect(leaks(invite, name) || leaks(invite, group), isFalse);
    for (final accepted in [true, false]) {
      final friend = friendNotificationText(NotificationContent.nothing,
          name: name, accepted: accepted);
      expect(leaks(friend, name), isFalse);
    }
  });

  test('join requests name the requester and the community, and no one at "nothing"', () {
    const community = 'Climbing club';
    for (final level in [
      NotificationContent.nameAndMessage,
      NotificationContent.nameOnly,
    ]) {
      final request = joinRequestNotificationText(level,
          requesterName: name, communityTitle: community);
      expect(request.title, 'Join request');
      expect(request.body, '$name asked to join $community');
    }
    expect(
        joinRequestNotificationText(NotificationContent.nameOnly,
                requesterName: name, communityTitle: '')
            .body,
        '$name asked to join your community');
    final nothing = joinRequestNotificationText(NotificationContent.nothing,
        requesterName: name, communityTitle: community);
    expect(leaks(nothing, name) || leaks(nothing, community), isFalse);
    expect(nothing.body, 'New join request');
  });

  test('default: name only, with or without an app passcode', () {
    expect(defaultNotificationContent, NotificationContent.nameOnly);
  });

  test('stored values round-trip; anything else is "not chosen"', () {
    for (final level in NotificationContent.values) {
      expect(NotificationContent.fromStored(level.stored), level);
    }
    expect(NotificationContent.fromStored(null), isNull);
    expect(NotificationContent.fromStored('everything'), isNull);
  });
}
