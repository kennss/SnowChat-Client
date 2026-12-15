/// @file        sealed_recipient_key_bytes_test.dart
/// @description W-20 R5 (design 2026-12-14-w20-identity-key-one-account §3): an envelope opens only for the exact bytes
///              of the recipient key it was sealed to. X25519 takes other spellings of a key as the same key — the top
///              bit set, or the point plus a point of small order (here the order-2 point: u becomes 1/u) — and the
///              DH with them is the same; the seal still fails, because its first layer derives from the recipient
///              key's bytes. The server's one-account rule compares those bytes, so this property is what makes it
///              enough: if a change of the seal ever lost it, this test says so.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-15
/// @lastUpdated 2026-12-15
///
/// @functions
///  - main(): the cases above
///  - _otherSpellings(key): the top-bit spelling and the order-2-added spelling of an X25519 key
library;

import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:pinenacl/ed25519.dart' as ed;
import 'package:snowchat/core/crypto/sealed_sender.dart';
import 'package:snowchat/core/crypto/sender_certificate.dart';

import 'identity_test_support.dart';

final BigInt _p = (BigInt.one << 255) - BigInt.from(19);

BigInt _toU(Uint8List key) {
  var u = BigInt.zero;
  for (var i = 31; i >= 0; i--) {
    u = (u << 8) | BigInt.from(key[i]);
  }
  return u;
}

Uint8List _fromU(BigInt u) {
  final out = Uint8List(32);
  var v = u;
  for (var i = 0; i < 32; i++) {
    out[i] = (v & BigInt.from(0xff)).toInt();
    v >>= 8;
  }
  return out;
}

Map<String, Uint8List> _otherSpellings(Uint8List key) {
  final topBit = Uint8List.fromList(key)..[31] |= 0x80;
  // On the Montgomery curve, P + (0, 0) = (1/u, …): the same key once the clamped scalar (a multiple of 8) acts.
  final plusOrder2 = _fromU(_toU(key).modInverse(_p));
  return {'top bit set': topBit, 'order-2 point added': plusOrder2};
}

void main() {
  final server = ed.SigningKey(seed: Uint8List.fromList(List.filled(32, 0x44)));
  final serverPublic = Uint8List.fromList(server.verifyKey.asTypedList);
  final nowMs = DateTime.utc(2026, 12, 15).millisecondsSinceEpoch;

  SenderCertificate certFor(TestParty p) {
    SenderCertificate make(Uint8List sig) => SenderCertificate(
          version: 1,
          senderSnowchatId: p.snowId,
          senderDeviceId: p.deviceId,
          senderIdentityKey: p.signal.identityPublicKey!,
          expiryMs: nowMs + 86400000,
          serverSignature: sig,
        );
    final unsigned = make(Uint8List(64)).toBytes();
    return make(Uint8List.fromList(server.sign(unsigned.sublist(0, 113)).signature.asTypedList));
  }

  test('an envelope sealed to another spelling of the recipient key does not open', () async {
    final alice = await TestParty.create(seedByte: 1, deviceId: '11111111-1111-4111-8111-111111111111');
    final bob = await TestParty.create(seedByte: 2, deviceId: '22222222-2222-4222-8222-222222222222');
    final sealer = SealedSenderService(trustedServerKeys: [serverPublic], clockMs: () => nowMs);
    final body = Uint8List.fromList(List.generate(48, (i) => i));

    Uint8List sealTo(Uint8List recipientKey) => sealer.seal(
          recipientIdentityPubKey: recipientKey,
          sender: alice.signal.sealingIdentity!,
          drCiphertext: body,
          certificate: certFor(alice),
          messageContext: sealedType1to1,
        );

    // The exact key: Bob opens it.
    final opened = sealer.unseal(
        receiver: bob.signal.sealingIdentity!, sealedEnvelope: sealTo(bob.identityKey), expectedContext: sealedType1to1);
    expect(opened.senderSnowchatId, alice.snowId);
    expect(opened.drCiphertext, body);

    for (final entry in _otherSpellings(bob.identityKey).entries) {
      final variant = entry.value;
      expect(variant, isNot(equals(bob.identityKey)));
      // X25519 takes it as Bob's key …
      expect(alice.signal.sealingIdentity!.dh(variant), equals(alice.signal.sealingIdentity!.dh(bob.identityKey)),
          reason: '${entry.key}: the same key for X25519');
      // … but the seal binds the bytes: Bob cannot open it.
      expect(
        () => sealer.unseal(
            receiver: bob.signal.sealingIdentity!, sealedEnvelope: sealTo(variant), expectedContext: sealedType1to1),
        throwsA(isA<StateError>()),
        reason: '${entry.key}: sealed to these bytes, the envelope must not open for Bob',
      );
    }
  });
}
