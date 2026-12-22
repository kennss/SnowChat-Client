/// @file        identity_admission_race_test.dart
/// @description Admitting a peer's identity while something else happens (design 2026-12-22-audit-fixes-design §5.2: P-07, L-02, L-05,
///              L-23, L-26): the peer's old and new install at once with a secure storage that is slow or fails, a kill before the
///              commit, and a first message that does not open.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-22
/// @lastUpdated 2026-12-22
///
/// @functions
///  - main(): the cases above
///  - _Storage: secure storage whose calls can be slow or fail, and which lists the writes
///  - _Peer: one account, before and after a reinstall
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:snowchat/core/crypto/identity_admission.dart';
import 'package:snowchat/core/crypto/identity_binding_exception.dart';
import 'package:snowchat/core/crypto/signal_peer_state.dart';
import 'package:snowchat/core/crypto/signal_protocol_service.dart';
import 'package:snowchat/core/crypto/signal_state_store.dart';
import 'package:snowchat/core/crypto/verified_identity_store.dart';
import 'package:snowchat/core/errors/device_failure.dart';

import '../storage/failing_database.dart';
import 'identity_test_support.dart';
import 'signal_device.dart';

const _record = VerifiedIdentityStore.recordPrefix;
const _digest = VerifiedIdentityStore.latchKeysPrefix;
const _latch = VerifiedIdentityStore.latchPrefix;

class _Storage extends InMemorySecureStorage {
  /// The call with this number (from 0, those with identity keys only) answers late.
  int? slowCall;
  int _calls = 0;

  /// The next read / write of a key with this prefix fails; [written]: the write had been done.
  String? failRead, failWrite;
  bool written = false;

  /// The prefixes written, in order.
  final List<String> writes = [];

  Future<void> _wait(String key) async {
    if (!key.contains('identity_')) return;
    if (slowCall != null && _calls++ == slowCall) await Future<void>.delayed(const Duration(milliseconds: 10));
  }

  @override
  Future<String?> read(String key) async {
    if (failRead != null && key.startsWith(failRead!)) {
      failRead = null;
      throw const FileSystemException('keychain');
    }
    final value = await super.read(key);
    await _wait(key);
    return value;
  }

  @override
  Future<void> write(String key, String value) async {
    await _wait(key);
    final fails = failWrite != null && key.startsWith(failWrite!);
    if (fails) failWrite = null;
    if (!fails || written) {
      await super.write(key, value);
      writes.add(key.substring(0, key.indexOf(':') + 1));
    }
    if (fails) throw const FileSystemException('keychain');
  }
}

class _Peer {
  /// The install the account left (epoch 1000), and the one it has (epoch 2000).
  final TestParty old, now;
  _Peer._(this.old, this.now);

  static Future<_Peer> of(SignalDevice me) async {
    final bundle = await me.bundle();
    Future<TestParty> install(String device, int epoch) async {
      final p = await TestParty.create(seedByte: 1, deviceId: device, opkCount: 1);
      p.signal.setLocalIdentityBinding(p.localBinding(epoch: epoch));
      await p.startSession(me, bundle);
      return p;
    }

    return _Peer._(await install('00000000-2222-4222-8222-0000000000a1', 1000),
        await install('00000000-2222-4222-8222-0000000000a2', 2000));
  }

  String get snowId => now.snowId;
}

final Matcher _refused = isA<IdentityBindingInvalidException>()
    .having((e) => e.reason, 'reason', IdentityBindingFailure.epochRegression);
final Matcher _deviceFailure = predicate<Object?>((e) => e != null && isDeviceFailure(e), 'a failure of this device');

void main() {
  late Directory dir;
  late _Storage storage;
  late SignalDevice me;
  late _Peer peer;
  quiet();

  setUp(() async {
    dir = Directory.systemTemp.createTempSync('identity_race');
    storage = _Storage();
    me = await SignalDevice.start(storage, '${dir.path}/s');
    peer = await _Peer.of(me);
  });
  tearDown(() {
    me.kill();
    dir.deleteSync(recursive: true);
  });

  Future<Object?> hear(TestParty p, Uint8List c) => outcome(me.hear(p, c));
  Future<void> restart() async => me = await SignalDevice.start(storage, '${dir.path}/s');

  /// What is stored: the epoch of the record, the latch, whether the digest is of the latched epoch.
  Future<(int?, int?, bool)> stored() async {
    final store = VerifiedIdentityStore(storage), latch = await store.latchedEpoch(peer.snowId);
    return (
      (await store.get(peer.snowId))?.epoch,
      latch,
      storage.data['$_digest${peer.snowId}']?.startsWith('$latch:') ?? false
    );
  }

  Future<void> admit(VerifiedIdentityStore store, TestParty p, int epoch) async {
    await IdentityAdmission(store).admitBound(
      snowId: p.snowId,
      deviceId: p.deviceId,
      identityKey: p.identityKey,
      ed25519: p.ed25519,
      accountPublicKey: p.accountPub,
      epoch: epoch,
      signature: p.bindingFor(epoch: epoch).signature,
    );
  }

  group('the old and the new install at once', () {
    for (final known in [false, true]) {
      for (final oldFirst in [true, false]) {
        test('every call of the storage slow in turn; the old one ${known ? 'known' : 'not known'}, '
            '${oldFirst ? 'first' : 'second'} to come', () async {
          for (var slow = 0; slow < 16; slow++) {
            storage = _Storage();
            me = await SignalDevice.start(storage, '${dir.path}/$slow');
            peer = await _Peer.of(me);
            if (known) expect(await hear(peer.old, await peer.old.say(me, 'hello')), 'hello');
            final late = await peer.old.say(me, 'late'), fresh = await peer.now.say(me, 'fresh');
            storage.slowCall = slow;
            final both = await Future.wait(
                oldFirst ? [hear(peer.old, late), hear(peer.now, fresh)] : [hear(peer.now, fresh), hear(peer.old, late)]);
            storage.slowCall = null;
            final (gotOld, gotNew) = oldFirst ? (both[0], both[1]) : (both[1], both[0]);
            final why = 'call $slow, got $both';
            expect(gotNew, 'fresh', reason: why);
            expect(gotOld, anyOf('late', _refused), reason: why);
            expect(await stored(), (2000, 2000, true), reason: why);
            expect(await hear(peer.now, await peer.now.say(me, 'second')), 'second', reason: why);
            expect(await hear(peer.old, await peer.old.say(me, 'again')), _refused, reason: why);
            me.kill();
          }
        });
      }
    }

    test('two bare admissions: the newer stays, whichever call is slow', () async {
      for (var slow = 0; slow < 10; slow++) {
        final s = _Storage()..slowCall = slow;
        final store = VerifiedIdentityStore(s);
        final both = await Future.wait([
          outcome(admit(store, peer.now, 10)),
          outcome(admit(store, peer.old, 5)),
        ]);
        expect(both, [null, _refused], reason: 'call $slow');
        final after = VerifiedIdentityStore(s);
        expect(((await after.get(peer.snowId))!.epoch, await after.latchedEpoch(peer.snowId)), (10, 10));
      }
    });

    test('the account key pinned during an admission does not bring the old record back', () async {
      expect(await hear(peer.old, await peer.old.say(me, 'hello')), 'hello');
      final fresh = await peer.now.say(me, 'fresh');
      for (var slow = 0; slow < 8; slow++) {
        storage
          .._calls = 0
          ..slowCall = slow;
        final both = await Future.wait([
          me.signal.identityStore.pinAccountKey(peer.snowId, peer.old.accountPub),
          if (slow == 0) hear(peer.now, fresh) else hear(peer.now, await peer.now.say(me, 'more')),
        ]);
        expect(both, [true, slow == 0 ? 'fresh' : 'more']);
        expect(await stored(), (2000, 2000, true));
      }
    });
  });

  group('a call of the storage fails', () {
    test('the order is record, digest, latch', () async {
      storage.writes.clear();
      expect(await hear(peer.now, await peer.now.say(me, 'fresh')), 'fresh');
      expect(storage.writes.where({_record, _digest, _latch}.contains), [_record, _digest, _latch]);
    });

    for (final prefix in [_record, _digest, _latch]) {
      for (final written in [false, true]) {
        for (final restarts in [false, true]) {
          test('the write of $prefix${written ? ', though it was done' : ''}${restarts ? ', then a restart' : ''}: '
              'nothing is lost, and there is no way back', () async {
            expect(await hear(peer.old, await peer.old.say(me, 'hello')), 'hello');
            final before = me.rows(StateKind.session);
            final fresh = await peer.now.say(me, 'fresh');
            storage
              ..failWrite = prefix
              ..written = written;
            expect(await hear(peer.now, fresh), _deviceFailure);
            expect(storage.failWrite, isNull);
            expect(me.rows(StateKind.session), before, reason: 'the message changed no state');
            if (restarts) await restart();

            // The record alone is enough to refuse the old install.
            if (prefix != _record || written) {
              expect(await hear(peer.old, await peer.old.say(me, 'late')), _refused);
            }
            expect(await hear(peer.now, fresh), 'fresh');
            final (record, latch, _) = await stored();
            expect((record, latch), (2000, 2000));
            await VerifiedIdentityStore(storage).remove(peer.snowId);
            await restart();
            expect(await hear(peer.old, await peer.old.say(me, 'later')), _refused);
          });
        }
      }
    }

    test('the latch stayed behind the record: an epoch between them is refused, and the next admission raises it',
        () async {
      final store = VerifiedIdentityStore(storage);
      await admit(store, peer.old, 1000);
      storage.failWrite = _latch;
      expect(await outcome(admit(store, peer.now, 2000)), _deviceFailure);
      final (record, latch, _) = await stored();
      expect((record, latch), (2000, 1000));
      expect(await outcome(admit(store, peer.old, 1500)), _refused);
      await admit(store, peer.now, 2000);
      expect(await VerifiedIdentityStore(storage).latchedEpoch(peer.snowId), 2000);
    });

    for (final prefix in [_record, _latch, _digest]) {
      test('the read of $prefix: tried again, the message opens', () async {
        // Only an epoch that is known already asks for the digest.
        if (prefix == _digest) {
          expect(await hear(peer.now, await peer.now.say(me, 'hello')), 'hello');
          await me.signal.identityStore.remove(peer.snowId);
        }
        final fresh = await peer.now.say(me, 'fresh');
        storage.failRead = prefix;
        expect(await hear(peer.now, fresh), _deviceFailure);
        expect(storage.failRead, isNull);
        expect(await hear(peer.now, fresh), 'fresh');
        expect(await stored(), (2000, 2000, true));
      });
    }

    test('killed between the identity and the commit: the message opens after the restart', () async {
      expect(await hear(peer.old, await peer.old.say(me, 'hello')), 'hello');
      final fresh = await peer.now.say(me, 'fresh');
      me.faults.arm(FaultAt.beforeCommit, kill: true);
      hear(peer.now, fresh).ignore();
      await me.faults.killed;
      expect(await stored(), (2000, 2000, true), reason: 'the identity is ahead');
      await restart();
      expect(await hear(peer.now, fresh), 'fresh');
      expect(await hear(peer.old, await peer.old.say(me, 'late')), _refused);
    });
  });

  group('a first message that does not open (L-26)', () {
    /// [p] starts over with a one-time prekey this device never had.
    Future<Uint8List> unopenable(TestParty p) async {
      final [key, ...] = (await p.signal.generateOneTimePreKeys(900, 1)).keys;
      await p.signal.archiveSession(me.snowId, me.deviceId);
      await p.startSession(me, await me.bundle(oneTimePreKey: key));
      return p.say(me, 'lost');
    }

    test('changes neither the identity nor the sessions of the old install', () async {
      expect(await hear(peer.old, await peer.old.say(me, 'hello')), 'hello');
      final before = me.rows(StateKind.session), writes = storage.writes.length;
      expect(await hear(peer.now, await unopenable(peer.now)), isA<SignalProtocolException>());
      expect(await stored(), (1000, 1000, true));
      expect(storage.writes, hasLength(writes));
      expect(me.rows(StateKind.session), before);
      expect(await hear(peer.old, await peer.old.say(me, 'more')), 'more');
    });

    test('of an account not known yet: it is the sender\'s failure, and nothing is recorded', () async {
      expect(await hear(peer.now, await unopenable(peer.now)), isA<SignalProtocolException>());
      expect(await me.manager.attributeFailure(peer.snowId, peer.now.identityKey), isTrue);
      expect(await me.manager.attributeFailure(peer.snowId, peer.old.identityKey), isFalse);
      expect(await stored(), (null, null, false));
    });

    test('a late one of the install the account left does not replace the newer proof', () async {
      expect(await hear(peer.now, await unopenable(peer.now)), isA<SignalProtocolException>());
      expect(await hear(peer.old, await unopenable(peer.old)), isA<SignalProtocolException>());
      expect(await me.manager.attributeFailure(peer.snowId, peer.now.identityKey), isTrue);
      expect(await me.manager.attributeFailure(peer.snowId, peer.old.identityKey), isFalse);
    });

    test('of the new install of a known account: it is the sender\'s failure', () async {
      expect(await hear(peer.old, await peer.old.say(me, 'hello')), 'hello');
      expect(await hear(peer.now, await unopenable(peer.now)), isA<SignalProtocolException>());
      expect(await me.manager.attributeFailure(peer.snowId, peer.now.identityKey), isTrue);
    });

    test('of the install the account left, after a bundle of the new one: not the sender\'s failure', () async {
      expect(await hear(peer.old, await peer.old.say(me, 'hello')), 'hello');
      expect(await me.manager.attributeFailure(peer.snowId, peer.old.identityKey), isTrue);
      await admit(VerifiedIdentityStore(storage), peer.now, 2000); // what createSession and the directory do
      expect(await me.manager.attributeFailure(peer.snowId, peer.old.identityKey), isFalse);
      expect(await me.manager.attributeFailure(peer.snowId, peer.now.identityKey), isTrue);
    });

    test('of the install the account left: refused, not the sender\'s failure', () async {
      expect(await hear(peer.now, await peer.now.say(me, 'fresh')), 'fresh');
      expect(await hear(peer.old, await unopenable(peer.old)), _refused);
      expect(await me.manager.attributeFailure(peer.snowId, peer.old.identityKey), isFalse);
    });
  });

  test('the sessions of the old install go when the new one is admitted, kept ones too (L-05)', () async {
    expect(await hear(peer.old, await peer.old.say(me, 'one')), 'one');
    expect(await peer.old.hear(me, await me.say(peer.old, 'answer')), 'answer');
    final answered = await peer.old.say(me, 'on the active session');
    for (var i = 0; i < SignalLimits.activePerDevice; i++) {
      await peer.old.signal.archiveSession(me.snowId, me.deviceId);
      await peer.old.startSession(me, await me.bundle());
      expect(await hear(peer.old, await peer.old.say(me, 'x')), 'x');
    }
    await me.manager.archivePeerSessions(peer.snowId);
    expect((me.archivedWith(peer.old), me.statesOf(peer.old)), (SignalLimits.activePerDevice, 1));

    expect(await hear(peer.now, await peer.now.say(me, 'fresh')), 'fresh');
    expect((me.activeWith(peer.old), me.archivedWith(peer.old), me.statesOf(peer.old)), (0, 0, 0));
    expect(me.basesOf(peer.old), hasLength(SignalLimits.activePerDevice + 2), reason: 'the hashes stay');
    expect(await hear(peer.old, answered), isA<SignalProtocolException>());
    expect(me.activeWith(peer.now), 1);
  });

  group('the record is gone, the chat was deleted (L-23)', () {
    test('other keys with the latched epoch are refused, the same ones are taken', () async {
      expect(await hear(peer.now, await peer.now.say(me, 'fresh')), 'fresh');
      final store = VerifiedIdentityStore(storage);
      await store.remove(peer.snowId);
      expect(await outcome(admit(store, peer.old, 2000)), _refused);
      expect(await outcome(admit(store, peer.old, 1999)), _refused);
      expect(await outcome(admit(store, peer.now, 2000)), isNull);
      expect(await stored(), (2000, 2000, true));
    });

    test('a record without a digest (build 1031) leaves one when it is removed', () async {
      final store = VerifiedIdentityStore(storage);
      await admit(store, peer.now, 2000);
      storage.data.remove('$_digest${peer.snowId}');
      await store.remove(peer.snowId);
      expect(await outcome(admit(store, peer.old, 2000)), _refused);
      expect(await outcome(admit(store, peer.now, 2000)), isNull);
    });

    for (final (name, prefix) in [('a write that failed', _digest), ('a record of build 1031, which wrote none', null)]) {
      test('the digest is made up for by the next admission of the same keys, after $name', () async {
        final store = VerifiedIdentityStore(storage);
        storage.failWrite = prefix;
        await outcome(admit(store, peer.now, 2000));
        if (prefix == null) storage.data.remove('$_digest${peer.snowId}');
        await admit(store, peer.now, 2000);
        expect(await stored(), (2000, 2000, true));
        await store.remove(peer.snowId);
        expect(await outcome(admit(store, peer.old, 2000)), _refused);
      });
    }

    test('a digest of another epoch says nothing', () async {
      final store = VerifiedIdentityStore(storage);
      await admit(store, peer.now, 2000);
      await store.remove(peer.snowId);
      await store.raiseLatch(peer.snowId, 3000);
      expect(await outcome(admit(store, peer.old, 3000)), isNull);
      expect(await stored(), (3000, 3000, true));
    });
  });
}
