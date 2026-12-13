/// @file        notification_content.dart
/// @description A-16 / SC-34: how much a local notification shows — the
///              sender's name and the start of the message, the name only, or
///              nothing that names anyone. Notifications are made on the phone
///              (the server's push says only "New message"), but they appear
///              on the lock screen and stay in the system's notification
///              history, outside the app lock and the encrypted database.
///              This file decides the wording; NotificationService shows it.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-11-29
/// @lastUpdated 2026-12-10 (joinRequestNotificationText(): a community join request for an admin). Earlier 2026-12-08 (a
///              notification nobody chose a level for shows the name only — with or without an app passcode; W-18). Earlier 2026-11-29
///
/// @functions
///  - NotificationContent: the three levels (stored value, label, description)
///  - NotificationContent.fromStored(): the level of a stored value, or null
///  - defaultNotificationContent: the level when none was chosen (name only)
///  - NotificationText: title + body of one notification
///  - messageNotificationText() / groupMessageNotificationText() /
///    groupInviteNotificationText() / friendNotificationText() /
///    joinRequestNotificationText(): the wording at a level
library;

/// How much a local notification shows.
enum NotificationContent {
  /// The sender (or group) and the start of the message.
  nameAndMessage('name_and_message', 'Name and message',
      'Who wrote, and the start of the message'),

  /// The sender (or group), not the message.
  nameOnly('name_only', 'Name only', 'Who wrote, but not what'),

  /// "New message" only — no name, no content.
  nothing('nothing', 'No name or message', 'Only "New message"');

  const NotificationContent(this.stored, this.label, this.description);

  /// The value kept in secure storage.
  final String stored;

  /// Short name for the settings screen.
  final String label;

  /// One line under the label.
  final String description;

  /// The level of a value read from storage; null when absent or unknown.
  static NotificationContent? fromStored(String? value) {
    for (final level in values) {
      if (level.stored == value) return level;
    }
    return null;
  }
}

/// The level when the user never chose one: who wrote, not what. The text of a
/// notification also lands in the system's notification history (Android 11+
/// keeps it 24 hours when the user turned that on), outside the app lock and the
/// encrypted database, so the message itself is shown only when the user asks.
const NotificationContent defaultNotificationContent =
    NotificationContent.nameOnly;

/// The title and body of one notification.
typedef NotificationText = ({String title, String body});

const String _appName = 'SnowChat';
const String _newMessage = 'New message';

/// A 1:1 message from [senderName] whose preview is [preview].
NotificationText messageNotificationText(
  NotificationContent level, {
  required String senderName,
  required String preview,
}) =>
    switch (level) {
      NotificationContent.nameAndMessage => (title: senderName, body: preview),
      NotificationContent.nameOnly => (title: senderName, body: _newMessage),
      NotificationContent.nothing => (title: _appName, body: _newMessage),
    };

/// A message of the group [groupName] from [senderName].
NotificationText groupMessageNotificationText(
  NotificationContent level, {
  required String groupName,
  required String senderName,
  required String preview,
}) =>
    switch (level) {
      NotificationContent.nameAndMessage =>
        (title: groupName, body: '$senderName: $preview'),
      NotificationContent.nameOnly =>
        (title: groupName, body: '$_newMessage from $senderName'),
      NotificationContent.nothing => (title: _appName, body: _newMessage),
    };

/// [inviterName] invited this user to [groupTitle] (null or empty: unnamed).
/// An invitation carries no message, so only [NotificationContent.nothing]
/// changes it.
NotificationText groupInviteNotificationText(
  NotificationContent level, {
  required String inviterName,
  required String? groupTitle,
}) {
  if (level == NotificationContent.nothing) {
    return (title: _appName, body: 'New group invitation');
  }
  final title =
      (groupTitle == null || groupTitle.isEmpty) ? 'a group' : groupTitle;
  return (
    title: 'Group invitation',
    body: '$inviterName invited you to $title',
  );
}

/// [requesterName] asked to join the community [communityTitle] (null or empty: unnamed), for one of its admins.
/// A request carries no message, so only [NotificationContent.nothing] changes it.
NotificationText joinRequestNotificationText(
  NotificationContent level, {
  required String requesterName,
  required String? communityTitle,
}) {
  if (level == NotificationContent.nothing) {
    return (title: _appName, body: 'New join request');
  }
  final title = (communityTitle == null || communityTitle.isEmpty) ? 'your community' : communityTitle;
  return (title: 'Join request', body: '$requesterName asked to join $title');
}

/// A friend request from [name] ([accepted] false) or this user's request
/// accepted by [name]. Only [NotificationContent.nothing] changes it.
NotificationText friendNotificationText(
  NotificationContent level, {
  required String name,
  required bool accepted,
}) {
  if (level == NotificationContent.nothing) {
    return (
      title: _appName,
      body: accepted ? 'Friend request accepted' : 'New friend request',
    );
  }
  return (
    title: _appName,
    body: accepted
        ? '$name accepted your friend request'
        : '$name sent you a friend request',
  );
}
