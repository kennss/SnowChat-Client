/// @file        sealed_certified_identity_test.dart
/// @description A-14 (SC-32): a sealed message opens only on a session
///              established with the identity its sender certificate vouches
///              for. A normal message offered with another certified identity
///              is refused and the session's ratchet does not move (the same
///              message still opens with the right identity); a prekey
///              message whose X3DH identity is not the certified one is
///              refused before a session is derived (its one-time prekey is
///              not used up).
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-11-29
/// @lastUpdated 2026-11-29
///
/// @functions
///  - main(): the cases above
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:snowchat/core/crypto/signal_protocol_service.dart';

import 'identity_test_support.dart';

Uint8List _bytes(String text) => Uint8List.fromList(utf8.encode(text));

void main() {
  const epoch = 1000;
  late TestParty alice;
  late TestParty bob;
  late TestParty carol;

  Future<void> connect(TestParty from, TestParty to) =>
      from.signal.createSession(
        recipientId: to.snowId,
        deviceId: to.deviceId,
        preKeyBundle: to.bundle(
          binding: to.bindingFor(epoch: epoch),
          accountPublicKey: to.accountPub,
        ),
      );

  Future<Map<String, dynamic>> send(TestParty from, TestParty to, String t) =>
      from.signal.encryptMessage(
        recipientId: to.snowId,
        deviceId: to.deviceId,
        plaintext: _bytes(t),
      );

  Future<String> open(
    TestParty at,
    TestParty from,
    Map<String, dynamic> message, {
    required Uint8List certified,
  }) async =>
      utf8.decode(await at.signal.decryptMessage(
        senderId: from.snowId,
        deviceId: from.deviceId,
        ciphertext: message['ciphertext'] as Uint8List,
        messageType: message['messageType'] as int,
        certifiedIdentityKey: certified,
        envelopeDeviceId: from.deviceId,
      ));

  setUp(() async {
    alice = await TestParty.create(
      seedByte: 1,
      deviceId: '11111111-1111-4111-8111-111111111111',
    );
    bob = await TestParty.create(
      seedByte: 2,
      deviceId: '22222222-2222-4222-8222-222222222222',
    );
    carol = await TestParty.create(
      seedByte: 3,
      deviceId: '33333333-3333-4333-8333-333333333333',
    );
    for (final p in [alice, bob, carol]) {
      p.signal.setLocalIdentityBinding(p.localBinding(epoch: epoch));
    }
    await connect(alice, bob);
  });

  test('a prekey message whose X3DH identity is not the certified one is '
      'refused, and nothing is used up', () async {
    final first = await send(alice, bob, 'first');
    expect(first['messageType'], 2);
    await expectLater(
      open(bob, alice, first, certified: carol.signal.identityPublicKey!),
      throwsA(isA<SignalProtocolException>()),
    );
    expect(await bob.signal.hasSession(alice.snowId, alice.deviceId), isFalse);
    expect(
      await open(bob, alice, first, certified: alice.signal.identityPublicKey!),
      'first',
    );
  });

  test('a normal message offered with another certified identity is refused; '
      'the ratchet does not move', () async {
    final aliceIk = alice.signal.identityPublicKey!;
    expect(await open(bob, alice, await send(alice, bob, 'first'), certified: aliceIk),
        'first');
    expect(await open(alice, bob, await send(bob, alice, 'reply'),
            certified: bob.signal.identityPublicKey!),
        'reply');

    final normal = await send(alice, bob, 'second');
    expect(normal['messageType'], 1);
    await expectLater(
      open(bob, alice, normal, certified: carol.signal.identityPublicKey!),
      throwsA(isA<SignalProtocolException>()),
    );
    expect(await open(bob, alice, normal, certified: aliceIk), 'second');
    expect(await open(bob, alice, await send(alice, bob, 'third'), certified: aliceIk),
        'third');
  });
}
