/// @file        message_queue_sealed_v3_test.dart
/// @description The 1:1 queue under Sealed Sender v3 (design 2026-12-09-sealed-sender-v2-design §6.2, §7.1, §7.2):
///              an envelope whose outcome is final — opened, or an attributed failure handled — is recorded and,
///              put in again under a new server row (or after a restart), dropped before it is opened; a failure
///              not attributable to its sender leaves no placeholder and no record; a copy and an envelope that did
///              not unseal are acknowledged at once with no trace; a failure for a passing reason leaves no record
///              and the envelope opens on its retry.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-09
/// @lastUpdated 2026-12-10 (design §15.6: '_' keys dropped, one ACK after the record, no ACK when it cannot be
///              written, the kept plaintext dropped once stored). Earlier 2026-12-09
///
/// @functions
///  - _Handler: decrypts every envelope to a message, or throws what the test set
///  - main(): the cases above
library;

import 'dart:typed_data';
import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:snowchat/core/crypto/encrypted_message_handler.dart';
import 'package:snowchat/core/crypto/signal_protocol_service.dart' show DuplicatePreKeyMessageException;
import 'package:snowchat/core/crypto/signal_session_manager.dart';
import 'package:snowchat/core/messaging/message_queue.dart';
import 'package:snowchat/core/network/api_client.dart';
import 'package:snowchat/core/network/file_service.dart';
import 'package:snowchat/core/network/socket_manager.dart';
import 'package:snowchat/core/storage/database.dart';
import 'package:snowchat/features/chat/models/message.dart';
import 'package:snowchat/features/chat/providers/expiring_message_manager.dart';

class _Socket extends Fake implements SocketManager {
  final List<String> acked = [];

  @override
  bool get isConnected => true;

  @override
  void sendMessageAck(List<String> messageIds) => acked.addAll(messageIds);
}

class _Sessions extends Fake implements SignalSessionManager {
  int recoveries = 0;

  /// The kept plaintexts the queue dropped (design §15.3).
  final forgotten = <String>[];

  @override
  void forgetOpened(Uint8List ekHash) => forgotten.add(ekHash.map((b) => b.toRadixString(16).padLeft(2, '0')).join());

  @override
  Future<bool> recoverAfterFailedDecrypt(String snowId, {bool knownPeer = false}) async {
    recoveries++;
    return false;
  }
}

class _Handler extends Fake implements EncryptedMessageHandler {
  int decrypts = 0;

  /// Thrown by the next decrypts, in order; when empty the envelope opens.
  final List<Object> failures = [];

  @override
  Future<Message> decryptSealedMessage(Map<String, dynamic> socketEvent) async {
    decrypts++;
    if (failures.isNotEmpty) throw failures.removeAt(0);
    return Message(
      id: (socketEvent['id'] ?? socketEvent['messageId']) as String,
      conversationId: _peer,
      senderSnowchatId: _peer,
      plaintext: 'hello',
      timestamp: DateTime.utc(2026, 12, 9, 12).add(Duration(seconds: decrypts)),
      status: MessageStatus.delivered,
    );
  }
}

class _Files extends Fake implements FileService {}

class _Expiring extends Fake implements ExpiringMessageManager {}

class _Api extends Fake implements ApiClient {}

const _me = 'snowmeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee';
const _peer = 'snow0123456789abcdef0123456789abcdef';

/// A v3-shaped envelope: the version byte, an ephemeral key of [ek], a body.
String _envelope(int ek) => base64Encode([0x03, ...List.filled(32, ek), ...List.filled(120, 0x5a)]);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late SnowDatabase db;
  late _Socket socket;
  late _Handler handler;
  late _Sessions sessions;
  late MessageQueue queue;

  var tagKeyFails = false;
  MessageQueue start() => MessageQueue(
        sessionManager: sessions,
        e2eeHandler: handler,
        messageDao: db.messageDao,
        conversationDao: db.conversationDao,
        attachmentDao: db.attachmentDao,
        fileService: _Files(),
        expiringManager: _Expiring(),
        database: db,
        apiClient: _Api(),
        socketManager: socket,
        myIdResolver: () => _me,
        consumedTagKey: () async {
          if (tagKeyFails) throw StateError('keychain locked');
          return Uint8List(32);
        },
      );

  setUp(() {
    db = SnowDatabase(NativeDatabase.memory());
    socket = _Socket();
    handler = _Handler();
    sessions = _Sessions();
    queue = start();
  });

  tearDown(() => db.close());

  var puts = 0;
  Future<void> put(String id, int ek) async {
    puts++;
    queue.enqueue({
      'id': id,
      'type': 'sealed',
      'sealedContent': _envelope(ek),
      'serverTimestamp': DateTime.utc(2026, 12, 9, 12, 0, puts).toIso8601String(),
    });
    await queue.waitForIdle();
    queue.flushAcks();
  }

  Future<List<LocalMessage>> rows() => db.messageDao.getMessagesForConversation(_peer);

  test('an opened envelope put in again under a new row: acknowledged, not opened again', () async {
    await put('srv_a', 1);
    expect(handler.decrypts, 1);
    expect(await db.select(db.sealedConsumed).get(), hasLength(1));
    await put('srv_b', 1);
    expect(handler.decrypts, 1);
    expect(socket.acked.toSet(), {'srv_a', 'srv_b'});
    expect((await rows()).map((r) => r.id), ['srv_a']);
  });

  test('after a restart the consumed envelope leaves no trace either', () async {
    await put('srv_a', 1);
    queue = start();
    await put('srv_c', 1);
    expect(handler.decrypts, 1);
    expect((await rows()).map((r) => r.id), ['srv_a']);
  });

  test('another envelope of the same sender opens', () async {
    await put('srv_a', 1);
    await put('srv_b', 2);
    expect(handler.decrypts, 2);
    expect((await rows()).map((r) => r.id).toSet(), {'srv_a', 'srv_b'});
  });

  test('an attributed final failure: one placeholder; put in again, no second', () async {
    handler.failures.add(SealedDecryptException(_peer, 'dev', const DuplicatePreKeyMessageException(alreadySeen: false)));
    await put('srv_a', 3);
    final placeholders = (await rows()).where((r) => r.outgoingStatus == 'decryption_failed').toList();
    expect(placeholders.map((r) => r.id), ['srv_a']);
    await put('srv_b', 3);
    expect(handler.decrypts, 1);
    expect((await rows()).map((r) => r.id), ['srv_a']);
  });

  test('a failure not attributable to its sender: no placeholder, no record, no recovery', () async {
    handler.failures.add(SealedDecryptException(null, 'dev', const DuplicatePreKeyMessageException(alreadySeen: false)));
    await put('srv_a', 4);
    expect(await rows(), isEmpty);
    expect(await db.select(db.sealedConsumed).get(), isEmpty);
    expect(sessions.recoveries, 0);
    expect(socket.acked, ['srv_a']);
  });

  test('a copy of an opened message: acknowledged at once, no trace', () async {
    handler.failures.add(const SealedDuplicateException());
    await put('srv_a', 5);
    expect(handler.decrypts, 1);
    expect(await rows(), isEmpty);
    expect(await db.select(db.sealedConsumed).get(), isEmpty);
    expect(socket.acked, ['srv_a']);
  });

  test('an envelope that did not unseal: acknowledged at once, no retry, no trace', () async {
    handler.failures.add(const SealedUnopenedException());
    await put('srv_a', 6);
    await Future<void>.delayed(const Duration(milliseconds: 400));
    await queue.waitForIdle();
    expect(handler.decrypts, 1);
    expect(await rows(), isEmpty);
    expect(sessions.recoveries, 0);
    expect(socket.acked, ['srv_a']);
  });

  test('a failure for a passing reason leaves no record: the envelope opens on its retry', () async {
    handler.failures.add(StateError('session manager not ready'));
    await put('srv_a', 7);
    expect(await db.select(db.sealedConsumed).get(), isEmpty);
    await Future<void>.delayed(const Duration(milliseconds: 400));
    await queue.waitForIdle();
    queue.flushAcks();
    expect(handler.decrypts, 2);
    expect((await rows()).map((r) => r.id), ['srv_a']);
    expect(await db.select(db.sealedConsumed).get(), hasLength(1));
  });

  test('a control from a sender is recorded once handled', () async {
    queue.enqueue({'id': 'ctl_a', 'type': 'sealed_control', 'sealedContent': _envelope(8)});
    await queue.waitForIdle();
    queue.enqueue({'id': 'ctl_b', 'type': 'sealed_control', 'sealedContent': _envelope(8)});
    await queue.waitForIdle();
    queue.flushAcks();
    expect(handler.decrypts, 1);
    expect(socket.acked.toSet(), {'ctl_a', 'ctl_b'});
  });

  group('design §15.6', () {
    test("a server row's own '_' keys are dropped: no record in a sender's name the row names", () async {
      handler.failures.add(const SealedUnopenedException());
      queue.enqueue({
        'id': 'srv_x',
        'type': 'sealed_control',
        'sealedContent': _envelope(20),
        '_sealedFrom': _peer,
        '_consumed': true,
      });
      await queue.waitForIdle();
      queue.flushAcks();
      expect(await db.select(db.sealedConsumed).get(), isEmpty);
      expect(socket.acked, ['srv_x']);
    });

    test('a row is acknowledged once, after its record', () async {
      await put('srv_a', 21);
      expect(socket.acked.where((id) => id == 'srv_a'), hasLength(1));
      expect(sessions.forgotten, hasLength(1), reason: 'the kept plaintext goes once the result is stored');
    });

    test('a record that cannot be written leaves the row unacknowledged; the copy the server sends again is '
        'acknowledged by the id check', () async {
      tagKeyFails = true;
      queue = start();
      await put('srv_a', 22);
      expect(socket.acked, isEmpty);
      expect(sessions.forgotten, isEmpty, reason: 'the plaintext stays kept until the outcome is recorded');
      tagKeyFails = false;
      await put('srv_a', 22);
      expect(socket.acked, ['srv_a']);
      expect(handler.decrypts, 1, reason: 'the stored row is not opened again');
    });
  });
}
