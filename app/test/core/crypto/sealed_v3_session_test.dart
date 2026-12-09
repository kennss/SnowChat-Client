/// @file        sealed_v3_session_test.dart
/// @description The session layer under Sealed Sender v3 (design 2026-12-09-sealed-sender-v2-design §7.2, §8, §11),
///              over the real SignalProtocolService: a copy of a message already opened is a
///              DuplicateMessageException out of decryptMessage — the trial loops do not swallow it — and moves
///              nothing; out-of-order messages still open, each once; a message of a chain before the last
///              ratchet turn is a copy too; a prekey message that does not decrypt leaves the one-time prekey; two
///              first messages of one base key opened at once make one session.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-09
/// @lastUpdated 2026-12-10 (the opened journal; skipped keys pushed out by the limit — design §15.3, §15.4).
///              Earlier 2026-12-09
///
/// @functions
///  - main(): the cases above
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:snowchat/core/crypto/double_ratchet.dart' show DuplicateMessageException;
import 'package:snowchat/core/crypto/signal_protocol_service.dart';

import 'identity_test_support.dart';

Uint8List _bytes(String text) => Uint8List.fromList(utf8.encode(text));

void main() {
  const epoch = 1000;
  late TestParty alice;
  late TestParty bob;

  Future<Map<String, dynamic>> send(TestParty from, TestParty to, String t) =>
      from.signal.encryptMessage(recipientId: to.snowId, deviceId: to.deviceId, plaintext: _bytes(t));

  Future<String> open(TestParty at, TestParty from, Map<String, dynamic> message) async => utf8.decode(
        await at.signal.decryptMessage(
          senderId: from.snowId,
          deviceId: from.deviceId,
          ciphertext: message['ciphertext'] as Uint8List,
          messageType: message['messageType'] as int,
          certifiedIdentityKey: from.signal.identityPublicKey!,
          envelopeDeviceId: from.deviceId,
        ),
      );

  setUp(() async {
    alice = await TestParty.create(seedByte: 1, deviceId: '11111111-1111-4111-8111-111111111111');
    bob = await TestParty.create(seedByte: 2, deviceId: '22222222-2222-4222-8222-222222222222');
    for (final p in [alice, bob]) {
      p.signal.setLocalIdentityBinding(p.localBinding(epoch: epoch));
    }
    await alice.signal.createSession(
      recipientId: bob.snowId,
      deviceId: bob.deviceId,
      preKeyBundle: bob.bundle(binding: bob.bindingFor(epoch: epoch), accountPublicKey: bob.accountPub),
    );
  });

  /// The first message, its reply: both sides hold the session.
  Future<void> handshake() async {
    expect(await open(bob, alice, await send(alice, bob, 'first')), 'first');
    expect(await open(alice, bob, await send(bob, alice, 'reply')), 'reply');
  }

  group('a copy of a message already opened', () {
    test('opened twice: DuplicateMessageException, and the session does not move', () async {
      await handshake();
      final m = await send(alice, bob, 'once');
      expect(m['messageType'], 1);
      expect(await open(bob, alice, m), 'once');
      await expectLater(open(bob, alice, m), throwsA(isA<DuplicateMessageException>()));
      expect(await open(bob, alice, await send(alice, bob, 'next')), 'next');
    });

    test('out of order: each opens once; the skipped one again is a copy', () async {
      await handshake();
      final a = await send(alice, bob, 'a');
      final b = await send(alice, bob, 'b');
      expect(await open(bob, alice, b), 'b');
      expect(await open(bob, alice, a), 'a');
      await expectLater(open(bob, alice, a), throwsA(isA<DuplicateMessageException>()));
      await expectLater(open(bob, alice, b), throwsA(isA<DuplicateMessageException>()));
    });

    test('a message of a chain before the last ratchet turn is a copy', () async {
      await handshake();
      final old = await send(alice, bob, 'old chain');
      expect(await open(bob, alice, old), 'old chain');
      expect(await open(alice, bob, await send(bob, alice, 'turn')), 'turn');
      expect(await open(bob, alice, await send(alice, bob, 'new chain')), 'new chain');
      await expectLater(open(bob, alice, old), throwsA(isA<DuplicateMessageException>()));
      expect(await open(bob, alice, await send(alice, bob, 'after')), 'after');
    });
  });

  group('the one-time prekey', () {
    test('a prekey message that does not decrypt leaves it; the real one uses it', () async {
      final opkId = bob.oneTimePreKeys[0]['keyId'] as int;
      final first = await send(alice, bob, 'first');
      expect(first['messageType'], 2);
      final json = jsonDecode(utf8.decode(first['ciphertext'] as Uint8List)) as Map<String, dynamic>;
      final body = json['ciphertext'] as String;
      final flipped = (int.parse(body.substring(body.length - 2), radix: 16) ^ 0x01).toRadixString(16).padLeft(2, '0');
      json['ciphertext'] = body.substring(0, body.length - 2) + flipped;
      final garbage = {'ciphertext': _bytes(jsonEncode(json)), 'messageType': 2};

      await expectLater(open(bob, alice, garbage), throwsA(anything));
      expect(bob.signal.hasOneTimePreKey(opkId), isTrue);
      expect(await bob.signal.hasSession(alice.snowId, alice.deviceId), isFalse);

      expect(await open(bob, alice, first), 'first');
      expect(bob.signal.hasOneTimePreKey(opkId), isFalse);
    });

    test('two first messages of one base key opened at once: both open, one session', () async {
      final opkId = bob.oneTimePreKeys[0]['keyId'] as int;
      final p1 = await send(alice, bob, 'p1');
      final p2 = await send(alice, bob, 'p2');
      expect([p1['messageType'], p2['messageType']], [2, 2]);
      final opened = await Future.wait([open(bob, alice, p1), open(bob, alice, p2)]);
      expect(opened, ['p1', 'p2']);
      expect(bob.signal.hasOneTimePreKey(opkId), isFalse);
      // One session both ways.
      expect(await open(alice, bob, await send(bob, alice, 'reply')), 'reply');
      expect(await open(bob, alice, await send(alice, bob, 'after')), 'after');
    });
  });

  group('the opened journal (design §15.3)', () {
    Future<Uint8List> openKept(TestParty at, TestParty from, Map<String, dynamic> m, Uint8List key) =>
        at.signal.decryptMessage(
          senderId: from.snowId,
          deviceId: from.deviceId,
          ciphertext: m['ciphertext'] as Uint8List,
          messageType: m['messageType'] as int,
          certifiedIdentityKey: from.signal.identityPublicKey!,
          envelopeDeviceId: from.deviceId,
          keepOpenedAs: key,
        );

    test('kept with the step that opened it; a copy finds it; forgotten once stored', () async {
      await handshake();
      final key = Uint8List.fromList(List.filled(32, 0x41));
      final m = await send(alice, bob, 'kept');
      expect(utf8.decode(await openKept(bob, alice, m, key)), 'kept');
      await expectLater(openKept(bob, alice, m, key), throwsA(isA<DuplicateMessageException>()));
      expect(utf8.decode(bob.signal.openedFor(key)!), 'kept');
      expect(bob.signal.forgetOpened(key), isTrue);
      expect(bob.signal.openedFor(key), isNull);
    });

    test('a first (prekey) message is kept too', () async {
      final key = Uint8List.fromList(List.filled(32, 0x42));
      expect(utf8.decode(await openKept(bob, alice, await send(alice, bob, 'first'), key)), 'first');
      expect(utf8.decode(bob.signal.openedFor(key)!), 'first');
    });

    test('it is saved with the ratchet state: after a restart a copy still finds it', () async {
      await handshake();
      final storeKey = Uint8List.fromList(List.filled(32, 7));
      bob.signal.setStoreEncryptionKey(storeKey);
      final dir = Directory.systemTemp.createTempSync('opened_journal');
      addTearDown(() => dir.deleteSync(recursive: true));
      final path = '${dir.path}/store.bin';
      final key = Uint8List.fromList(List.filled(32, 0x43));
      final m = await send(alice, bob, 'survives');
      await openKept(bob, alice, m, key);
      expect(await bob.signal.saveSessionStore(path), isTrue);

      final restarted = SignalProtocolService(identityStore: bob.store)..setStoreEncryptionKey(storeKey);
      await restarted.loadSessionStore(path);
      await expectLater(
        restarted.decryptMessage(
          senderId: alice.snowId,
          deviceId: alice.deviceId,
          ciphertext: m['ciphertext'] as Uint8List,
          messageType: m['messageType'] as int,
          certifiedIdentityKey: alice.signal.identityPublicKey!,
          envelopeDeviceId: alice.deviceId,
        ),
        throwsA(isA<DuplicateMessageException>()),
      );
      expect(utf8.decode(restarted.openedFor(key)!), 'survives');
    });

    test('entries expire with the consumed records (16 days)', () async {
      await handshake();
      var now = DateTime.utc(2026, 12, 10);
      SignalProtocolService.clock = () => now;
      addTearDown(() => SignalProtocolService.clock = DateTime.now);
      final key = Uint8List.fromList(List.filled(32, 0x44));
      await openKept(bob, alice, await send(alice, bob, 'ages'), key);
      now = now.add(const Duration(days: 16));
      expect(bob.signal.openedFor(key), isNull);
    });
  });

  group('skipped keys pushed out by the limit (design §15.4)', () {
    test('a message whose key was pushed out fails instead of reading as a copy', () async {
      await handshake();
      final early = <Map<String, dynamic>>[];
      for (var i = 0; i < 400; i++) {
        early.add(await send(alice, bob, 'a$i'));
      }
      expect(await open(bob, alice, early.last), 'a399');
      expect(await open(alice, bob, await send(bob, alice, 'turn')), 'turn');
      final later = <Map<String, dynamic>>[];
      for (var i = 0; i < 200; i++) {
        later.add(await send(alice, bob, 'b$i'));
      }
      expect(await open(bob, alice, later.last), 'b199');
      // 399 + 199 skipped keys > 500: the oldest of the first chain were pushed out.
      await expectLater(
        open(bob, alice, early.first),
        throwsA(isNot(isA<DuplicateMessageException>())),
      );
      // A skipped key still held opens; then it is a copy.
      expect(await open(bob, alice, early[300]), 'a300');
      await expectLater(open(bob, alice, early[300]), throwsA(isA<DuplicateMessageException>()));
    });
  });
}
