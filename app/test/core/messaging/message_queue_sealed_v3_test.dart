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
/// @lastUpdated 2026-12-22 (audit fixes: the fakes follow the changed interfaces). Earlier 2026-12-10 (R-06: F-08 — a redelivered stored row is recorded from the stored row's sender, only when
///              its envelope unseals to that sender; a failed tag-key read is retried; no ACK without the record on the
///              placeholder and copy paths; a copy is recorded. F-10 — a control's effect and its record are written
///              together: neither when the record cannot be, and a redelivery after it is dropped before it is
///              opened. F-11 — the kept plaintext is forgotten on every terminal branch (blocked, refused payload).
///              A1 — a malformed message is acknowledged with no record, retry, placeholder or reset; a prekey
///              message no new session opens never resets the session). Earlier 2026-12-10 (design §15.6: '_' keys
///              dropped, one ACK after the record, no ACK when it cannot be written, the kept plaintext dropped once
///              stored). Earlier 2026-12-09
///
/// @functions
///  - _Handler: decrypts every envelope to a message, or throws what the test set
///  - main(): the cases above
library;

import 'dart:typed_data';
import 'dart:convert';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:snowchat/core/crypto/encrypted_message_handler.dart';
import 'package:snowchat/core/blocking/block_list.dart' show BlockedSenderException;
import 'package:snowchat/core/crypto/signal_protocol_service.dart'
    show DuplicatePreKeyMessageException, MalformedMessageException, SignalProtocolException, noSessionOpensCode, prekeyNotDecryptedCode;
import 'package:snowchat/core/crypto/double_ratchet.dart' show MessageGapException, MessageKeyEvictedException;
import 'package:snowchat/core/crypto/signal_session_manager.dart';
import 'package:snowchat/core/messaging/message_queue.dart';
import 'package:snowchat/core/network/api_client.dart';
import 'package:snowchat/core/messaging/attachment_downloader.dart';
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
  @override
  bool get isInitialized => true;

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

  /// The metadata of what the envelope opens to (a control when it carries a control flag).
  Map<String, dynamic>? metadata;

  /// What an envelope unseals to without a decrypt (sealedSenderOf).
  String? unsealsTo = _peer;

  @override
  String? sealedSenderOf(Map<String, dynamic> event) => unsealsTo;

  @override
  Future<Message> decryptSealedMessage(Map<String, dynamic> socketEvent) async {
    decrypts++;
    if (failures.isNotEmpty) throw failures.removeAt(0);
    return Message(
      id: (socketEvent['id'] ?? socketEvent['messageId']) as String,
      conversationId: _peer,
      senderSnowchatId: _peer,
      plaintext: metadata == null ? 'hello' : '',
      timestamp: DateTime.utc(2026, 12, 9, 12).add(Duration(seconds: decrypts)),
      status: MessageStatus.delivered,
      type: metadata == null ? MessageType.text : MessageType.system,
      metadata: metadata,
    );
  }
}

class _Files extends Fake implements AttachmentDownloader {}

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
        downloader: _Files(),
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

  test('a copy of an opened message from a known sender: recorded, then acknowledged (F-08)', () async {
    handler.failures.add(const SealedDuplicateException(_peer));
    await put('srv_a', 5);
    expect(handler.decrypts, 1);
    expect(await rows(), isEmpty);
    expect(await db.select(db.sealedConsumed).get(), hasLength(1));
    expect(socket.acked, ['srv_a']);
  });

  test('a copy whose sender is not known: acknowledged, no record', () async {
    handler.failures.add(const SealedDuplicateException());
    await put('srv_a', 5);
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

    test('a record that cannot be written leaves the row unacknowledged; the row the server sends again is '
        'recorded from its stored sender, then acknowledged (F-08)', () async {
      tagKeyFails = true;
      queue = start();
      await put('srv_a', 22);
      expect(socket.acked, isEmpty);
      expect(sessions.forgotten, hasLength(1), reason: 'the result is stored: its kept plaintext goes first');
      tagKeyFails = false;
      await put('srv_a', 22);
      expect(handler.decrypts, 1, reason: 'the stored row is not opened again');
      expect(await db.select(db.sealedConsumed).get(), hasLength(1),
          reason: 'a failed tag-key read is not cached, and the id check records the envelope');
      expect(socket.acked, ['srv_a']);
      await put('srv_b', 22);
      expect(handler.decrypts, 1, reason: 'under a new row id it is dropped before it is opened');
    });
  });

  group('R-06', () {
    test('F-08: a stored row sent again with an envelope that is not its sender\'s: acknowledged, nothing recorded',
        () async {
      await put('srv_a', 30);
      await db.delete(db.sealedConsumed).go();
      handler.unsealsTo = 'snowffffffffffffffffffffffffffffffff';
      await put('srv_a', 31);
      expect(await db.select(db.sealedConsumed).get(), isEmpty);
      handler.unsealsTo = null;
      await put('srv_a', 32);
      expect(await db.select(db.sealedConsumed).get(), isEmpty);
      expect(socket.acked.where((id) => id == 'srv_a'), hasLength(3));
    });

    test('F-08: a placeholder whose record cannot be written is not acknowledged; the row sent again is', () async {
      tagKeyFails = true;
      queue = start();
      handler.failures.add(SealedDecryptException(_peer, 'dev', const DuplicatePreKeyMessageException(alreadySeen: false)));
      await put('srv_a', 33);
      expect((await rows()).map((r) => r.id), ['srv_a'], reason: 'the placeholder is stored');
      expect(socket.acked, isEmpty);
      tagKeyFails = false;
      await put('srv_a', 33);
      expect(await db.select(db.sealedConsumed).get(), hasLength(1));
      expect(socket.acked, ['srv_a']);
      expect(handler.decrypts, 1);
    });

    test('F-08: a copy whose record cannot be written is not acknowledged', () async {
      tagKeyFails = true;
      queue = start();
      handler.failures.add(const SealedDuplicateException(_peer));
      await put('srv_a', 34);
      expect(socket.acked, isEmpty);
    });

    test('F-10: a control is applied together with its record — not at all while the record cannot be written, '
        'once when it can, and never again', () async {
      Future<void> incoming(String id) => db.messageDao.insertIncomingMessage(
            message: LocalMessagesCompanion.insert(
              id: id,
              conversationId: _peer,
              senderSnowchatId: _peer,
              plaintext: 'to unsend',
              dateSent: 1,
              dateReceived: 1,
              type: const Value('text'),
            ),
            conversationId: _peer,
            snippetText: 'to unsend',
            receivedTimestamp: 1,
            senderId: _peer,
            mentionsSelf: false,
            isCurrentlyViewing: false,
          );
      await db.conversationDao.findOrCreate(id: _peer, type: 'direct', participantIds: [_me, _peer], title: _peer);
      await incoming('m1');
      handler.metadata = {'_isUnsend': true, 'deleteIds': ['m1']};
      Future<void> control(String id) async {
        queue.enqueue({'id': id, 'type': 'sealed_control', 'sealedContent': _envelope(40)});
        await queue.waitForIdle();
        queue.flushAcks();
      }

      tagKeyFails = true;
      queue = start();
      await control('ctl_a');
      expect(await db.messageDao.getMessageById('m1'), isNotNull, reason: 'no record, no effect');
      expect(socket.acked, isEmpty);
      expect(sessions.forgotten, isEmpty, reason: 'the kept plaintext opens the redelivery');

      tagKeyFails = false;
      await control('ctl_a');
      expect(await db.messageDao.getMessageById('m1'), isNull, reason: 'applied once the record can be written');
      expect(await db.select(db.sealedConsumed).get(), hasLength(1));
      expect(socket.acked, ['ctl_a']);
      expect(sessions.forgotten, hasLength(1));

      await incoming('m1');
      await control('ctl_b');
      expect(handler.decrypts, 2, reason: 'a redelivery under a new row is dropped before it is opened');
      expect(await db.messageDao.getMessageById('m1'), isNotNull, reason: 'never applied twice');
      expect(socket.acked.toSet(), {'ctl_a', 'ctl_b'});
    });

    test('F-11: a blocked sender — its kept plaintext is forgotten, the row acknowledged', () async {
      handler.failures.add(const BlockedSenderException());
      await put('srv_a', 41);
      expect(sessions.forgotten, hasLength(1));
      expect(socket.acked, ['srv_a']);
      expect(await rows(), isEmpty);
    });

    test('F-11: a payload refused after the decrypt — recorded, acknowledged, no retry, placeholder or reset', () async {
      handler.failures.add(const SealedPayloadRefusedException(_peer));
      await put('srv_a', 42);
      await Future<void>.delayed(const Duration(milliseconds: 400));
      await queue.waitForIdle();
      expect(handler.decrypts, 1);
      expect(await rows(), isEmpty);
      expect(sessions.recoveries, 0);
      expect(sessions.forgotten, hasLength(1));
      expect(await db.select(db.sealedConsumed).get(), hasLength(1));
      expect(socket.acked, ['srv_a']);
    });

    test('A1: a malformed message — acknowledged; no record, retry, placeholder or reset', () async {
      handler.failures.add(const SealedMalformedException());
      await put('srv_a', 43);
      await Future<void>.delayed(const Duration(milliseconds: 400));
      await queue.waitForIdle();
      expect(handler.decrypts, 1);
      expect(await rows(), isEmpty);
      expect(sessions.recoveries, 0);
      expect(await db.select(db.sealedConsumed).get(), isEmpty);
      expect(socket.acked, ['srv_a']);
    });

    test('A1: a failed decrypt resets the session — except a prekey message no new session opens, or a malformed one',
        () {
      expect(
          MessageQueue.resetsAfterFailedDecrypt(SealedDecryptException(
              _peer, 'dev', const SignalProtocolException('x', code: noSessionOpensCode))),
          isTrue);
      expect(MessageQueue.resetsAfterFailedDecrypt(SealedDecryptException(_peer, 'dev', MessageGapException(501))), isTrue);
      expect(MessageQueue.resetsAfterFailedDecrypt(SealedDecryptException(_peer, 'dev', MessageKeyEvictedException())),
          isFalse, reason: 'P-15: the session is healthy');
      expect(
          MessageQueue.resetsAfterFailedDecrypt(SealedDecryptException(
              _peer, 'dev', const SignalProtocolException('x', code: prekeyNotDecryptedCode))),
          isFalse);
      expect(
          MessageQueue.resetsAfterFailedDecrypt(
              SealedDecryptException(_peer, 'dev', const MalformedMessageException('bad hex'))),
          isFalse);
      expect(
          MessageQueue.resetsAfterFailedDecrypt(SealedDecryptException(
              _peer, 'dev', Exception('The message is forged or malformed or the shared secret is invalid'))),
          isFalse);
    });
  });
}
