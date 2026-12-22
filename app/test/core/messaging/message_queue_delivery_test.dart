/// @file        message_queue_delivery_test.dart
/// @description A-15 — the delivered mark through MessageQueue: a stored message of a chosen
///              sender is handed to the delivery receipt batcher under its server id, a repeat
///              copy (lost ack) under the copy's id; a stranger's message gets none; a peer's
///              delivery receipt (control path and message path) moves this user's sent rows to
///              that peer to delivered and is never stored as a message; a message read at once
///              gets a read receipt only.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-11-29
/// @lastUpdated 2026-12-22 (audit fixes: the fakes follow the changed interfaces). Earlier 2026-12-01 (SC-37: "seen at once" is the full viewing predicate — the helper's route
///              is uncovered and the app shows content; set for the read-at-once case)
///
/// @functions
///  - _Handler: decrypts every envelope to the message the test set
///  - main(): the cases

import 'dart:typed_data';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:snowchat/core/crypto/encrypted_message_handler.dart';
import 'package:snowchat/core/crypto/signal_session_manager.dart';
import 'package:snowchat/core/messaging/delivery_receipts.dart';
import 'package:snowchat/core/messaging/message_queue.dart';
import 'package:snowchat/core/network/api_client.dart';
import 'package:snowchat/core/messaging/attachment_downloader.dart';
import 'package:snowchat/core/network/socket_manager.dart';
import 'package:snowchat/core/storage/database.dart';
import 'package:snowchat/features/chat/models/message.dart';
import 'package:snowchat/features/chat/providers/expiring_message_manager.dart';
import 'package:snowchat/features/chat/providers/mark_read_helper.dart';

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
}

class _Handler extends Fake implements EncryptedMessageHandler {
  Message? next;

  @override
  Future<Message> decryptSealedMessage(Map<String, dynamic> socketEvent) async {
    final m = next!;
    return Message(
      id: (socketEvent['id'] ?? socketEvent['messageId']) as String,
      conversationId: m.conversationId,
      senderSnowchatId: m.senderSnowchatId,
      plaintext: m.plaintext,
      timestamp: m.timestamp,
      type: m.type,
      status: MessageStatus.delivered,
      metadata: m.metadata,
      peerClientId: m.peerClientId,
    );
  }

  final List<String> readReceipts = [];

  @override
  Future<void> sendSealedReadReceipt({
    required String recipientId,
    required List<String> readIds,
  }) async =>
      readReceipts.addAll(readIds);
}

class _Files extends Fake implements AttachmentDownloader {}

class _Expiring extends Fake implements ExpiringMessageManager {}

class _Api extends Fake implements ApiClient {}

const _me = 'snowmeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee';
const _peer = 'snow0123456789abcdef0123456789abcdef';
const _stranger = 'snow2123456789abcdef0123456789abcdef';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late SnowDatabase db;
  late _Socket socket;
  late _Handler handler;
  late MessageQueue queue;
  late List<String> receipts;
  late DeliveryReceiptBatcher batcher;

  setUp(() {
    db = SnowDatabase(NativeDatabase.memory());
    socket = _Socket();
    handler = _Handler();
    receipts = [];
    batcher = DeliveryReceiptBatcher(
      send: (peer, ids) async {
        receipts.add('$peer:${ids.join(",")}');
        return true;
      },
      isChosen: (peer) async => peer == _peer,
      delay: const Duration(days: 1), // flushed by the test
    );
    queue = MessageQueue(
      sessionManager: _Sessions(),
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
      consumedTagKey: () async => Uint8List(32),
    )..deliveryReceipts = batcher;
  });

  tearDown(() async {
    batcher.dispose();
    await db.close();
  });

  Message from(String sender, String text, {String? cid, Map<String, dynamic>? metadata}) =>
      Message(
        id: 'unused',
        conversationId: sender,
        senderSnowchatId: sender,
        plaintext: text,
        timestamp: DateTime.utc(2026, 11, 29, 12),
        type: metadata != null ? MessageType.system : MessageType.text,
        metadata: metadata,
        peerClientId: cid,
      );

  Future<void> deliver(String id, {String type = 'sealed'}) async {
    queue.enqueue({
      'id': id,
      'type': type,
      'sealedContent': 'AAAA',
      'serverTimestamp': '2026-11-29T12:00:00.000Z',
    });
    await queue.waitForIdle();
    // Let the batcher's chosen check run.
    await pumpEventQueue();
  }

  var sentAt = 1;
  Future<void> outgoing(String id, String peer, String status) async {
    final at = sentAt++;
    await db.messageDao.insertOutgoingMessage(
      message: LocalMessagesCompanion(
        id: Value(id),
        conversationId: Value(peer),
        senderSnowchatId: const Value(_me),
        plaintext: const Value('mine'),
        dateSent: Value(at),
        dateReceived: Value(at),
        type: const Value('text'),
        read: const Value(true),
        outgoingStatus: Value(status),
      ),
      conversationId: peer,
      snippetText: 'mine',
      sentTimestamp: at,
    );
  }

  Future<String?> status(String id) async =>
      (await db.messageDao.getMessageById(id))?.outgoingStatus;

  test('a stored message of a chosen sender is receipted under its server id; '
      'a repeat copy under the copy\'s id', () async {
    handler.next = from(_peer, 'hello', cid: 'msg_1');
    await deliver('srv_a');
    handler.next = from(_peer, 'hello', cid: 'msg_1'); // the outbox's second copy
    await deliver('srv_b');
    await batcher.flush();
    expect(receipts, [
      '$_peer:srv_a,srv_b',
    ]);
    expect((await db.messageDao.getMessagesForConversation(_peer)).map((r) => r.id), ['srv_a']);
  });

  test('a message read at once gets a read receipt, not a delivery receipt',
      () async {
    final viewing = MarkReadHelper(
        conversationId: _peer, messageDao: db.messageDao, myId: _me)
      ..activate()
      // On screen: its route uncovered, the app resumed and unlocked.
      ..attachRoute(() => true);
    MarkReadHelper.screenShowsContentForTest = () => true;
    try {
      handler.next = from(_peer, 'seen at once', cid: 'msg_v');
      await deliver('srv_v');
      await batcher.flush();
      expect(handler.readReceipts, ['srv_v']);
      expect(receipts, isEmpty, reason: 'read includes delivered');
    } finally {
      viewing.deactivate();
      MarkReadHelper.screenShowsContentForTest = null;
    }
  });

  test("a stranger's message is stored but gets no receipt", () async {
    handler.next = from(_stranger, 'hi there');
    await deliver('srv_s');
    await batcher.flush();
    expect(receipts, isEmpty);
    expect(await db.messageDao.getMessageById('srv_s'), isNotNull);
  });

  for (final type in ['sealed_control', 'sealed']) {
    test('$type: a delivery receipt moves this user\'s sent rows to that peer, '
        'nothing else, and is never stored', () async {
      await outgoing('out_1', _peer, 'sent');
      await outgoing('out_2', _peer, 'read');
      await outgoing('out_3', _stranger, 'sent');
      handler.next = from(_peer, '', metadata: {
        '_isDeliveryReceipt': true,
        'deliveredIds': ['out_1', 'out_2', 'out_3'],
      });
      await deliver('srv_r', type: type);
      expect(await status('out_1'), 'delivered');
      expect(await status('out_2'), 'read', reason: 'never back from read');
      expect(await status('out_3'), 'sent', reason: 'a message to someone else');
      expect(await db.messageDao.getMessageById('srv_r'), isNull);
      queue.flushAcks();
      expect(socket.acked, contains('srv_r'));
      await batcher.flush();
      expect(receipts, isEmpty, reason: 'a receipt is not receipted');
    });
  }
}
