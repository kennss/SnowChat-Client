/// @file        direct_community_screens_test.dart
/// @description 1:1 chats, friends and communities through the app, on two
///              devices at once against the dev server (design
///              2026-11-20-community-roster-v1-removal §3.3, and the friend
///              list on the device of 2026-11-22-friend-graph-off-server): a
///              friend request and its acceptance as sealed contact notices
///              (each side's own list), a community (a group protocol v2
///              roster — design 2026-12-08-enterprise-admin-hidden-communities
///              §4) the guest is invited to and accepts on the Communities
///              tab, opened expanded there, a 1:1 started from the roster and talked in
///              both ways — each message stored in its SENDER's room, the
///              peer's snowId, and nowhere else — and a 1:1 the peer deletes
///              leaving this device too.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-11-21
/// @lastUpdated 2026-12-09 (the guest accepts the Accept of this run's invite tile — invites left by other runs may be listed too; the host scrolls to the 1:1 — below the group chats when there are many). Earlier 2026-12-08 (the community is a v2 roster: created with the guest invited, accepted on the tab, the guest removed, the community ended — no server community routes). Earlier 2026-11-22 (friend graph off the server: no find-or-create gate — anyone may start
///              a 1:1; friends are each device's list (ContactNotifier request / accept, the labels of
///              ContactEntry)). Earlier 2026-11-21 (acceptFriendRequest takes the request). Earlier 2026-11-21 (texts carry the run's tag)
///
/// @functions
///  - main(): one test; what it does is chosen by S2_ROLE (host | guest)
///  - _roomsHolding(): the conversations whose messages hold a text
///
/// Notes:
///  - Build the test as the app and install it over an onboarded install
///    (`flutter build apk --debug --target=integration_test/...` then
///    `adb install -r`); `flutter test integration_test` uninstalls the app
///    when it ends.
///  - `--dart-define=S2_ROLE=host|guest`, `S2_PEER=<the other account's
///    snowId>`, `S2_TAG=<a name for the run>` (the same on both devices).
///    Start the guest first.
///  - The host owns the community and invites the guest; the guest accepts,
///    talks, is removed, asks to be friends. The host deletes the 1:1 at the end.
///  - The two accounts must not be friends when it starts: each removes the
///    other from its own list first.
///  - It prints steps only: no keys, no message content beyond its own
///    fixed texts.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:snowchat/app/providers.dart';
import 'package:snowchat/core/contacts/contact_store.dart';
import 'package:snowchat/core/group_v2/gv2_keys.dart' show Gv2GroupKind;
import 'package:snowchat/core/storage/database.dart';
import 'package:snowchat/core/storage/tables/gv2_tables.dart';
import 'package:snowchat/features/group/widgets/gv2_invite_tile.dart';
import 'package:snowchat/features/chat/providers/chat_provider.dart';
import 'package:snowchat/features/chat/screens/chat_screen.dart';
import 'package:snowchat/features/chat/widgets/conversation_tile.dart';
import 'package:snowchat/features/contacts/contact_provider.dart';
import 'package:snowchat/shared/widgets/snow_avatar.dart';

import 'support/screen_driver.dart';

const _role = String.fromEnvironment('S2_ROLE');
const _peer = String.fromEnvironment('S2_PEER');
const _tag = String.fromEnvironment('S2_TAG', defaultValue: 'run');


void _say(String line) {
  // The test's own progress lines (read from the device log).
  // ignore: avoid_print
  print('S2UI[$_role] $line');
}

/// The ids of the conversations whose stored messages hold [text].
Future<Set<String>> _roomsHolding(SnowDatabase db, String text) async {
  final rooms = <String>{};
  for (final c in await db.conversationDao.getAllConversations()) {
    final rows = await db.messageDao.getMessagesForConversation(c.id);
    if (rows.any((m) => m.plaintext == text)) rooms.add(c.id);
  }
  return rooms;
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('1:1, friends and communities through the screens ($_role)',
      (tester) async {
    expect({'host', 'guest'}.contains(_role), isTrue, reason: 'S2_ROLE');
    expect(_peer.length, 36, reason: 'S2_PEER');

    final community = 's2 com $_tag';
    // Texts of this run only (an earlier run left its own in the same room).
    final hello = 'hello from the guest $_tag';
    final reply = 'reply from the host $_tag';
    final friendsNow = 'friends now $_tag';

    final d = ScreenDriver(tester, _say);
    await d.start();
    final container = d.container;
    final me = d.me;
    expect(_peer, isNot(me));
    final db = d.db;
    final groups = container.read(gv2RuntimeProvider)!.groups;
    final store = db.gv2Store;
    final contacts = container.read(contactStoreProvider);
    final until = d.until;
    final see = d.see;
    final tap = d.tap;

    /// The label of the peer in this device's list (null: not in it).
    Future<ContactLabel?> peerLabel() async => (await contacts.entry(_peer))?.label;

    /// The 1:1 room with the peer holds [text], written by [sender], and no
    /// other conversation does.
    Future<void> storedInPeerRoom(String text, String sender) => until<bool>(
          '"$text" stored in the room of the peer, and nowhere else',
          () async {
            final rows = await db.messageDao.getMessagesForConversation(_peer);
            final there =
                rows.any((m) => m.plaintext == text && m.senderSnowchatId == sender);
            if (!there) return null;
            final rooms = await _roomsHolding(db, text);
            expect(rooms, {_peer}, reason: 'the rooms holding "$text"');
            final room = await db.conversationDao.getConversation(_peer);
            expect(room?.type, 'direct');
            return true;
          },
        );

    if (_role == 'host') {
      // ---- A clean start: the guest is not in this device's list ----
      await contacts.remove(_peer);
      await contacts.forget(_peer);
      _say('the guest is not in the list');

      // ---- A community the guest is invited to ----
      final communityId = await groups.create(
        title: community,
        kind: Gv2GroupKind.roster,
        invite: [_peer],
      );
      await until('the community is created', () async {
        final row = await store.group(communityId);
        return row?.membership == Gv2Membership.active ? true : null;
      });
      _say('community created, guest invited');
      expect(await db.conversationDao.getConversation(communityId), isNull,
          reason: 'a community has no chat');

      await until('the guest joined and is confirmed', () async {
        final member = await store.memberBySnowId(communityId, _peer);
        return member?.checkState == Gv2MemberCheckState.confirmed ? true : null;
      });
      _say('guest joined');

      // ---- The guest's 1:1, started from the roster ----
      await storedInPeerRoom(hello, _peer);
      d.router().go('/chat');
      await see('the Chats tab', find.text('SnowChat'));
      // Below the group chats when there are many: scrolled into view first.
      final oneToOne = find.byWidgetPredicate(
          (w) => w is ConversationTile && w.conversation.id == _peer);
      await d.scrollTo('the 1:1 with the guest', oneToOne);
      await tap('the 1:1 with the guest', oneToOne);
      await see('"$hello" in the chat', find.text(hello));
      await d.write(reply);
      await storedInPeerRoom(reply, me);

      // ---- Removed: no longer a co-member ----
      await groups.remove(communityId, _peer);
      _say('guest removed');

      // ---- Friends ----
      await until('the guest\'s friend request', () async =>
          await peerLabel() == ContactLabel.requestReceived ? true : null);
      await container.read(contactProvider.notifier).accept(_peer);
      expect(await peerLabel(), ContactLabel.friend);
      _say('friend request accepted');

      // ---- The guest says so in the 1:1; then the host deletes it ----
      await storedInPeerRoom(friendsNow, _peer);
      await container.read(chatProvider(_peer).notifier).deleteChat();
      _say('1:1 deleted');
      expect(await db.conversationDao.getConversation(_peer), isNull);

      await groups.end(communityId);
      _say('community deleted');
      _say('PASS');
      return;
    }

    // ================= guest =================
    // A clean start: the host is not in this device's list.
    await contacts.remove(_peer);
    await contacts.forget(_peer);
    _say('the host is not in the list');

    // ---- The host's invite, accepted on the Communities tab ----
    final communityId = await until('the community invite', () async {
      for (final g in await store.groups()) {
        if (g.membership == Gv2Membership.invited && g.title == community) {
          return g.groupId;
        }
      }
      return null;
    });
    d.router().go('/contacts');
    await see('the invite on the Communities tab', find.text(community));
    // This run's invite: invites left by other runs may be listed too.
    await tap(
      'Accept',
      find.descendant(
        of: find.ancestor(of: find.text(community), matching: find.byType(Gv2InviteTile)),
        matching: find.text('Accept'),
      ),
    );
    await until('a member of the community', () async {
      final row = await store.group(communityId);
      return row?.membership == Gv2Membership.active ? true : null;
    });
    expect(await db.conversationDao.getConversation(communityId), isNull,
        reason: 'a community has no chat');

    // ---- The Communities tab, opened with it expanded ----
    d.router().go('/contacts?expand=${Uri.encodeQueryComponent(communityId)}');
    final hostInRoster = find.ancestor(
      of: find.byWidgetPredicate((w) => w is SnowAvatar && w.snowId == _peer),
      matching: find.byType(ListTile),
    );
    await see('the host in the expanded roster', hostInRoster);
    await tap('the host in the roster', hostInRoster.first);
    // (A pushed route is not the router's location: look at the screen.)
    await until(
      'the 1:1 opens under the host\'s snowId',
      () => find
              .byWidgetPredicate(
                  (w) => w is ChatScreen && w.conversationId == _peer)
              .evaluate()
              .isNotEmpty
          ? true
          : null,
    );
    await d.write(hello);
    await storedInPeerRoom(hello, me);
    await see('"$reply" in the chat', find.text(reply));
    await storedInPeerRoom(reply, _peer);

    // ---- Removed ----
    await until('no longer a member of the community', () async {
      final row = await store.group(communityId);
      return row?.membership == Gv2Membership.removed ? true : null;
    });
    _say('removed from the community');

    // ---- Friends: a request, then the host's acceptance ----
    await container.read(contactProvider.notifier).request(_peer);
    expect(await peerLabel(), ContactLabel.requestSent);
    _say('friend request sent');
    await until('the host accepted (guest side)', () async =>
        await peerLabel() == ContactLabel.friend ? true : null);
    // Still in the 1:1 opened from the roster (the removal closed nothing).
    await until(
      'the 1:1 with the host is still open',
      () => find
              .byWidgetPredicate(
                  (w) => w is ChatScreen && w.conversationId == _peer)
              .hitTestable()
              .evaluate()
              .isNotEmpty
          ? true
          : null,
    );
    await d.write(friendsNow);
    await storedInPeerRoom(friendsNow, me);

    // ---- The host deletes the 1:1: it leaves this device too ----
    await until('the 1:1 is gone from this device', () async {
      final room = await db.conversationDao.getConversation(_peer);
      return room == null ? true : null;
    });
    final left = await db.messageDao.getMessagesForConversation(_peer);
    expect(left, isEmpty, reason: 'its messages went with it');
    _say('PASS');
  });
}
