/// @file        create_group_roster_test.dart
/// @description The group pickers. The new-group screen opened from a
///              community: the roster split into accounts this user vouched
///              for (known) and the others — an account whose key a session
///              proved (the identity latch) but that the user never chose
///              is NOT known; "Select all" takes the known ones
///              only; the unknown ones are listed only after a warning; at
///              most gv2GroupSizeLimit - 1 accounts can be picked (and
///              "Select all" turns to "Clear" there); blocked accounts are
///              not listed; a community not on this device says so. From
///              the contacts and on the add-members screen: the same split
///              and warning, existing members left out. A new community:
///              its form, and it may start with nobody picked. Start over (design 2026-12-08 §6.6): the
///              group's members to pick from, one the server does not know marked, one proven deleted left
///              out, and a confirmation before anything is made.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-11-21
/// @lastUpdated 2026-12-09 (start-over mode). Earlier 2026-12-08 (the roster is the community's members on this device — gv2RosterProvider, no server call; the community form). Earlier 2026-11-21 (X1: the blocked accounts come from this device's list — no server call, no "without the block list" case). Earlier 2026-11-21 (known = vouched; contacts mode and add members)
///
/// @functions
///  - main(): the cases above
///  - _roster(): a community roster as gv2RosterProvider gives it
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:snowchat/app/providers.dart';
import 'package:snowchat/core/blocking/block_list.dart';
import 'package:snowchat/core/crypto/verified_identity_store.dart';
import 'package:snowchat/core/group_v2/gv2_groups.dart';
import 'package:snowchat/features/chat/screens/create_group_screen.dart';
import 'package:snowchat/features/group/providers/gv2_group_provider.dart';
import 'package:snowchat/features/group/providers/pick_candidates.dart';
import 'package:snowchat/features/group/screens/add_group_members_screen.dart';
import 'package:snowchat/features/group/widgets/account_picker_list.dart';
import 'dart:typed_data';
import 'package:snowchat/core/group_v2/gv2_codec.dart';
import 'package:snowchat/core/group_v2/gv2_keys.dart';
import 'package:snowchat/core/storage/database.dart';
import 'package:snowchat/core/storage/tables/gv2_tables.dart';

import '../../core/crypto/identity_test_support.dart';

const _community = 'community-1';

String _snow(int i) => 'snow${i.toRadixString(16).padLeft(32, '0')}';

/// This device's block list (X1), as the screens read it.
class _Blocks extends Fake implements BlockList {
  final Set<String> ids;
  _Blocks(this.ids);

  @override
  Future<void> load() async {}

  @override
  Set<String> get blocked => Set.unmodifiable(ids);

  @override
  Future<bool> isBlocked(String snowId) async => ids.contains(snowId);

  @override
  Stream<Set<String>> get changes => const Stream.empty();
}

Gv2Roster _roster(Map<int, String> people) => Gv2Roster(
      title: 'Snow',
      members: [
        for (final e in people.entries)
          (snowId: _snow(e.key), name: e.value, confirmed: true),
      ],
    );

void main() {
  late VerifiedIdentityStore store;

  setUp(() => store = VerifiedIdentityStore(InMemorySecureStorage()));

  Future<void> open(
    WidgetTester tester,
    Gv2Roster? roster, {
    Set<String> blocked = const {},
  }) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          gv2RosterProvider(_community).overrideWithValue(AsyncValue.data(roster)),
          blockListProvider.overrideWithValue(_Blocks(blocked)),
          verifiedIdentityStoreProvider.overrideWithValue(store),
          currentSnowIdProvider.overrideWith((_) => _snow(0)),
        ],
        child: const MaterialApp(
          home: CreateGroupScreen(rosterGroupId: _community),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('known accounts are listed and "Select all" takes only them; '
      'the others appear only after a warning', (tester) async {
    await store.vouch(_snow(1), VouchSource.message); // wrote to them
    await store.vouch(_snow(2), VouchSource.friendRequest);
    // A session proved this one's key, but the user never chose it.
    await store.raiseLatch(_snow(3), 9);
    await store.vouch(_snow(4), VouchSource.message); // then blocked
    await open(
      tester,
      _roster({0: 'Me', 1: 'Ann', 2: 'Ben', 3: 'Stranger', 4: 'Blocked'}),
      blocked: {_snow(4)},
    );
    expect(find.text('New group · Snow'), findsOneWidget);
    expect(find.text('Blocked'), findsNothing);
    expect(find.text('People you know (2)'), findsOneWidget);
    expect(find.text('Ann'), findsOneWidget);
    expect(find.text('Ben'), findsOneWidget);
    expect(find.text('Me'), findsNothing);
    expect(find.text('Not verified (1)'), findsOneWidget);
    expect(find.text('Stranger'), findsNothing);
    // Every account shows its snowId (the name is the server's word).
    expect(find.text('${_snow(1).substring(0, 10)}...${_snow(1).substring(32)}'),
        findsOneWidget);

    await tester.tap(find.text('Select all'));
    await tester.pumpAndSettle();
    expect(find.textContaining('2 members selected'), findsOneWidget);
    expect(find.text('Clear'), findsOneWidget);

    // Cancel keeps them hidden.
    await tester.tap(find.textContaining("haven't verified"));
    await tester.pumpAndSettle();
    expect(find.text(accountPickerWarningTitle), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(find.text('Stranger'), findsNothing);

    await tester.tap(find.textContaining("haven't verified"));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Show them'));
    await tester.pumpAndSettle();
    expect(find.text('Stranger'), findsOneWidget);
    await tester.tap(find.text('Stranger'));
    await tester.pumpAndSettle();
    expect(find.textContaining('3 members selected'), findsOneWidget);

    // "Clear" unpicks the known ones only.
    await tester.tap(find.text('Clear'));
    await tester.pumpAndSettle();
    expect(find.textContaining('1 member selected'), findsOneWidget);
  });

  testWidgets('no more than gv2GroupSizeLimit - 1 accounts can be picked',
      (tester) async {
    final people = {for (var i = 1; i <= gv2GroupSizeLimit + 10; i++) i: 'P$i'};
    for (final i in people.keys) {
      await store.vouch(_snow(i), VouchSource.message);
    }
    await open(tester, _roster(people));
    await tester.tap(find.text('Select all'));
    await tester.pumpAndSettle();
    expect(
      find.textContaining('${gv2GroupSizeLimit - 1} members selected'),
      findsOneWidget,
    );
    expect(
      find.text('A group holds up to $gv2GroupSizeLimit people for now.'),
      findsOneWidget,
    );
    // Full: "Select all" has become "Clear", which unpicks them.
    await tester.tap(find.text('Clear'));
    await tester.pumpAndSettle();
    expect(find.textContaining('0 members selected'), findsOneWidget);
  });

  testWidgets('a community not on this device says so', (tester) async {
    await open(tester, null);
    expect(find.text('This community is not on this device.'), findsOneWidget);
  });

  List<PickCandidate> contacts() => [
        PickCandidate(snowId: _snow(1), name: 'Ann', known: true),
        PickCandidate(snowId: _snow(2), name: 'Ben', known: true),
        PickCandidate(snowId: _snow(3), name: 'Co-member', known: false),
      ];

  testWidgets('from the contacts: the same split; the not verified ones '
      'after the warning', (tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          contactPickCandidatesProvider.overrideWith((_) async => contacts()),
        ],
        child: const MaterialApp(home: CreateGroupScreen()),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('New Group'), findsOneWidget);
    expect(find.text('People you know (2)'), findsOneWidget);
    expect(find.text('Co-member'), findsNothing);
    await tester.tap(find.text('Select all'));
    await tester.pumpAndSettle();
    expect(find.textContaining('2 members selected'), findsOneWidget);
    await tester.tap(find.textContaining("haven't verified"));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Show them'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Co-member'));
    await tester.pumpAndSettle();
    expect(find.textContaining('3 members selected'), findsOneWidget);
  });

  testWidgets('add members: members left out; the same split', (tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          contactPickCandidatesProvider.overrideWith((_) async => contacts()),
        ],
        child: MaterialApp(
          home: AddGroupMembersScreen(
            groupId: 'ab' * 32,
            existingMemberSnowchatIds: [_snow(2)],
            placesTaken: 2,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('People you know (1)'), findsOneWidget);
    expect(find.text('Ann'), findsOneWidget);
    expect(find.text('Ben'), findsNothing, reason: 'already a member');
    expect(find.text('Not verified (1)'), findsOneWidget);
    expect(find.text('Co-member'), findsNothing);
    await tester.tap(find.text('Ann'));
    await tester.pumpAndSettle();
    expect(find.textContaining('1 member selected'), findsOneWidget);
  });

  testWidgets('a new community: its form, nobody needs to be picked, a name '
      'is needed', (tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          contactPickCandidatesProvider.overrideWith((_) async => contacts()),
        ],
        child: const MaterialApp(home: CreateGroupScreen(community: true)),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('New Community'), findsOneWidget);
    expect(find.text('Description (optional)'), findsOneWidget);
    expect(find.text('Category'), findsOneWidget);
    expect(find.textContaining('Everyone in a community sees who else is in it.'),
        findsOneWidget);
    // Nobody picked: the button is there all the same.
    expect(find.byType(FloatingActionButton), findsOneWidget);
    await tester.tap(find.byType(FloatingActionButton));
    await tester.pumpAndSettle();
    expect(find.text('A community needs a name.'), findsOneWidget);
  });

  group('start over (design 2026-12-08 §6.6)', () {
    const old = 'ab'; // repeated to a group id below
    final oldId = old * 32;

    Uint8List chatKey() {
      for (var i = 0;; i++) {
        final key = Uint8List(32)..[0] = i;
        if (gv2GroupKindOf(key, gv2Unhex(oldId)) == Gv2GroupKind.chat) return key;
      }
    }

    Gv2MemberView member(int i, String name, Gv2Reach reach, {bool me = false}) => Gv2MemberView(
          snowId: _snow(i),
          ciphertext: i.toRadixString(16).padLeft(130, '0'),
          role: i == 0 ? 2 : 0,
          confirmed: true,
          unchecked: false,
          reach: reach,
          name: name,
          isMe: me,
          joinedRevision: 0,
        );

    Future<void> openStartOver(WidgetTester tester) async {
      final members = [
        member(0, 'Me', Gv2Reach.ok, me: true),
        member(1, 'Ann', Gv2Reach.ok),
        member(2, 'Gone', Gv2Reach.deleted),
        member(3, 'Away', Gv2Reach.unreachable),
      ];
      final view = Gv2GroupView(
        row: Gv2GroupRow(
          groupId: oldId,
          masterKey: chatKey(),
          myCiphertext: 0.toRadixString(16).padLeft(130, '0'),
          protocolVersion: 1,
          membership: Gv2Membership.active,
          hold: Gv2Hold.none,
          revision: 3,
          chain: Uint8List(32),
          stateHash: Uint8List(32),
          stateLoaded: true,
          deleted: false,
          titlePayload: Uint8List(0),
          title: 'Snow',
          resetPending: false,
          lastSyncAtMs: 0,
        ),
        members: members,
        invitees: const [],
      );
      await store.vouch(_snow(1), VouchSource.message);
      await store.vouch(_snow(3), VouchSource.message);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            gv2GroupViewProvider.overrideWith((ref, id) => AsyncValue.data(view)),
            gv2RosterProvider(oldId).overrideWithValue(AsyncValue.data(Gv2Roster(
              title: 'Snow',
              members: [
                for (final m in members) (snowId: m.snowId!, name: m.name, confirmed: true),
              ],
            ))),
            blockListProvider.overrideWithValue(_Blocks(const {})),
            verifiedIdentityStoreProvider.overrideWithValue(store),
            currentSnowIdProvider.overrideWith((_) => _snow(0)),
          ],
          child: MaterialApp(home: CreateGroupScreen(startOverGroupId: oldId)),
        ),
      );
      await tester.pumpAndSettle();
    }

    testWidgets('offers the members: one the server does not know marked, one '
        'proven deleted left out; nothing is made before a confirmation',
        (tester) async {
      await openStartOver(tester);
      expect(find.text('Start over · Snow'), findsOneWidget);
      expect(find.text('Ann'), findsOneWidget);
      expect(find.text('Away'), findsOneWidget);
      expect(find.textContaining('not reachable'), findsOneWidget);
      expect(find.text('Gone'), findsNothing);
      expect(find.text('Me'), findsNothing);
      await tester.tap(find.text('Ann'));
      await tester.pumpAndSettle();
      await tester.tap(find.byType(FloatingActionButton));
      await tester.pumpAndSettle();
      expect(find.textContaining('A new group is made with a new key'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(find.text('Start over · Snow'), findsOneWidget);
    });
  });
}
