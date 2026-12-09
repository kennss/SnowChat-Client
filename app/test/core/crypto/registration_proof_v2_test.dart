/// @file        registration_proof_v2_test.dart
/// @description Registration proof v2 (RegistrationProofV2, design 2026-12-08-enterprise-admin-hidden-communities
///              appendix A.7) against test/fixtures/registration_v2.json, which the server builds: the message
///              bytes and the signature, plus refusals of malformed inputs.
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
import 'package:snowchat/core/crypto/registration_proof.dart';

Uint8List _h(String hex) {
  final out = Uint8List(hex.length ~/ 2);
  for (var i = 0; i < out.length; i++) {
    out[i] = int.parse(hex.substring(i * 2, i * 2 + 2), radix: 16);
  }
  return out;
}

String _hex(Uint8List b) => b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();

void main() {
  final cases = ((jsonDecode(File('test/fixtures/registration_v2.json').readAsStringSync()) as Map)['cases'] as List)
      .cast<Map<String, dynamic>>();

  for (final c in cases) {
    test('golden: kind ${c['enrollKind']} ${jsonEncode(c['nickname'])}', () {
      final msg = RegistrationProofV2.buildMessage(
        snowId: c['snowId'] as String,
        registeredAtMs: c['registeredAtMs'] as int,
        orgId: _h(c['orgIdHex'] as String),
        enrollKind: c['enrollKind'] as int,
        enrollKey: _h(c['enrollKeyHex'] as String),
        nickname: c['nickname'] as String,
      );
      expect(_hex(msg), c['messageHex']);
      expect(verifyEd25519Strict(_h(c['accountPublicKeyHex'] as String), msg, base64Decode(c['sig'] as String)), isTrue);
    });
  }

  test('refusals', () {
    final c = cases.first;
    Uint8List build({int? kind, Uint8List? key, Uint8List? org}) => RegistrationProofV2.buildMessage(
          snowId: c['snowId'] as String,
          registeredAtMs: c['registeredAtMs'] as int,
          orgId: org ?? _h(c['orgIdHex'] as String),
          enrollKind: kind ?? c['enrollKind'] as int,
          enrollKey: key ?? _h(c['enrollKeyHex'] as String),
          nickname: c['nickname'] as String,
        );
    expect(() => build(kind: 3), throwsArgumentError);
    expect(() => build(kind: RegistrationProofV2.enrollDirect), throwsArgumentError); // non-zero key
    expect(() => build(org: Uint8List(31)), throwsArgumentError);
    expect(build(kind: RegistrationProofV2.enrollDirect, key: Uint8List(32)).length, 132 + (c['nickname'] as String).length);
  });
}
