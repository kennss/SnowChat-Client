/// @file        opened_journal_test.dart
/// @description The opened journal of SignalProtocolService (Sealed Sender v3 design §15.3) under the R-06 limits
///              (F-11): a plaintext is kept by decryptMessage(keepOpenedAs:) and found by openedFor; the journal is
///              capped at 4 MiB of plaintext (oldest out first; one larger than the cap is not kept), at 2,000
///              entries, and an entry lives the largest Sealed Sender window (8 days); a dropped plaintext is zeroed
///              — forgotten, pushed out, cleared by clearAllSessions or clearIdentity (A4).
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-10
/// @lastUpdated 2026-12-22 (kept in the state store; time is TrustedTime). Earlier 2026-12-10 (created for R-06)
///
/// @functions
///  - main(): the cases above
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:snowchat/core/crypto/sealed_sender.dart' show sealedMaxWindowMs;
import 'package:snowchat/core/crypto/signal_protocol_service.dart';
import 'package:snowchat/core/crypto/signal_state_store.dart';
import 'package:snowchat/core/time/trusted_time.dart';

import 'identity_test_support.dart';

const _devA = 'aaaaaaaa-1111-4111-8111-111111111111';
const _devB = 'bbbbbbbb-2222-4222-8222-222222222222';
const _mib = 1024 * 1024;

Uint8List _key(int n) => Uint8List(32)..buffer.asByteData().setUint32(0, n);

void main() {
  late TestParty alice;
  late TestParty bob;
  late DateTime now;

  setUp(() async {
    now = DateTime.utc(2026, 12, 10);
    setTestTime(now);
    alice = await TestParty.create(seedByte: 1, deviceId: _devA);
    bob = await TestParty.create(seedByte: 2, deviceId: _devB);
    alice.signal.setLocalIdentityBinding(alice.localBinding(epoch: 1000));
    await alice.signal.createSession(
      recipientId: bob.snowId,
      deviceId: _devB,
      preKeyBundle: bob.bundle(binding: bob.bindingFor(epoch: 1000), accountPublicKey: bob.accountPub),
    );
  });

  tearDown(TrustedTime.reset);

  /// Alice sends [plaintext]; Bob opens it, keeping it under [keep].
  Future<void> deliver(Uint8List plaintext, Uint8List keep) async {
    final m = await alice.signal.encryptMessage(recipientId: bob.snowId, deviceId: _devB, plaintext: plaintext);
    await bob.signal.decryptMessage(
      senderId: alice.snowId,
      deviceId: _devA,
      ciphertext: m['ciphertext'] as Uint8List,
      messageType: m['messageType'] as int,
      certifiedIdentityKey: alice.signal.identityPublicKey!,
      envelopeDeviceId: _devA,
      keepOpenedAs: keep,
    );
  }

  Uint8List text(String s) => Uint8List.fromList(utf8.encode(s));

  test('the limits: 2,000 entries, 4 MiB, the largest window (8 days)', () {
    expect(SignalProtocolService.openedMax, 2000);
    expect(SignalProtocolService.openedMaxBytes, 4 * _mib);
    expect(SignalProtocolService.openedLifetime, const Duration(milliseconds: sealedMaxWindowMs));
    expect(SignalProtocolService.openedLifetime, const Duration(days: 8));
  });

  test('kept and found; forgotten once stored', () async {
    await deliver(text('kept'), _key(1));
    expect(utf8.decode(bob.signal.openedFor(_key(1))!), 'kept');
    expect(bob.signal.forgetOpened(_key(1)), isTrue);
    expect(bob.signal.openedFor(_key(1)), isNull);
    // Its row goes a moment later, without the caller waiting for it.
    await Future<void>.delayed(Duration.zero);
    expect(bob.stateStore.of(StateKind.opened), isEmpty);
  });

  test('forgotten while a sweep dates it: stays gone, here and in the store', () async {
    TrustedTime.reset(); // no server time yet: the entry has no sure date
    await deliver(text('secret'), _key(2));
    setTestTime(DateTime.now());
    bob.stateStore.duringApply = () => expect(bob.signal.forgetOpened(_key(2)), isTrue);
    await bob.signal.sweep();
    expect(bob.signal.openedFor(_key(2)), isNull);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(bob.stateStore.of(StateKind.opened), isEmpty);
  });

  test('capped by bytes: the oldest go first', () async {
    for (var i = 0; i < 5; i++) {
      await deliver(Uint8List(_mib)..fillRange(0, _mib, 0x41 + i), _key(10 + i));
    }
    expect(bob.signal.openedFor(_key(10)), isNull, reason: '5 MiB kept would pass the 4 MiB cap');
    for (var i = 1; i < 5; i++) {
      expect(bob.signal.openedFor(_key(10 + i)), isNotNull, reason: '$i');
    }
  });

  test('a plaintext larger than the whole cap is not kept', () async {
    await deliver(text('small'), _key(20));
    await deliver(Uint8List(4 * _mib + 1), _key(21));
    expect(bob.signal.openedFor(_key(21)), isNull);
    expect(utf8.decode(bob.signal.openedFor(_key(20))!), 'small', reason: 'nothing else was pushed out for it');
  });

  test('an entry lives 8 days', () async {
    await deliver(text('week'), _key(30));
    setTestTime(now.add(const Duration(milliseconds: sealedMaxWindowMs - 1000)));
    expect(bob.signal.openedFor(_key(30)), isNotNull);
    setTestTime(now.add(const Duration(milliseconds: sealedMaxWindowMs + 1000)));
    expect(bob.signal.openedFor(_key(30)), isNull);
    await bob.signal.sweep();
    expect(bob.stateStore.of(StateKind.opened), isEmpty);
  });

  group('A4: a dropped plaintext is zeroed', () {
    test('forgotten', () async {
      await deliver(text('secret'), _key(40));
      final held = bob.signal.debugOpenedBuffer(_key(40))!;
      bob.signal.forgetOpened(_key(40));
      expect(held.every((b) => b == 0), isTrue);
    });

    test('pushed out by the byte cap', () async {
      await deliver(Uint8List(3 * _mib)..fillRange(0, 3 * _mib, 7), _key(41));
      final held = bob.signal.debugOpenedBuffer(_key(41))!;
      await deliver(Uint8List(2 * _mib)..fillRange(0, 2 * _mib, 8), _key(42));
      expect(bob.signal.openedFor(_key(41)), isNull);
      expect(held.every((b) => b == 0), isTrue);
    });

    test('cleared by clearAllSessions', () async {
      await deliver(text('secret'), _key(43));
      final held = bob.signal.debugOpenedBuffer(_key(43))!;
      await bob.signal.clearAllSessions();
      expect(bob.signal.openedFor(_key(43)), isNull);
      expect(held.every((b) => b == 0), isTrue);
    });

    test('dropped with the identity', () async {
      await deliver(text('secret'), _key(44));
      final held = bob.signal.debugOpenedBuffer(_key(44))!;
      await bob.signal.clearIdentity();
      expect(bob.signal.openedFor(_key(44)), isNull);
      expect(held.every((b) => b == 0), isTrue);
    });
  });
}
