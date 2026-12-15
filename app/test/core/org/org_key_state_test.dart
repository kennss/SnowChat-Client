/// @file        org_key_state_test.dart
/// @description The organisation key state on the device (stage 3-5; R-02 — design
///              2026-12-10-r02-r03-org-key-state-proofs §0), over the shared vectors (test/fixtures/org_v1.json — the
///              server's orgKeyState.test.ts runs the same cases): the chain leaves org2 in force and org1 revoked; a
///              device that stored a state holds, under the next build's pins (org2 active, org1 revoked, same
///              ORG_ID), exactly what a fresh install of that build holds (F-01); a revoke applies after a rotate the
///              build cannot apply and across a gap, and a statement shown late gives the same keys (F-14); a replayed,
///              forged or foreign statement, or a rotate between keys nobody pinned, is not kept; the refresh reads the
///              whole chain, keeps what it accepted and a revocation stays when the server later shows nothing.
///              DR-5: one stolen key and the server cannot fill seqs with rotates that change nothing here and so
///              refuse a later revoke; a revoke is kept beside a rotate at its seq and folds first.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-09
/// @lastUpdated 2026-12-14 (DR-5: only rotates that can take effect are kept; a revoke is never refused for its seq).
///              Earlier 2026-12-11 (R-02: pins with ORG_ID and a revoked list; the fold; no statement blocks another)
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:pinenacl/ed25519.dart' as ed;
import 'package:snowchat/core/config/server_profile.dart';
import 'package:snowchat/core/org/org_enrollment.dart';
import 'package:snowchat/core/org/org_formats.dart';
import 'package:snowchat/core/org/org_key_state.dart';

import '../crypto/identity_test_support.dart';

Uint8List _h(String hex) =>
    Uint8List.fromList([for (var i = 0; i < hex.length; i += 2) int.parse(hex.substring(i, i + 2), radix: 16)]);

void main() {
  final v = jsonDecode(File('test/fixtures/org_v1.json').readAsStringSync()) as Map<String, dynamic>;
  final keys = v['keys'] as Map<String, dynamic>;
  String hexOf(String k) => (keys[k] as Map)['publicKeyHex'] as String;
  Uint8List pub(String k) => _h(hexOf(k));
  ed.SigningKey signer(String k) => ed.SigningKey(seed: _h((keys[k] as Map)['seedHex'] as String));
  Uint8List sign(String k, Uint8List m) => Uint8List.fromList(signer(k).sign(m).signature.asTypedList);
  final orgId = _h(v['orgIdHex'] as String);
  final pins = OrgKeyPins(orgId: orgId, active: [pub('org1')], reserve: [pub('org2')], revoked: const [], recovery: pub('recovery'));
  // The next build: org1 dropped and pinned revoked, org2 active, the same organisation id.
  final next = OrgKeyPins(orgId: orgId, active: [pub('org2')], reserve: const [], revoked: [pub('org1')], recovery: pub('recovery'));
  final r = v['rotate'] as Map<String, dynamic>;
  final x = v['revoke'] as Map<String, dynamic>;
  final rotateBytes = Uint8List.fromList([..._h(r['messageHex'] as String), ..._h(r['sigOldHex'] as String), ..._h(r['sigNewHex'] as String)]);
  final revokeBytes = Uint8List.fromList([..._h(x['messageHex'] as String), ..._h(x['sigHex'] as String)]);
  final rotate = parseOrgKeyStatement(rotateBytes)!;
  final revoke = parseOrgKeyStatement(revokeBytes)!;
  Set<String> inForce(OrgKeyPins p, List<OrgKeyStatement> s) => orgKeyStateOf(p, s).active.toSet();

  test('the chain: org2 joins, then org1 is revoked', () {
    expect(inForce(pins, const []), {hexOf('org1')});
    expect(inForce(pins, [rotate]), {hexOf('org1'), hexOf('org2')});
    final s = orgKeyStateOf(pins, [rotate, revoke]);
    expect(s.seq, 2);
    expect(s.active, [hexOf('org2')]);
    expect(s.revoked, [hexOf('org1')]);
  });

  test('F-01: under the next build a stored state holds what a fresh install holds — org1 is out', () {
    expect(inForce(next, [rotate]), {hexOf('org2')});
    expect(inForce(next, const []), {hexOf('org2')});
    expect(inForce(next, [rotate, revoke]), {hexOf('org2')});
    expect(acceptOrgKeyStatement(next, const [], rotate), isNull, reason: 'the same organisation id');
    final odd = OrgKeyPins(orgId: orgId, active: [pub('org1'), pub('other')], reserve: const [], revoked: [pub('org1')], recovery: pub('recovery'));
    expect(odd.active.length, 2);
    expect(inForce(odd, const []), {hexOf('other')}, reason: 'a build-pinned revoked key is never in force');
  });

  test('F-01: the stored chain under the next build, through the store and OrgPins.current()', () async {
    final storage = InMemorySecureStorage();
    await OrgKeyStateStore(storage).keep(pins, [rotate]);
    final profile = ServerProfile.fromDefines({
      ...devProfileDefines,
      ServerProfileKeys.orgId: base64Encode(orgId),
      ServerProfileKeys.orgKeys: base64Encode(pub('org2')),
      ServerProfileKeys.orgRevokedKeys: base64Encode(pub('org1')),
      ServerProfileKeys.orgRecoveryKey: base64Encode(pub('recovery')),
    });
    final current = (await OrgPins.current(storage, profile: profile))!;
    expect(current.orgId, orgId);
    expect(current.activeKeys.map((k) => k.toList()).toList(), [pub('org2').toList()]);
  });

  test('F-14: a revoke after a rotate the build cannot apply still revokes; a gap does not stop it', () {
    final unpinned = OrgKeyPins(orgId: orgId, active: [pub('org1'), pub('other')], reserve: const [], revoked: const [], recovery: pub('recovery'));
    final s = orgKeyStateOf(unpinned, [rotate, revoke]);
    expect(s.active, [hexOf('other')]);
    expect(s.revoked, [hexOf('org1')]);
    expect(inForce(pins, [revoke]), {hexOf('org2')}, reason: 'seq 2 with seq 1 hidden');
    expect(inForce(pins, [revoke, rotate]), inForce(pins, [rotate, revoke]), reason: 'shown late: the same keys');
  });

  test('replayed, forged, foreign or by the wrong key: not accepted', () {
    expect(acceptOrgKeyStatement(pins, [rotate], rotate), OrgKeyStatementProblem.seq);
    final forged = Uint8List.fromList(rotateBytes)..[200] ^= 1;
    expect(acceptOrgKeyStatement(pins, const [], parseOrgKeyStatement(forged)!), OrgKeyStatementProblem.signature);
    final other = OrgKeyPins(orgId: Uint8List(32), active: pins.active, reserve: pins.reserve, revoked: const [], recovery: pins.recovery);
    expect(acceptOrgKeyStatement(other, const [], rotate), OrgKeyStatementProblem.organisation);
    final m = _h(x['messageHex'] as String);
    final byOrgKey = parseOrgKeyStatement(Uint8List.fromList([...m, ...sign('org1', m)]))!;
    expect(acceptOrgKeyStatement(pins, [rotate], byOrgKey), OrgKeyStatementProblem.signature);
    expect(parseOrgKeyStatement(Uint8List(100)), isNull);
  });

  test('a revoked key never comes back', () {
    final back = orgRotateMessage(orgId, 3, pub('org2'), pub('org1'), 1797100000000);
    final rotateBack = parseOrgKeyStatement(Uint8List.fromList([...back, ...sign('org2', back), ...sign('org1', back)]))!;
    final pinsBack = OrgKeyPins(orgId: orgId, active: [pub('org1')], reserve: [pub('org2'), pub('org1')], revoked: const [], recovery: pub('recovery'));
    expect(inForce(pinsBack, [rotate, revoke, rotateBack]).contains(hexOf('org1')), isFalse);
  });

  test('refresh: reads the whole chain, keeps it, a revocation stays when the server later shows nothing', () async {
    final storage = InMemorySecureStorage();
    final store = OrgKeyStateStore(storage);
    final asked = <int>[];
    var served = [base64Encode(rotateBytes), base64Encode(revokeBytes)];
    Future<List<String>> fetch(int after) async {
      asked.add(after);
      return after == 0 ? served : const [];
    }

    final first = await refreshOrgKeyState(pins: pins, store: store, fetch: fetch);
    expect(first.state.seq, 2);
    expect(first.changed, isTrue);
    expect(asked.first, 0);
    served = [];
    final again = await refreshOrgKeyState(pins: pins, store: store, fetch: fetch);
    expect(again.changed, isFalse);
    expect(again.state.revoked, [hexOf('org1')]);
    expect(asked.where((a) => a == 0).length, 2, reason: 'every refresh reads from the start');
    expect((await store.load(pins)).activeKeys.map((k) => k.toList()).toList(), [pub('org2').toList()]);
  });

  test('F-14 refresh: a statement that does not verify blocks nothing after it', () async {
    final store = OrgKeyStateStore(InMemorySecureStorage());
    final bad = Uint8List.fromList(rotateBytes)..[200] ^= 1;
    final result = await refreshOrgKeyState(
        pins: pins, store: store, fetch: (after) async => after == 0 ? [base64Encode(bad), 'not base64!', base64Encode(revokeBytes)] : const []);
    expect(result.state.revoked, [hexOf('org1')]);
    expect(result.state.active, [hexOf('org2')]);
    // The real seq 1 shown later lands in its place.
    final later = await refreshOrgKeyState(
        pins: pins, store: store, fetch: (after) async => after == 0 ? [base64Encode(rotateBytes), base64Encode(revokeBytes)] : const []);
    expect((await store.statements(pins)).map((s) => s.seq).toList(), [1, 2]);
    expect(later.state.active, [hexOf('org2')]);
  });

  test('a rotate between keys nobody pinned is not kept', () async {
    final a = ed.SigningKey.generate();
    final b = ed.SigningKey.generate();
    final m = orgRotateMessage(orgId, 1, Uint8List.fromList(a.verifyKey.asTypedList), Uint8List.fromList(b.verifyKey.asTypedList), 1797100000000);
    final junk = Uint8List.fromList([...m, ...a.sign(m).signature.asTypedList, ...b.sign(m).signature.asTypedList]);
    final store = OrgKeyStateStore(InMemorySecureStorage());
    await refreshOrgKeyState(pins: pins, store: store, fetch: (after) async => after == 0 ? [base64Encode(junk)] : const []);
    expect(await store.statements(pins), isEmpty);
  });

  group('DR-5', () {
    Uint8List rot(ed.SigningKey from, ed.SigningKey to, int seq) {
      final m = orgRotateMessage(orgId, seq, Uint8List.fromList(from.verifyKey.asTypedList),
          Uint8List.fromList(to.verifyKey.asTypedList), 1797100000000);
      return Uint8List.fromList([...m, ...from.sign(m).signature.asTypedList, ...to.sign(m).signature.asTypedList]);
    }

    test('a stolen key and the server fill seqs with rotates to unpinned keys: the honest revoke still applies', () async {
      final x = ed.SigningKey.generate();
      final y = ed.SigningKey.generate();
      // org1 → X (seq 1, signed with the stolen org1), X → Y at seq 2 — the seq of the honest revoke.
      final served = [base64Encode(rot(signer('org1'), x, 1)), base64Encode(rot(x, y, 2)), base64Encode(revokeBytes)];
      final store = OrgKeyStateStore(InMemorySecureStorage());
      final result = await refreshOrgKeyState(
          pins: pins, store: store, fetch: (after) async => after == 0 ? served : const []);
      expect(result.state.revoked, contains(hexOf('org1')));
      expect(result.state.active, [hexOf('org2')]);
      final kept = await store.statements(pins);
      expect(kept.whereType<OrgRotateStatement>(), isEmpty, reason: 'neither rotate can take effect here');
      expect(kept.whereType<OrgRevokeStatement>().length, 1);
    });

    test('a revoke at the seq of a kept rotate is kept beside it and folds first', () async {
      // A recovery-signed revoke of org1 at seq 1 — the seq the vector rotate holds.
      final m = orgRevokeMessage(orgId, 1, pub('org1'), pub('org2'), 1797000000000, 1797100000000);
      final revokeAt1 = Uint8List.fromList([...m, ...sign('recovery', m)]);
      final store = OrgKeyStateStore(InMemorySecureStorage());
      final result = await refreshOrgKeyState(
          pins: pins,
          store: store,
          fetch: (after) async => after == 0 ? [base64Encode(rotateBytes), base64Encode(revokeAt1)] : const []);
      expect(result.state.revoked, [hexOf('org1')]);
      expect(result.state.active, [hexOf('org2')]);
      expect((await store.statements(pins)).length, 2, reason: 'both kept, told apart by their bytes');
      expect(acceptOrgKeyStatement(pins, [rotate], parseOrgKeyStatement(revokeAt1)!), isNull);
      expect(acceptOrgKeyStatement(pins, [parseOrgKeyStatement(revokeAt1)!], rotate), OrgKeyStatementProblem.seq,
          reason: 'a rotate still needs a seq not held');
    });

    test('a stored rotate that cannot take effect under this build is dropped when read', () async {
      final storage = InMemorySecureStorage();
      final x = ed.SigningKey.generate();
      await OrgKeyStateStore(storage).keep(pins, [parseOrgKeyStatement(rot(signer('org1'), x, 3))!, rotate]);
      final read = await OrgKeyStateStore(storage).statements(pins);
      expect(read.map((s) => s.seq), [1]);
    });
  });

  test('DR-10: the revoked keys of a build before R-02 stay revoked after the upgrade', () async {
    final storage = InMemorySecureStorage();
    // What 1022 stored: org1 revoked by a statement it had applied.
    await storage.write('org_key_state',
        jsonEncode({'seq': 2, 'active': [hexOf('org2')], 'revoked': [hexOf('org1')], 'orgId': v['orgIdHex']}));
    final store = OrgKeyStateStore(storage);
    // The server shows nothing (a T4 server hides the revoke): org1 stays out.
    final result = await refreshOrgKeyState(pins: pins, store: store, fetch: (after) async => const []);
    expect(result.state.active, isEmpty, reason: 'org1 revoked, org2 never put in force here');
    expect(result.state.revoked, contains(hexOf('org1')));
    expect(await storage.read('org_key_state'), isNull, reason: 'the old entry goes once carried');
    expect((await store.load(pins)).revoked, contains(hexOf('org1')), reason: 'kept for good');
    // Another organisation's old entry carries nothing.
    final other = InMemorySecureStorage();
    await other.write('org_key_state',
        jsonEncode({'seq': 1, 'active': const [], 'revoked': [hexOf('org1')], 'orgId': '00' * 32}));
    expect((await OrgKeyStateStore(other).load(pins)).revoked, isEmpty);
  });

  test('the state of another organisation, or of the old format, is not read', () async {
    final storage = InMemorySecureStorage();
    await storage.write('org_key_state', jsonEncode({'seq': 2, 'active': [hexOf('other')], 'revoked': const [], 'orgId': v['orgIdHex']}));
    await OrgKeyStateStore(storage).keep(pins, [rotate]);
    expect(await storage.read('org_key_state'), isNull, reason: 'the old entry goes');
    final otherPins = OrgKeyPins(orgId: Uint8List(32), active: pins.active, reserve: pins.reserve, revoked: const [], recovery: pins.recovery);
    expect(await OrgKeyStateStore(storage).statements(otherPins), isEmpty);
  });
}
