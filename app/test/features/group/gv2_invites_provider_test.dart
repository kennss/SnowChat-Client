/// @file        gv2_invites_provider_test.dart
/// @description gv2InvitesProvider names an invite's inviter: the name this user gave the
///              account (a contact) first, else the name it joined the group with as this
///              device confirmed it, else a short snowId — and lists an invite only once its
///              inviter is checked (gv2InviterChecksProvider). An invite pairs with a group this account is in
///              that its sender started over, of the same kind (design 2026-12-08 §6.6).
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-09
/// @lastUpdated 2026-12-09 (start over: the pairing of a moved group with its invite)
///
/// @functions
///  - main(): the cases above
///  - _invited(): a group row waiting for this account's answer
library;

import 'dart:typed_data';

import 'package:drift/drift.dart' show Value;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:snowchat/app/providers.dart';
import 'package:snowchat/core/group_v2/gv2_codec.dart' show gv2Unhex;
import 'package:snowchat/core/group_v2/gv2_keys.dart';
import 'package:snowchat/core/storage/database.dart';
import 'package:snowchat/core/storage/tables/gv2_tables.dart';
import 'package:snowchat/features/group/providers/gv2_group_provider.dart';

final String _groupId = 'cd' * 32;
final String _inviter = 'snow${'e5' * 16}';

Gv2GroupRow _invited() => Gv2GroupRow(
      groupId: _groupId,
      masterKey: Uint8List(32),
      myCiphertext: 'a' * 130,
      protocolVersion: 1,
      membership: Gv2Membership.invited,
      hold: Gv2Hold.none,
      revision: 3,
      chain: Uint8List(32),
      stateHash: Uint8List(32),
      stateLoaded: true,
      deleted: false,
      titlePayload: Uint8List(0),
      title: 'Team chat',
      resetPending: false,
      lastSyncAtMs: 0,
      invitedBySnowId: _inviter,
    );

void main() {
  Future<String> inviterName({
    Map<String, String> known = const {},
    Map<String, String?>? checks,
  }) async {
    final container = ProviderContainer(overrides: [
      gv2GroupsProvider.overrideWith((ref) => Stream.value([_invited()])),
      gv2KnownNamesProvider.overrideWithValue(known),
      gv2InviterChecksProvider.overrideWith(
          (ref) => Stream.value(checks ?? {_groupId: null})),
      blockedAccountsProvider.overrideWith((ref) => Stream.value(<String>{})),
    ]);
    addTearDown(container.dispose);
    // Let the streams deliver.
    container.listen(gv2InvitesProvider, (_, _) {});
    await container.read(gv2GroupsProvider.future);
    await container.read(gv2InviterChecksProvider.future);
    await container.read(blockedAccountsProvider.future);
    return container.read(gv2InvitesProvider).single.inviterName;
  }

  test('an invite whose inviter is not checked yet is not listed', () async {
    final container = ProviderContainer(overrides: [
      gv2GroupsProvider.overrideWith((ref) => Stream.value([_invited()])),
      gv2KnownNamesProvider.overrideWithValue(const {}),
      gv2InviterChecksProvider.overrideWith((ref) => Stream.value(const {})),
      blockedAccountsProvider.overrideWith((ref) => Stream.value(<String>{})),
    ]);
    addTearDown(container.dispose);
    container.listen(gv2InvitesProvider, (_, _) {});
    await container.read(gv2GroupsProvider.future);
    await container.read(gv2InviterChecksProvider.future);
    await container.read(blockedAccountsProvider.future);
    expect(container.read(gv2InvitesProvider), isEmpty);
  });

  test('the name the inviter joined the group with, when this device confirmed it', () async {
    expect(await inviterName(checks: {_groupId: 'sc19caller'}), 'sc19caller');
  });

  test("the user's own name for the account comes first", () async {
    expect(
      await inviterName(known: {_inviter: 'Robin'}, checks: {_groupId: 'sc19caller'}),
      'Robin',
    );
  });

  test('neither: a short snowId', () async {
    expect(await inviterName(), gv2ShortSnowId(_inviter));
  });

  group('start over (design 2026-12-08 §6.6)', () {
    /// A master key that gives [groupId] the group kind [kind].
    Uint8List keyOf(String groupId, Gv2GroupKind kind) {
      for (var i = 0;; i++) {
        final key = Uint8List(32)..[0] = i;
        if (gv2GroupKindOf(key, gv2Unhex(groupId)) == kind) return key;
      }
    }

    Future<Gv2InviteView> inviteWith(Gv2GroupRow old) async {
      final invite = _invited().copyWith(masterKey: keyOf(_groupId, Gv2GroupKind.chat));
      final container = ProviderContainer(overrides: [
        gv2GroupsProvider.overrideWith((ref) => Stream.value([invite, old])),
        gv2KnownNamesProvider.overrideWithValue(const {}),
        gv2InviterChecksProvider.overrideWith((ref) => Stream.value({_groupId: null})),
        blockedAccountsProvider.overrideWith((ref) => Stream.value(<String>{})),
      ]);
      addTearDown(container.dispose);
      container.listen(gv2InvitesProvider, (_, _) {});
      await container.read(gv2GroupsProvider.future);
      await container.read(gv2InviterChecksProvider.future);
      await container.read(blockedAccountsProvider.future);
      return container.read(gv2InvitesProvider).single;
    }

    final oldId = 'ef' * 32;
    Gv2GroupRow old({String? movedBy, Gv2GroupKind kind = Gv2GroupKind.chat}) =>
        _invited().copyWith(
          groupId: oldId,
          masterKey: keyOf(oldId, kind),
          membership: Gv2Membership.active,
          title: const Value('Old team'),
          movedBySnowId: Value(movedBy),
        );

    test('an invite of the member who started a group over, of its kind, is '
        'where it moved', () async {
      final invite = await inviteWith(old(movedBy: _inviter));
      expect(invite.movedFromGroupId, oldId);
      expect(invite.movedFromTitle, 'Old team');
    });

    test('another sender, another kind, or a group not moved: no pairing',
        () async {
      expect((await inviteWith(old(movedBy: 'snow${'0' * 32}'))).movedFromGroupId, isNull);
      expect((await inviteWith(old(movedBy: _inviter, kind: Gv2GroupKind.roster))).movedFromGroupId,
          isNull);
      expect((await inviteWith(old())).movedFromGroupId, isNull);
    });
  });
}
