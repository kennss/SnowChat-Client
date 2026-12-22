/// @file        one_time_prekey_batches_test.dart
/// @description The batches of one-time prekeys and what the server's answer to an upload makes of them (design
///              2026-12-22-audit-fixes-design §7, P-16): no key the server may hand out is given up, and the server cannot make this
///              device keep ever more of them; and the prekeys of a device that lost its database.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-22
/// @lastUpdated 2026-12-22
///
/// @functions
///  - main(): the cases above
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:snowchat/core/crypto/signal_protocol_service.dart';
import 'package:snowchat/core/crypto/signal_session_manager.dart';
import 'package:snowchat/core/crypto/signal_state_records.dart';
import 'package:snowchat/core/crypto/signal_state_store.dart';

import '../storage/failing_database.dart';
import 'identity_test_support.dart';
import 'signal_device.dart';

void main() {
  late Directory dir;
  late InMemorySecureStorage storage;
  late KeyServer server;
  late SignalDevice me;
  var parties = 0;
  quiet();

  String path() => '${dir.path}/s';
  Future<void> restart() async => me = await SignalDevice.start(storage, path(), server: server);

  setUp(() async {
    parties = 0;
    dir = Directory.systemTemp.createTempSync('prekey_batches');
    storage = InMemorySecureStorage();
    server = KeyServer();
    me = await SignalDevice.start(storage, path(), server: server);
    server.preKeyCount = {'count': 100, 'hasEd25519': true, 'hasIdentityBinding': true};
  });
  tearDown(() {
    me.kill();
    dir.deleteSync(recursive: true);
  });

  List<Map<String, dynamic>> keysOf(Map<String, dynamic> upload) =>
      [for (final k in upload['oneTimePreKeys'] as List) (k as Map).cast<String, dynamic>()];
  List<int> idsOf(Map<String, dynamic> upload) => [for (final k in keysOf(upload)) k['keyId'] as int];

  /// One upload; its body.
  Future<Map<String, dynamic>> upload(UploadAnswer answer) async {
    server.uploadAnswer = answer;
    final done = await outcome(me.manager.uploadPreKeys());
    expect(done, answer == UploadAnswer.accepts ? isTrue : isNot(isTrue));
    return server.uploads.last;
  }

  /// Someone new writes with the [index]-th key of [upload], as the server handed it out.
  Future<Object?> firstMessage(Map<String, dynamic> upload, int index) async {
    final key = keysOf(upload)[index], peer = await testPeer(1 + parties++);
    final bundle = await me.bundle(
        oneTimePreKey: {'keyId': key['keyId'], 'publicKey': base64Decode(key['publicKey'] as String)});
    await peer.startSession(me, bundle);
    return outcome(me.hear(peer, await peer.say(me, 'hi')));
  }

  int held() => me.rows(StateKind.opk).length;
  List<PreKeyBatchState> states() => [for (final b in me.signal.debugBatches) b.state];

  test('taken by the server: the next upload makes others, the replaced ones still open first messages', () async {
    final one = await upload(UploadAnswer.accepts);
    expect(states(), [PreKeyBatchState.confirmed]);
    final two = await upload(UploadAnswer.accepts);
    expect(idsOf(two).toSet().intersection(idsOf(one).toSet()), isEmpty);
    expect(states(), [PreKeyBatchState.replaced, PreKeyBatchState.confirmed]);
    expect(await firstMessage(one, 0), 'hi');
    await restart();
    expect(states(), [PreKeyBatchState.replaced, PreKeyBatchState.confirmed]);
    expect(await firstMessage(one, 99), 'hi');
    expect(await firstMessage(two, 0), 'hi');
    expect(held(), 197, reason: 'each used one is gone');
  });

  test('refused: the same keys go again, after a restart too, and no others are made', () async {
    final one = await upload(UploadAnswer.refuses);
    expect(states(), [PreKeyBatchState.refused]);
    expect(keysOf(await upload(UploadAnswer.refuses)), keysOf(one));
    await restart();
    expect(keysOf(await upload(UploadAnswer.accepts)), keysOf(one));
    expect(states(), [PreKeyBatchState.confirmed]);
    expect(held(), 100);
  });

  test('no answer: the server may have them, so they stay, and others are made', () async {
    final lost = await upload(UploadAnswer.lost);
    expect(states(), [PreKeyBatchState.unconfirmed]);
    await restart();
    final next = await upload(UploadAnswer.accepts);
    expect(idsOf(next).toSet().intersection(idsOf(lost).toSet()), isEmpty);
    expect(await firstMessage(lost, 0), 'hi');
    expect(await firstMessage(next, 0), 'hi');
  });

  test('five without an answer: from then on the newest goes again', () async {
    final sent = [for (var i = 0; i < SignalProtocolService.unansweredBatches; i++) await upload(UploadAnswer.lost)];
    expect({for (final u in sent) ...idsOf(u)}, hasLength(500));
    for (var i = 0; i < 3; i++) {
      expect(keysOf(await upload(UploadAnswer.lost)), keysOf(sent.last));
      await restart();
    }
    expect(held(), 500);
    expect(keysOf(await upload(UploadAnswer.accepts)), keysOf(sent.last));
    expect(states(), [...List.filled(4, PreKeyBatchState.replaced), PreKeyBatchState.confirmed]);
    expect(await firstMessage(sent.first, 0), 'hi');
  });

  test('prekeys_low again and again, over restarts: the last batch and 500 replaced keys stay', () async {
    server.preKeyCount!['count'] = 0;
    for (var i = 0; i < 8; i++) {
      await restart(); // each run fills up once
      await me.manager.handlePreKeysLow(0);
      await me.manager.checkPreKeyCount();
    }
    expect(server.uploads, hasLength(8));
    expect(held(), SignalSessionManager.preKeyBatchSize + SignalProtocolService.replacedPreKeysKept);
    expect(states(), [...List.filled(5, PreKeyBatchState.replaced), PreKeyBatchState.confirmed]);
    expect(await firstMessage(server.uploads[0], 0), isA<SignalProtocolException>());
    expect(await firstMessage(server.uploads[2], 0), 'hi', reason: 'the oldest of the 500');
    expect(await firstMessage(server.uploads[7], 0), 'hi');
    server.preKeyCount!['count'] = 100;
    await restart();
    expect(states(), hasLength(6));
  });

  group('the answer came and', () {
    // An upload commits the new keys, then what the answer made of them: the signed prekey is not new.
    Future<Map<String, dynamic>> withoutRecord({required bool kill}) async {
      final commits = me.faults.commits;
      await upload(UploadAnswer.accepts);
      final each = me.faults.commits - commits;
      server.uploadAnswer = UploadAnswer.accepts;
      me.faults.arm(FaultAt.beforeCommit, after: each - 1, kill: kill);
      final running = outcome(me.manager.uploadPreKeys());
      kill ? await me.faults.killed : expect(await running, isTrue);
      expect(server.uploads, hasLength(2));
      return server.uploads.last;
    }

    test('could not be recorded: they count as not answered', () async {
      final sent = await withoutRecord(kill: false);
      expect(states(), [PreKeyBatchState.confirmed, PreKeyBatchState.unconfirmed]);
      expect(await firstMessage(sent, 0), 'hi');
      final next = await upload(UploadAnswer.accepts);
      expect(states().last, PreKeyBatchState.confirmed);
      expect(await firstMessage(sent, 1), 'hi');
      expect(await firstMessage(next, 0), 'hi');
    });

    test('the process was killed before it was recorded: they are there after the restart', () async {
      final sent = await withoutRecord(kill: true);
      server.preKeyCount = null; // offline
      await restart();
      expect(await firstMessage(sent, 0), 'hi');
    });
  });

  group('the message database is lost, the identity is not', () {
    Future<Set<int>> loseDatabase() async {
      final before = idsOf(await upload(UploadAnswer.accepts)).toSet();
      me.kill();
      for (final f in dir.listSync()) {
        f.deleteSync();
      }
      server.uploads.clear();
      return before;
    }

    test('new prekeys with ids never used go up at the start, and first messages open', () async {
      final before = await loseDatabase();
      await restart();
      final sent = server.uploads.single;
      expect(idsOf(sent), hasLength(100));
      expect(idsOf(sent).toSet().intersection(before), isEmpty);
      expect((sent['signedPreKey'] as Map)['keyId'], greaterThan(1));
      expect(await firstMessage(sent, 0), 'hi');
    });

    test('the server is out of reach at the start: they go up when the socket connects', () async {
      await loseDatabase();
      final count = server.preKeyCount;
      server.preKeyCount = null;
      await restart();
      expect(server.uploads, isEmpty);
      server.preKeyCount = count; // it still has a hundred keys this device no longer holds
      me.manager.wake();
      await me.manager.connected(); // GlobalMessageRouter, on connect
      expect(server.uploads, hasLength(1));
    });
  });
}
