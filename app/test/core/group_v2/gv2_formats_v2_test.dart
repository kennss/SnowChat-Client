/// @file        gv2_formats_v2_test.dart
/// @description Stage-0 group formats (design 2026-12-08-enterprise-admin-hidden-communities appendix A.1-A.5)
///              against test/fixtures/gv2_formats_v2.json, which server/scripts/generate-format-vectors-v2.ts builds
///              from an independent implementation: key derivations and the kind bit, title v2, member payload v2
///              (with a real name certificate and organisation proof), the roster request link and the avatar
///              blob — byte equality, opening the generator's sealed bytes, and refusals.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-08
/// @lastUpdated 2026-12-08
///
/// @functions
///  - main(): the test groups below.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:snowchat/core/contacts/name_certificate.dart';
import 'package:snowchat/core/group_v2/gv2_avatar_blob.dart';
import 'package:snowchat/core/group_v2/gv2_keys.dart';
import 'package:snowchat/core/group_v2/gv2_payloads_v2.dart';
import 'package:snowchat/core/group_v2/gv2_roster_link.dart';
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
  final v = jsonDecode(File('test/fixtures/gv2_formats_v2.json').readAsStringSync()) as Map<String, dynamic>;
  final org = jsonDecode(File('test/fixtures/org_v1.json').readAsStringSync()) as Map<String, dynamic>;
  final masterKey = _h(v['masterKeyHex'] as String);
  final groupId = _h(v['groupIdHex'] as String);
  final derived = v['derived'] as Map<String, dynamic>;
  final stateKey = gv2DeriveStateKey(masterKey, groupId);

  group('key derivations and kind', () {
    test('K_state, K_link, K_avatar match the vectors', () {
      expect(_hex(stateKey), derived['stateKeyHex']);
      expect(_hex(gv2DeriveLinkKey(masterKey, groupId)), derived['linkKeyHex']);
      expect(_hex(gv2DeriveAvatarKey(masterKey, groupId)), derived['avatarKeyHex']);
    });
    test('kind bit', () {
      expect(gv2GroupKindOf(masterKey, groupId), derived['kindBit'] == 0 ? Gv2GroupKind.chat : Gv2GroupKind.roster);
      for (final c in (v['kindCases'] as List).cast<Map<String, dynamic>>()) {
        expect(gv2GroupKindOf(_h(c['masterKeyHex'] as String), groupId),
            c['kindBit'] == 0 ? Gv2GroupKind.chat : Gv2GroupKind.roster);
      }
    });
    test('gv2NewMasterKeyOfKind draws until the kind matches', () {
      for (final kind in Gv2GroupKind.values) {
        final mk = gv2NewMasterKeyOfKind(kind, (_) => groupId);
        expect(gv2GroupKindOf(mk, groupId), kind);
      }
    });
  });

  group('title v2', () {
    final t = v['titleRoster'] as Map<String, dynamic>;
    final roster = Gv2TitleV2(
      groupKind: Gv2GroupKind.roster,
      serverKeyHash: _h(t['serverKeyHashHex'] as String),
      name: t['name'] as String,
      description: t['description'] as String,
      category: t['category'] as int,
      avatarHash: _h(t['avatarHashHex'] as String),
      linkEpoch: t['linkEpoch'] as int,
      revoked: [
        for (final r in (t['revoked'] as List).cast<Map<String, dynamic>>().reversed)
          Gv2RevokedLink(linkId: _h(r['linkIdHex'] as String), expiresAtMs: r['expiresAtMs'] as int),
      ],
    );
    test('encodes to the vector bytes (revoked links sorted by the encoder)', () {
      expect(_hex(gv2EncodeTitleV2(roster)), t['plainHex']);
    });
    test('the generator\'s sealed title opens to the same fields', () {
      final opened = gv2OpenTitleV2(stateKey, _h(t['sealedHex'] as String));
      expect(opened.status, Gv2PayloadStatus.ok);
      final got = opened.value!;
      expect(got.groupKind, Gv2GroupKind.roster);
      expect(got.name, roster.name);
      expect(got.description, roster.description);
      expect(got.linkEpoch, roster.linkEpoch);
      expect(got.revoked.map((r) => _hex(r.linkId)).toList(),
          (t['revoked'] as List).map((r) => (r as Map)['linkIdHex']).toList());
      expect(_hex(gv2EncodeTitleV2(got)), t['plainHex']);
    });
    test('a chat title with nothing', () {
      final c = v['titleChat'] as Map<String, dynamic>;
      final opened = gv2OpenTitleV2(stateKey, _h(c['sealedHex'] as String));
      expect(opened.value!.groupKind, Gv2GroupKind.chat);
      expect(opened.value!.name, 'Lunch');
      expect(_hex(gv2EncodeTitleV2(opened.value!)), c['plainHex']);
    });
    test('sealing gives 1,024 bytes that open again', () {
      final sealed = gv2SealTitleV2(stateKey, roster);
      expect(sealed.length, 1024);
      expect(gv2OpenTitleV2(stateKey, sealed).status, Gv2PayloadStatus.ok);
    });
    test('refusals: corrupt vs unsupported version', () {
      final plain = _h(t['plainHex'] as String);
      Uint8List altered(int at, int value) => Uint8List.fromList(plain)..[at] = value;
      expect(gv2DecodeTitleV2(altered(1, 0x03)).status, Gv2PayloadStatus.unsupportedVersion);
      expect(gv2DecodeTitleV2(altered(2, 0x03)).status, Gv2PayloadStatus.corrupt);
      expect(gv2DecodeTitleV2(altered(983, 1)).status, Gv2PayloadStatus.corrupt); // reserved
      expect(gv2DecodeTitleV2(altered(292, 1)).status, Gv2PayloadStatus.corrupt); // name slot tail
      expect(gv2DecodeTitleV2(altered(716, 9)).status, Gv2PayloadStatus.corrupt); // revoked count
      expect(gv2DecodeTitleV2(Uint8List.fromList(plain.sublist(0, 983))).status, Gv2PayloadStatus.corrupt);
      // Swap the two revoked entries: unsorted.
      final swapped = Uint8List.fromList(plain)
        ..setAll(717, plain.sublist(737, 757))
        ..setAll(737, plain.sublist(717, 737));
      expect(gv2DecodeTitleV2(swapped).status, Gv2PayloadStatus.corrupt);
      expect(gv2OpenTitleV2(gv2DeriveLinkKey(masterKey, groupId), _h(t['sealedHex'] as String)).status,
          Gv2PayloadStatus.corrupt);
    });
    test('the encoder refuses (never truncates) what does not fit', () {
      Gv2TitleV2 withName(String name, {String description = ''}) => Gv2TitleV2(
            groupKind: Gv2GroupKind.chat, serverKeyHash: Uint8List(32), name: name, description: description,
            category: 0, avatarHash: Uint8List(32), linkEpoch: 0, revoked: const []);
      expect(() => gv2EncodeTitleV2(withName('a' * 257)), throwsArgumentError);
      expect(() => gv2EncodeTitleV2(withName('', description: 'b' * 385)), throwsArgumentError);
      expect(gv2EncodeTitleV2(withName('\u{AC00}' * 85)).length, 984); // 255 bytes
      expect(() => gv2EncodeTitleV2(withName('\u{AC00}' * 86)), throwsArgumentError); // 258 bytes
    });
  });

  group('member payload v2', () {
    final m = v['member'] as Map<String, dynamic>;
    final full = Gv2MemberPayloadV2(
      accountPublicKey: _h(m['accountPublicKeyHex'] as String),
      issuedAtMs: m['issuedAtMs'] as int,
      certSignature: _h(m['certSigHex'] as String),
      nameCertificate: _h(m['nameCertHex'] as String),
      orgProof: _h(m['orgProofHex'] as String),
    );
    test('encodes to the vector bytes, with and without the slots', () {
      expect(_hex(gv2EncodeMemberPayloadV2(full)), m['fullPlainHex']);
      expect(
          _hex(gv2EncodeMemberPayloadV2(Gv2MemberPayloadV2(
              accountPublicKey: full.accountPublicKey, issuedAtMs: full.issuedAtMs, certSignature: full.certSignature))),
          m['barePlainHex']);
    });
    test('the generator\'s sealed payload opens; its certificates verify', () {
      final opened = gv2OpenMemberPayloadV2(stateKey, _h(m['fullSealedHex'] as String));
      expect(opened.status, Gv2PayloadStatus.ok);
      final got = opened.value!;
      expect(_hex(got.nameCertificate!), m['nameCertHex']);
      expect(_hex(got.orgProof!), m['orgProofHex']);
      expect(
          gv2VerifyMemberCert(
            accountPublicKey: got.accountPublicKey,
            groupId: groupId,
            memberPub: _h(m['memberPublicKeyHex'] as String),
            issuedAtMs: got.issuedAtMs,
            signature: got.certSignature,
          ),
          isTrue);
      // Name certificate: subject = this payload's account, age judged at the member certificate's time.
      final cert = NameCertificate.parse(got.nameCertificate!);
      final snowId = 'snow${_hex(got.accountPublicKey).substring(0, 32)}';
      cert.verify(trustedKeys: [_h(m['sealedServerPublicKeyHex'] as String)], expectedSnowId: snowId, nowMs: got.issuedAtMs);
      expect(
          () => cert.verify(
              trustedKeys: [_h(m['sealedServerPublicKeyHex'] as String)],
              expectedSnowId: snowId,
              nowMs: got.issuedAtMs + const Duration(days: 30).inMilliseconds),
          throwsA(isA<NameCertException>()));
      // Organisation proof for this account.
      final keys = org['keys'] as Map<String, dynamic>;
      expect(
          verifyOrgAccountProof(
            proof: OrgAccountProof.parse(got.orgProof!)!,
            orgId: _h(org['orgIdHex'] as String),
            accountPub: got.accountPublicKey,
            activeOrgKeys: [_h((keys['org1'] as Map)['publicKeyHex'] as String)],
          ),
          isTrue);
    });
    test('a bad slot reads as empty, the member stays', () {
      final plain = _h(m['fullPlainHex'] as String);
      final badCertLen = Uint8List.fromList(plain)..[107] = 50; // 50 < 112
      final got = gv2DecodeMemberPayloadV2(badCertLen);
      expect(got.status, Gv2PayloadStatus.ok);
      expect(got.value!.nameCertificate, isNull);
      expect(got.value!.orgProof, isNotNull);
      final badProof = Uint8List.fromList(plain)..[301] = 0x09;
      expect(gv2DecodeMemberPayloadV2(badProof).value!.orgProof, isNull);
      expect(gv2DecodeMemberPayloadV2(Uint8List.fromList(plain)..[1] = 3).status, Gv2PayloadStatus.unsupportedVersion);
      expect(gv2DecodeMemberPayloadV2(Uint8List.fromList(plain)..[34] = 0x80).status, Gv2PayloadStatus.corrupt);
      expect(gv2SealMemberPayloadV2(stateKey, full).length, 512);
    });
  });

  group('roster request link v1', () {
    final l = v['link'] as Map<String, dynamic>;
    final linkKey = gv2DeriveLinkKey(masterKey, groupId);
    test('header bytes and signature message', () {
      final header = Gv2RosterLinkHeader(
        linkId: _h(l['linkIdHex'] as String),
        expiresAtMs: l['expiresAtMs'] as int,
        mode: Gv2LinkMode.automatic,
        adminAccountIds: [for (final a in (l['adminAccountIdsHex'] as List).reversed) _h(a as String)],
      );
      final bytes = gv2EncodeLinkHeader(header);
      expect(_hex(bytes), l['headerHex']);
      expect(
          _hex(gv2RosterLinkSignatureMessage(groupId: groupId, linkEpoch: l['linkEpoch'] as int, headerBytes: bytes)),
          l['signatureMessageHex']);
    });
    test('the generator\'s link parses, opens and verifies', () {
      final raw = base64Url.decode(base64Url.normalize(l['linkBase64Url'] as String));
      expect(_hex(raw), l['linkHex']);
      final link = gv2ParseRosterLink(raw)!;
      expect(link.header.mode, Gv2LinkMode.automatic);
      expect(link.header.adminAccountIds.length, 2);
      final inner = gv2OpenRosterLink(link, linkKey)!;
      expect(inner.linkEpoch, l['linkEpoch']);
      expect(_hex(inner.signerMemberPub), l['signerMemberPublicKeyHex']);
      expect(gv2VerifyRosterLinkSignature(link: link, inner: inner, groupId: groupId), isTrue);
    });
    test('another group cannot open it; an altered header fails the signature', () {
      final raw = _h(l['linkHex'] as String);
      final link = gv2ParseRosterLink(raw)!;
      expect(gv2OpenRosterLink(link, gv2DeriveStateKey(masterKey, groupId)), isNull);
      final altered = Uint8List.fromList(raw)..[21] = 0x01; // mode automatic → approval
      final alteredLink = gv2ParseRosterLink(altered)!;
      final inner = gv2OpenRosterLink(alteredLink, linkKey)!;
      expect(gv2VerifyRosterLinkSignature(link: alteredLink, inner: inner, groupId: groupId), isFalse);
      expect(gv2ParseRosterLink(Uint8List.fromList(raw)..[0] = 0x02), isNull);
      expect(gv2ParseRosterLink(Uint8List.fromList(raw.sublist(0, raw.length - 1))), isNull);
    });
    test('created links round-trip', () {
      final signer = Gv2SigningKey.fromSeed(Uint8List(32)..[0] = 9);
      final header = Gv2RosterLinkHeader(
          linkId: Uint8List(12)..[0] = 1, expiresAtMs: 1797300000000, mode: Gv2LinkMode.approval,
          adminAccountIds: [Uint8List(16)..[0] = 5]);
      final raw = gv2CreateRosterLink(header: header, groupId: groupId, linkKey: linkKey, linkEpoch: 7, signer: signer);
      expect(raw.length, 179);
      final link = gv2ParseRosterLink(raw)!;
      final inner = gv2OpenRosterLink(link, linkKey)!;
      expect(inner.linkEpoch, 7);
      expect(gv2VerifyRosterLinkSignature(link: link, inner: inner, groupId: groupId), isTrue);
    });
  });

  group('avatar blob', () {
    final a = v['avatar'] as Map<String, dynamic>;
    final avatarKey = gv2DeriveAvatarKey(masterKey, groupId);
    test('plaintext, opening and hash', () {
      final avatar = Gv2Avatar(mime: Gv2AvatarMime.png, image: _h(a['imageHex'] as String));
      expect(_hex(gv2EncodeAvatarPlain(avatar)), a['plainHex']);
      final stored = _h(a['storedHex'] as String);
      final opened = gv2OpenAvatar(avatarKey, stored)!;
      expect(opened.mime, Gv2AvatarMime.png);
      expect(_hex(opened.image), a['imageHex']);
      expect(_hex(gv2AvatarHash(groupId, stored)), a['avatarHashHex']);
      expect(_hex(gv2AvatarHash(groupId, stored)), (v['titleRoster'] as Map)['avatarHashHex']);
    });
    test('steps and refusals', () {
      expect(gv2SealAvatar(avatarKey, Gv2Avatar(mime: Gv2AvatarMime.jpeg, image: Uint8List(5000))).length, 16384 + 40);
      expect(() => gv2EncodeAvatarPlain(Gv2Avatar(mime: Gv2AvatarMime.jpeg, image: Uint8List(65536))), throwsArgumentError);
      expect(gv2OpenAvatar(gv2DeriveStateKey(masterKey, groupId), _h(a['storedHex'] as String)), isNull);
      // Too large a step for the image: not the one encoding.
      final plain = Uint8List(16384)..setAll(0, _h(a['plainHex'] as String));
      expect(gv2DecodeAvatarPlain(plain), isNull);
    });
  });
}
