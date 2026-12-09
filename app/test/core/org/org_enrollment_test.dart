/// @file        org_enrollment_test.dart
/// @description Stage 3-2 sign-up on an organisation's server (org_enrollment.dart), over the shared vectors
///              (test/fixtures/org_v1.json): an invite code holds only for its organisation and before its expiry;
///              the enrolment signature and the account proof are the server's bytes; a direct answer holds only
///              for its account; the pending enrolment survives a restart and goes once the sign-up is done, the
///              account proof stays.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-09
/// @lastUpdated 2026-12-09
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:snowchat/core/org/org_enrollment.dart';
import 'package:snowchat/core/org/org_formats.dart';

import '../crypto/identity_test_support.dart';

Uint8List _h(String hex) =>
    Uint8List.fromList([for (var i = 0; i < hex.length; i += 2) int.parse(hex.substring(i, i + 2), radix: 16)]);
String _hex(Uint8List b) => b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();
String _url(Uint8List b) => base64Url.encode(b).replaceAll('=', '');
Uint8List _fromUrl(String s) => base64Url.decode(s.padRight(s.length + (4 - s.length % 4) % 4, '='));

void main() {
  final v = jsonDecode(File('test/fixtures/org_v1.json').readAsStringSync()) as Map<String, dynamic>;
  final keys = v['keys'] as Map<String, dynamic>;
  Uint8List pub(String k) => _h((keys[k] as Map)['publicKeyHex'] as String);
  final orgId = _h(v['orgIdHex'] as String);
  final account = pub('account');
  final qr = v['qr'] as Map<String, dynamic>;
  final inviteCode = qr['inviteBase64Url'] as String;
  final invite = v['invite'] as Map<String, dynamic>;
  final expiresAtMs = invite['expiresAtMs'] as int;
  final before = expiresAtMs - 86400000;
  final pins = OrgPins(orgId: orgId, activeKeys: [pub('org1')]);

  test('an invite code holds for its organisation before its expiry', () {
    final ok = parseInviteCode(inviteCode, pins, before);
    expect(ok.problem, isNull);
    expect(_hex(ok.invite!.enrollPub), (keys['enroll'] as Map)['publicKeyHex']);

    expect(parseInviteCode(inviteCode, pins, expiresAtMs + 1).problem, InviteCodeProblem.expired);
    final other = OrgPins(orgId: orgId, activeKeys: [pub('other')]);
    expect(parseInviteCode(inviteCode, other, before).problem, InviteCodeProblem.otherOrganisation);
    expect(parseInviteCode('$inviteCode=', pins, before).problem, InviteCodeProblem.notACode);
    expect(parseInviteCode(_url(_h(qr['directReplyHex'] as String)), pins, before).problem, InviteCodeProblem.notACode);
  });

  test("the enrolment of an invite is the server's bytes, and its proof verifies", () {
    final pending = PendingInvite(parseInviteCode(inviteCode, pins, before).invite!);
    final request = pending.request(pins, account);
    expect(request.kind, 1);
    expect(_hex(base64Decode(request.enroll['enrollSig'] as String)), (v['enroll'] as Map)['enrollSigHex']);
    expect(_hex(base64Decode(request.enroll['orgSig'] as String)), invite['orgSigHex']);
    expect(request.enroll['expiresAtMs'], expiresAtMs);
    expect(verifyOrgAccountProof(proof: request.proof, orgId: orgId, accountPub: account, activeOrgKeys: [pub('org1')]),
        isTrue);
    expect(
        verifyOrgAccountProof(proof: request.proof, orgId: orgId, accountPub: pub('other'), activeOrgKeys: [pub('org1')]),
        isFalse);
  });

  test('a direct answer holds only for its account and organisation', () {
    expect(_hex(_fromUrl(directRequestCode(account))), qr['directRequestHex']);
    final answer = _url(_h(qr['directReplyHex'] as String));
    final sig = parseDirectReply(answer, account, pins);
    expect(_hex(sig!), (v['enrollDirect'] as Map)['directSigHex']);
    expect(parseDirectReply(answer, pub('other'), pins), isNull);
    expect(parseDirectReply(answer, account, OrgPins(orgId: orgId, activeKeys: [pub('other')])), isNull);
    expect(parseDirectReply(inviteCode, account, pins), isNull);
    final request = PendingDirect(sig).request(pins, account);
    expect(request.kind, 2);
    expect(request.enrollKey, Uint8List(32));
    expect(verifyOrgAccountProof(proof: request.proof, orgId: orgId, accountPub: account, activeOrgKeys: [pub('org1')]),
        isTrue);
  });

  test('the pending enrolment survives a restart; finishing keeps only the account proof', () async {
    final storage = InMemorySecureStorage();
    final store = OrgEnrollmentStore(storage);
    expect(await store.pending(), isNull);
    final parsed = parseInviteCode(inviteCode, pins, before).invite!;
    await store.keep(PendingInvite(parsed));

    final again = await OrgEnrollmentStore(storage).pending();
    expect(again, isA<PendingInvite>());
    expect((again! as PendingInvite).invite.encode(), parsed.encode());

    final request = again.request(pins, account);
    await store.finish(request.proof);
    expect(await store.pending(), isNull);
    expect(storage.data.values.any((s) => s.contains(base64Encode(parsed.encode()))), isFalse,
        reason: 'the invite key is gone once the sign-up is done');
    final proof = await store.accountProof();
    expect(proof!.encode(), request.proof.encode());
  });

  test('a direct enrolment is kept and discarded', () async {
    final store = OrgEnrollmentStore(InMemorySecureStorage());
    await store.keep(PendingDirect(_h((v['enrollDirect'] as Map)['directSigHex'] as String)));
    expect(await store.pending(), isA<PendingDirect>());
    await store.discard();
    expect(await store.pending(), isNull);
  });
}
