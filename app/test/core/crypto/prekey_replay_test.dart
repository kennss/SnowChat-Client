/// @file        prekey_replay_test.dart
/// @description SC-38 (design 2026-11-30-audit-1130-fixes §1.3-4·5) over the REAL Signal layer: a session without
///              a one-time prekey works end to end; a prekey message replayed with the same base key never makes
///              a new session (DuplicatePreKeyMessageException) — while its state is active, after it was evicted
///              from the five active sessions, after six resets, after the ratchet moved on, after a restart, and
///              30 h later (an envelope dated ahead), 49 h and 15 days later (F-09: the envelope window is 8 days,
///              the state is kept twice that); a superseded signed prekey's private key goes 30 days after the next
///              one was accepted.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-01
/// @lastUpdated 2026-12-22 (the state is in a store, time is TrustedTime; a refused message is refused again until it was shown). Earlier 2026-12-10 (R-06 F-09: replays at +49 h and +15 days; the retention is twice the largest Sealed Sender
///              window). Earlier 2026-12-09 (F-14: alreadySeen — a copy of an opened message vs a message the state cannot open). Earlier 2026-12-09 (a refused replay leaves the live session able to open the next message)
///
/// @functions
///  - _firstMessage(): Alice starts a session with Bob (no one-time prekey) and encrypts one message
///  - _decrypt(): Bob decrypts a message from Alice
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:snowchat/core/crypto/sealed_sender.dart' show sealedMaxWindowMs;
import 'package:snowchat/core/crypto/signal_peer_state.dart' show SignalLimits;
import 'package:snowchat/core/crypto/signal_protocol_service.dart';
import 'package:snowchat/core/time/trusted_time.dart';

import 'identity_test_support.dart';

const _devA = 'aaaaaaaa-1111-4111-8111-111111111111';
const _devB = 'bbbbbbbb-2222-4222-8222-222222222222';

Uint8List _utf8(String s) => Uint8List.fromList(utf8.encode(s));

void main() {
  late TestParty alice;
  late TestParty bob;
  var epoch = 5000;

  setUp(() async {
    setTestTime(DateTime.utc(2026, 12, 22));
    alice = await TestParty.create(seedByte: 1, deviceId: _devA);
    bob = await TestParty.create(seedByte: 2, deviceId: _devB);
  });

  tearDown(TrustedTime.reset);

  /// A fresh session from Alice to Bob without a one-time prekey, and its
  /// first (type-2) message.
  Future<Map<String, dynamic>> firstMessage(String text) async {
    await alice.signal.archiveSession(bob.snowId, _devB);
    alice.signal.setLocalIdentityBinding(alice.localBinding(epoch: epoch++));
    await alice.signal.createSession(
      recipientId: bob.snowId,
      deviceId: _devB,
      preKeyBundle: bob.bundle(
          binding: bob.bindingFor(epoch: 1000),
          accountPublicKey: bob.accountPub,
          opkIndex: null),
    );
    return alice.signal.encryptMessage(
        recipientId: bob.snowId, deviceId: _devB, plaintext: _utf8(text));
  }

  Future<String> decrypt(SignalProtocolService receiver, Map<String, dynamic> enc) async {
    final pt = await receiver.decryptMessage(
      senderId: alice.snowId,
      deviceId: _devA,
      ciphertext: enc['ciphertext'] as Uint8List,
      messageType: enc['messageType'] as int,
      certifiedIdentityKey: alice.signal.identityPublicKey!,
      envelopeDeviceId: _devA,
    );
    return utf8.decode(pt);
  }

  test('a session without a one-time prekey works end to end', () async {
    final enc = await firstMessage('hello');
    expect(enc['messageType'], 2);
    expect(await decrypt(bob.signal, enc), 'hello');
  });

  test('the same prekey message again makes no new session', () async {
    final enc = await firstMessage('hello');
    expect(await decrypt(bob.signal, enc), 'hello');
    await expectLater(decrypt(bob.signal, enc), throwsA(isA<DuplicatePreKeyMessageException>()));
  });

  test('F-14: a copy of an opened message is a plain duplicate', () async {
    final enc = await firstMessage('hello');
    expect(await decrypt(bob.signal, enc), 'hello');
    await expectLater(decrypt(bob.signal, enc),
        throwsA(isA<DuplicatePreKeyMessageException>().having((e) => e.alreadySeen, 'alreadySeen', isTrue)));
  });

  test('F-14: a message under a known base key that its state cannot open is reported once', () async {
    final first = await firstMessage('one');
    expect(await decrypt(bob.signal, first), 'one');
    final second = await alice.signal.encryptMessage(
        recipientId: bob.snowId, deviceId: _devB, plaintext: _utf8('two'));
    // The same prekey message with one bit of its Double Ratchet ciphertext flipped (hex, last character).
    final wire = jsonDecode(utf8.decode(second['ciphertext'] as Uint8List)) as Map<String, dynamic>;
    final hex = wire['ciphertext'] as String;
    final last = int.parse(hex.substring(hex.length - 1), radix: 16) ^ 0x1;
    wire['ciphertext'] = hex.substring(0, hex.length - 1) + last.toRadixString(16);
    final tampered = {...second, 'ciphertext': Uint8List.fromList(utf8.encode(jsonEncode(wire)))};
    RefusedFirstMessage? refusal;
    for (final when in ['first', 'again: nothing was shown yet']) {
      await expectLater(
          decrypt(bob.signal, tampered),
          throwsA(isA<DuplicatePreKeyMessageException>()
              .having((e) => e.alreadySeen, 'alreadySeen', isFalse)
              .having((e) => refusal = e.refusal, 'refusal', isNotNull)),
          reason: when);
    }
    // The same after a restart: a crash before the placeholder costs nothing.
    await expectLater(decrypt(await bob.restarted(), tampered),
        throwsA(isA<DuplicatePreKeyMessageException>().having((e) => e.alreadySeen, 'alreadySeen', isFalse)));
    await bob.signal.refusalShown(refusal!);
    await expectLater(decrypt(bob.signal, tampered),
        throwsA(isA<DuplicatePreKeyMessageException>().having((e) => e.alreadySeen, 'alreadySeen', isTrue)),
        reason: 'shown once: the second copy is a plain duplicate');
    expect(await decrypt(bob.signal, second), 'two', reason: 'the live state was left intact');
  });

  test('a second message of the same initiator session still decrypts', () async {
    final enc = await firstMessage('one');
    expect(await decrypt(bob.signal, enc), 'one');
    final second = await alice.signal.encryptMessage(
        recipientId: bob.snowId, deviceId: _devB, plaintext: _utf8('two'));
    expect(second['messageType'], 2, reason: 'type-2 until the peer replies');
    expect(await decrypt(bob.signal, second), 'two');
  });

  test('a replay after the state was evicted from the five active sessions', () async {
    final first = await firstMessage('first');
    expect(await decrypt(bob.signal, first), 'first');
    for (var i = 0; i < 6; i++) {
      expect(await decrypt(bob.signal, await firstMessage('m$i')), 'm$i');
    }
    await expectLater(decrypt(bob.signal, first), throwsA(isA<DuplicatePreKeyMessageException>()));
  });

  test('a replay after six resets', () async {
    final first = await firstMessage('first');
    expect(await decrypt(bob.signal, first), 'first');
    for (var i = 0; i < 6; i++) {
      await bob.signal.archiveSession(alice.snowId, _devA);
      expect(await decrypt(bob.signal, await firstMessage('r$i')), 'r$i');
    }
    await expectLater(decrypt(bob.signal, first), throwsA(isA<DuplicatePreKeyMessageException>()));
  });

  test('a replay after the ratchet moved on leaves the live session untouched', () async {
    // 2026-12-09: the active-session branch tried the state through a
    // throw-away list, so the rollback of a failed trial landed in that list
    // and the live state stayed mutated (the ratchet moves before the AEAD
    // check): the replay was refused, but the next real message did not open.
    final first = await firstMessage('first');
    expect(await decrypt(bob.signal, first), 'first');
    final reply = await bob.signal.encryptMessage(
        recipientId: alice.snowId, deviceId: _devA, plaintext: _utf8('reply'));
    await alice.signal.decryptMessage(
      senderId: bob.snowId,
      deviceId: _devB,
      ciphertext: reply['ciphertext'] as Uint8List,
      messageType: reply['messageType'] as int,
      certifiedIdentityKey: bob.signal.identityPublicKey!,
      envelopeDeviceId: _devB,
    );
    final second = await alice.signal.encryptMessage(
        recipientId: bob.snowId, deviceId: _devB, plaintext: _utf8('second'));
    expect(await decrypt(bob.signal, second), 'second');
    await expectLater(decrypt(bob.signal, first), throwsA(isA<DuplicatePreKeyMessageException>()));
    final third = await alice.signal.encryptMessage(
        recipientId: bob.snowId, deviceId: _devB, plaintext: _utf8('third'));
    expect(await decrypt(bob.signal, third), 'third');
  });

  test('a replay after the ratchet moved on', () async {
    final first = await firstMessage('first');
    expect(await decrypt(bob.signal, first), 'first');
    final reply = await bob.signal.encryptMessage(
        recipientId: alice.snowId, deviceId: _devA, plaintext: _utf8('reply'));
    final pt = await alice.signal.decryptMessage(
      senderId: bob.snowId,
      deviceId: _devB,
      ciphertext: reply['ciphertext'] as Uint8List,
      messageType: reply['messageType'] as int,
      certifiedIdentityKey: bob.signal.identityPublicKey!,
      envelopeDeviceId: _devB,
    );
    expect(utf8.decode(pt), 'reply');
    final next = await alice.signal.encryptMessage(
        recipientId: bob.snowId, deviceId: _devB, plaintext: _utf8('next'));
    expect(next['messageType'], 1);
    expect(await decrypt(bob.signal, next), 'next');
    await expectLater(decrypt(bob.signal, first), throwsA(isA<DuplicatePreKeyMessageException>()));
  });

  test('a replay after a restart (the state read again)', () async {
    final first = await firstMessage('first');
    expect(await decrypt(bob.signal, first), 'first');
    await expectLater(decrypt(await bob.restarted(), first), throwsA(isA<DuplicatePreKeyMessageException>()));
  });

  test('a replay 30 h later (an envelope dated ahead passes the sealed check for 48 h)', () async {
    final t0 = DateTime.now();
    setTestTime(t0);
    final first = await firstMessage('first');
    expect(await decrypt(bob.signal, first), 'first');
    // The state leaves the active list and the archive in between.
    for (var i = 0; i < 6; i++) {
      await bob.signal.archiveSession(alice.snowId, _devA);
      expect(await decrypt(bob.signal, await firstMessage('r$i')), 'r$i');
    }
    setTestTime(t0.add(const Duration(hours: 30)));
    await bob.signal.sweep();
    await expectLater(decrypt(bob.signal, first), throwsA(isA<DuplicatePreKeyMessageException>()));
  });

  group('F-09: the state outlives the 8-day envelope window', () {
    Future<void> replayAfter(Duration later) async {
      final t0 = DateTime.now();
      setTestTime(t0);
      final first = await firstMessage('first');
      expect(await decrypt(bob.signal, first), 'first');
      for (var i = 0; i < 6; i++) {
        await bob.signal.archiveSession(alice.snowId, _devA);
        expect(await decrypt(bob.signal, await firstMessage('r$i')), 'r$i');
      }
      setTestTime(t0.add(later));
      await bob.signal.sweep();
      await expectLater(decrypt(bob.signal, first), throwsA(isA<DuplicatePreKeyMessageException>()),
          reason: 'never a second session from the same base key');
    }

    test('a replay 49 h later', () => replayAfter(const Duration(hours: 49)));

    test('a replay 15 days later (an envelope dated 7 days ahead, delivered 8 days after it first came)',
        () => replayAfter(const Duration(days: 15)));

    test('the retention is twice the largest Sealed Sender window (16 days)', () {
      expect(SignalLimits.baseKeyFor, const Duration(milliseconds: 2 * sealedMaxWindowMs));
      expect(SignalLimits.baseKeyFor, const Duration(days: 16));
    });
  });

  test('a superseded signed prekey goes 30 days after the next one was accepted', () async {
    final s = bob.signal;
    final t0 = DateTime(2026, 12, 1);
    setTestTime(t0);
    await s.preKeysAnswered(signedPreKeyId: 1, accepted: true);
    await s.generateSignedPreKey(2);
    final t1 = t0.add(const Duration(days: 7));
    setTestTime(t1);
    await s.preKeysAnswered(signedPreKeyId: 2, accepted: true);
    expect(s.lastSignedPreKeyAcceptedAt!.difference(t1).inSeconds, 0);
    setTestTime(t1.add(const Duration(days: 29)));
    expect(await s.retireSignedPreKeys(), 0);
    expect(s.signedPreKeyPublicKey(1), isNotNull);
    setTestTime(t1.add(const Duration(days: 31)));
    expect(await s.retireSignedPreKeys(), 1);
    expect(s.signedPreKeyPublicKey(1), isNull);
    expect(s.signedPreKeyPublicKey(2), isNotNull, reason: 'the current one stays');
  });
}
