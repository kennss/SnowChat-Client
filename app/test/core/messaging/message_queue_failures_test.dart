/// @file        message_queue_failures_test.dart
/// @description The 1:1 queue when this device fails, or a message for a reason nobody knows (design Documentation/TO-DO/2026-12-22-audit-fixes-design.md §3.3): nothing is acknowledged before its outcome is stored, and one that this device cannot store is never given up.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-22
/// @lastUpdated 2026-12-22
///
/// @functions
///  - - main(): the cases above
library;



import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart' show RequestOptions, Response;
import 'package:flutter/services.dart' show PlatformException;
import 'package:flutter_test/flutter_test.dart';
import 'package:snowchat/core/crypto/double_ratchet.dart' show MessageGapException, MessageKeyEvictedException;
import 'package:snowchat/core/crypto/encrypted_message_handler.dart';
import 'package:snowchat/core/crypto/signal_protocol_service.dart';
import 'package:snowchat/core/crypto/signal_session_manager.dart';
import 'package:snowchat/core/messaging/message_queue.dart';
import 'package:snowchat/core/network/api_client.dart';
import 'package:snowchat/core/messaging/attachment_downloader.dart';
import 'package:snowchat/core/network/socket_manager.dart';
import 'package:snowchat/core/storage/database.dart';
import 'package:snowchat/features/chat/models/message.dart';
import 'package:snowchat/features/chat/providers/expiring_message_manager.dart';

import '../storage/failing_database.dart';

class _Socket extends Fake implements SocketManager {
  final acked = <String>[];

  @override
  bool isConnected = true;

  @override
  void sendMessageAck(List<String> messageIds) => acked.addAll(messageIds);
}

class _Sessions extends Fake implements SignalSessionManager {
  bool ready = true;
  Completer<void> readySignal = Completer<void>();
  int recoveries = 0;
  int spkRepairs = 0;
  final wiped = <String>[];
  Object? wipeFails;
  final refusalsShown = <Object>[];

  @override
  bool get isInitialized => ready;

  @override
  Future<void> get whenReady => readySignal.future;

  @override
  void forgetOpened(Uint8List ekHash) {}

  @override
  Future<bool> recoverAfterFailedDecrypt(String snowId, {bool knownPeer = false}) async {
    recoveries++;
    return false;
  }

  @override
  Future<bool> reconcileSignedPreKey({bool force = false}) async {
    spkRepairs++;
    return false;
  }

  @override
  Future<void> deleteSessionForPeer(String snowId) async {
    final e = wipeFails;
    if (e != null) throw e;
    wiped.add(snowId);
  }

  @override
  Future<void> refusalShown(RefusedFirstMessage refusal) async => refusalsShown.add(refusal);
}

/// Envelopes are told apart by the byte their ephemeral key is filled with.
class _Handler extends Fake implements EncryptedMessageHandler {
  final opened = <int>[];
  final failures = <int, List<Object>>{};
  Object? Function(int ek)? failure;
  final senders = <int, String>{};
  final controls = <int, Map<String, dynamic>>{};

  static int ekOf(Map<String, dynamic> e) => base64Decode(e['sealedContent'] as String)[1];

  @override
  String? sealedSenderOf(Map<String, dynamic> event) => senders[ekOf(event)] ?? _peer;

  @override
  Future<Message> decryptSealedMessage(Map<String, dynamic> socketEvent) async {
    final ek = ekOf(socketEvent);
    opened.add(ek);
    final e = (failures[ek]?.isNotEmpty ?? false) ? failures[ek]!.removeAt(0) : failure?.call(ek);
    if (e != null) throw e;
    final from = senders[ek] ?? _peer;
    final control = controls[ek];
    return Message(
      id: (socketEvent['id'] ?? socketEvent['messageId']) as String,
      conversationId: from,
      senderSnowchatId: from,
      plaintext: control == null ? 'secret words' : '',
      timestamp: DateTime.utc(2026, 12, 22, 12, 0, ek),
      status: MessageStatus.delivered,
      type: control == null ? MessageType.text : MessageType.system,
      metadata: control,
    );
  }
}

class _Files extends Fake implements AttachmentDownloader {}

class _Expiring extends Fake implements ExpiringMessageManager {}

/// The server's queue: every row not acknowledged yet, a page at a time.
class _Api extends Fake implements ApiClient {
  final rows = <Map<String, dynamic>>[];
  int page = 500, fetches = 0, failNext = 0;
  List<String> Function() acked = () => const [];

  @override
  Future<Response<T>> get<T>(String path, {Map<String, dynamic>? queryParameters}) async {
    fetches++;
    if (failNext > 0) {
      failNext--;
      throw StateError('the request failed');
    }
    final done = acked().toSet();
    final left = [for (final r in rows) if (!done.contains(r['id'])) r];
    return Response<T>(
      requestOptions: RequestOptions(path: path),
      statusCode: 200,
      data: {'messages': left.take(page).toList(), 'more': left.length > page} as T,
    );
  }
}

const _peer = 'snow0123456789abcdef0123456789abcdef';
const _other = 'snowfedcba9876543210fedcba9876543210';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late FailingDatabase disk;
  late SnowDatabase db;
  late _Socket socket;
  late _Handler handler;
  late _Sessions sessions;
  late MessageQueue queue;
  late _Api api;
  Object? keychain;

  setUp(() {
    keychain = null;
    disk = FailingDatabase();
    db = failingMemoryDatabase(disk);
    socket = _Socket();
    handler = _Handler();
    sessions = _Sessions();
    queue = MessageQueue(
      sessionManager: sessions,
      e2eeHandler: handler,
      messageDao: db.messageDao,
      conversationDao: db.conversationDao,
      attachmentDao: db.attachmentDao,
      downloader: _Files(),
      expiringManager: _Expiring(),
      database: db,
      apiClient: api = _Api()..acked = (() => socket.acked),
      socketManager: socket,
      myIdResolver: () => 'snowmeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee',
      consumedTagKey: () async {
        final e = keychain;
        if (e != null) throw e;
        return Uint8List(32);
      },
      timing: const MessageQueueTiming(
        retry: [
          Duration(milliseconds: 5),
          Duration(milliseconds: 5),
          Duration(milliseconds: 5),
          Duration(milliseconds: 5),
        ],
        pauseFirst: Duration(milliseconds: 20),
        pauseLongest: Duration(milliseconds: 80),
        troubleAfter: Duration(milliseconds: 150),
      ),
    );
  });

  tearDown(() async {
    queue.dispose();
    await db.close();
  });

  Map<String, dynamic> row(int ek, {String type = 'sealed'}) => {
        'id': 'srv_$ek',
        'type': type,
        'sealedContent': base64Encode([0x03, ...List.filled(32, ek), ...List.filled(120, 0x5a)]),
        'serverTimestamp': DateTime.utc(2026, 12, 22, 12, 0, ek).toIso8601String(),
      };
  void put(int ek, {String type = 'sealed'}) => queue.enqueue(row(ek, type: type));

  Future<void> wait(int ms) => Future<void>.delayed(Duration(milliseconds: ms));

  /// Waits until [done], at most 5 s.
  Future<void> until(FutureOr<bool> Function() done) async {
    for (var i = 0; i < 500; i++) {
      if (await done()) return;
      await wait(10);
    }
    fail('not within 5 s');
  }

  Future<List<LocalMessage>> rows() => db.select(db.localMessages).get();
  Future<Set<String>> ids() async => {for (final r in await rows()) r.id};

  group('this device fails', () {
    test('a full disk: nothing acknowledged or lost, however long; then all of it, in order', () async {
      disk.fail = (sql, _) => diskFull();
      for (var i = 1; i <= 6; i++) {
        put(i);
      }
      await wait(1200);
      expect(socket.acked, isEmpty);
      expect(handler.opened.toSet(), {1}, reason: 'the queue waits with the first in front');
      disk.fail = null;
      queue.wake();
      await until(() => socket.acked.length == 6);
      expect(await ids(), {for (var i = 1; i <= 6; i++) 'srv_$i'});
      expect(handler.opened.where((e) => e != 1), [2, 3, 4, 5, 6]);
      expect((await rows()).where((r) => r.outgoingStatus == 'decryption_failed'), isEmpty);
    });

    test('one message this device cannot store: set aside with the later ones of its sender; others go on; '
        'never acknowledged, and stored once it can be', () async {
      var broken = true;
      handler.senders[3] = _other;
      disk.fail = (_, args) => broken && args.contains('srv_1') ? diskError() : null;
      put(1);
      put(2);
      put(3);
      await until(() async => (await ids()).contains('srv_3'));
      expect(await ids(), {'srv_3'});
      expect(socket.acked, ['srv_3']);
      await wait(300);
      expect(await ids(), {'srv_3'}, reason: 'the later message of the same sender keeps its place');
      broken = false;
      queue.wake();
      await until(() => socket.acked.length == 3);
      expect(handler.opened.lastIndexOf(1), lessThan(handler.opened.lastIndexOf(2)));
    });

    test('a chat deletion that cannot be stored holds what came after it', () async {
      handler.controls[1] = {'_isDeleteChat': true};
      disk.fail = (sql, _) => sql.contains('sealed_consumed') ? diskFull() : null;
      put(1, type: 'sealed_control');
      put(2);
      await wait(60);
      expect(await ids(), isEmpty);
      expect(socket.acked, isEmpty);
      disk.fail = null;
      queue.wake();
      await until(() => socket.acked.length == 2);
      expect(await ids(), {'srv_2'}, reason: 'the later message is not deleted by the earlier control');
    });

    test('a chat deletion whose session cannot be put aside is tried again', () async {
      handler.controls[1] = {'_isDeleteChat': true};
      sessions.wipeFails = PlatformException(code: 'keychain');
      put(1, type: 'sealed_control');
      await wait(60);
      expect(socket.acked, isEmpty);
      sessions.wipeFails = null;
      queue.wake();
      await until(() => socket.acked.isNotEmpty);
      expect(sessions.wiped, [_peer]);
    });

    test('a placeholder that cannot be stored: not acknowledged, no session reset yet', () async {
      handler.failure = (_) => SealedDecryptException(_peer, 'dev', MessageGapException(501));
      disk.fail = (sql, args) => args.contains('srv_1') ? diskFull() : null;
      put(1);
      await wait(100);
      expect(socket.acked, isEmpty);
      expect(sessions.recoveries, 0);
      disk.fail = null;
      queue.wake();
      await until(() => socket.acked.isNotEmpty);
      expect((await rows()).single.outgoingStatus, 'decryption_failed');
      expect(sessions.recoveries, 1);
    });

    test('while it waits: idle for its callers, the same row is not taken twice, and the user is told in time',
        () async {
      disk.fail = (sql, _) => diskFull();
      put(1);
      await wait(10);
      put(1);
      await queue.waitForIdle().timeout(const Duration(seconds: 1));
      expect(queue.storageTrouble.value, isFalse);
      await until(() => queue.storageTrouble.value);
      disk.fail = null;
      queue.wake();
      await until(() => socket.acked.isNotEmpty);
      expect(socket.acked, ['srv_1']);
      expect(queue.storageTrouble.value, isFalse);
    });

    test('a keychain that fails for everything: no loop, nothing acknowledged', () async {
      keychain = PlatformException(code: 'keychain');
      for (var i = 1; i <= 20; i++) {
        put(i);
      }
      await wait(1000);
      expect(socket.acked, isEmpty);
      expect(handler.opened.length, lessThan(30));
      keychain = null;
      queue.wake();
      await until(() => socket.acked.length == 20);
      expect(await ids(), hasLength(20));
    });

    test('while more pages wait on the server: they are fetched once it works again, without a reconnect', () async {
      api
        ..page = 4
        ..rows.addAll([for (var i = 1; i <= 12; i++) row(i)]);
      disk.fail = (sql, _) => diskFull();
      await queue.fetchPending();
      expect(socket.acked, isEmpty);
      expect(api.fetches, 1, reason: 'the same page would come again');
      disk.fail = null;
      await until(() => socket.acked.length == 12);
      expect(await ids(), {for (var i = 1; i <= 12; i++) 'srv_$i'});
    });

    test('while more pages wait on the server and the Signal layer is not ready: the same', () async {
      sessions.ready = false;
      api
        ..page = 4
        ..rows.addAll([for (var i = 1; i <= 12; i++) row(i)]);
      await queue.fetchPending();
      expect(handler.opened, isEmpty);
      sessions.ready = true;
      sessions.readySignal.complete();
      await until(() => socket.acked.length == 12);
    });

    test('a whole page set aside, more on the server: the rest comes once the page moved, and not before', () async {
      var broken = true;
      disk.fail = (_, args) => broken && args.contains('srv_1') ? diskError() : null;
      api
        ..page = 4
        ..rows.addAll([for (var i = 1; i <= 12; i++) row(i)]);
      await queue.fetchPending();
      await until(() => handler.opened.length >= 5);
      await wait(100);
      await wait(200);
      final before = api.fetches;
      await wait(400);
      expect(api.fetches, before, reason: 'the same page would come again');
      broken = false;
      queue.wake();
      await until(() => socket.acked.length == 12);
      expect(await ids(), {for (var i = 1; i <= 12; i++) 'srv_$i'});
    });

    test('a whole page nobody can open, more on the server: the rest comes', () async {
      handler.failure = (ek) => ek <= 4 ? SealedDecryptException(_peer, 'dev', StateError('x')) : null;
      api
        ..page = 4
        ..rows.addAll([for (var i = 1; i <= 12; i++) row(i)]);
      await queue.fetchPending();
      await until(() => socket.acked.length == 12);
    });

    test('the request for what is left fails: asked again with growing waits, without a reconnect', () async {
      api
        ..page = 4
        ..failNext = 3
        ..rows.addAll([for (var i = 1; i <= 12; i++) row(i)]);
      await queue.fetchPending();
      expect(socket.acked, isEmpty);
      await until(() => socket.acked.length == 12);
    });

    test('offline or disposed: no request of its own', () async {
      api.failNext = 1000;
      socket.isConnected = false;
      await queue.fetchPending();
      await wait(200);
      expect(api.fetches, 1);
    });

    test('rows beyond the limit of a sender set aside: a later live one does not overtake them', () async {
      var broken = true;
      disk.fail = (_, args) => broken && args.contains('srv_1') ? diskError() : null;
      final all = [for (var i = 1; i <= 230; i++) row(i)];
      put(1);
      await until(() => handler.opened.length >= 5);
      await wait(100);
      api.rows.addAll(all);
      for (final r in all.skip(1)) {
        queue.enqueue(r);
      }
      await queue.waitForIdle();
      handler.opened.clear();
      api.rows.add(row(231));
      broken = false;
      queue.wake();
      queue.enqueue(row(231));
      await until(() => socket.acked.length == 231);
      expect(handler.opened, [for (var i = 1; i <= 231; i++) i]);
    });

    test('before the Signal layer is ready nothing is taken from the queue', () async {
      sessions.ready = false;
      put(1);
      await wait(100);
      expect(handler.opened, isEmpty);
      sessions.ready = true;
      sessions.readySignal.complete();
      await until(() => socket.acked.isNotEmpty);
      expect(handler.opened, [1]);
    });
  });

  group('a reason nobody knows', () {
    test('a message: five attempts, then a placeholder in the chat of the certified sender, then the ACK', () async {
      handler.failure = (ek) => ek == 1 ? StateError('surprise: secret words') : null;
      handler.senders[3] = _other;
      put(1);
      put(2);
      put(3);
      await until(() => socket.acked.length == 3);
      expect(handler.opened.where((e) => e == 1), hasLength(5));
      expect(handler.opened.lastIndexOf(1), lessThan(handler.opened.indexOf(2)), reason: 'its sender waits');
      expect(handler.opened.indexOf(3), lessThan(handler.opened.lastIndexOf(1)), reason: 'nobody else does');
      final placeholder = (await rows()).singleWhere((r) => r.id == 'srv_1');
      expect(placeholder.conversationId, _peer);
      expect(placeholder.outgoingStatus, 'decryption_failed');
      expect(placeholder.metadata, isNot(contains('secret')), reason: 'no exception text is stored');
      expect(sessions.recoveries, 0, reason: 'nothing says that the session is broken');
    });

    test('a control: five attempts, then dropped — one failure does not lose it', () async {
      handler.controls[1] = {'_isDeleteChat': true};
      handler.failures[1] = [StateError('surprise')];
      put(1, type: 'sealed_control');
      await until(() => socket.acked.isNotEmpty);
      expect(sessions.wiped, [_peer]);

      handler.failure = (_) => StateError('surprise');
      put(2, type: 'sealed_control');
      await until(() => socket.acked.length == 2);
      expect(handler.opened.where((e) => e == 2), hasLength(5));
      expect(await rows(), isEmpty);
    });
  });

  group('final at once', () {
    test('P-14: a gap — a placeholder, the recovery, the ACK', () async {
      handler.failure = (_) => SealedDecryptException(_peer, 'dev', MessageGapException(501));
      put(1);
      await until(() => socket.acked.isNotEmpty);
      expect(handler.opened, [1]);
      expect((await rows()).single.outgoingStatus, 'decryption_failed');
      expect(sessions.recoveries, 1);
    });

    test('P-15: a dropped key — a placeholder, no reset', () async {
      handler.failure = (_) => SealedDecryptException(_peer, 'dev', MessageKeyEvictedException());
      put(1);
      await until(() => socket.acked.isNotEmpty);
      expect(handler.opened, [1]);
      expect((await rows()).single.outgoingStatus, 'decryption_failed');
      expect(sessions.recoveries, 0);
    });
  });

  test('a signed prekey this device does not hold: repaired once the message is given up', () async {
    handler.failure = (_) =>
        SealedDecryptException(_peer, 'dev', const SignalProtocolException('x', code: signedPreKeyNotHeldCode));
    put(1);
    await until(() => socket.acked.isNotEmpty);
    expect(sessions.spkRepairs, 1);
    expect((await rows()).single.outgoingStatus, 'decryption_failed');
  });
}
