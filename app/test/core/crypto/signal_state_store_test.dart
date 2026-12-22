/// @file        signal_state_store_test.dart
/// @description The Signal state in the database (design 2026-12-22-audit-fixes-design §2): an operation returns once its step is
///              committed. Failed and unclear commits, a process killed at every commit boundary, operations beside a clear, and a
///              random model of traffic, faults and restarts.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-22
/// @lastUpdated 2026-12-22
///
/// @functions
///  - main(): the cases above
///  - _killedAtEveryCommit(): run an operation again and again, killed at one commit after the other
///  - _Scene: a device and a peer that have talked
///  - _Model: one random run — nothing sent or received is lost, nothing opens twice
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:snowchat/core/crypto/double_ratchet.dart';
import 'package:snowchat/core/crypto/signal_protocol_service.dart';
import 'package:snowchat/core/crypto/signal_state_store.dart';
import 'package:snowchat/core/errors/device_failure.dart';
import 'package:snowchat/core/time/trusted_time.dart';
import 'package:sqlite3/sqlite3.dart' as sql;

import '../storage/failing_database.dart';
import 'identity_test_support.dart';
import 'signal_device.dart';

/// A device and a peer that have exchanged a message each way.
class _Scene {
  final InMemorySecureStorage storage;
  final String path;
  final TestParty peer;
  final KeyServer server;
  SignalDevice me;
  _Scene(this.storage, this.path, this.peer, this.server, this.me);

  static Future<_Scene> make(String path) async {
    final storage = InMemorySecureStorage(), peer = await testPeer(1), server = KeyServer();
    server.parties[peer.snowId] = peer;
    final me = await SignalDevice.start(storage, path, server: server);
    await me.connect(peer);
    expect(await peer.hear(me, await me.say(peer, 'hello')), 'hello');
    expect(await me.hear(peer, await peer.say(me, 'hi')), 'hi');
    return _Scene(storage, path, peer, server, me);
  }

  Future<void> restart() async => me = await SignalDevice.start(storage, path, server: server);

  /// Both directions go on.
  Future<void> talk() async {
    if (!await me.signal.hasSession(peer.snowId, peer.deviceId)) await me.connect(peer);
    expect(await peer.hear(me, await me.say(peer, 'on')), 'on');
    expect(await me.hear(peer, await peer.say(me, 'and on')), 'and on');
  }

  /// [ciphertext], delivered again after a failure: it opens, or it was opened and its plaintext is kept.
  Future<void> delivered(Uint8List ciphertext, String text, Uint8List key) async {
    final got = await outcome(me.hear(peer, ciphertext, as: key));
    if (got == text) return;
    expect(got, anyOf(isA<DuplicateMessageException>(), isA<DuplicatePreKeyMessageException>()));
    expect(utf8.decode(me.signal.openedFor(key)!), text);
  }
}

/// [run] in a new scene each time, killed before and after its first commit, its second, … Then the app starts again
/// and [check] looks at what is left, knowing how many commits had happened. Returns the number of commits [run] makes.
Future<int> _killedAtEveryCommit<T>(
  Directory dir, {
  required Future<T> Function(_Scene scene) prepare,
  required Future<void> Function(_Scene scene, T prepared) run,
  required Future<void> Function(_Scene scene, T prepared, int commits) check,
}) async {
  final all = <int>[];
  for (final at in [FaultAt.beforeCommit, FaultAt.afterCommit]) {
    for (var n = 0;; n++) {
      final scene = await _Scene.make('${dir.path}/${at.name}$n');
      final prepared = await prepare(scene);
      final faults = scene.me.faults..arm(at, after: n, kill: true);
      await Future.any([outcome(run(scene, prepared)), faults.killed]);
      final killed = faults.dead;
      await scene.restart();
      await check(scene, prepared, killed && at == FaultAt.afterCommit ? n + 1 : n);
      scene.me.kill();
      if (!killed) {
        all.add(n);
        break;
      }
    }
  }
  expect(all[0], all[1]);
  return all[0];
}

bool _deviceFailed(Object e) => e is SignalStoreUnavailable || e is SignalNotReady || e is Killed;

/// One random run of a device with three peers: messages both ways out of order, resets of either side, a disk that
/// fails, kills, and several operations at once. A message not acknowledged is delivered again.
class _Model {
  final int seed;
  final String path;
  final InMemorySecureStorage storage;
  final Random random;
  final List<TestParty> peers;

  /// What the server hands out for this device: made once, it does not learn of later keys.
  final Map<String, dynamic> bundle;
  final List<Map<String, dynamic>> oneTimePreKeys;
  SignalDevice me;

  _Model(this.seed, this.path, this.storage, this.peers, this.me, this.bundle, this.oneTimePreKeys)
      : random = Random(seed);

  int messages = 0, restarts = 0, failures = 0, fromJournal = 0;
  int _resets = 0, _nextOneTimePreKey = 0;
  late final List<List<(int, String, Uint8List)>> toMe = [for (final _ in peers) []];
  late final List<List<(String, Uint8List)>> toPeer = [for (final _ in peers) []];
  final Set<String> sent = {}, received = {};
  final List<String> wrong = [];

  /// The parties of the other side do one thing at a time.
  late final List<Future<void>> _peerLanes = [for (final _ in peers) Future.value()];
  Future<void> _atPeer(int i, Future<void> Function() run) => _peerLanes[i] = _peerLanes[i].then((_) => run());

  /// The operations of a killed run never report: what they took is delivered again.
  int _run = 0;
  final List<(int, (int, String, Uint8List))> _taken = [];

  static Future<_Model> start(Directory dir, int seed) async {
    final storage = InMemorySecureStorage(), path = '${dir.path}/model$seed';
    final peers = [for (var i = 1; i <= 3; i++) await testPeer(i)];
    final me = await SignalDevice.start(storage, path);
    final keys = (await me.signal.generateOneTimePreKeys(1, 20)).keys;
    final model = _Model(seed, path, storage, peers, me, await me.bundle(), keys);
    for (var i = 0; i < peers.length; i++) {
      if (i.isEven) {
        await me.connect(peers[i]);
        await model._say(i);
        await model._peerHears(i);
      } else {
        await peers[i].startSession(me, model._bundle());
        await model._peerSays(i);
        await model._hear(i);
      }
    }
    return model;
  }

  Map<String, dynamic> _bundle() => {
        ...bundle,
        'oneTimePreKey': ?(_nextOneTimePreKey < oneTimePreKeys.length ? oneTimePreKeys[_nextOneTimePreKey++] : null),
      };

  Future<void> _restart() async {
    restarts++;
    _run++;
    for (final (i, m) in _taken) {
      toMe[i].add(m);
    }
    _taken.clear();
    me = await SignalDevice.start(storage, path);
  }

  Future<void> _say(int i) async {
    final text = 's${messages++}', run = _run;
    try {
      if (!await me.signal.hasSession(peers[i].snowId, peers[i].deviceId)) await me.connect(peers[i]);
      final ciphertext = await me.say(peers[i], text);
      if (run == _run) toPeer[i].add((text, ciphertext));
    } catch (e) {
      if (run != _run) return;
      failures++;
      // A reset came between the two.
      if (!_deviceFailed(e) && !'$e'.contains('No session for')) wrong.add('$seed send: $e');
    }
  }

  Future<void> _hear(int i, {bool diesBeforeStored = false}) async {
    if (toMe[i].isEmpty) return;
    final message = toMe[i].removeAt(random.nextInt(min(6, toMe[i].length)));
    final (id, text, ciphertext) = message;
    final run = _run, key = envelopeKey(id);
    _taken.add((i, message));
    String got;
    try {
      got = await me.hear(peers[i], ciphertext, as: key);
      if (run != _run) return;
    } catch (e) {
      if (run != _run) return;
      if (_deviceFailed(e)) {
        failures++;
        _taken.removeWhere((t) => identical(t.$2.$3, ciphertext));
        toMe[i].add(message);
        return;
      }
      final kept = me.signal.openedFor(key);
      if (kept == null) {
        wrong.add('$seed lost $text: $e');
        _taken.removeWhere((t) => identical(t.$2.$3, ciphertext));
        return;
      }
      fromJournal++;
      got = utf8.decode(kept);
    }
    _taken.removeWhere((t) => identical(t.$2.$3, ciphertext));
    if (got != text) wrong.add('$seed wrong text');
    if (diesBeforeStored) {
      toMe[i].add(message); // not acknowledged
      return;
    }
    received.add(text);
    me.signal.forgetOpened(key);
  }

  Future<void> _peerSays(int i) => _atPeer(i, () async {
        final text = 'r${messages++}';
        sent.add(text);
        toMe[i].add((messages, text, await peers[i].say(me, text)));
      });

  Future<void> _peerHears(int i) => _atPeer(i, () async {
        if (toPeer[i].isEmpty) return;
        final (text, ciphertext) = toPeer[i].removeAt(random.nextInt(min(6, toPeer[i].length)));
        final got = await outcome(peers[i].hear(me, ciphertext));
        if (got != text) wrong.add('$seed the peer cannot open $text: $got');
      });

  Future<void> _reset(int i) async {
    if (_resets++ >= 6) return;
    if (random.nextBool()) {
      final e = await outcome(() async {
        await me.signal.archiveSessionsOf(peers[i].snowId);
        await me.connect(peers[i]);
      }());
      if (e == null) return;
      failures++;
      if (!_deviceFailed(e)) wrong.add('$seed reset: $e');
    } else {
      await _atPeer(i, () async {
        await peers[i].signal.archiveSession(me.snowId, me.deviceId);
        await peers[i].startSession(me, _bundle());
      });
    }
  }

  Future<void> _step() {
    final i = random.nextInt(peers.length);
    return switch (random.nextInt(12)) {
      0 || 1 || 2 => _say(i),
      3 || 4 || 5 => _peerSays(i),
      6 || 7 || 8 => _hear(i, diesBeforeStored: random.nextInt(5) == 0),
      9 || 10 => _peerHears(i),
      _ => _reset(i),
    };
  }

  static const _places = [FaultAt.write, FaultAt.write, FaultAt.beforeCommit, FaultAt.afterCommit, FaultAt.read];

  Future<void> run(int steps) async {
    for (var s = 0; s < steps; s++) {
      if (random.nextInt(4) == 0) {
        me.faults.arm(_places[random.nextInt(5)],
            after: random.nextInt(5),
            times: 1 + random.nextInt(3),
            kill: random.nextInt(3) == 0,
            error: const [diskFull, databaseBusy, diskError][random.nextInt(3)]);
      }
      await Future.any([
        Future.wait([for (var k = random.nextInt(5); k >= 0; k--) _step()]),
        me.faults.killed,
      ]).timeout(const Duration(seconds: 20));
      if (me.faults.dead || random.nextInt(25) == 0) {
        await _restart();
      } else if (random.nextInt(3) == 0) {
        me.faults.disarm();
      }
    }
    await _restart();
    // Everything on its way arrives, and every conversation goes on.
    for (var i = 0; i < peers.length; i++) {
      while (toPeer[i].isNotEmpty) {
        await _peerHears(i);
      }
      for (var tries = 0; toMe[i].isNotEmpty && tries < 400; tries++) {
        await _hear(i);
      }
      if (toMe[i].isNotEmpty) wrong.add('$seed ${toMe[i].length} messages never opened');
      await _say(i);
      await _peerHears(i);
      await _peerSays(i);
      await _hear(i);
    }
    final missing = sent.difference(received);
    if (missing.isNotEmpty) wrong.add('$seed never received: $missing');
    me.kill();
  }
}

/// Secure storage whose reads for some keys wait.
class _SlowStorage extends InMemorySecureStorage {
  String? slowFor;
  final Completer<void> release = Completer<void>();

  @override
  Future<String?> read(String key) async {
    if (slowFor != null && key.contains(slowFor!)) await release.future;
    return super.read(key);
  }
}

void main() {
  late Directory dir;
  quiet();
  setUp(() => dir = Directory.systemTemp.createTempSync('signal_state'));
  tearDown(() {
    TrustedTime.reset();
    dir.deleteSync(recursive: true);
  });

  group('a commit that fails', () {
    const places = [FaultAt.begin, FaultAt.write, FaultAt.beforeCommit, FaultAt.afterCommit];

    for (final at in places) {
      test('${at.name}: a send gives no ciphertext, the next one opens', () async {
        final s = await _Scene.make('${dir.path}/a');
        s.me.faults.arm(at);
        await expectLater(s.me.say(s.peer, 'lost'), throwsA(isA<SignalStoreUnavailable>()));
        expect(s.me.faults.fired, 1);
        await s.talk();
        await s.restart();
        await s.talk();
        s.me.kill();
      });

      test('${at.name}: a message is not opened, and not lost', () async {
        final s = await _Scene.make('${dir.path}/a');
        final ciphertext = await s.peer.say(s.me, 'once'), key = envelopeKey(1);
        s.me.faults.arm(at);
        await expectLater(s.me.hear(s.peer, ciphertext, as: key), throwsA(isA<SignalStoreUnavailable>()));
        expect(s.me.signal.openedFor(key), isNull);
        final again = await outcome(s.me.hear(s.peer, ciphertext, as: key));
        if (at == FaultAt.afterCommit) {
          expect(again, isA<DuplicateMessageException>());
          expect(utf8.decode(s.me.signal.openedFor(key)!), 'once');
        } else {
          expect(again, 'once');
        }
        await s.talk();
        s.me.kill();
      });

      test('${at.name}: a first message with a one-time prekey opens the next time, and spends the key once', () async {
        final peer = await testPeer(1), key = envelopeKey(1);
        final me = await SignalDevice.start(InMemorySecureStorage(), '${dir.path}/a');
        final keys = (await me.signal.generateOneTimePreKeys(1, 2)).keys;
        await peer.startSession(me, await me.bundle(oneTimePreKey: keys.first));
        final ciphertext = await peer.say(me, 'first');
        me.faults.arm(at);
        await expectLater(me.hear(peer, ciphertext, as: key), throwsA(isA<SignalStoreUnavailable>()));
        final again = await outcome(me.hear(peer, ciphertext, as: key));
        if (at == FaultAt.afterCommit) {
          expect(again, isA<DuplicatePreKeyMessageException>().having((e) => e.alreadySeen, 'alreadySeen', isTrue));
          expect(utf8.decode(me.signal.openedFor(key)!), 'first');
        } else {
          expect(again, 'first');
        }
        // Another account cannot use the key again.
        final other = await testPeer(2);
        await other.startSession(me, await me.bundle(oneTimePreKey: keys.first));
        expect(await outcome(me.hear(other, await other.say(me, 'x'))), isA<SignalProtocolException>());
        expect(me.rows(StateKind.opk).keys, ['2']);
        expect(await me.hear(peer, await peer.say(me, 'second')), 'second');
        expect(await peer.hear(me, await me.say(peer, 'reply')), 'reply');
        me.kill();
      });

      test('${at.name}: a session is made the next time, once', () async {
        final peer = await testPeer(1);
        final me = await SignalDevice.start(InMemorySecureStorage(), '${dir.path}/a');
        me.faults.arm(at);
        await expectLater(me.connect(peer), throwsA(isA<SignalStoreUnavailable>()));
        expect(await me.signal.hasSession(peer.snowId, peer.deviceId), at == FaultAt.afterCommit);
        if (at != FaultAt.afterCommit) await me.connect(peer);
        expect(me.activeWith(peer), 1);
        expect(await peer.hear(me, await me.say(peer, 'x')), 'x');
        me.kill();
      });
    }

    test('the records cannot be read again either: the operations wait for the disk, then go on', () async {
      final s = await _Scene.make('${dir.path}/a');
      final ciphertext = await s.peer.say(s.me, 'once'), key = envelopeKey(1);
      s.me.faults.arm(FaultAt.afterCommit);
      await expectLater(s.me.hear(s.peer, ciphertext, as: key), throwsA(isA<SignalStoreUnavailable>()));
      s.me.faults.arm(FaultAt.read, times: 2, error: diskError);
      await expectLater(s.me.hear(s.peer, ciphertext, as: key), throwsA(isA<SignalStoreUnavailable>()));
      await expectLater(s.me.say(s.peer, 'x'), throwsA(isA<SignalStoreUnavailable>()));
      await s.delivered(ciphertext, 'once', key);
      await s.talk();
      s.me.kill();
    });

    test('the state cannot be read at the start: not ready, nothing changed, ready the next time', () async {
      final s = await _Scene.make('${dir.path}/a');
      final before = s.me.rows(StateKind.session);
      final faults = FailingDatabase()..arm(FaultAt.read, error: diskError);
      final me = await SignalDevice.start(s.storage, s.path, faults: faults, initialize: false);
      await expectLater(me.manager.initialize(), throwsA(isA<SignalNotReady>()));
      await expectLater(me.say(s.peer, 'x'), throwsA(isA<SignalNotReady>()));
      expect(me.rows(StateKind.session), before);
      await me.manager.initialize();
      s.me = me;
      await s.talk();
      me.kill();
    });

    test('a full disk and a locked database of SQLite itself', () async {
      final s = await _Scene.make('${dir.path}/a');
      final pages = s.me.raw.select('PRAGMA page_count').first.values.first as int;
      s.me.raw.execute('PRAGMA max_page_count = $pages');
      final big = 'x' * 200000, ciphertext = await s.peer.say(s.me, big), key = envelopeKey(1);
      await expectLater(
          s.me.hear(s.peer, ciphertext, as: key),
          throwsA(isA<SignalStoreUnavailable>()
              .having(isDeviceFailure, 'a device failure', isTrue)
              .having((e) => '$e', 'text', isNot(contains(base64Encode(utf8.encode('x' * 300)))))));
      s.me.raw.execute('PRAGMA max_page_count = 1000000');
      expect(await s.me.hear(s.peer, ciphertext, as: key), big);

      final other = sql.sqlite3.open('${s.path}.db')..execute('BEGIN IMMEDIATE');
      await expectLater(s.me.say(s.peer, 'x'), throwsA(isA<SignalStoreUnavailable>()));
      other
        ..execute('ROLLBACK')
        ..close();
      await s.talk();
      s.me.kill();
    });
  });

  group('killed at every commit', () {
    test('a send', () async {
      final commits = await _killedAtEveryCommit(
        dir,
        prepare: (_) async {},
        run: (s, _) async => s.me.say(s.peer, 'never left'),
        check: (s, _, commits) => s.talk(),
      );
      expect(commits, 1);
    });

    test('a message', () async {
      final commits = await _killedAtEveryCommit(
        dir,
        prepare: (s) => s.peer.say(s.me, 'once'),
        run: (s, ciphertext) async => s.me.hear(s.peer, ciphertext, as: envelopeKey(1)),
        check: (s, ciphertext, commits) async {
          expect(s.me.signal.openedFor(envelopeKey(1)), commits == 1 ? isNotNull : isNull);
          await s.delivered(ciphertext, 'once', envelopeKey(1));
          await s.talk();
        },
      );
      expect(commits, 1);
    });

    test('a first message with a one-time prekey', () async {
      final commits = await _killedAtEveryCommit(
        dir,
        prepare: (s) async {
          final keys = (await s.me.signal.generateOneTimePreKeys(1, 1)).keys;
          await s.peer.signal.archiveSession(s.me.snowId, s.me.deviceId);
          await s.peer.startSession(s.me, await s.me.bundle(oneTimePreKey: keys.first));
          return s.peer.say(s.me, 'first');
        },
        run: (s, ciphertext) async => s.me.hear(s.peer, ciphertext, as: envelopeKey(1)),
        check: (s, ciphertext, commits) async {
          expect(s.me.rows(StateKind.opk), hasLength(1 - commits));
          await s.delivered(ciphertext, 'first', envelopeKey(1));
          expect(s.me.rows(StateKind.opk), isEmpty);
          expect(s.me.basesOf(s.peer), hasLength(1));
          await s.talk();
        },
      );
      expect(commits, 1);
    });

    test('a new session', () async {
      final commits = await _killedAtEveryCommit(
        dir,
        prepare: (_) => testPeer(2),
        run: (s, other) => s.me.connect(other),
        check: (s, other, commits) async {
          expect(await s.me.signal.hasSession(other.snowId, other.deviceId), commits == 1);
          if (commits == 0) await s.me.connect(other);
          expect(await other.hear(s.me, await s.me.say(other, 'x')), 'x');
          await s.talk();
        },
      );
      expect(commits, 1);
    });

    test('new prekeys: what was sent is held, and no id names two keys', () async {
      final commits = await _killedAtEveryCommit(
        dir,
        prepare: (s) async => s.server.preKeyCount = {'count': 100, 'hasEd25519': true, 'hasIdentityBinding': true},
        run: (s, _) async => s.me.manager.uploadPreKeys(),
        check: (s, _, commits) async {
          await s.me.manager.uploadPreKeys();
          final signed = {for (final u in s.server.uploads) u['signedPreKey'] as Map};
          final oneTime = [for (final u in s.server.uploads) ...(u['oneTimePreKeys'] as List).cast<Map>()];
          for (final (kind, keys) in [(StateKind.spk, signed), (StateKind.opk, oneTime)]) {
            final held = {
              for (final e in s.me.rows(kind).entries) int.parse(e.key): (jsonDecode(e.value) as Map)['publicKey'],
            };
            for (final k in keys) {
              expect(held[k['keyId']], _hex(k['publicKey'] as String), reason: '$kind ${k['keyId']}');
            }
          }
          await s.talk();
        },
      );
      expect(commits, 3, reason: 'the signed prekey, the one-time prekeys, the answer');
    });

    test('a session reset: what is on its way to the old session still opens', () async {
      final commits = await _killedAtEveryCommit(
        dir,
        prepare: (s) => s.peer.say(s.me, 'on its way'),
        run: (s, _) async => s.me.manager.archiveAndResetSession(s.peer.snowId, force: true, notifyPeer: false),
        check: (s, ciphertext, commits) async {
          expect(s.me.activeWith(s.peer), commits == 1 ? 0 : 1);
          expect(await s.me.hear(s.peer, ciphertext), 'on its way');
          await s.me.manager.ensureFreshSession(s.peer.snowId);
          await s.talk();
        },
      );
      expect(commits, 2, reason: 'the archive, then the new session');
    });

    test('a deleted chat: the same, and its first message makes no session again', () async {
      final commits = await _killedAtEveryCommit(
        dir,
        prepare: (s) async {
          final other = await testPeer(2);
          await other.startSession(s.me, await s.me.bundle());
          final first = await other.say(s.me, 'first');
          expect(await s.me.hear(other, first), 'first');
          return (other, first, await other.say(s.me, 'on its way'));
        },
        run: (s, p) => s.me.manager.deleteSessionForPeer(p.$1.snowId),
        check: (s, p, commits) async {
          final (other, first, late) = p;
          expect(await s.me.signal.hasSession(other.snowId, other.deviceId), commits == 0);
          final copy = await outcome(s.me.hear(other, first));
          expect(copy, isA<DuplicatePreKeyMessageException>().having((e) => e.alreadySeen, 'alreadySeen', isTrue));
          expect(await s.me.hear(other, late), 'on its way');
          expect(await s.me.signal.hasSession(other.snowId, other.deviceId), commits == 0);
          await s.talk();
        },
      );
      expect(commits, 1);
    });

    test('a clear of all sessions: all of them, or none', () async {
      final commits = await _killedAtEveryCommit(
        dir,
        prepare: (s) async {
          for (var i = 2; i < 5; i++) {
            await s.me.connect(await testPeer(i));
          }
        },
        run: (s, _) => s.me.signal.clearAllSessions(),
        check: (s, _, commits) async {
          expect(s.me.rows(StateKind.session), hasLength(commits == 1 ? 0 : 4));
          expect(s.me.rows(StateKind.spk), hasLength(1));
        },
      );
      expect(commits, 1);
    });
  });

  test('what is stored is what the next run has', () async {
    final s = await _Scene.make('${dir.path}/a');
    final late = await s.peer.say(s.me, 'late');
    expect(await s.me.hear(s.peer, await s.peer.say(s.me, 'now'), as: envelopeKey(1)), 'now');
    final other = await testPeer(2);
    await other.startSession(s.me, await s.me.bundle());
    final first = await other.say(s.me, 'first'), second = await other.say(s.me, 'second');
    expect(await s.me.hear(other, first), 'first');
    await s.me.signal.archiveSessionsOf(other.snowId);
    final before = [for (final kind in _kinds) s.me.rows(kind)];

    await s.restart();
    expect([for (final kind in _kinds) s.me.rows(kind)], before);
    expect(utf8.decode(s.me.signal.openedFor(envelopeKey(1))!), 'now');
    expect(await s.me.hear(s.peer, late), 'late');
    expect(await s.me.hear(other, second), 'second');
    expect(await outcome(s.me.hear(other, first)), isA<DuplicatePreKeyMessageException>());
    expect(s.me.signal.getRemoteIdentityKey(other.snowId), other.identityKey);

    // Its result is stored: the plaintext goes, from the database too.
    expect(s.me.signal.forgetOpened(envelopeKey(1)), isTrue);
    await pumpEventQueue();
    expect(s.me.rows(StateKind.opened), isEmpty);
    await s.restart();
    expect(s.me.signal.openedFor(envelopeKey(1)), isNull);
    s.me.kill();
  });

  group('operations beside each other', () {
    test('forty sends at once to two peers: each opens, in any order', () async {
      final a = await testPeer(1), b = await testPeer(2);
      final me = await SignalDevice.start(InMemorySecureStorage(), '${dir.path}/a');
      await me.connect(a);
      await me.connect(b);
      final all = await Future.wait([for (var i = 0; i < 40; i++) me.say(i.isEven ? a : b, 'm$i')]);
      for (var i = 39; i >= 0; i--) {
        expect(await (i.isEven ? a : b).hear(me, all[i]), 'm$i');
      }
      me.kill();
    });

    test('a slow operation holds back its own peer only', () async {
      final storage = _SlowStorage(), a = await testPeer(1), b = await testPeer(2);
      var me = await SignalDevice.start(storage, '${dir.path}/a');
      await me.connect(a);
      await me.connect(b);
      me = await SignalDevice.start(storage, '${dir.path}/a'); // no identity record is in memory
      storage.slowFor = a.snowId;
      final order = <String>[];
      final slow = [
        for (final text in ['1', '2'])
          me.say(a, text).then((c) {
            order.add(text);
            return c;
          }),
      ];
      expect(await b.hear(me, await me.say(b, 'x').timeout(const Duration(seconds: 5))), 'x');
      expect(order, isEmpty);
      storage.release.complete();
      final sent = await Future.wait(slow);
      expect(order, ['1', '2']);
      expect([for (final c in sent) await a.hear(me, c)], ['1', '2']);
      me.kill();
    });

    test('two first messages cannot both use a one-time prekey', () async {
      final a = await testPeer(1), b = await testPeer(2);
      final me = await SignalDevice.start(InMemorySecureStorage(), '${dir.path}/a');
      final key = (await me.signal.generateOneTimePreKeys(1, 1)).keys.single;
      for (final p in [a, b]) {
        await p.startSession(me, await me.bundle(oneTimePreKey: key));
      }
      final got = await Future.wait([
        for (final p in [a, b]) outcome(me.hear(p, await p.say(me, 'x'))),
      ]);
      expect(got.whereType<String>(), hasLength(1));
      expect(got.whereType<SignalProtocolException>(), hasLength(1));
      me.kill();
    });

    test('a clear waits for the running operations, and those after it find nothing', () async {
      final s = await _Scene.make('${dir.path}/a');
      final running = [for (var i = 0; i < 10; i++) outcome(s.me.say(s.peer, 'm$i'))];
      final clearing = s.me.signal.clearAllSessions();
      final after = [for (var i = 0; i < 4; i++) outcome(s.me.say(s.peer, 'n$i'))];
      await clearing.timeout(const Duration(seconds: 10));
      expect((await Future.wait(running)).whereType<Uint8List>(), hasLength(10));
      expect((await Future.wait(after)).whereType<SignalProtocolException>(), hasLength(4));
      for (final kind in [StateKind.session, StateKind.archive, StateKind.base, StateKind.opened]) {
        expect(s.me.rows(kind), isEmpty, reason: kind);
      }
      await s.me.connect(s.peer);
      expect(await s.peer.hear(s.me, await s.me.say(s.peer, 'new')), 'new');
      s.me.kill();
    });

    test('close: the running operations end, later ones are refused, nothing is written after it', () async {
      final s = await _Scene.make('${dir.path}/a');
      final running = [for (var i = 0; i < 5; i++) outcome(s.me.say(s.peer, 'm$i'))];
      final closing = s.me.signal.close();
      await closing.timeout(const Duration(seconds: 10));
      await Future.wait(running);
      final commits = s.me.faults.commits;
      await expectLater(s.me.say(s.peer, 'x'), throwsA(isA<SignalNotReady>()));
      await expectLater(s.me.connect(s.peer), throwsA(isA<SignalNotReady>()));
      await expectLater(s.me.signal.generateSignedPreKey(9), throwsA(isA<SignalNotReady>()));
      await expectLater(s.me.signal.clearAllSessions(), throwsA(isA<SignalNotReady>()));
      expect(s.me.faults.commits, commits);
      s.me.kill();
    });

    test('inside a transaction of the caller: refused, and nothing moved', () async {
      final s = await _Scene.make('${dir.path}/a');
      await expectLater(s.me.db.transaction(() => s.me.say(s.peer, 'x')), throwsStateError);
      await s.talk();
      await s.restart();
      await s.talk();
      s.me.kill();
    });
  });

  test('random traffic, faults, kills and restarts: nothing lost, nothing opened twice', () async {
    var messages = 0, restarts = 0, failures = 0, fromJournal = 0;
    for (var seed = 1; seed <= 12; seed++) {
      final model = await _Model.start(dir, seed);
      await model.run(100);
      expect(model.wrong, isEmpty);
      messages += model.messages;
      restarts += model.restarts;
      failures += model.failures;
      fromJournal += model.fromJournal;
    }
    // The runs met what they are for.
    expect(messages, greaterThan(1000));
    expect(restarts, greaterThan(50));
    expect(failures, greaterThan(100));
    expect(fromJournal, greaterThan(20));
  }, timeout: const Timeout(Duration(minutes: 3)));
}

const _kinds = [
  StateKind.session, StateKind.archive, StateKind.base, StateKind.remote, StateKind.spk, StateKind.opk, //
  StateKind.opened, StateKind.meta,
];

String _hex(String base64) => [for (final b in base64Decode(base64)) b.toRadixString(16).padLeft(2, '0')].join();
