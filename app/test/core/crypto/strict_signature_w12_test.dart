/// @file        strict_signature_w12_test.dart
/// @description W-12: the signed prekey signature and the sealed sender
///              certificate are checked with strict Ed25519 — a signature
///              with a non-reduced scalar (S + L, which TweetNaCl accepts)
///              and a small-order key with its trivial signature are refused,
///              a genuine signature passes.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-11-29
/// @lastUpdated 2026-11-29
///
/// @functions
///  - main(): the cases above
library;

import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:pinenacl/ed25519.dart' as ed;
import 'package:snowchat/core/crypto/prekey_bundle.dart';
import 'package:snowchat/core/crypto/sender_certificate.dart';
import 'package:snowchat/core/crypto/x25519.dart';

import '../group_v2/gv2_session_support.dart';
import 'identity_test_support.dart';

/// [signature] with S replaced by S + L — the same point, a non-reduced
/// scalar. TweetNaCl's verify accepts it.
Uint8List _malleate(Uint8List signature) {
  final l = (BigInt.one << 252) +
      BigInt.parse('27742317777372353535851937790883648493');
  var s = BigInt.zero;
  for (var i = 63; i >= 32; i--) {
    s = (s << 8) | BigInt.from(signature[i]);
  }
  var v = s + l;
  expect(v.bitLength <= 256, isTrue);
  final out = Uint8List.fromList(signature);
  for (var i = 32; i < 64; i++) {
    out[i] = (v & BigInt.from(0xff)).toInt();
    v = v >> 8;
  }
  return out;
}

/// The identity point (a small-order key) and the signature (R = identity,
/// S = 0) that verifies for it under any message in a lax verifier.
final Uint8List _smallOrderKey = Uint8List(32)..[0] = 1;
final Uint8List _trivialSignature = Uint8List(64)..[0] = 1;

bool _laxAccepts(Uint8List key, Uint8List message, Uint8List signature) {
  try {
    return ed.VerifyKey(key)
        .verify(signature: ed.Signature(signature), message: message);
  } catch (_) {
    return false;
  }
}

void main() {
  final signer = ed.SigningKey(seed: Uint8List.fromList(List.filled(32, 7)));
  final signerPub = Uint8List.fromList(signer.verifyKey.asTypedList);

  group('signed prekey', () {
    late Uint8List spk;
    late Uint8List sig;

    PreKeyBundle bundle(Uint8List signature) => PreKeyBundle(
          identityKey: X25519KeyPair.generate().publicKey,
          signedPreKey: spk,
          signedPreKeySignature: signature,
          signedPreKeyId: 1,
          registrationId: 1,
        );

    setUp(() {
      spk = X25519KeyPair.generate().publicKey;
      sig = Uint8List.fromList(signer.sign(spk).signature.asTypedList);
    });

    test('a genuine signature passes', () {
      expect(bundle(sig).verifySignature(signerPub), isTrue);
    });

    test('S + L is refused (TweetNaCl alone accepts it)', () {
      final mal = _malleate(sig);
      expect(_laxAccepts(signerPub, spk, mal), isTrue);
      expect(bundle(mal).verifySignature(signerPub), isFalse);
    });

    test('a small-order key with the trivial signature is refused', () {
      expect(_laxAccepts(_smallOrderKey, spk, _trivialSignature), isTrue);
      expect(bundle(_trivialSignature).verifySignature(_smallOrderKey), isFalse);
    });
  });

  group('sender certificate', () {
    late TestParty sender;

    setUp(() async {
      sender = await TestParty.create(
        seedByte: 2,
        deviceId: '22222222-2222-4222-8222-222222222222',
      );
    });

    SenderCertificate withSignature(SenderCertificate c, Uint8List sig) =>
        SenderCertificate(
          version: c.version,
          senderSnowchatId: c.senderSnowchatId,
          senderDeviceId: c.senderDeviceId,
          senderIdentityKey: c.senderIdentityKey,
          expiryMs: c.expiryMs,
          serverSignature: sig,
        );

    test('a genuine server signature passes', () {
      final cert = gv2TestCertificate(signer, sender);
      expect(() => cert.verify([signerPub]), returnsNormally);
    });

    test('S + L is refused (TweetNaCl alone accepts it)', () {
      final cert = gv2TestCertificate(signer, sender);
      final mal = withSignature(cert, _malleate(cert.serverSignature));
      final signed = Uint8List.sublistView(mal.toBytes(), 0, 113);
      expect(_laxAccepts(signerPub, signed, mal.serverSignature), isTrue);
      expect(() => mal.verify([signerPub]), throwsStateError);
    });

    test('a small-order key with the trivial signature is refused', () {
      final cert = gv2TestCertificate(signer, sender);
      final forged = withSignature(cert, _trivialSignature);
      final signed = Uint8List.sublistView(forged.toBytes(), 0, 113);
      expect(_laxAccepts(_smallOrderKey, signed, _trivialSignature), isTrue);
      expect(() => forged.verify([_smallOrderKey]), throwsStateError);
    });
  });
}
