/// @file        direct_outbox_test.dart
/// @description The 1:1 outbox (DirectOutbox) on a real in-memory database: nothing leaves while
///              offline and everything leaves on connect, in order per peer and one at a time; an
///              ack settles the message under the server's id; no ack in time, no socket or a
///              server hiccup postpone it with a growing wait (a late ack still settles it); a
///              refusal, a forged identity binding or 24 hours fail it; a failed message is sent
///              again from its row; an attachment is uploaded from the kept copy first (later
///              when the upload fails, failed when the copy is gone); with Sealed Sender not active
///              nothing is sent and the message waits (no non-sealed fallback). Control jobs (contact
///              notices, design 2026-11-22 §5.3): no message row, sealed after the peer's identity
///              is refreshed, kept until the server's ack (a messageId), given up after 7 days (not
///              24 hours), in order with the peer's messages; a contact_added carries this account's
///              name certificate — it waits for one only noticeCertAttempts attempts, then goes
///              without (the lane is not held); a message carries the certificate until the server
///              took one to that peer. A-15: the ack gives `sent` only — `delivered` comes from the
///              peer's receipt (markOutgoingAsDelivered: this user's rows in the receipt sender's
///              room, never over a read). Review fixes: a contact_removed takes the place of a contact_added not sent yet;
///              dropPeer() (a block) removes a peer's jobs and fails its messages. The server's word on a recipient (it took a send /
///              USER_NOT_FOUND) is handed to onRecipientChecked — other refusals are not.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-11-21
/// @lastUpdated 2026-12-22 (P-09: the file of a deleted message goes with its job). Earlier 2026-12-11 (QA-25: a session that cannot be set up because the account does not exist fails the message (and a control job) and reports the recipient). Earlier 2026-12-01 (SC-39: a link preview that fits goes with the message and stays in its row; one that
///              would make the message too large is left out — the message goes; a failed message is sent again
///              with the preview its row keeps). Earlier 2026-12-01 (SC-40: a message too large to seal fails at once). Earlier 2026-11-29 (A-15: no server status events and no wire id; the delivered case is the
///              peer receipt's DAO guard). Earlier 2026-11-22 (review fixes: the delivered mark from status events, the bounded wait for a
///              certificate, a contact_removed replacing an unsent contact_added, dropPeer). Earlier
///              2026-11-22 (onRecipientChecked: a send taken, a USER_NOT_FOUND refusal — for
///              messages and control jobs). Earlier 2026-11-22 (control jobs; name certificates on
///              messages). Earlier 2026-11-22 (Sealed Sender not active: the message waits — SC-05). Earlier 2026-11-21
///
/// @functions
///  - _Handler: an EncryptedMessageHandler whose sends are recorded and answered by the test
///  - _Clock: the outbox's clock
///  - main(): the cases

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pinenacl/ed25519.dart' as ed;
import 'package:snowchat/core/contacts/contact_notice.dart';
import 'package:snowchat/core/contacts/name_cert_service.dart';
import 'package:snowchat/core/crypto/encrypted_message_handler.dart';
import 'package:snowchat/core/crypto/identity_binding_exception.dart';
import 'package:snowchat/core/link_preview/link_preview.dart';
import 'package:snowchat/core/messaging/direct_outbox.dart';
import 'package:snowchat/core/network/account_not_found.dart';
import 'package:snowchat/core/storage/database.dart';
import 'package:snowchat/core/storage/local_file_protection.dart' show AttachmentStorage;
import 'package:snowchat/core/storage/message_removal.dart';
import 'package:snowchat/features/chat/models/message.dart';

import '../contacts/name_cert_support.dart';
import '../storage/documents_directory.dart';
import '../storage/failing_database.dart';

/// One send the outbox made: a message ([messageId] its local id) or a
/// control ([payload] its inner JSON, [messageId] 'control').
class _Sent {
  _Sent(this.messageId, this.peer, this.type, this.text, this.metadata, this.ttl,
      this.replyToId, this.onAck,
      {this.nameCert, this.payload, this.control, this.linkPreview});
  final String? nameCert;
  final LinkPreview? linkPreview;
  final Map<String, dynamic>? payload;
  final bool? control;
  final String messageId;
  final String peer;
  final MessageType type;
  final String text;
  final Map<String, dynamic>? metadata;
  final int? ttl;
  final String? replyToId;
  final Function(dynamic)? onAck;
}

class _Handler extends Fake implements EncryptedMessageHandler {
  final sent = <_Sent>[];

  /// How a send is answered: an ack map, null (no ack ever), or a throw.
  Object? Function(_Sent send) answer = (s) => {'messageId': 'srv_${s.messageId}'};

  /// Whether Sealed Sender is active (the outbox never sends otherwise).
  bool sealed = true;

  @override
  bool get isSealedSenderAvailable => sealed;

  @override
  Future<void> sendSealedMessage({
    required String conversationId,
    required String recipientId,
    required String text,
    required String clientMessageId,
    String? attachmentFileKey,
    MessageType type = MessageType.text,
    Map<String, dynamic>? metadata,
    int? ttlSeconds,
    String? replyToId,
    String? replyToPreview,
    String? replyToSenderId,
    String? nameCert,
    LinkPreview? linkPreview,
    Function(dynamic)? onAck,
  }) async {
    final s = _Sent(clientMessageId, recipientId, type, text, metadata, ttlSeconds,
        replyToId, onAck, nameCert: nameCert, linkPreview: linkPreview);
    sent.add(s);
    final a = answer(s);
    if (a is Exception) throw a;
    if (a != null) onAck?.call(a);
  }

  @override
  Future<void> sendSealedPayload({
    required String recipientId,
    required Map<String, dynamic> payload,
    required bool control,
    Function(dynamic)? onAck,
  }) async {
    final s = _Sent('control', recipientId, MessageType.system, '', null, null,
        null, onAck, payload: Map.of(payload), control: control);
    sent.add(s);
    final a = answer(s);
    if (a is Exception) throw a;
    if (a != null) onAck?.call(a);
  }
}

class _Clock {
  DateTime now = DateTime.utc(2026, 11, 21, 12);
  void advance(Duration d) => now = now.add(d);
}

const _alice = 'snow0123456789abcdef0123456789abcdef';
const _bob = 'snow1123456789abcdef0123456789abcdef';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late SnowDatabase db;
  late _Handler handler;
  late _Clock clock;
  late bool connected;
  late StreamController<bool> connection;
  late List<(Uint8List, String)> uploads;
  late Future<String> Function(Uint8List, String) uploader;
  late Directory docs;
  Directory? attachmentsHome; // instead of [docs]: where AttachmentStorage keeps its files
  late DirectOutbox outbox;

  NameCertService? names;

  /// What onRecipientChecked was told: (peer, notFound).
  late List<(String, bool)> checked;

  DirectOutbox make({Duration ackTimeout = const Duration(seconds: 20)}) =>
      DirectOutbox(
        nameCerts: names,
        onRecipientChecked: (peer, notFound) async => checked.add((peer, notFound)),
        jobs: db.directOutboxDao,
        messages: db.messageDao,
        attachments: db.attachmentDao,
        handler: () => handler,
        isConnected: () => connected,
        connectionChanges: connection.stream,
        upload: (data, hash) => uploader(data, hash),
        documentsPath: () async => (attachmentsHome ?? docs).path,
        now: () => clock.now,
        ackTimeout: ackTimeout,
      );

  setUp(() async {
    db = SnowDatabase(NativeDatabase.memory());
    handler = _Handler();
    clock = _Clock();
    connected = true;
    connection = StreamController<bool>.broadcast();
    uploads = [];
    uploader = (data, hash) async {
      uploads.add((data, hash));
      return '6f1c2b8e-1d2a-4c3b-9e8f-0a1b2c3d4e5f';
    };
    docs = await Directory.systemTemp.createTemp('outbox');
    names = null;
    attachmentsHome = null;
    checked = [];
    outbox = make();
  });

  tearDown(() async {
    await outbox.stop();
    await connection.close();
    await db.close();
    await docs.delete(recursive: true);
  });

  // Each stored row gets its own send time: (sender, date_sent, conversation)
  // is unique in local_messages.
  var sentOffset = 0;

  /// Store an outgoing message row the way the chat screen does.
  Future<void> stored(String id, String peer,
      {String text = 'hello', String type = 'text', String? metadata}) async {
    final sentAt = clock.now.millisecondsSinceEpoch + sentOffset++;
    await db.messageDao.insertOutgoingMessage(
      message: LocalMessagesCompanion(
        id: Value(id),
        conversationId: Value(peer),
        senderSnowchatId: const Value('snowmeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee'),
        plaintext: Value(text),
        dateSent: Value(sentAt),
        dateReceived: Value(sentAt),
        type: Value(type),
        metadata: Value(metadata),
        read: const Value(true),
        outgoingStatus: const Value('sending'),
      ),
      conversationId: peer,
      snippetText: text,
      sentTimestamp: clock.now.millisecondsSinceEpoch,
    );
  }

  Future<String?> status(String id) async =>
      (await db.messageDao.getMessageById(id))?.outgoingStatus;

  test('SC-40: a message too large to seal fails at once — no job, nothing sent', () async {
    await stored('big', _alice);
    await outbox.enqueueText(messageId: 'big', peer: _alice, text: 'a' * 70000);
    expect(await status('big'), 'failed');
    expect(await db.directOutboxDao.allJobs(), isEmpty);
    await outbox.drain();
    expect(handler.sent, isEmpty);
  });

  test('queued offline, nothing leaves; on connect each peer goes in order, '
      'settled under the server id', () async {
    connected = false;
    await stored('m1', _alice);
    await stored('m2', _alice);
    await stored('m3', _bob);
    await outbox.enqueueText(messageId: 'm1', peer: _alice, text: 'one');
    await outbox.enqueueText(messageId: 'm2', peer: _alice, text: 'two');
    await outbox.enqueueText(messageId: 'm3', peer: _bob, text: 'three');
    await outbox.drain();
    expect(handler.sent, isEmpty);
    expect(await db.directOutboxDao.allJobs(), hasLength(3));

    connected = true;
    outbox.start();
    connection.add(true);
    await pumpEventQueue();
    await outbox.drain();
    expect(handler.sent.map((s) => s.messageId), ['m1', 'm3', 'm2']);
    expect(handler.sent.first.text, 'one');
    // Settled: the local row became the server's, `sent`; no job is left.
    expect(await db.messageDao.getMessageById('m1'), isNull);
    expect(await status('srv_m1'), 'sent');
    expect(await status('srv_m2'), 'sent');
    expect(await status('srv_m3'), 'sent');
    expect(await db.directOutboxDao.allJobs(), isEmpty);
  });

  test('a peer\'s next message waits until the one before it is acked; '
      'another peer does not wait', () async {
    await stored('a1', _alice);
    await stored('a2', _alice);
    await stored('b1', _bob);
    handler.answer = (s) => s.messageId == 'a1'
        ? {'error': {'code': 'INTERNAL_ERROR'}}
        : {'messageId': 'srv_${s.messageId}'};
    await outbox.enqueueText(messageId: 'a1', peer: _alice, text: 'x');
    await outbox.enqueueText(messageId: 'a2', peer: _alice, text: 'y');
    await outbox.enqueueText(messageId: 'b1', peer: _bob, text: 'z');
    await outbox.drain();
    expect(handler.sent.map((s) => s.messageId).toSet(), {'a1', 'b1'});
    expect(await status('a2'), 'sending');
    final a1 = await db.directOutboxDao.job('a1');
    expect(a1!.attempts, 1);
    expect(a1.nextAttemptAtMs,
        clock.now.millisecondsSinceEpoch + DirectOutbox.baseBackoff.inMilliseconds);

    // Not before the wait is over.
    await outbox.drain();
    expect(handler.sent.where((s) => s.messageId == 'a1'), hasLength(1));
    clock.advance(DirectOutbox.baseBackoff);
    handler.answer = (s) => {'messageId': 'srv_${s.messageId}'};
    await outbox.drain();
    expect(handler.sent.map((s) => s.messageId), ['a1', 'b1', 'a1', 'a2']);
    expect(await status('srv_a2'), 'sent');
  });

  test('the wait grows per attempt and stops growing at the cap', () {
    expect(DirectOutbox.backoff(1), DirectOutbox.baseBackoff);
    expect(DirectOutbox.backoff(2), DirectOutbox.baseBackoff * 2);
    expect(DirectOutbox.backoff(3), DirectOutbox.baseBackoff * 4);
    expect(DirectOutbox.backoff(40), DirectOutbox.maxBackoff);
  });

  test('no ack in time: later; an ack that comes after still settles it',
      () async {
    await outbox.stop();
    outbox = make(ackTimeout: const Duration(milliseconds: 50));
    await stored('m1', _alice);
    handler.answer = (s) => null;
    await outbox.enqueueText(messageId: 'm1', peer: _alice, text: 'x');
    await outbox.drain();
    expect((await db.directOutboxDao.job('m1'))!.attempts, 1);
    expect(await status('m1'), 'sending');

    handler.sent.single.onAck!({'messageId': 'srv_late'});
    await pumpEventQueue();
    expect(await status('srv_late'), 'sent');
    expect(await db.directOutboxDao.allJobs(), isEmpty);
  });

  test('Sealed Sender not active: nothing is sent (no non-sealed fallback), '
      'the message waits and leaves sealed once it is', () async {
    await stored('m1', _alice);
    handler.sealed = false;
    await outbox.enqueueText(messageId: 'm1', peer: _alice, text: 'x');
    await outbox.drain();
    expect(handler.sent, isEmpty);
    expect(await status('m1'), 'sending');
    expect((await db.directOutboxDao.job('m1'))!.attempts, 1);

    handler.sealed = true;
    clock.advance(DirectOutbox.baseBackoff);
    await outbox.drain();
    expect(handler.sent.map((s) => s.messageId), ['m1']);
    expect(await status('srv_m1'), 'sent');
  });

  test('no socket at the moment of sending (NOT_CONNECTED): later, not failed',
      () async {
    await stored('m1', _alice);
    handler.answer = (s) => {'error': {'code': 'NOT_CONNECTED'}};
    await outbox.enqueueText(messageId: 'm1', peer: _alice, text: 'x');
    await outbox.drain();
    expect(await status('m1'), 'sending');
    expect((await db.directOutboxDao.job('m1'))!.attempts, 1);
  });

  test('a refusal that will not change fails the message', () async {
    await stored('m1', _alice);
    handler.answer = (s) => {'error': {'code': 'USER_NOT_FOUND'}};
    await outbox.enqueueText(messageId: 'm1', peer: _alice, text: 'x');
    await outbox.drain();
    expect(await status('m1'), 'failed');
    expect(await db.directOutboxDao.allJobs(), isEmpty);
  });

  test('the server\'s word on a recipient is passed on: a send taken, a '
      'USER_NOT_FOUND refusal; another refusal says nothing about it', () async {
    await stored('m1', _alice);
    await stored('m2', _bob);
    await stored('m3', _bob);
    handler.answer = (s) => switch (s.messageId) {
          'm1' => {'messageId': 'srv_m1'},
          'm2' => {'error': {'code': 'USER_NOT_FOUND'}},
          _ => {'error': {'code': 'INVALID_REQUEST'}},
        };
    await outbox.enqueueText(messageId: 'm1', peer: _alice, text: 'x');
    await outbox.enqueueText(messageId: 'm2', peer: _bob, text: 'y');
    await outbox.enqueueText(messageId: 'm3', peer: _bob, text: 'z');
    await outbox.drain();
    expect(checked, [(_alice, false), (_bob, true)]);
    expect(await status('m3'), 'failed');
  });

  test('QA-25: no session because the account does not exist — the message fails at once and the '
      'recipient is reported as not found (a message and a control job)', () async {
    await stored('m1', _alice);
    handler.answer = (s) => const RecipientAccountNotFound();
    await outbox.enqueueText(messageId: 'm1', peer: _alice, text: 'x');
    await outbox.enqueueNotice(peer: _bob, notice: ContactNotice.removed);
    await outbox.drain();
    expect(await status('m1'), 'failed');
    expect(await db.directOutboxDao.allJobs(), isEmpty);
    expect(checked, [(_alice, true), (_bob, true)]);
  });

  test('a forged identity binding fails the message', () async {
    await stored('m1', _alice);
    handler.answer = (s) => IdentityBindingInvalidException(
        peerSnowchatId: _alice, reason: IdentityBindingFailure.bindingRequired);
    await outbox.enqueueText(messageId: 'm1', peer: _alice, text: 'x');
    await outbox.drain();
    expect(await status('m1'), 'failed');
  });

  test('not taken within 24 hours: failed, even while offline', () async {
    connected = false;
    await stored('m1', _alice);
    await outbox.enqueueText(messageId: 'm1', peer: _alice, text: 'x');
    clock.advance(DirectOutbox.maxAge + const Duration(minutes: 1));
    await outbox.drain();
    expect(await status('m1'), 'failed');
    expect(handler.sent, isEmpty);
  });

  test('a failed message is sent again from its row, under the same id',
      () async {
    await stored('m1', _alice, text: 'again');
    handler.answer = (s) => {'error': {'code': 'USER_NOT_FOUND'}};
    await outbox.enqueueText(messageId: 'm1', peer: _alice, text: 'again');
    await outbox.drain();
    expect(await status('m1'), 'failed');

    handler.answer = (s) => {'messageId': 'srv_${s.messageId}'};
    expect(await outbox.retry('m1'), isTrue);
    await outbox.drain();
    expect(handler.sent.last.messageId, 'm1');
    expect(handler.sent.last.text, 'again');
    expect(await status('srv_m1'), 'sent');
    // Only a failed message can be sent again.
    expect(await outbox.retry('srv_m1'), isFalse);
  });

  group('SC-39 link previews', () {
    const url = 'https://example.com/a';
    final preview = LinkPreview(url: url, title: 'A page', description: 'About it');

    Future<Map<String, dynamic>?> metadataOf(String id) async {
      final raw = (await db.messageDao.getMessageById(id))?.metadata;
      return raw == null ? null : jsonDecode(raw) as Map<String, dynamic>;
    }

    test('a preview that fits goes with the message and stays in its row (no pad)', () async {
      const text = 'look $url';
      await stored('m1', _alice, text: text);
      await outbox.enqueueText(messageId: 'm1', peer: _alice, text: text, linkPreview: preview);
      final kept = (await metadataOf('m1'))![linkPreviewMetadataKey] as Map;
      expect(kept['url'], url);
      expect(kept.containsKey('pad'), isFalse);
      await outbox.drain();
      expect(handler.sent.single.linkPreview?.url, url);
      expect(handler.sent.single.linkPreview?.title, 'A page');
      expect(LinkPreview.fromMetadata(await metadataOf('srv_m1'), text)?.url, url);
    });

    test('a message that fits only without its preview goes without it', () async {
      // The longest text that fits without a preview, less a little: with
      // the preview's 24,576 bytes it no longer fits.
      var lo = 0;
      var hi = maxSealedPlaintextBytes;
      while (lo < hi) {
        final mid = (lo + hi + 1) ~/ 2;
        if (sealedMessageFits(text: '$url ${'a' * mid}', type: MessageType.text)) {
          lo = mid;
        } else {
          hi = mid - 1;
        }
      }
      final text = '$url ${'a' * (lo - 100)}';
      expect(sealedMessageFits(text: text, type: MessageType.text, linkPreview: preview), isFalse);
      await stored('m1', _alice, text: text);
      await outbox.enqueueText(messageId: 'm1', peer: _alice, text: text, linkPreview: preview);
      expect(await status('m1'), 'sending');
      expect(await metadataOf('m1'), isNull);
      await outbox.drain();
      expect(handler.sent.single.text, text);
      expect(handler.sent.single.linkPreview, isNull);
    });

    test('a failed message is sent again with the preview its row keeps', () async {
      const text = 'again $url';
      await stored('m1', _alice, text: text);
      handler.answer = (s) => {'error': {'code': 'USER_NOT_FOUND'}};
      await outbox.enqueueText(messageId: 'm1', peer: _alice, text: text, linkPreview: preview);
      await outbox.drain();
      expect(await status('m1'), 'failed');

      handler.answer = (s) => {'messageId': 'srv_${s.messageId}'};
      expect(await outbox.retry('m1'), isTrue);
      await outbox.drain();
      expect(handler.sent.last.linkPreview?.url, url);
      expect(handler.sent.last.linkPreview?.description, 'About it');
    });
  });

  test('a message deleted before it left is dropped, not sent', () async {
    connected = false;
    await stored('m1', _alice);
    await outbox.enqueueText(messageId: 'm1', peer: _alice, text: 'x');
    await db.messageDao.deleteMessage('m1');
    connected = true;
    await outbox.drain();
    expect(handler.sent, isEmpty);
    expect(await db.directOutboxDao.allJobs(), isEmpty);
  });

  test('the kept copy of a deleted message goes with its job', () async {
    connected = false;
    final scratch = useScratchDocuments();
    final rel = await AttachmentStorage.store(Uint8List(3), 'a.png');
    await stored('m1', _alice);
    await outbox.enqueueAttachment(
      messageId: 'm1', peer: _alice, kind: MessageType.file, text: 'a.png',
      relativePath: rel, fileName: 'a.png', mimeType: 'image/png', size: 3,
    );
    await removeMessages(db, ['m1']);
    expect(File('${scratch.path}/$rel').existsSync(), isTrue, reason: 'the job still names it');
    connected = true;
    await outbox.drain();
    expect(await db.directOutboxDao.allJobs(), isEmpty);
    expect(File('${scratch.path}/$rel').existsSync(), isFalse);
  });

  group('attachments', () {
    Future<String> keep(String name, List<int> bytes) async {
      final rel = 'snowchat_attachments/$name';
      await Directory('${docs.path}/snowchat_attachments').create(recursive: true);
      await File('${docs.path}/$rel').writeAsBytes(bytes);
      return rel;
    }

    Future<void> attachmentRow(String messageId, String rel) =>
        db.attachmentDao.insertAttachment(LocalAttachmentsCompanion(
          id: Value('att_${messageId}_0'),
          messageId: Value(messageId),
          displayOrder: const Value(0),
          contentType: const Value('image/png'),
          fileName: const Value('a.png'),
          fileSize: const Value(3),
          localPath: Value(rel),
          transferState: const Value(0),
        ));

    test('uploaded from the kept copy, then sent with the file key; the row '
        'and the attachment get the server file id', () async {
      final rel = await keep('k.png', [1, 2, 3]);
      await stored('f1', _alice, type: 'file', text: 'a.png',
          metadata: jsonEncode({'fileName': 'a.png'}));
      await attachmentRow('f1', rel);
      await outbox.enqueueAttachment(
        messageId: 'f1',
        peer: _alice,
        kind: MessageType.file,
        text: 'a.png',
        relativePath: rel,
        fileName: 'a.png',
        mimeType: 'image/png',
        size: 3,
      );
      await outbox.drain();
      expect(uploads, hasLength(1));
      final sent = handler.sent.single;
      expect(sent.type, MessageType.file);
      expect(sent.metadata!['fileId'], '6f1c2b8e-1d2a-4c3b-9e8f-0a1b2c3d4e5f');
      expect(sent.metadata!['fileKey'], isA<String>());
      expect(sent.metadata!['attachments'], hasLength(1));
      final row = await db.messageDao.getMessageById('srv_f1');
      expect(row!.outgoingStatus, 'sent');
      expect(jsonDecode(row.metadata!)['fileId'],
          '6f1c2b8e-1d2a-4c3b-9e8f-0a1b2c3d4e5f');
      final att = await db.attachmentDao.getForMessage('srv_f1');
      expect(att.single.remoteFileId, '6f1c2b8e-1d2a-4c3b-9e8f-0a1b2c3d4e5f');
    });

    test('an upload that fails is tried again later, not failed; once '
        'uploaded it is not uploaded again', () async {
      final rel = await keep('k.png', [1, 2, 3]);
      await stored('f1', _alice, type: 'file', text: 'a.png');
      await attachmentRow('f1', rel);
      uploader = (data, hash) async => throw const SocketException('offline');
      await outbox.enqueueAttachment(
        messageId: 'f1', peer: _alice, kind: MessageType.file, text: 'a.png',
        relativePath: rel, fileName: 'a.png', mimeType: 'image/png', size: 3,
      );
      await outbox.drain();
      expect(await status('f1'), 'sending');
      expect(handler.sent, isEmpty);

      // Uploaded, then the send gets no ack: the next try only sends.
      var uploadCount = 0;
      uploader = (data, hash) async {
        uploadCount++;
        return '6f1c2b8e-1d2a-4c3b-9e8f-0a1b2c3d4e5f';
      };
      handler.answer = (s) => {'error': {'code': 'INTERNAL_ERROR'}};
      clock.advance(DirectOutbox.maxBackoff);
      await outbox.drain();
      expect(uploadCount, 1);
      handler.answer = (s) => {'messageId': 'srv_${s.messageId}'};
      clock.advance(DirectOutbox.maxBackoff);
      await outbox.drain();
      expect(uploadCount, 1);
      expect(await status('srv_f1'), 'sent');
    });

    test('the kept copy is gone: failed', () async {
      await stored('f1', _alice, type: 'file', text: 'a.png');
      await outbox.enqueueAttachment(
        messageId: 'f1', peer: _alice, kind: MessageType.file, text: 'a.png',
        relativePath: 'snowchat_attachments/missing.png', fileName: 'a.png',
        mimeType: 'image/png', size: 3,
      );
      await outbox.drain();
      expect(await status('f1'), 'failed');
    });

    test('a failed attachment never uploaded is sent again from its kept copy',
        () async {
      final rel = await keep('k.png', [1, 2, 3]);
      await stored('f1', _alice, type: 'file', text: 'a.png',
          metadata: jsonEncode({'fileName': 'a.png', 'mimeType': 'image/png'}));
      await attachmentRow('f1', rel);
      await db.messageDao.updateOutgoingStatus('f1', 'failed');
      expect(await outbox.retry('f1'), isTrue);
      await outbox.drain();
      expect(uploads, hasLength(1));
      expect(await status('srv_f1'), 'sent');
    });
  });

  test('delivered comes only from the peer receipt (A-15): this user\'s sent '
      'rows in the receipt sender\'s room, never back from read', () async {
    const me = 'snowmeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee';
    await stored('m1', _alice);
    await stored('m2', _alice);
    await stored('m3', _bob);
    await outbox.enqueueText(messageId: 'm1', peer: _alice, text: 'one');
    await outbox.enqueueText(messageId: 'm2', peer: _alice, text: 'two');
    await outbox.enqueueText(messageId: 'm3', peer: _bob, text: 'three');
    await outbox.drain();
    expect(await status('srv_m1'), 'sent', reason: 'the ack gives sent, nothing more');

    // Alice's receipt names her message and one sent to bob: only hers moves.
    expect(
        await db.messageDao.markOutgoingAsDelivered(['srv_m1', 'srv_m3'],
            myId: me, conversationId: _alice),
        1);
    expect(await status('srv_m1'), 'delivered');
    expect(await status('srv_m3'), 'sent');

    // Read first, then a late delivery receipt: stays read.
    await db.messageDao.markOutgoingAsRead(['srv_m2'], myId: me, conversationId: _alice);
    expect(
        await db.messageDao.markOutgoingAsDelivered(['srv_m2'],
            myId: me, conversationId: _alice),
        0);
    expect(await status('srv_m2'), 'read');

    // Rows another account sent are never touched.
    expect(
        await db.messageDao.markOutgoingAsDelivered(['srv_m3'],
            myId: 'snowotherrrrrrrrrrrrrrrrrrrrrrrrrrrr', conversationId: _bob),
        0);
    expect(await status('srv_m3'), 'sent');
  });

  group('control jobs (contact notices)', () {
    final key = testServerKey();
    const me = 'snow2123456789abcdef0123456789abcdef';

    Future<void> withNames() async {
      await outbox.stop();
      names = NameCertService(
        dao: db.contactDao,
        conversations: db.conversationDao,
        fetchOwn: () async => signNameCert(
            key: key,
            snowId: me,
            name: 'Me',
            issuedAtMs: clock.now.millisecondsSinceEpoch),
        trustedKeys: [Uint8List.fromList(key.verifyKey.asTypedList)],
        mySnowId: () => me,
        nowMs: () => clock.now.millisecondsSinceEpoch,
      );
      outbox = make(ackTimeout: const Duration(milliseconds: 50));
    }

    test('contact_removed: a control row, no message row, ends on the ack',
        () async {
      await outbox.enqueueNotice(peer: _alice, notice: ContactNotice.removed);
      await outbox.drain();
      final s = handler.sent.single;
      expect(s.payload, {'type': 'contact_removed', 'v': 1});
      expect(s.control, isTrue);
      expect(s.peer, _alice);
      expect(await db.directOutboxDao.allJobs(), isEmpty);
    });

    test('contact_added without a certificate waits only a few attempts, then '
        'goes without one — the peer\'s lane is not held', () async {
      await stored('m1', _alice);
      await outbox.enqueueNotice(peer: _alice, notice: ContactNotice.added);
      clock.advance(const Duration(milliseconds: 1));
      await outbox.enqueueText(messageId: 'm1', peer: _alice, text: 'after');
      for (var i = 0; i < DirectOutbox.noticeCertAttempts; i++) {
        await outbox.drain();
        expect(handler.sent, isEmpty, reason: 'attempt ${i + 1}: later');
        clock.advance(DirectOutbox.backoff(i + 1));
      }
      await outbox.drain();
      expect(handler.sent.map((s) => s.messageId), ['control', 'm1']);
      expect(handler.sent.first.payload!.containsKey('nameCert'), isFalse);
      expect(await db.directOutboxDao.allJobs(), isEmpty);
      // Nothing was announced: the next message carries the certificate.
      expect(await db.contactDao.peerName(_alice), isNull);
    });

    test('contact_added carries the name certificate and is pushed like a '
        'message', () async {
      await outbox.enqueueNotice(peer: _alice, notice: ContactNotice.added);
      await outbox.drain();
      expect(handler.sent, isEmpty, reason: 'no certificate: later');
      expect((await db.directOutboxDao.allJobs()).single.attempts, 1);

      await withNames();
      await db.directOutboxDao.retryAllNow();
      await outbox.drain();
      final s = handler.sent.single;
      expect(s.control, isFalse);
      expect(s.payload!['type'], 'contact_added');
      expect(s.payload!['v'], 1);
      expect(s.payload!['nameCert'], isA<String>());
      expect(await db.directOutboxDao.allJobs(), isEmpty);
      // Announced: the next message to Alice does not carry it again.
      final announced = await db.contactDao.peerName(_alice);
      expect(announced!.announcedIssuedAtMs, isNotNull);
    });

    test('no ack in time, or an ack without a messageId: kept and sent again',
        () async {
      await outbox.stop();
      outbox = make(ackTimeout: const Duration(milliseconds: 50));
      handler.answer = (s) => null;
      await outbox.enqueueNotice(peer: _alice, notice: ContactNotice.removed);
      await outbox.drain();
      expect((await db.directOutboxDao.allJobs()).single.attempts, 1);

      handler.answer = (s) => {'ok': true};
      clock.advance(DirectOutbox.baseBackoff);
      await outbox.drain();
      expect((await db.directOutboxDao.allJobs()).single.attempts, 2);

      handler.answer = (s) => {'messageId': 'srv_1'};
      clock.advance(DirectOutbox.baseBackoff * 2);
      await outbox.drain();
      expect(handler.sent, hasLength(3));
      expect(await db.directOutboxDao.allJobs(), isEmpty);
    });

    test('given up after 7 days, not 24 hours; no message row is touched',
        () async {
      connected = false;
      await stored('m1', _bob);
      await outbox.enqueueText(messageId: 'm1', peer: _bob, text: 'x');
      await outbox.enqueueNotice(peer: _alice, notice: ContactNotice.removed);
      clock.advance(const Duration(hours: 25));
      await outbox.drain();
      expect(await status('m1'), 'failed', reason: 'a message: 24 hours');
      expect(await db.directOutboxDao.allJobs(), hasLength(1),
          reason: 'the notice is kept');
      clock.advance(const Duration(days: 6));
      await outbox.drain();
      expect(await db.directOutboxDao.allJobs(), isEmpty);
      expect(handler.sent, isEmpty);
    });

    test('a contact_removed takes the place of a contact_added not sent yet',
        () async {
      connected = false;
      await outbox.enqueueNotice(peer: _alice, notice: ContactNotice.added);
      await outbox.enqueueNotice(peer: _bob, notice: ContactNotice.added);
      await outbox.enqueueNotice(peer: _alice, notice: ContactNotice.answer);
      await outbox.enqueueNotice(peer: _alice, notice: ContactNotice.removed);
      final jobs = await db.directOutboxDao.allJobs();
      expect(jobs.map((j) => j.peer), unorderedEquals([_bob, _alice]));
      final alice = jobs.singleWhere((j) => j.peer == _alice);
      expect(jsonDecode(alice.payload)['inner']['type'], 'contact_removed');
    });

    test('dropPeer (a block): the peer\'s jobs go, its messages read failed; '
        'another peer\'s stay', () async {
      connected = false;
      await stored('a1', _alice);
      await stored('b1', _bob);
      await outbox.enqueueText(messageId: 'a1', peer: _alice, text: 'x');
      await outbox.enqueueNotice(peer: _alice, notice: ContactNotice.removed);
      await outbox.enqueueText(messageId: 'b1', peer: _bob, text: 'y');
      await outbox.dropPeer(_alice);
      expect((await db.directOutboxDao.allJobs()).map((j) => j.peer), [_bob]);
      expect(await status('a1'), 'failed');
      expect(await status('b1'), 'sending');
      connected = true;
      await outbox.drain();
      expect(handler.sent.map((s) => s.peer), [_bob]);
    });

    test('a refusal drops the job', () async {
      handler.answer = (s) => {'error': {'code': 'USER_NOT_FOUND'}};
      await outbox.enqueueNotice(peer: _alice, notice: ContactNotice.removed);
      await outbox.drain();
      expect(await db.directOutboxDao.allJobs(), isEmpty);
      expect(checked, [(_alice, true)]);
    });

    test('a control the server took says the recipient exists', () async {
      await outbox.enqueueNotice(peer: _alice, notice: ContactNotice.removed);
      await outbox.drain();
      expect(checked, [(_alice, false)]);
    });

    test('in order with the peer\'s messages, one at a time', () async {
      connected = false;
      await stored('a1', _alice);
      await stored('a2', _alice);
      await outbox.enqueueText(messageId: 'a1', peer: _alice, text: 'one');
      clock.advance(const Duration(milliseconds: 1));
      await outbox.enqueueNotice(peer: _alice, notice: ContactNotice.removed);
      clock.advance(const Duration(milliseconds: 1));
      await outbox.enqueueText(messageId: 'a2', peer: _alice, text: 'two');
      connected = true;
      await outbox.drain();
      expect(handler.sent.map((s) => s.messageId), ['a1', 'control', 'a2']);
    });

    test('a message carries the certificate until the server took one to '
        'that peer', () async {
      await withNames();
      await stored('m1', _alice);
      await stored('m2', _alice);
      await stored('m3', _bob);
      await outbox.enqueueText(messageId: 'm1', peer: _alice, text: 'one');
      await outbox.drain();
      await outbox.enqueueText(messageId: 'm2', peer: _alice, text: 'two');
      await outbox.drain();
      await outbox.enqueueText(messageId: 'm3', peer: _bob, text: 'three');
      await outbox.drain();
      expect(handler.sent.map((s) => s.nameCert != null), [true, false, true]);
    });
  });

  group('this device fails while a send is settled', () {
    late FailingDatabase disk;
    setUp(() async {
      await db.close();
      disk = FailingDatabase();
      db = failingMemoryDatabase(disk);
      outbox = make();
    });

    Future<void> until(Future<bool> Function() done) async {
      for (var i = 0; i < 400; i++) {
        if (await done()) return;
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      fail('not within 4 s');
    }

    for (final (name, statement) in [
      ('the status', 'DELETE FROM "local_messages"'),
      ('the end of the job', 'DELETE FROM "direct_outbox'),
    ]) {
      test('$name cannot be written: both stay, and the message is settled later without a reconnect', () async {
        await stored('m1', _alice);
        var full = true, hits = 0;
        disk.fail = (sql, _) {
          if (!full || (hits == 0 && !sql.startsWith(statement))) return null;
          hits++;
          return sql.startsWith('SELECT') ? null : diskFull();
        };
        await outbox.enqueueText(messageId: 'm1', peer: _alice, text: 'hello');
        await until(() async => hits > 1);
        await outbox.drain();
        expect((await db.messageDao.getMessageById('m1'))?.outgoingStatus, 'sending');
        expect(await db.directOutboxDao.job('m1'), isNotNull);
        full = false;
        clock.advance(DirectOutbox.baseBackoff);
        await until(() async => (await db.messageDao.getMessageById('srv_m1'))?.outgoingStatus == 'sent');
        expect(await db.directOutboxDao.allJobs(), isEmpty);
        expect(handler.sent.map((s) => s.messageId).toSet(), {'m1'}, reason: 'the same id: the server knows it');
      });
    }
  });

  test('a peer whose wait ended while another send took its time is tried right after', () async {
    handler.answer = (s) => {'error': {'code': 'INTERNAL_ERROR'}};
    await stored('a1', _alice);
    await outbox.enqueueText(messageId: 'a1', peer: _alice, text: 'x');
    await outbox.drain();
    expect(handler.sent, hasLength(1));
    handler.answer = (s) {
      if (s.messageId == 'b1') clock.advance(const Duration(seconds: 20));
      return {'error': {'code': 'INTERNAL_ERROR'}};
    };
    connected = false;
    await stored('b1', _bob);
    await outbox.enqueueText(messageId: 'b1', peer: _bob, text: 'y');
    await outbox.drain();
    await db.directOutboxDao.postpone('b1', attempts: 12, nextAttemptAtMs: 0); // its next wait is 5 minutes
    connected = true;
    await outbox.drain();
    await Future<void>.delayed(const Duration(milliseconds: 1500));
    expect(handler.sent.map((s) => s.messageId), ['a1', 'b1', 'a1']);
  });

  test('an answer that is not a map is no acknowledgement: later, not at once', () async {
    await stored('m1', _alice);
    handler.answer = (s) => 'ok';
    await outbox.enqueueText(messageId: 'm1', peer: _alice, text: 'x');
    await outbox.drain();
    expect(handler.sent, hasLength(1));
    expect((await db.directOutboxDao.job('m1'))!.nextAttemptAtMs, greaterThan(clock.now.millisecondsSinceEpoch));
  });

  group('the kept copy of a deleted message goes with the end of its job:', () {
    late Directory scratch;
    late String kept;

    Future<void> sendFile() async {
      scratch = useScratchDocuments();
      await outbox.stop();
      attachmentsHome = scratch;
      outbox = make();
      kept = await AttachmentStorage.store(Uint8List(3), 'a.png');
      await stored('m1', _alice, type: 'file');
      handler.answer = (s) => null;
      await outbox.enqueueAttachment(
          messageId: 'm1',
          peer: _alice,
          kind: MessageType.file,
          text: 'a.png',
          relativePath: kept,
          fileName: 'a.png',
          mimeType: 'image/png',
          size: 3);
      for (var i = 0; i < 100 && handler.sent.isEmpty; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect(handler.sent, hasLength(1));
    }

    bool exists() => File('${scratch.path}/$kept').existsSync();

    test('the server took it', () async {
      await sendFile();
      await removeMessages(db, ['m1']);
      expect(exists(), isTrue);
      handler.sent.single.onAck!({'messageId': 'srv_m1'});
      await outbox.drain();
      expect(await db.directOutboxDao.allJobs(), isEmpty);
      expect(exists(), isFalse);
    });

    test('the server refused it', () async {
      await sendFile();
      await removeMessages(db, ['m1']);
      handler.sent.single.onAck!({'error': {'code': 'USER_NOT_FOUND'}});
      await outbox.drain();
      expect(await db.directOutboxDao.allJobs(), isEmpty);
      expect(exists(), isFalse);
    });

    test('its peer was blocked', () async {
      await sendFile();
      await removeMessages(db, ['m1']);
      await outbox.dropPeer(_alice);
      expect(exists(), isFalse);
      handler.sent.single.onAck!({'messageId': 'srv_m1'});
      await outbox.drain();
    });

    test('a message still there keeps it', () async {
      await sendFile();
      await db.attachmentDao.insertAttachment(LocalAttachmentsCompanion.insert(
          id: 'att_m1_0', messageId: 'm1', contentType: 'image/png', localPath: Value(kept)));
      handler.sent.single.onAck!({'messageId': 'srv_m1'});
      await outbox.drain();
      expect(await db.messageDao.getMessageById('srv_m1'), isNotNull);
      expect(exists(), isTrue);
    });
  });

  for (var turns = 0; turns < 10; turns++) {
    test('a message deleted $turns turns after its swap to the server id began does not come back without its file',
        () async {
      useScratchDocuments();
      await stored('m1', _alice);
      await db.attachmentDao.insertAttachment(
          LocalAttachmentsCompanion.insert(id: 'att_m1_0', messageId: 'm1', contentType: 'text/plain'));
      final swap = db.messageDao.updateOutgoingStatus('m1', 'sent', serverMessageId: 'srv_m1');
      for (var i = 0; i < turns; i++) {
        await Future<void>.microtask(() {});
      }
      await removeMessages(db, ['m1']);
      await swap;
      final row = await db.messageDao.getMessageById('srv_m1');
      expect(row != null, (await db.attachmentDao.getForMessage('srv_m1')).isNotEmpty);
    });
  }
}
