/// @file        org_key_state_test.dart
/// @description Stage 3-5: the organisation key state on the device, over the shared vectors (test/fixtures/
///              org_v1.json — the same chain the server's orgKeyState.test.ts applies): rotate (seq 1, org1 → org2) and
///              revoke (seq 2, org1 revoked) leave org2 active; out of order, replayed, forged, or naming keys the pins
///              do not allow — not applied; the refresh fetches after the stored seq, stops at a statement that does
///              not apply, and a revocation stays when the server later shows nothing; OrgPins.current() gives the
///              keys in force.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-09
/// @lastUpdated 2026-12-09
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:snowchat/core/org/org_key_state.dart';

import '../crypto/identity_test_support.dart';

Uint8List _h(String hex) =>
    Uint8List.fromList([for (var i = 0; i < hex.length; i += 2) int.parse(hex.substring(i, i + 2), radix: 16)]);

void main() {
  final v = jsonDecode(File('test/fixtures/org_v1.json').readAsStringSync()) as Map<String, dynamic>;
  final keys = v['keys'] as Map<String, dynamic>;
  String hexOf(String k) => (keys[k] as Map)['publicKeyHex'] as String;
  Uint8List pub(String k) => _h(hexOf(k));
  final pins = OrgKeyPins(orgId: _h(v['orgIdHex'] as String), active: [pub('org1')], reserve: [pub('org2')], recovery: pub('recovery'));
  final r = v['rotate'] as Map<String, dynamic>;
  final x = v['revoke'] as Map<String, dynamic>;
  final rotate = Uint8List.fromList([..._h(r['messageHex'] as String), ..._h(r['sigOldHex'] as String), ..._h(r['sigNewHex'] as String)]);
  final revoke = Uint8List.fromList([..._h(x['messageHex'] as String), ..._h(x['sigHex'] as String)]);

  test('the chain: org2 joins, then org1 is revoked', () {
    final s0 = OrgKeyState.initial(pins);
    final s1 = applyOrgKeyStatement(s0, pins, parseOrgKeyStatement(rotate)!)!;
    expect(s1.active.toSet(), {hexOf('org1'), hexOf('org2')});
    final s2 = applyOrgKeyStatement(s1, pins, parseOrgKeyStatement(revoke)!)!;
    expect(s2.seq, 2);
    expect(s2.active, [hexOf('org2')]);
    expect(s2.revoked, [hexOf('org1')]);
  });

  test('out of order, replayed, forged or not pinned: not applied', () {
    final s0 = OrgKeyState.initial(pins);
    expect(applyOrgKeyStatement(s0, pins, parseOrgKeyStatement(revoke)!), isNull, reason: 'seq 2 before seq 1');
    final s1 = applyOrgKeyStatement(s0, pins, parseOrgKeyStatement(rotate)!)!;
    expect(applyOrgKeyStatement(s1, pins, parseOrgKeyStatement(rotate)!), isNull, reason: 'replayed');
    final forged = Uint8List.fromList(rotate)..[200] ^= 1;
    expect(applyOrgKeyStatement(s0, pins, parseOrgKeyStatement(forged)!), isNull);
    final noReserve = OrgKeyPins(orgId: pins.orgId, active: pins.active, reserve: const [], recovery: pins.recovery);
    expect(applyOrgKeyStatement(OrgKeyState.initial(noReserve), noReserve, parseOrgKeyStatement(rotate)!), isNull);
    expect(parseOrgKeyStatement(Uint8List(100)), isNull);
  });

  test('refresh: fetches after the stored seq, keeps a revocation, stops at what does not apply', () async {
    final store = OrgKeyStateStore(InMemorySecureStorage());
    final asked = <int>[];
    var served = [base64Encode(rotate), base64Encode(revoke)];
    Future<List<String>> fetch(int after) async {
      asked.add(after);
      return served.skip(after).toList();
    }

    final s = await refreshOrgKeyState(pins: pins, store: store, fetch: fetch);
    expect(s.seq, 2);
    expect(asked.first, 0);
    // The server shows nothing any more: the revocation stays.
    served = [];
    final again = await refreshOrgKeyState(pins: pins, store: store, fetch: (_) async => const []);
    expect(again.revoked, [hexOf('org1')]);
    expect(again.activeKeys.map((k) => k.toList()).toList(), [pub('org2').toList()]);

    // A bad statement after the good ones: the state stays at the last good one.
    final store2 = OrgKeyStateStore(InMemorySecureStorage());
    final bad = Uint8List.fromList(revoke)..[150] ^= 1;
    final partial = await refreshOrgKeyState(
        pins: pins, store: store2, fetch: (after) async => after == 0 ? [base64Encode(rotate), base64Encode(bad)] : const []);
    expect(partial.seq, 1);
  });
}
