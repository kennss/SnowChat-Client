/// @file        old_signal_store_test.dart
/// @description The store file of builds up to 1031 moves into the database (design 2026-12-22-audit-fixes-design §2.4): a file and a
///              database that build 1031 wrote, older formats, damage, kills at every step, build 1031 installed again, files that do
///              not open, a locked Keychain — and no plaintext or old file stays behind.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-22
/// @lastUpdated 2026-12-22
///
/// @functions
///  - main(): the cases above
///  - _World: the fixture (test/fixtures/signal_store_1031) in a directory of its own, and its other side
///  - _World.check(): every message on its way at the move opens once, copies do not, both directions go on
///  - _seal(): a store file of that build around other content
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:pinenacl/x25519.dart' as nacl;
import 'package:snowchat/core/crypto/double_ratchet.dart';
import 'package:snowchat/core/crypto/identity_binding.dart';
import 'package:snowchat/core/crypto/old_signal_store.dart';
import 'package:snowchat/core/crypto/signal_protocol_service.dart';
import 'package:snowchat/core/crypto/signal_state_records.dart';
import 'package:snowchat/core/crypto/signal_state_store.dart';
import 'package:snowchat/core/crypto/verified_identity_store.dart';
import 'package:snowchat/core/time/trusted_time.dart';

import '../storage/failing_database.dart';
import 'identity_test_support.dart';
import 'memory_state_store.dart';
import 'signal_device.dart';

const String _fixtures = 'test/fixtures/signal_store_1031';

Uint8List _bytes(Object? base64) => base64Decode(base64 as String);

Uint8List _keyOf(InMemorySecureStorage storage) =>
    OldSignalStore.keyOf(hexToBytesStrict(storage.data['signal_identity_private_key']!));

/// [store] as build 1031 writes it: a nonce, then the SecretBox of its JSON.
Uint8List _seal(Map<String, dynamic> store, Uint8List key) {
  final box = nacl.SecretBox(key).encrypt(Uint8List.fromList(utf8.encode(jsonEncode(store))));
  return Uint8List.fromList([...box.nonce, ...box.cipherText]);
}

/// The state of [device] as build 1031 would have it in its file.
Map<String, dynamic> _asOldStore(SignalDevice device) {
  Map<String, dynamic> of(String kind) =>
      {for (final e in device.rows(kind).entries) e.key: jsonDecode(e.value)};
  final bases = <String, List<Object?>>{};
  for (final MapEntry(:key, :value) in of(StateKind.base).entries) {
    final record = value as Map<String, dynamic>;
    (bases['${key.split(':').first}:${record['device']}'] ??= [])
        .add({...record}..removeWhere((k, _) => k == 'device' || k == 'point'));
  }
  return {
    'sessions': of(StateKind.session),
    'archivedSessions': of(StateKind.archive),
    'retainedBaseKeys': bases,
    'signedPreKeys': of(StateKind.spk),
    'oneTimePreKeys': of(StateKind.opk),
    'remoteIdentityKeys': device.rows(StateKind.remote),
    'identityPublicKey': device.rows(StateKind.meta)[identityKeyName],
  };
}

class _World {
  final Directory dir;
  final Map<String, dynamic> json;
  final InMemorySecureStorage storage;
  _World._(this.dir, this.json, this.storage);

  File get file => File('${dir.path}/${OldSignalStore.fileName}');
  File get temporary => File('${file.path}.0badcafe.tmp');
  List<Map<String, dynamic>> get peers => (json['peers'] as List).cast();

  static final String _text = utf8.decode(gzip.decode(File('$_fixtures/world.json.gz').readAsBytesSync()));
  static final List<int> _database = gzip.decode(File('$_fixtures/v28.db.gz').readAsBytesSync());

  /// [database]: with the v28 database, else without one.
  static _World make(Directory parent, String name, {bool database = false}) {
    final json = jsonDecode(_text) as Map<String, dynamic>;
    final w = _World._(Directory('${parent.path}/$name')..createSync(), json,
        InMemorySecureStorage()..data.addAll((json['storage'] as Map).cast()));
    // The fixture's one-time prekeys (1 to 61) were made without the manager, which counts them.
    w.storage.data['signal_next_prekey_id'] = '62';
    File('$_fixtures/signal_session_store.bin').copySync(w.file.path);
    w.temporary.writeAsBytesSync(List.filled(100, 1)); // a write that was cut off
    if (database) File('${w.file.path}.db').writeAsBytesSync(_database);
    return w;
  }

  Map<String, dynamic> get store => OldSignalStore.decode(file.readAsBytesSync(), _keyOf(storage))!;
  set store(Map<String, dynamic> store) => file.writeAsBytesSync(_seal(store, _keyOf(storage)));

  Future<SignalDevice> start({FailingDatabase? faults, bool initialize = true, KeyServer? server}) =>
      SignalDevice.start(storage, file.path, faults: faults, initialize: initialize, server: server);

  bool get anyOldFile => dir.listSync().any((f) => f.path.contains(OldSignalStore.fileName) && !f.path.contains('.db'));

  /// The other side of peer [i], as build 1031 left it.
  Future<SignalProtocolService> peer(int i) async {
    final p = peers[i], store = p['store'] as Map<String, dynamic>;
    Uint8List key(String name) => hexToBytesStrict(store[name] as String);
    final state = MemorySignalStateStore();
    await state.apply(mergeOldStore(store, const []).$1, generation: 0);
    final signal = SignalProtocolService(
      identityStore: VerifiedIdentityStore(InMemorySecureStorage()..data.addAll((p['storage'] as Map).cast())),
      stateStore: state,
    )
      ..setIdentityKeyPair(key('identityPublicKey'), key('identityPrivateKey'))
      ..setSigningKey(key('identitySigningKeySeed'), key('identityVerifyKey'))
      ..setRegistrationId(store['registrationId'] as int);
    // The app signs its binding at each start; the store does not hold it.
    final account = await TestParty.create(seedByte: p['seedByte'] as int, deviceId: p['deviceId'] as String);
    final ik = key('identityPublicKey'), edKey = key('identityVerifyKey');
    signal.setLocalIdentityBinding(LocalIdentityBinding(
      snowId: account.snowId,
      accountPublicKey: account.accountPub,
      deviceId: account.deviceId,
      epoch: testEpoch,
      identityKey: ik,
      ed25519: edKey,
      signature: account.bindingFor(epoch: testEpoch, ikOverride: ik, edOverride: edKey).signature,
    ));
    return signal;
  }

  Future<Object?> open(SignalDevice me, Map<String, dynamic> from, Object? ciphertext) {
    final bytes = _bytes(ciphertext), ik = _bytes(from['identityKey']);
    return outcome(() async {
      return utf8.decode(await me.signal.decryptMessage(
        senderId: from['snowId'] as String,
        deviceId: from['deviceId'] as String,
        ciphertext: bytes,
        messageType: me.signal.resolveSealedMessageType(bytes, ik),
        certifiedIdentityKey: ik,
        envelopeDeviceId: from['deviceId'] as String,
      ));
    }());
  }

  Future<Uint8List> say(SignalDevice me, Map<String, dynamic> to, String text) async => (await me.manager.encrypt(
      to['snowId'] as String, to['deviceId'] as String, Uint8List.fromList(utf8.encode(text))))['ciphertext'] as Uint8List;

  static Future<Object?> openAt(SignalProtocolService peer, SignalDevice from, Uint8List ciphertext) => outcome(() async {
        return utf8.decode(await peer.decryptMessage(
          senderId: from.snowId,
          deviceId: from.deviceId,
          ciphertext: ciphertext,
          messageType: peer.resolveSealedMessageType(ciphertext, from.identityKey),
          certifiedIdentityKey: from.identityKey,
          envelopeDeviceId: from.deviceId,
        ));
      }());

  /// What is not as before the move.
  Future<List<String>> check(SignalDevice me) async {
    final wrong = <String>[];
    for (var i = 0; i < peers.length; i++) {
      final p = peers[i], at = '${p['kind']} $i';
      List<Map<String, dynamic>> list(String name) => (p[name] as List).cast();
      for (final o in list('opened')) {
        final kept = me.signal.openedFor(_bytes(o['k']));
        if (kept == null || utf8.decode(kept) != o['t']) wrong.add('$at: an opened plaintext is gone');
      }
      for (final s in list('seen')) {
        if (await open(me, p, s['c']) is String) wrong.add('$at: a copy opened again');
      }
      for (final m in list('pending')..shuffle(Random(i))) {
        final got = await open(me, p, m['c']);
        if (got != m['t']) wrong.add('$at: ${m['t']} -> $got');
        if (await open(me, p, m['c']) is String) wrong.add('$at: ${m['t']} opened twice');
      }
      final other = await peer(i);
      if (await me.signal.hasSession(p['snowId'] as String, p['deviceId'] as String)) {
        final got = await openAt(other, me, await say(me, p, 'after $i'));
        if (got != 'after $i') wrong.add('$at: the peer cannot open the next message: $got');
      } else if (!(p['kind'] as String).toLowerCase().contains('archived')) {
        wrong.add('$at: the session is gone');
      }
      if (p['toPeer'] != null) {
        final got = await openAt(other, me, _bytes(p['toPeer']));
        if (got != 'to peer $i') wrong.add('$at: the peer cannot open what was sent before: $got');
      }
      final back = (await other.encryptMessage(
          recipientId: me.snowId,
          deviceId: me.deviceId,
          plaintext: Uint8List.fromList(utf8.encode('back $i'))))['ciphertext'] as Uint8List;
      final got = await open(me, p, base64Encode(back));
      if (got != 'back $i') wrong.add('$at: the next message of the peer: $got');
    }
    final fresh = json['fresh'] as Map<String, dynamic>, got = await open(me, fresh, fresh['c']);
    if (got != 'fresh') wrong.add('the account not known yet: $got');
    return wrong;
  }
}

class _Stop implements Exception {}

void main() {
  late Directory dir;
  quiet();
  setUp(() => dir = Directory.systemTemp.createTempSync('old_store'));
  tearDown(() {
    TrustedTime.reset();
    dir.deleteSync(recursive: true);
  });

  group('a file of build 1031', () {
    test('with its database: everything goes on, the files are gone, the next run needs neither', () async {
      final w = _World.make(dir, 'a', database: true);
      var me = await w.start();
      expect(me.raw.userVersion, 29);
      expect(w.anyOldFile, isFalse);
      expect(await w.check(me), isEmpty);
      me = await w.start();
      for (final p in w.peers) {
        for (final m in (p['pending'] as List).cast<Map>()) {
          expect(await w.open(me, p, m['c']), isNot(isA<String>()));
        }
      }
      me.kill();
    });

    test('what it holds is in the database: each kind, with its dates', () async {
      final w = _World.make(dir, 'a');
      final old = w.store;
      final me = await w.start();
      Map<String, dynamic> of(String name) => (old[name] as Map).cast();
      expect(me.rows(StateKind.session).keys, unorderedEquals(of('sessions').keys));
      expect(me.rows(StateKind.archive).keys, unorderedEquals(of('archivedSessions').keys));
      for (final MapEntry(:key, :value) in of('archivedSessions').entries) {
        final moved = jsonDecode(me.rows(StateKind.archive)[key]!) as List;
        expect([for (final a in moved) (a as Map)['archivedAt']], [for (final a in value as List) (a as Map)['archivedAt']]);
      }
      final bases = {
        for (final v in me.rows(StateKind.base).values)
          (jsonDecode(v) as Map)['hash']: jsonDecode(v) as Map<String, dynamic>,
      };
      for (final MapEntry(:key, :value) in of('retainedBaseKeys').entries) {
        for (final b in (value as List).cast<Map>()) {
          final moved = bases.remove(b['hash'])!;
          expect(moved['createdAt'], b['createdAt']);
          expect(moved['seen'], b['seen']);
          expect(moved['device'], key.split(':')[1]);
          expect(moved['point'], isNotNull, reason: 'its session is still there: the second name is made (L-04)');
        }
      }
      expect(bases, isEmpty);
      expect(me.rows(StateKind.remote), of('remoteIdentityKeys'));
      expect(me.rows(StateKind.opened).keys, unorderedEquals([for (final o in old['openedJournal'] as List) (o as Map)['k']]));
      expect(me.rows(StateKind.spk).keys, containsAll(of('signedPreKeys').keys));
      final moved = [
        for (final e in me.rows(StateKind.opk).entries) if ((jsonDecode(e.value) as Map)['batch'] == PreKeyBatch.moved) e.key,
      ];
      expect(moved, unorderedEquals(of('oneTimePreKeys').keys));
      expect(me.signal.debugBatches.first.state, PreKeyBatchState.confirmed);
      me.kill();
    });

    test('killed at each step of the move, then started again', () async {
      for (final step in ['read', 'merged', 'committed', 'deleted']) {
        final w = _World.make(dir, step);
        var me = await w.start(initialize: false);
        me.oldStore.onStep = (s) {
          if (s == step) {
            me.faults.die();
            throw _Stop();
          }
        };
        await expectLater(me.manager.initialize(), throwsA(isA<SignalNotReady>()), reason: step);
        expect(w.file.existsSync(), step != 'deleted');
        me = await w.start();
        expect(await w.check(me), isEmpty, reason: step);
        expect(w.anyOldFile, isFalse);
        me.kill();
      }
    });

    for (final kill in [true, false]) {
      test('${kill ? 'killed' : 'the disk fails'} at a write or at the commit of the move', () async {
        for (final (at, after) in [
          (FaultAt.write, 0), (FaultAt.write, 60), (FaultAt.write, 150), //
          (FaultAt.beforeCommit, 0), (FaultAt.afterCommit, 0),
        ]) {
          final w = _World.make(dir, '${at.name}$after');
          var me = await w.start(initialize: false);
          await me.db.customSelect('SELECT 1').get(); // the schema has its own writes
          me.faults.arm(at, after: after, kill: kill);
          await expectLater(me.manager.initialize(), throwsA(isA<SignalNotReady>()));
          expect(me.faults.fired, 1);
          expect(me.manager.isInitialized, isFalse);
          expect(w.file.existsSync(), isTrue);
          if (kill) {
            me = await w.start();
          } else {
            await me.manager.initialize();
          }
          expect(await w.check(me), isEmpty, reason: '$at $after');
          expect(w.anyOldFile, isFalse);
          me.kill();
        }
      });
    }

    test('it comes back, or could not be deleted: it is known, the newer state stays', () async {
      final w = _World.make(dir, 'a');
      var me = await w.start(initialize: false);
      me.oldStore.onStep = (s) {
        if (s == 'committed') Process.runSync('chmod', ['500', w.dir.path]);
        if (s == 'deleted') Process.runSync('chmod', ['700', w.dir.path]);
      };
      await me.manager.initialize();
      expect(w.file.existsSync(), isTrue, reason: 'the directory was read-only');
      final p = w.peers.first, other = await w.peer(0);
      final sent = [for (var i = 0; i < 3; i++) await w.say(me, p, '$i')];
      me = await w.start();
      expect(w.anyOldFile, isFalse);
      sent.add(await w.say(me, p, '3'));
      for (var i = 0; i < sent.length; i++) {
        expect(await _World.openAt(other, me, sent[i]), '$i');
      }
      me.kill();
    });

    test('only what a cut-off delete left is there: it goes too', () async {
      final w = _World.make(dir, 'a');
      final me = await w.start(initialize: false);
      w.file.deleteSync();
      await me.manager.initialize();
      expect(w.anyOldFile, isFalse);
      me.kill();
    });
  });

  group('build 1031 was installed again after the move', () {
    test('its new file is merged: nothing moved before is lost', () async {
      final w = _World.make(dir, 'a');
      var me = await w.start();
      final prekeys = me.rows(StateKind.opk), sessions = me.rows(StateKind.session);
      me.kill();
      File('$_fixtures/reinstalled.bin').copySync(w.file.path);
      final added = (w.store['sessions'] as Map).keys.cast<String>();
      me = await w.start();
      expect(w.anyOldFile, isFalse);
      expect(me.rows(StateKind.session), {...sessions, for (final k in added) k: isNotEmpty});
      expect(me.rows(StateKind.opk).keys, containsAll(prekeys.keys));
      expect(me.rows(StateKind.spk).keys, containsAll(['1', '3']));
      expect(await w.check(me), isEmpty);
      me.kill();
    });

    test('sessions with one device on both sides: the file\'s is used, both open what is on its way', () async {
      final storage = InMemorySecureStorage(), path = '${dir.path}/here', peer = await testPeer(1, opkCount: 2);
      var me = await SignalDevice.start(storage, path);
      final keys = (await me.signal.generateOneTimePreKeys(1, 3)).keys;
      storage.data['signal_next_prekey_id'] = '4';
      await me.signal.preKeysAnswered(signedPreKeyId: 1, batch: 1, accepted: true);
      await peer.startSession(me, await me.bundle(oneTimePreKey: keys[0]));
      final first = await peer.say(me, 'first'), late = await peer.say(me, 'late');
      expect(await me.hear(peer, first, as: envelopeKey(1)), 'first');
      final unused = await testPeer(2);
      await unused.startSession(me, await me.bundle(oneTimePreKey: keys[1]));
      final toOldKey = await unused.say(me, 'to a key of before');
      me.kill();

      // The old build starts empty, under the same identity.
      final again = await SignalDevice.start(storage, '${dir.path}/there');
      await again.signal.generateSignedPreKey(7);
      final newKeys = (await again.signal.generateOneTimePreKeys(500, 2)).keys;
      await peer.signal.archiveSession(me.snowId, me.deviceId);
      await peer.startSession(again, await again.bundle(oneTimePreKey: newKeys[0]));
      final newFirst = await peer.say(again, 'new first'), newLate = await peer.say(again, 'new late');
      expect(await again.hear(peer, newFirst), 'new first');
      File(path).writeAsBytesSync(_seal(_asOldStore(again), _keyOf(storage)));
      again.kill();

      me = await SignalDevice.start(storage, path);
      expect((me.activeWith(peer), me.archivedWith(peer)), (1, 1));
      expect(me.basesOf(peer), hasLength(2));
      expect(utf8.decode(me.signal.openedFor(envelopeKey(1))!), 'first');
      expect(await me.hear(peer, late), 'late');
      expect(await me.hear(peer, newLate), 'new late');
      for (final copy in [first, newFirst]) {
        expect(await outcome(me.hear(peer, copy)), isA<DuplicatePreKeyMessageException>());
      }
      expect(await me.hear(unused, toOldKey), 'to a key of before');
      expect(await peer.hear(me, await me.say(peer, 'on the new one')), 'on the new one');
      expect(me.signal.debugBatches.map((b) => b.state), [PreKeyBatchState.replaced, PreKeyBatchState.confirmed]);
      expect(me.signal.hasOneTimePreKey(501), isTrue);
      me.kill();
    });
  });

  group('older formats and damage', () {
    test('one session as an object, no dates of prekeys, no mark of a hash without a session', () async {
      final w = _World.make(dir, 'a');
      final store = w.store;
      final sessions = store['sessions'] as Map;
      var single = 0;
      for (final MapEntry(:key, :value) in sessions.entries.toList()) {
        if (value case [final one]) {
          sessions[key] = one;
          single++;
        }
      }
      expect(single, greaterThan(10));
      store.remove('signedPreKeyMeta');
      for (final list in (store['retainedBaseKeys'] as Map).values) {
        for (final b in list as List) {
          (b as Map).remove('hashOnly');
        }
      }
      w.store = store;
      final me = await w.start();
      expect(await w.check(me), isEmpty);
      me.kill();
    });

    test('parts that builds before them did not write are missing', () async {
      final w = _World.make(dir, 'a');
      w.store = {
        for (final name in ['sessions', 'signedPreKeys', 'oneTimePreKeys', 'remoteIdentityKeys', 'identityPublicKey'])
          name: w.store[name],
      };
      final me = await w.start();
      final p = w.peers.first;
      expect(p['kind'], 'active');
      for (final m in (p['pending'] as List).cast<Map>()) {
        expect(await w.open(me, p, m['c']), m['t']);
      }
      expect(await _World.openAt(await w.peer(0), me, await w.say(me, p, 'on')), 'on');
      me.kill();
    });

    test('broken items are left out, one by one', () async {
      final w = _World.make(dir, 'a');
      final store = w.store;
      Map<String, dynamic> part(String name) => store[name] as Map<String, dynamic>;
      part('sessions')
        ..['snowbroken:1'] = {'nonsense': true}
        ..['no device'] = <Object?>[];
      final good = part('sessions').keys.first;
      part('sessions')[good] = [{'rootKey': 'zz'}, ...part('sessions')[good] as List];
      part('archivedSessions')['snowbroken:1'] = [{'archivedAt': 'yesterday'}];
      part('retainedBaseKeys')['snowbroken:1'] = [{'hash': 5}, 7];
      part('oneTimePreKeys')
        ..['99999'] = 'x'
        ..['no number'] = part('oneTimePreKeys').values.first;
      part('signedPreKeys')['88888'] = {'privateKey': '00', 'publicKey': '00', 'signature': ''};
      part('remoteIdentityKeys')['snowbroken'] = 'abc';
      (store['openedJournal'] as List)..insert(0, {'k': 'x'})..add('y');
      w.store = store;
      final me = await w.start();
      expect(await w.check(me), isEmpty);
      final all = me.raw.select("SELECT count(*) n FROM signal_state WHERE key LIKE 'snowbroken%' OR key IN "
          "('no device', '99999', '88888', 'no number', 'x')");
      expect(all.single['n'], 0);
      me.kill();
    });
  });

  group('a file that does not open', () {
    final damages = <String, void Function(_World w)>{
      'one byte changed': (w) => w.file.writeAsBytesSync(w.file.readAsBytesSync()..[5000] ^= 1),
      'cut short': (w) => w.file.writeAsBytesSync(w.file.readAsBytesSync().sublist(0, 9000)),
      'empty': (w) => w.file.writeAsBytesSync(const []),
      'shorter than a nonce': (w) => w.file.writeAsBytesSync(const [1, 2, 3]),
      'not JSON inside': (w) {
        final box = nacl.SecretBox(_keyOf(w.storage)).encrypt(Uint8List.fromList(utf8.encode('[1, 2]')));
        w.file.writeAsBytesSync([...box.nonce, ...box.cipherText]);
      },
      'of another identity': (w) => w.file.writeAsBytesSync(_seal(w.store, Uint8List(32)..[0] = 1)),
      // What an attacker with write access to the app's files could plant (SC-23).
      'planted, not encrypted': (w) => w.file.writeAsStringSync(jsonEncode(w.store)),
    };
    for (final MapEntry(key: name, value: damage) in damages.entries) {
      test('$name: left as it is, nothing of it is used, and the app works', () async {
        final w = _World.make(dir, 'a');
        damage(w);
        final before = w.file.readAsBytesSync();
        var me = await w.start();
        expect(me.manager.isInitialized, isTrue);
        expect(w.file.readAsBytesSync(), before);
        for (final kind in [StateKind.session, StateKind.archive, StateKind.base, StateKind.opened, StateKind.remote]) {
          expect(me.rows(kind), isEmpty, reason: kind);
        }
        final peer = await testPeer(1);
        await me.connect(peer);
        expect(await peer.hear(me, await me.say(peer, 'x')), 'x');
        me = await w.start();
        expect(await me.hear(peer, await peer.say(me, 'y')), 'y');
        expect(w.file.readAsBytesSync(), before);
        me.kill();
      });
    }

    final start = DateTime.utc(2026, 12, 22, 12);

    /// Clocks of the phone and the server ([server] null: not seen in this run).
    void clocks({required Duration phone, Duration? server}) {
      TrustedTime.reset();
      TrustedTime.phone = () => start.add(phone);
      if (server != null) TrustedTime.sawServer(start.add(server).millisecondsSinceEpoch);
    }

    Future<_World> refused() async {
      final w = _World.make(dir, 'a');
      w.file.writeAsBytesSync(const [1, 2, 3]);
      return w;
    }

    test('deleted 16 days after it was first seen, over restarts, with its temporary files', () async {
      final w = await refused();
      clocks(phone: Duration.zero, server: Duration.zero);
      var me = await w.start();
      await me.signal.sweep();
      clocks(phone: const Duration(days: 15, hours: 23), server: const Duration(days: 15, hours: 23));
      me = await w.start();
      await me.signal.sweep();
      expect(w.file.existsSync() && w.temporary.existsSync(), isTrue);
      clocks(phone: const Duration(days: 16, minutes: 1), server: const Duration(days: 16, minutes: 1));
      await me.signal.sweep();
      expect(w.anyOldFile, isFalse);
      expect(me.rows(StateKind.meta).keys, isNot(contains('refusedFile')));
      me.kill();
    });

    test('one clock alone does not delete it: the phone\'s ahead, or no server time in this run', () async {
      final w = await refused();
      clocks(phone: Duration.zero, server: Duration.zero);
      final me = await w.start();
      for (final (phone, server) in [
        (const Duration(days: 400), const Duration(days: 1)),
        (const Duration(days: 1), const Duration(days: 400)),
        (const Duration(days: 400), null),
      ]) {
        clocks(phone: phone, server: server);
        await me.signal.sweep();
        expect(w.file.existsSync(), isTrue, reason: '$phone $server');
      }
      me.kill();
    });

    test('first seen with a clock nobody confirmed: the 16 days begin with the server\'s time', () async {
      final w = await refused();
      clocks(phone: const Duration(days: -300)); // the phone's clock is long past, and the server was not reached
      final me = await w.start();
      clocks(phone: Duration.zero, server: Duration.zero);
      await me.signal.sweep();
      expect(w.file.existsSync(), isTrue);
      clocks(phone: const Duration(days: 15), server: const Duration(days: 15));
      await me.signal.sweep();
      expect(w.file.existsSync(), isTrue);
      clocks(phone: const Duration(days: 17), server: const Duration(days: 17));
      await me.signal.sweep();
      expect(w.file.existsSync(), isFalse);
      me.kill();
    });

    test('another file in its place has its own 16 days', () async {
      final w = await refused();
      clocks(phone: Duration.zero, server: Duration.zero);
      await w.start();
      w.file.writeAsBytesSync(const [4, 5, 6]);
      clocks(phone: const Duration(days: 10), server: const Duration(days: 10));
      final me = await w.start();
      clocks(phone: const Duration(days: 17), server: const Duration(days: 17));
      await me.signal.sweep();
      expect(w.file.existsSync(), isTrue);
      clocks(phone: const Duration(days: 27), server: const Duration(days: 27));
      await me.signal.sweep();
      expect(w.file.existsSync(), isFalse);
      me.kill();
    });

    test('one that opens takes its place: it moves', () async {
      final w = await refused();
      await w.start();
      File('$_fixtures/signal_session_store.bin').copySync(w.file.path);
      final me = await w.start();
      expect(await w.check(me), isEmpty);
      expect(me.rows(StateKind.meta).keys, isNot(contains('refusedFile')));
      expect(w.anyOldFile, isFalse);
      me.kill();
    });

    test('it goes with the sessions when they are cleared', () async {
      final w = await refused();
      final me = await w.start();
      await me.signal.clearAllSessions();
      expect(w.anyOldFile, isFalse);
      me.kill();
    });
  });

  group('the device cannot read now', () {
    for (final (name, lock, unlock) in <(String, void Function(_World), void Function(_World))>[
      (
        'the Keychain is locked',
        (w) => w.storage.failReadsFor.addAll(w.storage.data.keys.where((k) => k.startsWith('signal_'))),
        (w) => w.storage.failReadsFor.clear()
      ),
      (
        'the file is locked',
        (w) => Process.runSync('chmod', ['000', w.file.path]),
        (w) => Process.runSync('chmod', ['600', w.file.path])
      ),
    ]) {
      test('$name: not ready, no new keys are made or sent, and all is there later', () async {
        final w = _World.make(dir, 'a');
        final server = KeyServer()..preKeyCount = {'count': 0, 'hasEd25519': true, 'hasIdentityBinding': true};
        final before = Map.of(w.storage.data);
        lock(w);
        final me = await w.start(initialize: false, server: server);
        await me.db.customSelect('SELECT 1').get();
        await expectLater(me.manager.initialize(), throwsA(isA<SignalNotReady>()));
        await me.manager.checkPreKeyCount();
        await expectLater(me.manager.uploadPreKeys(), throwsA(isA<SignalNotReady>()));
        expect(server.uploads, isEmpty);
        expect(w.storage.data, before);
        expect(me.raw.select('SELECT * FROM signal_state'), isEmpty, reason: 'not even a note that it does not open');
        unlock(w);
        server.preKeyCount = null;
        await me.manager.initialize();
        expect(await w.check(me), isEmpty);
        expect(w.anyOldFile, isFalse);
        me.kill();
      });
    }
  });

  test('no plaintext that was handled is left, and nothing of the old file', () async {
    final w = _World.make(dir, 'a');
    final me = await w.start();
    final p = w.peers.firstWhere((p) => p['kind'] == 'opened');
    final kept = (p['opened'] as List).cast<Map>().single;
    expect(me.rows(StateKind.opened).keys, contains(bytesToHexKey(_bytes(kept['k']))));

    final peer = await testPeer(1);
    await me.connect(peer);
    await peer.hear(me, await me.say(peer, 'said by this device'));
    final handled = envelopeKey(1), waiting = envelopeKey(2);
    await me.hear(peer, await peer.say(me, 'heard and stored'), as: handled);
    await me.hear(peer, await peer.say(me, 'heard and waiting'), as: waiting);
    me.signal
      ..forgetOpened(handled)
      ..forgetOpened(_bytes(kept['k']));
    await pumpEventQueue();

    final values = [for (final r in me.raw.select('SELECT value FROM signal_state')) r['value'] as String].join('\n');
    bool holds(String text) => values.contains(text) || values.contains(base64Encode(utf8.encode(text)));
    expect(holds('said by this device'), isFalse);
    expect(holds('heard and stored'), isFalse);
    expect(holds(kept['t'] as String), isFalse);
    expect(holds('heard and waiting'), isTrue, reason: 'opened and not handled: kept until it is');
    // The database is the only file (encrypted in the app).
    expect([for (final f in w.dir.listSync()) if (!f.path.startsWith('${w.file.path}.db')) f.path], isEmpty);
    me.kill();
  });

  test('a message opened before the move and not handled: its plaintext is found, by its copy', () async {
    final w = _World.make(dir, 'a');
    final me = await w.start();
    final p = w.peers.firstWhere((p) => p['kind'] == 'opened');
    final kept = (p['opened'] as List).cast<Map>().single;
    final message = (p['seen'] as List).cast<Map>().firstWhere((m) => m['t'] == kept['t']);
    expect(await w.open(me, p, message['c']), isA<DuplicateMessageException>());
    expect(utf8.decode(me.signal.openedFor(_bytes(kept['k']))!), kept['t']);
    me.kill();
  });
}
