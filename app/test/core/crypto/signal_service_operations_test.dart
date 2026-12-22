/// @file        signal_service_operations_test.dart
/// @description Operations of SignalProtocolService that are not about one message (design 2026-12-22-audit-fixes-design §2.1, §8):
///              a commit that fails or whose outcome is unknown (the database decides, not memory), clearIdentity() while others
///              run, malformed prekey bundles, an identity store that cannot be read, the device a binding names, key buffers.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-22
/// @lastUpdated 2026-12-22
///
/// @functions
///  - main(): the cases above
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:snowchat/core/crypto/identity_binding_exception.dart';
import 'package:snowchat/core/crypto/signal_protocol_service.dart';
import 'package:snowchat/core/crypto/signal_state_store.dart';
import 'package:snowchat/core/crypto/verified_identity_store.dart';
import 'package:snowchat/core/errors/device_failure.dart';
import 'package:snowchat/core/time/trusted_time.dart';

import '../storage/failing_database.dart';
import 'identity_test_support.dart';
import 'signal_device.dart';

void main() {
  late Directory dir;
  late InMemorySecureStorage storage;
  late SignalDevice me;
  late TestParty peer;
  quiet();

  setUp(() async {
    setTestTime(DateTime.utc(2026, 12, 22, 12));
    dir = Directory.systemTemp.createTempSync('signal_operations');
    storage = InMemorySecureStorage();
    peer = await testPeer(1);
    me = await SignalDevice.start(storage, '${dir.path}/s');
  });
  tearDown(() {
    me.kill();
    TrustedTime.reset();
    dir.deleteSync(recursive: true);
  });

  Future<void> restart() async => me = await SignalDevice.start(storage, '${dir.path}/s');
  Future<bool> hasSession() => me.signal.hasSession(peer.snowId, peer.deviceId);

  group('a commit that is not about one account', () {
    for (final at in [FaultAt.beforeCommit, FaultAt.afterCommit]) {
      final written = at == FaultAt.afterCommit;

      test('${at.name}: a new signed prekey', () async {
        me.faults.arm(at);
        expect(isDeviceFailure(await outcome(me.signal.generateSignedPreKey(2))), isTrue);
        await me.signal.load();
        expect(me.signal.signedPreKeyPublicKey(2), written ? isNotNull : isNull);
      });

      test('${at.name}: one-time prekeys; a batch number is not used twice', () async {
        me.faults.arm(at);
        expect(isDeviceFailure(await outcome(me.signal.generateOneTimePreKeys(1, 2))), isTrue);
        await me.signal.load();
        expect(me.signal.hasOneTimePreKey(1), written);
        expect((await me.signal.generateOneTimePreKeys(11, 1)).id, written ? 2 : 1);
        await restart();
        expect([for (final id in [1, 2, 11]) me.signal.hasOneTimePreKey(id)], [written, written, true]);
      });

      test('${at.name}: a clear of all sessions', () async {
        await me.connect(peer);
        expect(await peer.hear(me, await me.say(peer, 'a')), 'a');
        me.faults.arm(at);
        expect(isDeviceFailure(await outcome(me.signal.clearAllSessions())), isTrue);
        expect(await hasSession(), !written);
      });

      test('${at.name}: the state of another identity goes', () async {
        await me.connect(peer);
        final other = Uint8List.fromList(List.filled(32, 9));
        me.faults.arm(at);
        expect(isDeviceFailure(await outcome(me.signal.bindIdentity(other))), isTrue);
        expect(await me.signal.bindIdentity(other), !written);
        expect(await hasSession(), isFalse);
        expect(me.signal.hasAnySignedPreKey, isFalse);
      });
    }
  });

  test('a clear of all sessions: an old first message makes none', () async {
    await peer.startSession(me, await me.bundle());
    final first = await peer.say(me, 'first');
    expect(await me.hear(peer, first), 'first');
    await me.signal.clearAllSessions();
    expect(await outcome(me.hear(peer, first)), isA<DuplicatePreKeyMessageException>());
    expect(await hasSession(), isFalse);
  });

  test('clearIdentity while operations wait: none of them writes with the old identity', () async {
    for (var turns = 0; turns < 12; turns++) {
      final party = await testPeer(2);
      final signal = party.signal;
      await outcome(signal.createSession(
          recipientId: peer.snowId,
          deviceId: peer.deviceId,
          preKeyBundle:
              peer.bundle(binding: peer.bindingFor(epoch: testEpoch), accountPublicKey: peer.accountPub)));
      final running = [
        outcome(signal.encryptMessage(
            recipientId: peer.snowId, deviceId: peer.deviceId, plaintext: Uint8List.fromList([1]))),
        outcome(signal.generateSignedPreKey(2)),
        outcome(signal.clearAllSessions()),
      ];
      for (var i = 0; i < turns; i++) {
        await null;
      }
      await signal.clearIdentity();
      for (final result in await Future.wait(running)) {
        expect(result, isNot(isA<Error>()), reason: '$turns turns');
      }
      expect(party.stateStore.of(StateKind.spk), isEmpty, reason: '$turns turns');
      expect(party.stateStore.of(StateKind.session), isEmpty, reason: '$turns turns');
    }
  });

  test('without the identity in memory nothing is sent, opened or signed: not ready', () async {
    await me.connect(peer);
    final other = await testPeer(3);
    await other.startSession(me, await me.bundle());
    final first = await other.say(me, 'first');
    final sealing = me.signal.sealingIdentity!;
    me.signal.forgetUnstoredIdentity();
    for (final operation in [
      () => me.say(peer, 'x'),
      () => me.connect(peer),
      () => me.hear(other, first),
      () => me.signal.generateSignedPreKey(2),
    ]) {
      expect(await outcome(operation()), isA<SignalNotReady>());
    }
    expect(() => sealing.dh(peer.identityKey), throwsA(isA<SignalNotReady>()));
    await restart();
    expect(await peer.hear(me, await me.say(peer, 'y')), 'y');
    expect(await me.hear(other, first), 'first');
  });

  group('createSession: a malformed bundle is one kind of error, and changes nothing', () {
    final short = Uint8List(31);
    final cases = <String, void Function(Map<String, dynamic> b)>{
      for (final field in ['identityKey', 'identityKeyEd25519', 'signedPreKey'])
        '$field missing': (b) => b.remove(field),
      for (final field in [
        'identityKey', 'identityKeyEd25519', 'signedPreKey', 'oneTimePreKey', 'identityBinding', 'accountPublicKey', //
      ])
        '$field of the wrong type': (b) => b[field] = 'x',
      for (final field in ['identityKey', 'identityKeyEd25519', 'accountPublicKey'])
        '$field too short': (b) => b[field] = short,
      for (final part in ['signedPreKey', 'oneTimePreKey']) ...{
        '$part without a key': (b) => (b[part] as Map).remove('publicKey'),
        '$part: a negative id': (b) => (b[part] as Map)['keyId'] = -1,
        '$part: an id that is no integer': (b) => b[part] = {...b[part] as Map, 'keyId': '1'},
        '$part: a key too short': (b) => (b[part] as Map)['publicKey'] = short,
      },
      'a signature that does not verify': (b) => (b['signedPreKey'] as Map)['signature'] = Uint8List(64),
      'a one-time prekey X3DH refuses': (b) => (b['oneTimePreKey'] as Map)['publicKey'] = Uint8List(32),
    };
    cases.forEach((name, change) {
      test(name, () async {
        final bundle = peer.bundle(binding: peer.bindingFor(epoch: testEpoch), accountPublicKey: peer.accountPub);
        change(bundle);
        await expectLater(
            me.signal.createSession(recipientId: peer.snowId, deviceId: peer.deviceId, preKeyBundle: bundle),
            throwsA(isA<SignalProtocolException>().having((e) => e.code, 'code', badPreKeyBundleCode)));
        expect(await hasSession(), isFalse);
      });
    });
  });

  test('an identity store that cannot be read: a device failure; nothing sent, opened or lost', () async {
    await me.connect(peer);
    expect(await peer.hear(me, await me.say(peer, 'hello')), 'hello');
    final hi = await peer.say(me, 'hi');
    await restart(); // no record in memory
    storage.failReadsFor.add('${VerifiedIdentityStore.recordPrefix}${peer.snowId}');
    for (final operation in [() => me.say(peer, 'x'), () => me.hear(peer, hi), () => me.connect(peer), hasSession]) {
      expect(isDeviceFailure(await outcome(operation())), isTrue);
    }
    storage.failReadsFor.clear();
    expect(await me.hear(peer, hi), 'hi');
  });

  test('a first message under another device id than its binding names is refused', () async {
    await peer.startSession(me, await me.bundle());
    final first = await peer.say(me, 'first');
    const other = '99999999-9999-4999-8999-999999999999';
    for (final envelope in [null, other]) {
      await expectLater(
          me.signal.decryptMessage(
            senderId: peer.snowId,
            deviceId: other,
            ciphertext: first,
            messageType: 2,
            certifiedIdentityKey: peer.identityKey,
            envelopeDeviceId: envelope,
          ),
          throwsA(isA<IdentityBindingInvalidException>()
              .having((e) => e.reason, 'reason', IdentityBindingFailure.deviceMismatch)));
    }
    expect(await me.hear(peer, first), 'first');
  });

  test('the identity keys are copied in and out', () async {
    final seed = me.signal.signingKeySeed!, kept = Uint8List.fromList(seed);
    seed.fillRange(0, 32, 0);
    expect(me.signal.signingKeySeed, kept);
    final given = Uint8List.fromList(kept);
    me.signal.setSigningKey(given, me.signal.verifyKey!);
    given.fillRange(0, 32, 0);
    expect(me.signal.signingKeySeed, kept);
  });
}
