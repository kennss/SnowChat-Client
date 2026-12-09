/// @file        org_proof_service_test.dart
/// @description Stage 4 (design 2026-12-08 §6.4): organisation account proofs between accounts, over the shared vectors
///              (test/fixtures/org_v1.json). A proof that verifies for the account key this device confirmed is kept
///              and the account is "confirmed"; one for another key, a malformed or oversized one is not kept; once
///              the organisation revoked the key that signed it the account is "not confirmed" again, until a
///              carry-over proof signed by the new key arrives; ORG_UNPROVEN_POLICY block refuses an unconfirmed
///              account, warn refuses nothing; a public build sends, keeps and shows nothing.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-09
/// @lastUpdated 2026-12-09
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:snowchat/core/config/server_profile.dart';
import 'package:snowchat/core/crypto/key_derivation.dart';
import 'package:snowchat/core/org/org_enrollment.dart';
import 'package:snowchat/core/org/org_formats.dart';
import 'package:snowchat/core/org/org_key_state.dart';
import 'package:snowchat/core/org/org_proof_service.dart';
import 'package:snowchat/core/storage/database.dart';

import '../crypto/identity_test_support.dart';

Uint8List _h(String hex) =>
    Uint8List.fromList([for (var i = 0; i < hex.length; i += 2) int.parse(hex.substring(i, i + 2), radix: 16)]);

void main() {
  final v = jsonDecode(File('test/fixtures/org_v1.json').readAsStringSync()) as Map<String, dynamic>;
  final keys = v['keys'] as Map<String, dynamic>;
  Uint8List pub(String k) => _h((keys[k] as Map)['publicKeyHex'] as String);
  final proofs = v['accountProof'] as Map<String, dynamic>;
  String b64(String k) => base64Encode(_h(proofs[k] as String));
  final account = pub('account');
  final accountSnow = KeyDerivation.deriveSnowChatId(account);
  final org = ServerProfile.fromDefines({
    ...devProfileDefines,
    ServerProfileKeys.orgKeys: base64Encode(pub('org1')),
    ServerProfileKeys.orgReserveKeys: base64Encode(pub('org2')),
    ServerProfileKeys.orgRecoveryKey: base64Encode(pub('recovery')),
  });

  late SnowDatabase db;
  late InMemorySecureStorage storage;
  late Map<String, Uint8List> confirmed;
  OrgProofService service({ServerProfile? profile}) => OrgProofService(
        db: db,
        storage: storage,
        confirmedAccountKey: (snowId) async => confirmed[snowId],
        profile: profile ?? org,
      );

  setUp(() {
    db = SnowDatabase(NativeDatabase.memory());
    storage = InMemorySecureStorage();
    confirmed = {accountSnow: account};
  });
  tearDown(() => db.close());

  test('a proof that verifies for the confirmed key is kept: confirmed', () async {
    final s = service();
    expect(await s.statusOf(accountSnow), OrgPeerStatus.notConfirmed);
    await s.receive(accountSnow, b64('inviteHex'));
    expect(await s.statusOf(accountSnow), OrgPeerStatus.confirmed);
    expect(s.cachedStatus(accountSnow), OrgPeerStatus.confirmed);
  });

  test('for another key, malformed or oversized: not kept', () async {
    final s = service();
    confirmed[accountSnow] = pub('other');
    await s.receive(accountSnow, b64('inviteHex'));
    expect(await s.statusOf(accountSnow), OrgPeerStatus.notConfirmed, reason: 'the confirmed key is not the account');
    confirmed[accountSnow] = account;
    await s.receive(accountSnow, 'not base64!');
    await s.receive(accountSnow, 'A' * 300);
    expect(await s.statusOf(accountSnow), OrgPeerStatus.notConfirmed);
    final otherSnow = KeyDerivation.deriveSnowChatId(pub('other'));
    confirmed[otherSnow] = pub('other');
    await s.receive(otherSnow, b64('inviteHex'));
    expect(await s.statusOf(otherSnow), OrgPeerStatus.notConfirmed, reason: 'a proof moved to another account');
  });

  test('a member payload proof uses the key the member check confirmed', () async {
    final s = service();
    confirmed.clear();
    await s.receive(accountSnow, b64('directHex'), accountPub: account);
    expect(await s.statusOf(accountSnow), OrgPeerStatus.confirmed);
  });

  test('a revoked key: not confirmed, until a carry-over proof arrives', () async {
    final s = service();
    await s.receive(accountSnow, b64('inviteHex'));
    expect(await s.statusOf(accountSnow), OrgPeerStatus.confirmed);
    // The organisation rotates to org2 and revokes org1 (the vector chain).
    final pins = OrgKeyPins.ofProfile(org)!;
    final r = v['rotate'] as Map<String, dynamic>;
    final x = v['revoke'] as Map<String, dynamic>;
    var state = OrgKeyState.initial(pins);
    state = applyOrgKeyStatement(state, pins, parseOrgKeyStatement(Uint8List.fromList([
      ..._h(r['messageHex'] as String), ..._h(r['sigOldHex'] as String), ..._h(r['sigNewHex'] as String)]))!)!;
    state = applyOrgKeyStatement(state, pins, parseOrgKeyStatement(Uint8List.fromList([
      ..._h(x['messageHex'] as String), ..._h(x['sigHex'] as String)]))!)!;
    await OrgKeyStateStore(storage).save(pins, state);
    s.keysChanged();
    expect(await s.statusOf(accountSnow), OrgPeerStatus.notConfirmed);
    await s.receive(accountSnow, b64('carryOverHex'));
    expect(await s.statusOf(accountSnow), OrgPeerStatus.confirmed);
  });

  test("this account's own proof is what it sends", () async {
    final s = service();
    expect(await s.ownProofB64(), isNull);
    await OrgEnrollmentStore(storage).finish(OrgAccountProof.parse(_h(proofs['directHex'] as String))!);
    expect(await s.ownProofB64(), b64('directHex'));
  });

  test('ORG_UNPROVEN_POLICY block: an unconfirmed account is refused until its proof verifies; warn refuses nothing',
      () async {
    final block = ServerProfile.fromDefines({
      ...devProfileDefines,
      ServerProfileKeys.orgKeys: base64Encode(pub('org1')),
      ServerProfileKeys.orgReserveKeys: base64Encode(pub('org2')),
      ServerProfileKeys.orgRecoveryKey: base64Encode(pub('recovery')),
      ServerProfileKeys.orgUnprovenPolicy: 'block',
    });
    final s = service(profile: block);
    expect(s.policy, OrgUnprovenPolicy.block);
    expect(await s.refuses(accountSnow), isTrue);
    await s.receive(accountSnow, b64('inviteHex'));
    expect(await s.refuses(accountSnow), isFalse);
    final w = service();
    expect(w.policy, OrgUnprovenPolicy.warn);
    expect(await w.refuses(KeyDerivation.deriveSnowChatId(pub('other'))), isFalse);
    expect(service(profile: ServerProfile.dev).policy, isNull);
  });

  test('a public build sends, keeps and shows nothing', () async {
    final s = service(profile: ServerProfile.dev);
    await OrgEnrollmentStore(storage).finish(OrgAccountProof.parse(_h(proofs['directHex'] as String))!);
    expect(await s.ownProofB64(), isNull);
    await s.receive(accountSnow, b64('inviteHex'));
    expect(await s.statusOf(accountSnow), isNull);
    expect(await db.select(db.orgPeerProofs).get(), isEmpty);
  });
}
