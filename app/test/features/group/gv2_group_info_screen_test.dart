/// @file        gv2_group_info_screen_test.dart
/// @description Widget tests for Gv2GroupInfoScreen: the controls each role
///              gets (owner: rename, add members, end; member: leave only),
///              the note for each standing (frozen, withheld, update
///              required, server keys not the trusted ones) and for a group
///              created under other server keys, an unconfirmed member's
///              mark, the open invites, a group this account left (remove
///              chat, nothing else), a group not on this device, and the
///              leave dialog of a frozen group (the server is not told).
///              A community (a roster) is shown as one: its title, the
///              "everyone sees who else is in it" line, leave and delete
///              community.
///              The group comes from gv2GroupViewProvider; no runtime.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-11-20
/// @lastUpdated 2026-12-30 (F-25: use this group again). Earlier 2026-12-11 (QA-31: an invitee whose account no longer exists reads so; the account check is a
///              stand-in — accountPresenceOfProvider). Earlier 2026-12-09 (the public listing section: list, listed, waiting, withdrawing, taken down, not offered; listing links marked). Earlier 2026-12-09 (a join request row on a 320 dp screen: one-line name, avatar from the name,
///              Invite and Decline under it; turning one link off asks first). Earlier 2026-12-08 (the row's master key is drawn for its kind — the kind is fixed by it; a community case; an admin of a community is offered invite links). Earlier 2026-11-21 (views carry their ciphertext; P5.6: groups that cannot be read, or are not running yet). Earlier 2026-11-20
///
/// @functions
///  - main(): the cases above
///  - _row() / _member() / _view(): a group as the screen gets it
library;

import 'dart:typed_data';
import 'package:drift/drift.dart' show Value;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:snowchat/app/providers.dart';
import 'package:snowchat/core/contacts/account_presence.dart';
import 'package:snowchat/core/group_v2/gv2_codec.dart';
import 'package:snowchat/core/contacts/name_cert_service.dart';
import 'package:snowchat/core/group_v2/gv2_keys.dart';
import 'package:snowchat/core/group_v2/gv2_payloads_v2.dart';
import 'package:snowchat/core/storage/database.dart';
import 'package:snowchat/core/storage/tables/gv2_tables.dart';
import 'package:snowchat/features/group/providers/gv2_group_provider.dart';
import 'package:snowchat/features/group/screens/gv2_group_info_screen.dart';
import 'package:snowchat/shared/widgets/snow_avatar.dart';

final String _groupId = 'ab' * 32;

/// A master key whose group (of [_groupId]) is of [kind] — the kind is fixed
/// by the master key (design 2026-12-08 §3.1).
Uint8List _masterKeyOf(Gv2GroupKind kind) {
  for (var i = 0;; i++) {
    final key = Uint8List(32)..[0] = i;
    if (gv2GroupKindOf(key, gv2Unhex(_groupId)) == kind) return key;
  }
}


/// A member ciphertext (130 lowercase hex characters) made from [name].
String _ct(String name) => [
  for (final c in name.codeUnits) c.toRadixString(16).padLeft(2, '0'),
].join().padRight(130, '0');

Gv2GroupRow _row({
  Gv2Membership membership = Gv2Membership.active,
  Gv2Hold hold = Gv2Hold.none,
  Gv2GroupKind kind = Gv2GroupKind.chat,
}) => Gv2GroupRow(
  groupId: _groupId,
  masterKey: _masterKeyOf(kind),
  myCiphertext: _ct('me'),
  protocolVersion: 1,
  membership: membership,
  hold: hold,
  revision: 3,
  chain: Uint8List(32),
  stateHash: Uint8List(32),
  stateLoaded: true,
  deleted: false,
  titlePayload: Uint8List(0),
  title: 'Snow',
  resetPending: false,
  lastSyncAtMs: 0,
);

Gv2MemberView _member(
  String name, {
  int role = gv2RoleMember,
  bool me = false,
  bool confirmed = true,
}) => Gv2MemberView(
  snowId: 'snow${name.padRight(32, '0')}',
  ciphertext: _ct(name),
  role: role,
  confirmed: confirmed,
  unchecked: false,
  reach: Gv2Reach.ok,
  name: name,
  isMe: me,
  joinedRevision: 0,
);

Gv2GroupView _view({
  int myRole = gv2RoleMember,
  Gv2Membership membership = Gv2Membership.active,
  Gv2Hold hold = Gv2Hold.none,
  bool serverKeysDiffer = false,
  bool? titleKeysMatch,
  Gv2GroupKind kind = Gv2GroupKind.chat,
  String? movedBy,
}) => Gv2GroupView(
  row: _row(membership: membership, hold: hold, kind: kind).copyWith(movedBySnowId: Value(movedBy)),
  members: [
    _member('me', role: myRole, me: true),
    if (myRole != gv2RoleOwner) _member('owner', role: gv2RoleOwner),
    _member('dana'),
    _member('eve', confirmed: false),
  ],
  invitees: [
    Gv2InviteeView(snowId: 'snowinvited', ciphertext: _ct('invited'), name: 'invited', invitedByMe: true),
  ],
  serverKeysDiffer: serverKeysDiffer,
  titleKeysMatch: titleKeysMatch,
);

/// The name this device knows for a requester (its name certificate came with the request).
class _Names extends Fake implements NameCertService {
  @override
  Future<String?> nameOf(String peer) async => 'sc19caller';
}

void main() {
  Future<void> show(
    WidgetTester tester,
    Gv2GroupView? view, {
    bool onDevice = true,
    List<Gv2JoinRequestRow> requests = const [],
    List<Gv2LinkRow> links = const [],
    Size size = const Size(1080, 4000),
    double pixelRatio = 1,
    bool listingsOffered = true,
    Gv2ListingRow? listing,
    Set<String> goneAccounts = const {},
  }) async {
    // Tall enough for the whole list, its actions at the end included.
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = pixelRatio;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          gv2RuntimeProvider.overrideWithValue(null),
          gv2GroupsOnDeviceProvider.overrideWithValue(onDevice),
          gv2GroupViewProvider.overrideWith(
            (ref, groupId) => AsyncValue.data(view),
          ),
          gv2MyLinksProvider.overrideWith((ref, groupId) => Stream.value(links)),
          gv2JoinRequestsProvider.overrideWith((ref, groupId) => Stream.value(requests)),
          gv2ListingOfferedProvider.overrideWith((ref, groupId) async => listingsOffered),
          gv2ListingProvider.overrideWith((ref, groupId) => Stream.value(listing)),
          nameCertServiceProvider.overrideWithValue(_Names()),
          // QA-31: the identity directory, as a stand-in.
          accountPresenceOfProvider.overrideWith((ref, snowId) async =>
              goneAccounts.contains(snowId) ? AccountPresence.notFound : AccountPresence.exists),
        ],
        child: MaterialApp(home: Gv2GroupInfoScreen(groupId: _groupId)),
      ),
    );
    await tester.pump();
  }

  testWidgets('the owner may rename, add members, leave and end', (
    tester,
  ) async {
    await show(tester, _view(myRole: gv2RoleOwner));
    expect(find.text('Snow'), findsOneWidget);
    expect(find.byIcon(Icons.edit_rounded), findsOneWidget);
    expect(find.text('Add Members'), findsOneWidget);
    expect(find.text('Leave group'), findsOneWidget);
    expect(find.text('End group'), findsOneWidget);
  });

  testWidgets('QA-31: an invite to an account that exists has not been accepted yet', (tester) async {
    await show(tester, _view(myRole: gv2RoleOwner));
    await tester.pump();
    expect(find.text('Has not accepted yet'), findsOneWidget);
  });

  testWidgets('QA-31: an invite to an account that no longer exists says so', (tester) async {
    await show(tester, _view(myRole: gv2RoleOwner), goneAccounts: {'snowinvited'});
    await tester.pump();
    expect(find.text('This account no longer exists. Take the invite back.'), findsOneWidget);
    expect(find.text('Has not accepted yet'), findsNothing);
    expect(find.text('Take back'), findsOneWidget);
  });

  testWidgets('F-25: a group closed by a moved notice offers to use it again', (tester) async {
    await show(tester, _view(movedBy: 'snow${'a' * 32}'));
    expect(find.text('Use this group again'), findsOneWidget);
  });

  testWidgets('F-25: so does a community; a group that was not closed does not', (tester) async {
    await show(tester, _view(movedBy: 'snow${'a' * 32}', kind: Gv2GroupKind.roster));
    expect(find.text('Use this community again'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await show(tester, _view());
    expect(find.text('Leave group'), findsOneWidget);
    expect(find.textContaining('again'), findsNothing);
  });

  testWidgets('a member may only leave', (tester) async {
    await show(tester, _view());
    expect(find.byIcon(Icons.edit_rounded), findsNothing);
    expect(find.text('Add Members'), findsNothing);
    expect(find.text('End group'), findsNothing);
    expect(find.text('Leave group'), findsOneWidget);
  });

  testWidgets('an unconfirmed member is marked, and the open invites are '
      'listed', (tester) async {
    await show(tester, _view(myRole: gv2RoleOwner));
    expect(find.text('Not verified'), findsOneWidget);
    expect(find.text('invited'), findsOneWidget);
  });

  final notes = <String, Gv2GroupView>{
    'The server showed two different histories': _view(
      myRole: gv2RoleOwner,
      hold: Gv2Hold.frozen,
    ),
    'The server is holding back changes': _view(
      myRole: gv2RoleOwner,
      hold: Gv2Hold.withheld,
    ),
    'Update SnowChat': _view(
      myRole: gv2RoleOwner,
      hold: Gv2Hold.updateRequired,
    ),
    'The server is not using the keys this app trusts': _view(
      myRole: gv2RoleOwner,
      serverKeysDiffer: true,
    ),
    'created under other server keys': _view(
      myRole: gv2RoleOwner,
      titleKeysMatch: false,
    ),
  };
  for (final MapEntry(key: words, value: view) in notes.entries) {
    testWidgets('a note says "$words"; nothing but leaving is offered while '
        'the group is held', (tester) async {
      await show(tester, view);
      expect(find.textContaining(words), findsOneWidget);
      final held = view.standing != Gv2Standing.usable;
      expect(find.text('Add Members'), held ? findsNothing : findsOneWidget);
      expect(find.text('End group'), held ? findsNothing : findsOneWidget);
      expect(find.text('Leave group'), findsOneWidget);
    });
  }

  testWidgets('a usable group carries no note', (tester) async {
    await show(tester, _view(myRole: gv2RoleOwner, titleKeysMatch: true));
    for (final words in notes.keys) {
      expect(find.textContaining(words), findsNothing);
    }
  });

  testWidgets('a group this account was removed from offers only removing '
      'the chat', (tester) async {
    await show(tester, _view(membership: Gv2Membership.removed));
    expect(find.text('You are no longer in this group.'), findsOneWidget);
    expect(find.text('Remove chat'), findsOneWidget);
    expect(find.text('Leave group'), findsNothing);
    expect(find.textContaining('Members ('), findsNothing);
  });

  testWidgets('a group not on this device says so', (tester) async {
    await show(tester, null);
    expect(find.text('This group is not on this device.'), findsOneWidget);
  });

  testWidgets('where the groups cannot be read yet, no group is said to be '
      'missing', (tester) async {
    await show(tester, null, onDevice: false);
    expect(find.text('This group is not on this device.'), findsNothing);
    expect(
      find.text('Groups are not running on this device yet.'),
      findsOneWidget,
    );
  });

  testWidgets('a group shown while groups are not running: says so, offers '
      'no change and no removing of the chat', (tester) async {
    final v = _view(myRole: gv2RoleOwner);
    await show(
      tester,
      Gv2GroupView(
        row: v.row,
        members: v.members,
        invitees: v.invitees,
        ready: false,
      ),
    );
    expect(find.textContaining('Groups are not running on this device yet'),
        findsOneWidget);
    for (final action in [
      'Add Members',
      'Leave group',
      'End group',
      'Remove chat',
    ]) {
      expect(find.text(action), findsNothing, reason: action);
    }
    expect(find.textContaining('Members ('), findsOneWidget);
  });

  testWidgets('leaving a frozen group: the server is not told, and there is '
      'no taking messages back', (tester) async {
    await show(tester, _view(myRole: gv2RoleOwner, hold: Gv2Hold.frozen));
    await tester.tap(find.text('Leave group'));
    await tester.pumpAndSettle();
    expect(find.textContaining('it is not told'), findsOneWidget);
    expect(find.textContaining('take back'), findsNothing);
  });

  testWidgets('leaving a usable group offers taking this account\'s messages '
      'back', (tester) async {
    await show(tester, _view());
    await tester.tap(find.text('Leave group'));
    await tester.pumpAndSettle();
    expect(find.textContaining('take back all'), findsOneWidget);
  });

  testWidgets('a community is shown as one: its title, the line that everyone '
      'sees who else is in it, leave and delete community', (tester) async {
    await show(tester, _view(myRole: gv2RoleOwner, kind: Gv2GroupKind.roster));
    expect(find.text('Community'), findsOneWidget);
    expect(find.text('Everyone in a community sees who else is in it.'), findsOneWidget);
    expect(find.text('Leave community'), findsOneWidget);
    expect(find.text('Delete community'), findsOneWidget);
    expect(find.text('Leave group'), findsNothing);
    expect(find.text('End group'), findsNothing);
  });

  testWidgets('an admin of a community is offered invite links', (tester) async {
    await show(tester, _view(myRole: gv2RoleOwner, kind: Gv2GroupKind.roster));
    expect(find.text('Invite links'), findsOneWidget);
    expect(find.text('Create a link'), findsOneWidget);
    expect(find.text('Turn off every link'), findsOneWidget);
  });

  testWidgets('a plain member of a community is not offered links', (tester) async {
    await show(tester, _view(kind: Gv2GroupKind.roster));
    expect(find.text('Leave community'), findsOneWidget);
    expect(find.text('Invite links'), findsNothing);
  });

  testWidgets('a join request on a narrow screen: the name on one line, the '
      'avatar from the name, Invite and Decline under it', (tester) async {
    final requester = 'snow${'e5' * 16}';
    await show(
      tester,
      _view(myRole: gv2RoleOwner, kind: Gv2GroupKind.roster),
      requests: [
        Gv2JoinRequestRow(
          id: 1,
          serverRowId: 'r1',
          requester: requester,
          link: Uint8List(0),
          receivedAtMs: 0,
          state: Gv2JoinRequestState.waitingApproval,
          groupId: _groupId,
        ),
      ],
      // 320 x 2000 logical: the width of the smallest test phone.
      size: const Size(960, 6000),
      pixelRatio: 3,
    );
    await tester.pumpAndSettle();
    expect(find.text('Join requests (1)'), findsOneWidget);
    final name = find.text('sc19caller');
    expect(name, findsOneWidget);
    expect(tester.getSize(name).height, lessThan(24), reason: 'one line');
    expect(
      find.byWidgetPredicate((w) =>
          w is SnowAvatar && w.snowId == requester && w.displayName == 'sc19caller'),
      findsOneWidget,
      reason: 'the avatar is drawn from the name',
    );
    expect(find.text('Invite'), findsOneWidget);
    expect(find.text('Decline'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('turning one link off asks first', (tester) async {
    await show(
      tester,
      _view(myRole: gv2RoleOwner, kind: Gv2GroupKind.roster),
      links: [
        Gv2LinkRow(
          linkId: Uint8List(12),
          groupId: _groupId,
          automatic: false,
          expiresAtMs: DateTime(2030).millisecondsSinceEpoch,
          createdAtMs: 0,
          link: Uint8List(0),
          autoInvites: 0,
          revoked: false,
          listing: false,
        ),
      ],
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Turn off'));
    await tester.pumpAndSettle();
    expect(find.text('Turn off this link'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(find.text('Turn off this link'), findsNothing);
    expect(find.text('Asks an admin first'), findsOneWidget, reason: 'the link stays');
  });

  testWidgets('a chat group has no links', (tester) async {
    await show(tester, _view(myRole: gv2RoleOwner));
    expect(find.text('Invite links'), findsNothing);
  });

  group('public listing (design 2026-12-08 §3.10)', () {
    /// A community this account owns, with a valid title (what a listing publishes).
    Gv2GroupView listable({int myRole = gv2RoleOwner}) {
      final v = _view(myRole: myRole, kind: Gv2GroupKind.roster);
      final groupId = gv2Unhex(_groupId);
      final masterKey = v.row.masterKey;
      final title = gv2SealTitleV2(
        gv2DeriveStateKey(masterKey, groupId),
        Gv2TitleV2(
          groupKind: gv2GroupKindOf(masterKey, groupId),
          serverKeyHash: Uint8List(gv2HashLen),
          name: 'Snow',
          description: '',
          category: 0,
          avatarHash: Uint8List(gv2HashLen),
          linkEpoch: 1,
          revoked: const [],
        ),
      );
      return Gv2GroupView(
        row: v.row.copyWith(validTitlePayload: Value(title)),
        members: v.members,
        invitees: v.invitees,
      );
    }

    Gv2ListingRow listed(Gv2ListingState state, {int? confirmedAtMs = 1}) => Gv2ListingRow(
          groupId: _groupId,
          state: state,
          version: 5,
          automatic: false,
          linkId: Uint8List(12),
          linkExpiresAtMs: DateTime(2030).millisecondsSinceEpoch,
          linkEpoch: 1,
          name: 'Snow',
          description: '',
          category: 0,
          record: Uint8List(0),
          confirmedAtMs: confirmedAtMs,
        );

    testWidgets('an admin may list the community; the dialog says what becomes public', (tester) async {
      await show(tester, listable());
      expect(find.text('Public listing'), findsOneWidget);
      await tester.tap(find.text('List publicly'));
      await tester.pumpAndSettle();
      expect(find.textContaining('you and up to two other admins'), findsOneWidget);
      expect(find.textContaining('The members and how many there are are not listed'), findsOneWidget);
      expect(find.text('An admin approves each request'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });

    testWidgets('listed: says so and offers to withdraw, which asks first', (tester) async {
      await show(tester, listable(), listing: listed(Gv2ListingState.listed));
      expect(find.text('Listed publicly'), findsOneWidget);
      expect(find.textContaining('An admin approves each request.'), findsOneWidget);
      await tester.tap(find.text('Withdraw'));
      await tester.pumpAndSettle();
      expect(find.text('Withdraw the listing'), findsOneWidget);
      expect(find.textContaining('the links the listing made stop working'), findsOneWidget);
    });

    testWidgets('waiting for the server', (tester) async {
      await show(tester, listable(), listing: listed(Gv2ListingState.listed, confirmedAtMs: null));
      expect(find.text('Waiting to reach the server.'), findsOneWidget);
    });

    testWidgets('withdrawing', (tester) async {
      await show(tester, listable(), listing: listed(Gv2ListingState.withdrawing));
      expect(find.text('Withdrawing the listing'), findsOneWidget);
    });

    testWidgets('taken down by the operator', (tester) async {
      await show(tester, listable(), listing: listed(Gv2ListingState.blocked));
      expect(find.text('Listing taken down'), findsOneWidget);
    });

    testWidgets('nothing when the server lists nothing', (tester) async {
      await show(tester, listable(), listingsOffered: false);
      expect(find.text('Public listing'), findsNothing);
    });

    testWidgets('nothing for a member', (tester) async {
      await show(tester, listable(myRole: gv2RoleMember));
      expect(find.text('Public listing'), findsNothing);
    });

    testWidgets("the listing's links are marked in the link list", (tester) async {
      await show(
        tester,
        listable(),
        links: [
          Gv2LinkRow(
            linkId: Uint8List(12),
            groupId: _groupId,
            automatic: false,
            expiresAtMs: DateTime(2030).millisecondsSinceEpoch,
            createdAtMs: 0,
            link: Uint8List(0),
            autoInvites: 0,
            revoked: false,
            listing: true,
          ),
        ],
      );
      expect(find.text('Public listing · Asks an admin first'), findsOneWidget);
    });
  });

}
