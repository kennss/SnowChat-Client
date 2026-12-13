/// @file        sealed_sender_v3_test.dart
/// @description Sealed Sender v3 at the envelope level (design 2026-12-09-sealed-sender-v2-design §11): the golden
///              vectors of test/fixtures/sealed_sender_v3.json, made again here by an independent construction
///              (HKDF from package:crypto, SecretBox from pinenacl) and by sealWith; a round trip in each context;
///              the two forgeries the static layer stops; one rejection for everything; the certificate's expiry
///              judged at the envelope's time; the version byte apart from the group envelope's.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-09
/// @lastUpdated 2026-12-10 (R-06: F-20 — the receive time clamped to [envelope time - skew, now]; A2 — an in-memory
///              record lasts to the last millisecond unseal accepts). Earlier 2026-12-10 (design §15: windows per
///              context, timestamp range, expiry at the server's receive time, per-sender in-memory records).
///              Earlier 2026-12-09
///
/// @functions
///  - _Vector: the fixed inputs of a golden vector and the independent construction of its envelope
///  - _hkdf(): RFC 5869 HKDF-SHA256 over package:crypto (not the app's hkdf.dart)
///  - _certificate(): a sender certificate for an identity key, signed by a test server key
///  - main(): the cases above
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as hash;
import 'package:flutter_test/flutter_test.dart';
import 'package:pinenacl/ed25519.dart' as ed;
import 'package:pinenacl/x25519.dart' as nacl;
import 'package:snowchat/core/crypto/sealed_sender.dart';
import 'package:snowchat/core/crypto/sender_certificate.dart';
import 'package:snowchat/core/crypto/x25519.dart';
import 'package:snowchat/core/group_v2/gv2_envelope.dart' show gv2IsGroupEnvelope;

import 'identity_test_support.dart';

String _hex(List<int> b) => b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();

Uint8List _unhex(String s) =>
    Uint8List.fromList([for (var i = 0; i < s.length; i += 2) int.parse(s.substring(i, i + 2), radix: 16)]);

X25519KeyPair _pair(int fill) {
  final priv = Uint8List.fromList(List.filled(32, fill));
  return X25519KeyPair(
    privateKey: priv,
    publicKey: Uint8List.fromList(nacl.PrivateKey(Uint8List.fromList(priv)).publicKey.toList()),
  );
}

Uint8List _hkdf(Uint8List ikm, Uint8List salt, String info, int length) {
  final prk = hash.Hmac(hash.sha256, salt).convert(ikm).bytes;
  final out = <int>[];
  var previous = <int>[];
  for (var i = 1; out.length < length; i++) {
    previous = hash.Hmac(hash.sha256, prk).convert([...previous, ...utf8.encode(info), i]).bytes;
    out.addAll(previous);
  }
  return Uint8List.fromList(out.sublist(0, length));
}

Uint8List _box(Uint8List key, Uint8List nonce, Uint8List plaintext) =>
    Uint8List.fromList(nacl.SecretBox(key).encrypt(plaintext, nonce: nonce).cipherText.toList());

Uint8List _u64(int v) => Uint8List(8)..buffer.asByteData().setUint64(0, v);
Uint8List _u32(int v) => Uint8List(4)..buffer.asByteData().setUint32(0, v);

SenderCertificate _certificate(
  ed.SigningKey server, {
  required Uint8List identityKey,
  required int expiryMs,
  String snowId = 'snow55555555555555555555555555555555',
  String deviceId = '55555555-5555-4555-8555-555555555555',
}) {
  SenderCertificate make(Uint8List sig) => SenderCertificate(
        version: 1,
        senderSnowchatId: snowId,
        senderDeviceId: deviceId,
        senderIdentityKey: identityKey,
        expiryMs: expiryMs,
        serverSignature: sig,
      );
  final unsigned = make(Uint8List(64)).toBytes();
  return make(Uint8List.fromList(server.sign(unsigned.sublist(0, 113)).signature.asTypedList));
}

/// The fixed inputs of a golden vector.
class _Vector {
  final int context;
  final X25519KeyPair ephemeral = _pair(0x11);
  final X25519KeyPair sender = _pair(0x22);
  final X25519KeyPair recipient = _pair(0x33);
  final ed.SigningKey server = ed.SigningKey(seed: Uint8List.fromList(List.filled(32, 0x44)));
  final int expiryMs = 1799999999000;
  final int timestampMs = 1799990000000;
  final Uint8List dr = Uint8List.fromList(utf8.encode('SnowChat sealed sender v3 golden vector'));

  _Vector(this.context);

  late final SenderCertificate certificate =
      _certificate(server, identityKey: sender.publicKey, expiryMs: expiryMs);
  Uint8List get serverPublic => Uint8List.fromList(server.verifyKey.asTypedList);
  late final Uint8List padding = Uint8List.fromList(
      List.generate(SealedSenderService.paddingLengthFor(dr.length), (i) => i & 0xff));

  /// The envelope by the design's construction, with what it went through.
  Map<String, Uint8List> build({Uint8List? staticPublic, X25519KeyPair? staticPair, SenderCertificate? cert}) {
    final sPub = staticPublic ?? sender.publicKey;
    final sPair = staticPair ?? sender;
    final okmE = _hkdf(x25519Dh(ephemeral.privateKey, recipient.publicKey),
        Uint8List.fromList([...recipient.publicKey, ...ephemeral.publicKey]), 'SnowChat_SealedSender_v3_ephemeral', 88);
    final cStatic = _box(okmE.sublist(32, 64), okmE.sublist(64, 88), sPub);
    final okmS = _hkdf(x25519Dh(sPair.privateKey, recipient.publicKey),
        Uint8List.fromList([...okmE.sublist(0, 32), ...cStatic]), 'SnowChat_SealedSender_v3_static', 56);
    final inner = Uint8List.fromList([
      context,
      ...(cert ?? certificate).toBytes(),
      ..._u64(timestampMs),
      ..._u32(dr.length),
      ...dr,
      ...padding,
    ]);
    final cContent = _box(okmS.sublist(0, 32), okmS.sublist(32, 56), inner);
    return {
      'okm_e': okmE,
      'c_static': cStatic,
      'okm_s': okmS,
      'inner': inner,
      'envelope': Uint8List.fromList([0x03, ...ephemeral.publicKey, ...cStatic, ...cContent]),
    };
  }

  Uint8List sealWith(SealedSenderService service) => service.sealWith(
        recipientIdentityPubKey: recipient.publicKey,
        sender: TestSealingIdentity(sender),
        drCiphertext: dr,
        certificate: certificate,
        messageContext: context,
        ephemeral: ephemeral,
        timestampMs: timestampMs,
        padding: padding,
      );

  SealedSenderService service({int? nowMs}) =>
      SealedSenderService(trustedServerKeys: [serverPublic], clockMs: () => nowMs ?? timestampMs);
}

Matcher get _rejected =>
    throwsA(isA<StateError>().having((e) => e.message, 'message', 'Sealed message rejected'));

void main() {
  final fixture = jsonDecode(File('test/fixtures/sealed_sender_v3.json').readAsStringSync()) as Map<String, dynamic>;

  group('golden vectors', () {
    for (final entry in (fixture['vectors'] as List).cast<Map<String, dynamic>>()) {
      final context = entry['context'] as int;
      test('context $context: the fixture, the independent construction and sealWith agree', () {
        final v = _Vector(context);
        expect(_hex(v.ephemeral.publicKey), entry['e_pub']);
        expect(_hex(v.sender.publicKey), entry['ik_s_pub']);
        expect(_hex(v.recipient.publicKey), entry['ik_r_pub']);
        expect(_hex(v.certificate.toBytes()), entry['certificate']);
        final built = v.build();
        for (final k in ['okm_e', 'c_static', 'okm_s', 'inner', 'envelope']) {
          expect(_hex(built[k]!), entry[k], reason: k);
        }
        expect(_hex(v.sealWith(v.service())), entry['envelope']);

        final opened = v.service().unseal(
              receiver: TestSealingIdentity(v.recipient),
              sealedEnvelope: _unhex(entry['envelope'] as String),
              expectedContext: context,
            );
        expect(opened.senderSnowchatId, v.certificate.senderSnowchatId);
        expect(opened.senderDeviceId, v.certificate.senderDeviceId);
        expect(opened.senderIdentityKey, v.sender.publicKey);
        expect(opened.timestampMs, v.timestampMs);
        expect(opened.drCiphertext, v.dr);
        expect(opened.messageContext, context);
      });
    }
  });

  group('contexts', () {
    const contexts = [sealedType1to1, sealedTypeGroup, sealedTypeCall];
    for (final sealedAs in contexts) {
      for (final openedAs in contexts) {
        test('sealed as $sealedAs, opened as $openedAs', () {
          final v = _Vector(sealedAs);
          final envelope = v.sealWith(v.service());
          final open = () => v.service().unseal(
                receiver: TestSealingIdentity(v.recipient),
                sealedEnvelope: envelope,
                expectedContext: openedAs,
              );
          if (sealedAs == openedAs) {
            expect(open().drCiphertext, v.dr);
          } else {
            expect(open, _rejected);
          }
        });
      }
    }

    test('seal draws a new ephemeral key and padding each time; both open', () {
      final v = _Vector(sealedType1to1);
      final service = v.service();
      Uint8List seal() => service.seal(
            recipientIdentityPubKey: v.recipient.publicKey,
            sender: TestSealingIdentity(v.sender),
            drCiphertext: v.dr,
            certificate: v.certificate,
            messageContext: sealedType1to1,
          );
      final a = seal();
      final b = seal();
      expect(a, isNot(b));
      expect(a.length, b.length);
      for (final e in [a, b]) {
        expect(
          service.unseal(receiver: TestSealingIdentity(v.recipient), sealedEnvelope: e, expectedContext: sealedType1to1)
              .drCiphertext,
          v.dr,
        );
      }
    });
  });

  group('forgery', () {
    test("S's certificate over M's static key: the static layer proves M, not S — rejected", () {
      final v = _Vector(sealedType1to1);
      final mallory = _pair(0x66);
      final forged = v.build(staticPublic: mallory.publicKey, staticPair: mallory)['envelope']!;
      expect(
        () => v.service().unseal(
              receiver: TestSealingIdentity(v.recipient),
              sealedEnvelope: forged,
              expectedContext: sealedType1to1,
            ),
        _rejected,
      );
    });

    test("S's certificate and S's public key in C_static, but the second layer keyed by M — rejected", () {
      final v = _Vector(sealedType1to1);
      final forged = v.build(staticPair: _pair(0x66))['envelope']!;
      expect(
        () => v.service().unseal(
              receiver: TestSealingIdentity(v.recipient),
              sealedEnvelope: forged,
              expectedContext: sealedType1to1,
            ),
        _rejected,
      );
    });

    test('the honest construction over the same parts opens (the two above fail for the forgery alone)', () {
      final v = _Vector(sealedType1to1);
      expect(
        v.service().unseal(
              receiver: TestSealingIdentity(v.recipient),
              sealedEnvelope: v.build()['envelope']!,
              expectedContext: sealedType1to1,
            ).senderIdentityKey,
        v.sender.publicKey,
      );
    });

    test("seal refuses a sealing identity that is not the certificate's", () {
      final v = _Vector(sealedType1to1);
      expect(
        () => v.service().seal(
              recipientIdentityPubKey: v.recipient.publicKey,
              sender: TestSealingIdentity(_pair(0x66)),
              drCiphertext: v.dr,
              certificate: v.certificate,
              messageContext: sealedType1to1,
            ),
        throwsStateError,
      );
    });
  });

  group('one rejection for everything', () {
    late _Vector v;
    late Uint8List envelope;
    setUp(() {
      v = _Vector(sealedType1to1);
      envelope = v.sealWith(v.service());
    });
    // As a queued row: the server took the envelope in when it was sealed (its certificate valid then).
    UnsealedMessage open(Uint8List e, {SealedSenderService? by, X25519KeyPair? as}) =>
        (by ?? v.service()).unseal(
          receiver: TestSealingIdentity(as ?? v.recipient),
          sealedEnvelope: e,
          expectedContext: sealedType1to1,
          receivedAtMs: v.timestampMs,
        );

    test('every flipped bit', () {
      for (var i = 0; i < envelope.length; i++) {
        for (final bit in [0x01, 0x80]) {
          expect(() => open(Uint8List.fromList(envelope)..[i] ^= bit), _rejected, reason: 'byte $i bit $bit');
        }
      }
    });

    test('a v1 envelope, a group envelope byte, cut short, empty', () {
      expect(() => open(Uint8List.fromList(envelope)..[0] = 0x01), _rejected);
      expect(() => open(Uint8List.fromList(envelope)..[0] = 0x02), _rejected);
      expect(() => open(envelope.sublist(0, 81)), _rejected);
      expect(() => open(Uint8List(0)), _rejected);
    });

    test('for another recipient', () {
      expect(() => open(envelope, as: _pair(0x77)), _rejected);
    });

    test('a small-order ephemeral key (all zero) is refused, not computed with', () {
      final zero = Uint8List.fromList(envelope)..fillRange(1, 33, 0);
      expect(() => open(zero), _rejected);
    });

    test('the 1:1 window is 7-day retention + 1 day of skew, either way (design §15.1)', () {
      const w = sealedEnvelopeWindowMs;
      expect(w, 8 * 86400 * 1000);
      expect(() => open(envelope, by: v.service(nowMs: v.timestampMs + w + 1)), _rejected);
      expect(() => open(envelope, by: v.service(nowMs: v.timestampMs - w - 1)), _rejected);
      expect(open(envelope, by: v.service(nowMs: v.timestampMs + w)).drCiphertext, v.dr);
      // A message the server kept for its whole retention still opens.
      expect(open(envelope, by: v.service(nowMs: v.timestampMs + 7 * 86400 * 1000)).drCiphertext, v.dr);
    });

    test('a call signal older than 5 minutes is refused (design §15.1, §15.5)', () {
      final c = _Vector(sealedTypeCall);
      final callEnvelope = c.sealWith(c.service());
      UnsealedMessage openCall(int nowMs) => c.service(nowMs: nowMs).unseal(
            receiver: TestSealingIdentity(c.recipient),
            sealedEnvelope: callEnvelope,
            expectedContext: sealedTypeCall,
          );
      expect(openCall(c.timestampMs + sealedCallWindowMs).drCiphertext, c.dr);
      expect(() => openCall(c.timestampMs + sealedCallWindowMs + 1), _rejected);
    });

    test('a timestamp outside (0, 2^53) is refused — no overflow of the window arithmetic (design §15.1)', () {
      for (final ts in [0, -1, 9007199254740992, -9223372036854775808]) {
        final odd = SealedSenderService(trustedServerKeys: [v.serverPublic], clockMs: () => ts).sealWith(
          recipientIdentityPubKey: v.recipient.publicKey,
          sender: TestSealingIdentity(v.sender),
          drCiphertext: v.dr,
          certificate: v.certificate,
          messageContext: sealedType1to1,
          ephemeral: X25519KeyPair.generate(),
          timestampMs: ts,
          padding: v.padding,
        );
        final atTs = SealedSenderService(trustedServerKeys: [v.serverPublic], clockMs: () => ts);
        expect(() => open(odd, by: atTs), _rejected, reason: '$ts');
      }
    });

    test('a certificate signed by a key this build does not trust', () {
      final other = SealedSenderService(
        trustedServerKeys: [Uint8List.fromList(ed.SigningKey(seed: Uint8List(32)).verifyKey.asTypedList)],
        clockMs: () => v.timestampMs,
      );
      expect(() => open(envelope, by: other), _rejected);
    });
  });

  group("the certificate's expiry is judged when the server took the envelope in (design §15.2)", () {
    UnsealedMessage openAt(_Vector v, int sealedAtMs, int nowMs, SenderCertificate cert, {int? receivedAtMs}) {
      final envelope = SealedSenderService(trustedServerKeys: [v.serverPublic], clockMs: () => sealedAtMs).sealWith(
        recipientIdentityPubKey: v.recipient.publicKey,
        sender: TestSealingIdentity(v.sender),
        drCiphertext: v.dr,
        certificate: cert,
        messageContext: sealedType1to1,
        ephemeral: X25519KeyPair.generate(),
        timestampMs: sealedAtMs,
        padding: v.padding,
      );
      return v.service(nowMs: nowMs).unseal(
            receiver: TestSealingIdentity(v.recipient),
            sealedEnvelope: envelope,
            expectedContext: sealedType1to1,
            receivedAtMs: receivedAtMs,
          );
    }

    test('queued before the expiry, delivered days after it: the sender\'s', () {
      final v = _Vector(sealedType1to1);
      const hour = 3600 * 1000;
      final cert = _certificate(v.server, identityKey: v.sender.publicKey, expiryMs: v.expiryMs);
      expect(
        openAt(v, v.expiryMs - hour, v.expiryMs + 3 * 24 * hour, cert, receivedAtMs: v.expiryMs - hour).drCiphertext,
        v.dr,
      );
    });

    test('dated back to before the expiry but taken in after it: rejected', () {
      final v = _Vector(sealedType1to1);
      const hour = 3600 * 1000;
      final cert = _certificate(v.server, identityKey: v.sender.publicKey, expiryMs: v.expiryMs);
      expect(() => openAt(v, v.expiryMs - hour, v.expiryMs + hour, cert, receivedAtMs: v.expiryMs + hour), _rejected);
    });

    test('a live delivery (no server time) is judged now', () {
      final v = _Vector(sealedType1to1);
      const hour = 3600 * 1000;
      final cert = _certificate(v.server, identityKey: v.sender.publicKey, expiryMs: v.expiryMs);
      expect(openAt(v, v.expiryMs - 2 * hour, v.expiryMs - hour, cert).drCiphertext, v.dr);
      expect(() => openAt(v, v.expiryMs - hour, v.expiryMs + hour, cert), _rejected);
    });

    test('F-20: a receive time long before the envelope buys at most the skew', () {
      final v = _Vector(sealedType1to1);
      const hour = 3600 * 1000;
      final cert = _certificate(v.server, identityKey: v.sender.publicKey, expiryMs: v.expiryMs);
      // Sealed two days after the certificate expired; the row claims it was taken in a day before the expiry.
      expect(
          () => openAt(v, v.expiryMs + 48 * hour, v.expiryMs + 49 * hour, cert, receivedAtMs: v.expiryMs - 24 * hour),
          _rejected);
      // Within the skew of the envelope's own time: still the sender's (a queued message, the clocks a little apart).
      expect(
        openAt(v, v.expiryMs + hour, v.expiryMs + 2 * hour, cert, receivedAtMs: v.expiryMs - hour).drCiphertext,
        v.dr,
      );
    });

    test("F-20: a group row's day 0 (a rewritten day) does not reopen a long-expired certificate", () {
      final v = _Vector(sealedTypeGroup);
      const day = 86400 * 1000;
      final cert = _certificate(v.server, identityKey: v.sender.publicKey, expiryMs: v.expiryMs);
      final envelope = SealedSenderService(trustedServerKeys: [v.serverPublic], clockMs: () => v.expiryMs + 3 * day)
          .sealWith(
        recipientIdentityPubKey: v.recipient.publicKey,
        sender: TestSealingIdentity(v.sender),
        drCiphertext: v.dr,
        certificate: cert,
        messageContext: sealedTypeGroup,
        ephemeral: X25519KeyPair.generate(),
        timestampMs: v.expiryMs + 3 * day,
        padding: v.padding,
      );
      expect(
        () => v.service(nowMs: v.expiryMs + 3 * day).unseal(
              receiver: TestSealingIdentity(v.recipient),
              sealedEnvelope: envelope,
              expectedContext: sealedTypeGroup,
              receivedAtMs: 0,
            ),
        _rejected,
      );
    });

    test('F-20: a receive time in the future is judged now', () {
      final v = _Vector(sealedType1to1);
      const hour = 3600 * 1000;
      final cert = _certificate(v.server, identityKey: v.sender.publicKey, expiryMs: v.expiryMs);
      expect(
        openAt(v, v.expiryMs - 2 * hour, v.expiryMs - hour, cert, receivedAtMs: v.expiryMs + 100 * 24 * hour)
            .drCiphertext,
        v.dr,
      );
    });
  });

  group('the version byte', () {
    test('is 0x03 — neither v1 nor the group envelope', () {
      final v = _Vector(sealedTypeGroup);
      final envelope = v.sealWith(v.service());
      expect(envelope[0], sealedSenderVersion);
      expect(sealedSenderVersion, 0x03);
      expect(gv2IsGroupEnvelope(envelope), isFalse);
      expect(SealedSenderService.ephemeralKeyOf(envelope), v.ephemeral.publicKey);
      expect(SealedSenderService.ephemeralKeyOf(Uint8List.fromList(envelope)..[0] = 0x01), isNull);
    });
  });

  group('consumed in this process', () {
    test('isConsumed after markConsumed, until the window of the envelope closes', () {
      final v = _Vector(sealedTypeCall);
      var now = v.timestampMs;
      final service = SealedSenderService(trustedServerKeys: [v.serverPublic], clockMs: () => now);
      final envelope = v.sealWith(service);
      final opened = service.unseal(
          receiver: TestSealingIdentity(v.recipient), sealedEnvelope: envelope, expectedContext: sealedTypeCall);
      expect(service.isConsumed(envelope), isFalse);
      service.markConsumed(opened);
      expect(service.isConsumed(envelope), isTrue);
      now = v.timestampMs + sealedCallWindowMs + 1;
      expect(service.isConsumed(envelope), isFalse);
    });

    test('A2: the record lasts to the last millisecond unseal accepts the envelope', () {
      final v = _Vector(sealedTypeCall);
      var now = v.timestampMs;
      final service = SealedSenderService(trustedServerKeys: [v.serverPublic], clockMs: () => now);
      final envelope = v.sealWith(service);
      service.markConsumed(service.unseal(
          receiver: TestSealingIdentity(v.recipient), sealedEnvelope: envelope, expectedContext: sealedTypeCall));
      now = v.timestampMs + sealedCallWindowMs;
      expect(
          service
              .unseal(receiver: TestSealingIdentity(v.recipient), sealedEnvelope: envelope, expectedContext: sealedTypeCall)
              .drCiphertext,
          v.dr,
          reason: 'unseal still accepts the envelope at timestamp + window');
      expect(service.isConsumed(envelope), isTrue, reason: 'so the record must still be there');
    });

    test("one sender's flood pushes out only its own records (design §15.5)", () {
      final v = _Vector(sealedTypeCall);
      final service = v.service();
      final honest = v.sealWith(service);
      service.markConsumed(service.unseal(
          receiver: TestSealingIdentity(v.recipient), sealedEnvelope: honest, expectedContext: sealedTypeCall));
      final floodCert = _certificate(v.server,
          identityKey: _pair(0x66).publicKey, expiryMs: v.expiryMs, snowId: 'snow66666666666666666666666666666666');
      for (var i = 0; i < 600; i++) {
        final e = service.sealWith(
          recipientIdentityPubKey: v.recipient.publicKey,
          sender: TestSealingIdentity(_pair(0x66)),
          drCiphertext: v.dr,
          certificate: floodCert,
          messageContext: sealedTypeCall,
          ephemeral: X25519KeyPair.generate(),
          timestampMs: v.timestampMs,
          padding: v.padding,
        );
        service.markConsumed(service.unseal(
            receiver: TestSealingIdentity(v.recipient), sealedEnvelope: e, expectedContext: sealedTypeCall));
      }
      expect(service.isConsumed(honest), isTrue);
    });
  });
}
