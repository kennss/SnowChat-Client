/// @file        registration_proof_test.dart
/// @description Registration proof v1 (registration_proof.dart, SC-46 §3.3-2) against the golden vectors shared with
///              the server (test/fixtures/registration_v1.json): the message bytes and the signature, made by
///              IdentityManager.signRegistration from the vector's seed.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-01
/// @lastUpdated 2026-12-01
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:snowchat/core/crypto/identity_binding.dart' show bytesToHexLower;
import 'package:snowchat/core/crypto/identity_manager.dart';
import 'package:snowchat/core/crypto/registration_proof.dart';

import 'identity_test_support.dart';

void main() {
  final vectors = jsonDecode(File('test/fixtures/registration_v1.json').readAsStringSync()) as Map<String, dynamic>;
  final cases = (vectors['cases'] as List).cast<Map<String, dynamic>>();

  for (final c in cases) {
    test('golden ${jsonEncode(c['nickname'])}', () async {
      final msg = RegistrationProofV1.buildMessage(
        snowId: c['snowId'] as String,
        registeredAtMs: c['registeredAtMs'] as int,
        nickname: c['nickname'] as String,
      );
      expect(bytesToHexLower(msg), c['messageHex']);

      final storage = InMemorySecureStorage();
      storage.data['identity_private_key'] = c['seedHex'] as String;
      storage.data['identity_public_key'] = c['accountPublicKeyHex'] as String;
      storage.data['snow_chat_id'] = c['snowId'] as String;
      final proof = await IdentityManager(storage).signRegistration(
        registeredAtMs: c['registeredAtMs'] as int,
        nickname: c['nickname'] as String,
      );
      expect(proof.toWireJson(), {'registeredAtMs': c['registeredAtMs'], 'sig': c['sig']});
    });
  }

  test('a lone surrogate is refused', () {
    expect(
      () => RegistrationProofV1.buildMessage(
          snowId: cases.first['snowId'] as String, registeredAtMs: 1, nickname: String.fromCharCode(0xD800)),
      throwsArgumentError,
    );
  });
}
