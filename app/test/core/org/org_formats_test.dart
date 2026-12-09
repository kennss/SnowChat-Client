/// @file        org_formats_test.dart
/// @description Organisation formats (lib/core/org/org_formats.dart, design 2026-12-08-enterprise-admin-hidden-
///              communities appendix A.6-A.8) against test/fixtures/org_v1.json, which the server's
///              org/orgFormats.ts builds: the same message bytes, the account proofs and their verification, the QR
///              codes, and refusals.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-08
/// @lastUpdated 2026-12-08
///
/// @functions
///  - main(): the tests below.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:snowchat/core/crypto/ed25519_strict.dart';
import 'package:snowchat/core/org/org_formats.dart';

Uint8List _h(String hex) {
  final out = Uint8List(hex.length ~/ 2);
  for (var i = 0; i < out.length; i++) {
    out[i] = int.parse(hex.substring(i * 2, i * 2 + 2), radix: 16);
  }
  return out;
}

String _hex(Uint8List b) => b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();

void main() {
  final v = jsonDecode(File('test/fixtures/org_v1.json').readAsStringSync()) as Map<String, dynamic>;
  final keys = v['keys'] as Map<String, dynamic>;
  Uint8List pub(String k) => _h((keys[k] as Map)['publicKeyHex'] as String);
  final orgId = _h(v['orgIdHex'] as String);
  final account = pub('account');

  test('orgId and the message bytes match the server', () {
    expect(_hex(orgIdOf(pub('org1'))), v['orgIdHex']);
    final invite = v['invite'] as Map<String, dynamic>;
    expect(_hex(orgInviteMessage(orgId, pub('enroll'), invite['expiresAtMs'] as int)), invite['messageHex']);
    expect(_hex(orgEnrollMessage(orgId, account)), (v['enroll'] as Map)['messageHex']);
    expect(_hex(orgEnrollDirectMessage(orgId, account)), (v['enrollDirect'] as Map)['messageHex']);
    final carry = v['carryOver'] as Map<String, dynamic>;
    expect(_hex(orgCarryOverMessage(orgId, carry['seq'] as int, account, carry['issuedAtMs'] as int)), carry['messageHex']);
    final rotate = v['rotate'] as Map<String, dynamic>;
    expect(_hex(orgRotateMessage(orgId, rotate['seq'] as int, pub('org1'), pub('org2'), rotate['atMs'] as int)),
        rotate['messageHex']);
    final revoke = v['revoke'] as Map<String, dynamic>;
    expect(
        _hex(orgRevokeMessage(orgId, revoke['seq'] as int, pub('org1'), pub('org2'), revoke['compromisedSinceMs'] as int,
            revoke['atMs'] as int)),
        revoke['messageHex']);
    expect(verifyEd25519Strict(pub('recovery'), _h(revoke['messageHex'] as String), _h(revoke['sigHex'] as String)), isTrue);
    expect(verifyEd25519Strict(pub('org1'), _h(rotate['messageHex'] as String), _h(rotate['sigOldHex'] as String)), isTrue);
    expect(verifyEd25519Strict(pub('org2'), _h(rotate['messageHex'] as String), _h(rotate['sigNewHex'] as String)), isTrue);
  });

  test('account proofs: parse, re-encode, verify for this account only', () {
    final proofs = v['accountProof'] as Map<String, dynamic>;
    for (final field in ['inviteHex', 'directHex', 'carryOverHex']) {
      final raw = _h(proofs[field] as String);
      final proof = OrgAccountProof.parse(raw)!;
      expect(_hex(proof.encode()), proofs[field]);
      expect(verifyOrgAccountProof(proof: proof, orgId: orgId, accountPub: account, activeOrgKeys: [pub('org1'), pub('org2')]),
          isTrue, reason: field);
      expect(
          verifyOrgAccountProof(proof: proof, orgId: orgId, accountPub: pub('other'), activeOrgKeys: [pub('org1'), pub('org2')]),
          isFalse, reason: field);
    }
    // org1 revoked: only the carry-over (signed by org2) holds.
    expect(verifyOrgAccountProof(
        proof: OrgAccountProof.parse(_h(proofs['inviteHex'] as String))!, orgId: orgId, accountPub: account, activeOrgKeys: [pub('org2')]),
        isFalse);
    expect(verifyOrgAccountProof(
        proof: OrgAccountProof.parse(_h(proofs['carryOverHex'] as String))!, orgId: orgId, accountPub: account, activeOrgKeys: [pub('org2')]),
        isTrue);
    final invite = _h(proofs['inviteHex'] as String);
    expect(OrgAccountProof.parse(Uint8List.fromList(invite.sublist(0, 169))), isNull);
    expect(OrgAccountProof.parse(Uint8List.fromList(invite)..[1] = 4), isNull);
  });

  test('QR codes', () {
    final qr = v['qr'] as Map<String, dynamic>;
    final invite = OrgInviteQr.parse(base64Url.decode(base64Url.normalize(qr['inviteBase64Url'] as String)))!;
    expect(_hex(invite.enrollPub), (keys['enroll'] as Map)['publicKeyHex']);
    expect(_hex(invite.encode()), qr['inviteHex']);
    final expires = (v['invite'] as Map)['expiresAtMs'] as int;
    expect(invite.isValid(orgId: orgId, activeOrgKeys: [pub('org1')], nowMs: expires), isTrue);
    expect(invite.isValid(orgId: orgId, activeOrgKeys: [pub('org1')], nowMs: expires + 1), isFalse);
    expect(invite.isValid(orgId: orgId, activeOrgKeys: [pub('org2')], nowMs: 0), isFalse);
    expect(_hex(OrgDirectQr.encodeRequest(account)), qr['directRequestHex']);
    expect(_hex(OrgDirectQr.parseRequest(_h(qr['directRequestHex'] as String))!), _hex(account));
    final directSig = OrgDirectQr.parseReply(_h(qr['directReplyHex'] as String))!;
    expect(_hex(OrgDirectQr.encodeReply(directSig)), qr['directReplyHex']);
    expect(OrgDirectQr.parseRequest(Uint8List(34)), isNull);
  });
}
