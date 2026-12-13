/// @file        malformed_message_test.dart
/// @description A1 of R-06 over the real Signal layer: a Double Ratchet or prekey message that does not parse is a
///              MalformedMessageException — never a TypeError, RangeError or FormatException: not a JSON object, a
///              field missing or of the wrong type, signed or odd-length hex, a key of the wrong length, a ciphertext
///              shorter than nonce + tag, a counter outside 0..2^32-1, a prekey id that is not an integer, an X3DH
///              key X3DH refuses, a malformed prekey header given to resolveSealedMessageType. A well-formed prekey
///              message that a new session cannot open is a SignalProtocolException with code PREKEY_NOT_DECRYPTED.
///              Nothing moves: the session opens the next real message.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-10
/// @lastUpdated 2026-12-10 (created for R-06)
///
/// @functions
///  - main(): the cases above
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:snowchat/core/crypto/signal_protocol_service.dart';

import 'identity_test_support.dart';

const _devA = 'aaaaaaaa-1111-4111-8111-111111111111';
const _devB = 'bbbbbbbb-2222-4222-8222-222222222222';

final _isMalformed = throwsA(isA<MalformedMessageException>());

Uint8List _bytes(String s) => Uint8List.fromList(utf8.encode(s));

void main() {
  late TestParty alice;
  late TestParty bob;

  setUp(() async {
    SignalProtocolService.clock = DateTime.now;
    alice = await TestParty.create(seedByte: 1, deviceId: _devA);
    bob = await TestParty.create(seedByte: 2, deviceId: _devB);
    alice.signal.setLocalIdentityBinding(alice.localBinding(epoch: 1000));
    await alice.signal.createSession(
      recipientId: bob.snowId,
      deviceId: _devB,
      preKeyBundle: bob.bundle(binding: bob.bindingFor(epoch: 1000), accountPublicKey: bob.accountPub),
    );
  });

  Future<Uint8List> open(Uint8List ciphertext, int type) => bob.signal.decryptMessage(
        senderId: alice.snowId,
        deviceId: _devA,
        ciphertext: ciphertext,
        messageType: type,
        certifiedIdentityKey: alice.signal.identityPublicKey!,
        envelopeDeviceId: _devA,
      );

  Future<Map<String, dynamic>> send(String text) =>
      alice.signal.encryptMessage(recipientId: bob.snowId, deviceId: _devB, plaintext: _bytes(text));

  /// The wire JSON of a message, changed by [change].
  Uint8List rewrite(Map<String, dynamic> m, void Function(Map<String, dynamic>) change) {
    final wire = jsonDecode(utf8.decode(m['ciphertext'] as Uint8List)) as Map<String, dynamic>;
    change(wire);
    return _bytes(jsonEncode(wire));
  }

  /// A real conversation: Bob has the session and both sides sent once, so later messages are type 1.
  Future<void> handshake() async {
    final first = await send('first');
    expect(utf8.decode(await open(first['ciphertext'] as Uint8List, 2)), 'first');
    final reply = await bob.signal.encryptMessage(recipientId: alice.snowId, deviceId: _devA, plaintext: _bytes('r'));
    await alice.signal.decryptMessage(
      senderId: bob.snowId,
      deviceId: _devB,
      ciphertext: reply['ciphertext'] as Uint8List,
      messageType: reply['messageType'] as int,
      certifiedIdentityKey: bob.signal.identityPublicKey!,
      envelopeDeviceId: _devB,
    );
  }

  group('a normal message that does not parse', () {
    test('not JSON, not an object, not UTF-8', () async {
      await expectLater(open(_bytes('{'), 1), _isMalformed);
      await expectLater(open(_bytes('[1, 2]'), 1), _isMalformed);
      await expectLater(open(Uint8List.fromList([0xff, 0xfe]), 1), _isMalformed);
    });

    test('a field missing or of the wrong type', () async {
      await handshake();
      final m = await send('x');
      await expectLater(open(rewrite(m, (w) => w.remove('ciphertext')), 1), _isMalformed);
      await expectLater(open(rewrite(m, (w) => w['ciphertext'] = 5), 1), _isMalformed);
      await expectLater(open(rewrite(m, (w) => w['messageNumber'] = '1'), 1), _isMalformed);
      await expectLater(open(rewrite(m, (w) => w['previousChainLength'] = null), 1), _isMalformed);
    });

    test('signed, odd-length or non-hex hex', () async {
      await handshake();
      final m = await send('x');
      await expectLater(
          open(rewrite(m, (w) => w['ratchetPublicKey'] = '-1${(w['ratchetPublicKey'] as String).substring(2)}'), 1),
          _isMalformed);
      await expectLater(open(rewrite(m, (w) => w['ciphertext'] = '${w['ciphertext']}0'), 1), _isMalformed);
      await expectLater(open(rewrite(m, (w) => w['ciphertext'] = 'zz${(w['ciphertext'] as String).substring(2)}'), 1),
          _isMalformed);
    });

    test('a key of the wrong length, a ciphertext shorter than nonce + tag, a counter out of range', () async {
      await handshake();
      final m = await send('x');
      await expectLater(open(rewrite(m, (w) => w['ratchetPublicKey'] = '00' * 31), 1), _isMalformed);
      await expectLater(open(rewrite(m, (w) => w['ciphertext'] = '00' * 39), 1), _isMalformed);
      await expectLater(open(rewrite(m, (w) => w['messageNumber'] = -1), 1), _isMalformed);
      await expectLater(open(rewrite(m, (w) => w['previousChainLength'] = 0x100000000), 1), _isMalformed);
    });

    test('nothing moved: the real message still opens', () async {
      await handshake();
      final m = await send('real');
      await expectLater(open(rewrite(m, (w) => w['messageNumber'] = -1), 1), _isMalformed);
      expect(utf8.decode(await open(m['ciphertext'] as Uint8List, 1)), 'real');
    });
  });

  group('a prekey message that does not parse', () {
    test('a key of the wrong length, a prekey id that is not an integer', () async {
      final first = await send('first');
      await expectLater(open(rewrite(first, (w) => w['identityKey'] = '00' * 31), 2), _isMalformed);
      await expectLater(open(rewrite(first, (w) => w['ephemeralKey'] = 7), 2), _isMalformed);
      await expectLater(open(rewrite(first, (w) => w['signedPreKeyId'] = '1'), 2), _isMalformed);
      await expectLater(open(rewrite(first, (w) => w['oneTimePreKeyId'] = 1.5), 2), _isMalformed);
      expect(utf8.decode(await open(first['ciphertext'] as Uint8List, 2)), 'first', reason: 'nothing was spent');
    });

    test('an X3DH key X3DH refuses (a small-order ephemeral key)', () async {
      final first = await send('first');
      await expectLater(open(rewrite(first, (w) => w['ephemeralKey'] = '00' * 32), 2), _isMalformed);
      expect(utf8.decode(await open(first['ciphertext'] as Uint8List, 2)), 'first');
    });

    test('resolveSealedMessageType: a prekey header whose identity key is not a 32-byte hex key', () async {
      final first = await send('first');
      final ik = alice.signal.identityPublicKey!;
      expect(
        () => bob.signal.resolveSealedMessageType(
            rewrite(first, (w) => w['identityKey'] = '-1${(w['identityKey'] as String).substring(2)}'), ik),
        throwsA(isA<MalformedMessageException>()),
      );
      expect(bob.signal.resolveSealedMessageType(first['ciphertext'] as Uint8List, ik), 2);
    });
  });

  test('a well-formed prekey message a new session cannot open: PREKEY_NOT_DECRYPTED, nothing kept', () async {
    final first = await send('first');
    final tampered = rewrite(first, (w) {
      final hex = w['ciphertext'] as String;
      w['ciphertext'] = hex.substring(0, hex.length - 1) +
          (int.parse(hex.substring(hex.length - 1), radix: 16) ^ 1).toRadixString(16);
    });
    await expectLater(
      open(tampered, 2),
      throwsA(isA<SignalProtocolException>()
          .having((e) => e, 'type', isNot(isA<MalformedMessageException>()))
          .having((e) => e.code, 'code', 'PREKEY_NOT_DECRYPTED')),
    );
    expect(utf8.decode(await open(first['ciphertext'] as Uint8List, 2)), 'first');
  });
}
