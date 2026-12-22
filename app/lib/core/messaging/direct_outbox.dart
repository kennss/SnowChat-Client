/// @file        direct_outbox.dart
/// @description The 1:1 outbox. An outgoing 1:1 message (text, file, voice) is shown and stored
///              at once as `sending`; a job here sends it — whenever the socket is connected,
///              oldest first per peer, one at a time — and keeps it until the server acks it.
///              The job outlives the chat screen and the app process (it is a drift row), so a
///              message written while offline goes out on the next connection instead of
///              vanishing, and a send whose ack never came is tried again (the receiver stores a
///              message once per (sender, cid), so a repeat is harmless). An attachment that
///              could not be uploaded yet is uploaded by the job first, from the kept local copy.
///              Design: Documentation/TO-DO/2026-11-21-direct-outbox-design.md.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-11-21
/// @lastUpdated 2026-12-22 (an answer that is not a map is tried later; the kept copies go once the job is gone from the database; what this device could not write is tried again with the usual waits, also without a reconnect; the status of a sent message and the end of its job are one commit). Earlier 2026-12-22 (the kept copy of a message that was deleted while it waited goes with its job). Earlier 2026-12-22 (a kept copy that is there but cannot be read is tried later, not refused (design 2026-12-22-audit-fixes-design §3.4)). Earlier 2026-12-11 (QA-25: a send whose session cannot be set up because the account does not exist (RecipientAccountNotFound) is refused at once and the friend list told, not retried for good). Earlier 2026-12-08 (enqueueControl(): any sealed control, e.g. a community join request). Earlier 2026-12-01 (SC-39 §2.1: a text message may carry the link preview its sender built while writing —
///              enqueueText drops the preview (never the message) when the message would not fit with it, keeps it
///              in the row's metadata and the job, and every send of the job (retries, retry()) uses that stored
///              preview — nothing is fetched again). Earlier 2026-12-01 (SC-40 §2.2: a message too large to seal fails at once instead of being queued; a reply
///              preview is cut to 200 code units; SealedPlaintextTooLargeException is refused, not later).
///              Earlier 2026-11-29 (A-15: no server status events — the server says nothing about delivery any
///              more; the delivered mark comes from the peer's sealed delivery receipt (MessageQueue).
///              Gone with them: statusEvents, the wire id map and the early-delivered set; a send
///              carries no wire id). Earlier 2026-11-22 (review fixes: the outbox owns the sent / delivered marks of its messages —
///              every send has a wire id of its own (newWireMessageId), and the server's status events,
///              which echo it, are mapped back to the message: a "delivered" that comes before the ack
///              is written with the settle, one after it to the server's row; a contact_added waits
///              for this account's name certificate only noticeCertAttempts attempts, then goes without
///              one (the peer shows its chat name until the next message carries the certificate),
///              so the peer's lane is never held for days; dropPeer() — a blocked account's jobs go
///              (its messages read failed); a contact_removed takes the place of a contact_added to
///              the same peer that was not sent yet). Earlier 2026-11-22 (onRecipientChecked: the server's word on a job's recipient — it took
///              the send, or refused it with USER_NOT_FOUND — goes to the contact list, which shows
///              an account refused again and again as unavailable). Earlier 2026-11-22 (contact notices — design 2026-11-22-friend-graph-off-server §5.3: a
///              `control` job kind that is not tied to a local_messages row and carries its own
///              inner payload (contact_added / contact_removed); sent sealed after the peer's
///              identity is refreshed, kept until the server's ack, given up after
///              controlMaxAge (7 days), in order with the peer's messages. A message carries this
///              account's name certificate when the peer was not sent the current one yet
///              (NameCertService); the wire clientMessageId is a random UUID — the local id travels
///              only inside the E2EE payload). Earlier 2026-11-22 (SC-05: sealed only — with Sealed
///              Sender not active the message waits (later); the non-sealed fallback is gone).
///              Earlier 2026-11-21
///
/// @functions
///  - DirectOutbox.start() / stop(): follow the socket (drain on connect) / stop
///  - DirectOutbox.enqueueText(): queue a text message
///  - DirectOutbox.enqueueAttachment(): queue a file or voice message (upload, then send)
///  - DirectOutbox.enqueueNotice(): queue a contact notice (a control job, no message row); a
///    contact_removed drops a contact_added to the same peer not sent yet
///  - DirectOutbox.dropPeer(): every job of a peer goes (the account was blocked)
///  - DirectOutbox.retry(): send a failed message again (the bubble's "tap to retry")
///  - DirectOutbox.drain(): send what may go now
///  - DirectOutbox.backoff(): the wait after a number of failed attempts
///  - DirectSendOutcome: what one attempt came to
///  - RecipientChecked: the server took a send to a peer, or said the peer does not exist
///
/// Notes:
///  - The message's status lives on its local_messages row (`outgoingStatus`), which every open
///    chat screen watches: `sending` while a job exists, `sent` (with the local id swapped for the
///    server's) on the ack, `failed` after a refusal or DirectOutbox.maxAge.
///  - A control job (kind DirectOutbox.controlKind) has no row: its id is a random UUID, it ends
///    on the ack, and a refusal or DirectOutbox.controlMaxAge just drops it (a lost contact
///    notice only leaves a label behind — §5.3).
///  - Encryption happens at the moment of sending, never at enqueue: the Double Ratchet must see
///    the messages in the order they leave, and a session reset must not leave stale ciphertext.
///  - Status marks: the outbox writes `sent` (the ack). `delivered` and `read` come from the
///    peer's device as sealed receipts (MessageQueue), naming the server's row id.
///  - Nothing is logged but message ids and outcome kinds — never text, keys or metadata.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:flutter/foundation.dart';
import 'package:uuid/uuid.dart';

import '../../features/chat/models/message.dart' show MessageType;
import '../../features/chat/providers/expiring_message_manager.dart';
import '../contacts/contact_notice.dart';
import '../contacts/name_cert_service.dart';
import '../contacts/name_certificate.dart';
import '../crypto/encrypted_message_handler.dart';
import '../errors/device_failure.dart' show errorLabel;
import '../link_preview/link_preview.dart';
import '../network/account_not_found.dart';
import '../text/text_limits.dart';
import '../crypto/file_encryptor.dart';
import '../crypto/identity_binding.dart';
import '../crypto/identity_binding_exception.dart';
import '../crypto/signal_protocol_service.dart' show SignalProtocolException;
import '../storage/daos/attachment_dao.dart';
import '../storage/local_file_protection.dart' show AttachmentStorage;
import '../storage/daos/direct_outbox_dao.dart';
import '../storage/daos/message_dao.dart';
import '../storage/database.dart';
import '../storage/tables/direct_outbox_table.dart';

/// What one attempt of a job came to.
enum DirectSendOutcome {
  /// The server took it (or the job's message is gone): the job is over.
  done,

  /// Not now — no socket, no ack in time, a server hiccup: tried again later.
  later,

  /// Refused for good (the recipient does not exist, the request is invalid,
  /// the peer's identity binding is forged, the kept file is gone): failed.
  refused,
}

/// The server took a send to [peer] ([notFound] false), or refused it
/// because no such account exists ([notFound] true — USER_NOT_FOUND).
typedef RecipientChecked = Future<void> Function(String peer, bool notFound);

/// Uploads an encrypted attachment; returns the server's file id.
typedef DirectUpload = Future<String> Function(
    Uint8List encryptedData, String contentHash);

class DirectOutbox {
  DirectOutbox({
    required DirectOutboxDao jobs,
    required MessageDao messages,
    required AttachmentDao attachments,
    required EncryptedMessageHandler Function() handler,
    required bool Function() isConnected,
    required Stream<bool> connectionChanges,
    required DirectUpload upload,
    required Future<String> Function() documentsPath,
    ExpiringMessageManager? expiring,
    NameCertService? nameCerts,
    RecipientChecked? onRecipientChecked,
    DateTime Function()? now,
    this.ackTimeout = const Duration(seconds: 20),
  })  : _nameCerts = nameCerts,
        _onRecipientChecked = onRecipientChecked,
        _jobs = jobs,
        _messages = messages,
        _attachments = attachments,
        _handler = handler,
        _isConnected = isConnected,
        _connectionChanges = connectionChanges,
        _upload = upload,
        _documentsPath = documentsPath,
        _expiring = expiring,
        _now = now ?? DateTime.now;

  /// A message not taken by the server this long after it was written fails
  /// (the user can send it again from the bubble).
  static const Duration maxAge = Duration(hours: 24);

  /// A control job (a contact notice) not taken by the server this long
  /// after it was queued is dropped.
  static const Duration controlMaxAge = Duration(days: 7);

  /// The job kind of a control (a contact notice): no local_messages row.
  static const String controlKind = 'control';

  /// Attempts a contact_added waits for this account's name certificate
  /// (the server could not give one: offline, rate-limited) before it goes
  /// without one. With [backoff] that is a few seconds while connected — the
  /// peer's lane (its messages after the notice) is never held longer.
  static const int noticeCertAttempts = 3;

  /// The first wait after a failed attempt; doubled per attempt up to
  /// [maxBackoff]. A reconnect lets every job go at once anyway.
  static const Duration baseBackoff = Duration(seconds: 2);
  static const Duration maxBackoff = Duration(minutes: 5);

  /// Server ack codes that will not change by trying again.
  static const Set<String> refusedCodes = {
    'INVALID_REQUEST',
    'USER_NOT_FOUND',
    'UNSUPPORTED_TYPE',
    'FORBIDDEN',
    'NOT_FOUND',
    'SEALED_RETRY_UNSUPPORTED',
  };

  /// How long a send waits for the server's ack before it counts as not
  /// delivered (an ack that comes later still settles the message).
  final Duration ackTimeout;

  final DirectOutboxDao _jobs;
  final MessageDao _messages;
  final AttachmentDao _attachments;
  final EncryptedMessageHandler Function() _handler;
  final bool Function() _isConnected;
  final Stream<bool> _connectionChanges;
  final DirectUpload _upload;
  final Future<String> Function() _documentsPath;
  final ExpiringMessageManager? _expiring;
  final NameCertService? _nameCerts;
  final RecipientChecked? _onRecipientChecked;
  final DateTime Function() _now;

  StreamSubscription<bool>? _connectionSub;
  Timer? _timer;
  bool _started = false;
  bool _stopped = false;
  bool _draining = false;

  /// Passes in a row this device could not finish (disk, database).
  int _failures = 0;
  bool _drainAgain = false;
  Future<void>? _drainDone;

  /// The E2EE metadata an attachment send carries (see _uploadAttachment),
  /// with its server-made parts at their fixed sizes: fileId 36, fileKey 44
  /// (base64 of 32 bytes), contentHash 64.
  static Map<String, dynamic> _attachmentMetadataEstimate(
      String fileName, String mimeType, int size, int? duration) {
    const fileId = '00000000-0000-4000-8000-000000000000';
    return {
      'fileId': fileId,
      'fileName': fileName,
      'mimeType': mimeType,
      'size': size,
      'duration': ?duration,
      'fileKey': 'A' * 44,
      'contentHash': '0' * 64,
      'attachments': [
        {'fileId': fileId, 'fileName': fileName, 'mimeType': mimeType, 'size': size},
      ],
    };
  }

  /// The wait after [attempts] failed attempts.
  static Duration backoff(int attempts) {
    if (attempts <= 0) return Duration.zero;
    final shift = attempts - 1 > 16 ? 16 : attempts - 1;
    final ms = baseBackoff.inMilliseconds * (1 << shift);
    return ms > maxBackoff.inMilliseconds ? maxBackoff : Duration(milliseconds: ms);
  }

  int get _nowMs => _now().millisecondsSinceEpoch;

  /// Follow the socket: every (re)connect lets all jobs go at once. Drains
  /// what is queued from before (an earlier run of the app).
  void start() {
    if (_started) return;
    _started = true;
    _stopped = false;
    _connectionSub = _connectionChanges.listen((connected) {
      if (!connected) return;
      unawaited(() async {
        try {
          await _jobs.retryAllNow();
        } catch (e) {
          debugPrint('[DirectOutbox] the waits not ended: ${errorLabel(e)}');
        }
        await drain();
      }());
    });
    unawaited(drain());
  }

  Future<void> stop() async {
    _stopped = true;
    _started = false;
    _timer?.cancel();
    _timer = null;
    await _connectionSub?.cancel();
    _connectionSub = null;
    await _drainDone;
  }

  /// Queue the text message [messageId] (already stored and shown as
  /// `sending`) for [peer]. [linkPreview]: the preview built while it was
  /// written (SC-39) — dropped when the message would not fit with it, else
  /// kept in the row's metadata (the bubble shows it) and in the job.
  Future<void> enqueueText({
    required String messageId,
    required String peer,
    required String text,
    int? ttlSeconds,
    String? replyToId,
    String? replyToPreview,
    String? replyToSenderId,
    LinkPreview? linkPreview,
  }) async {
    // SC-40 §2.2: a quoted preview is cut to 200 UTF-16 code units (at a
    // grapheme boundary), and a message too large to seal is failed at once
    // instead of being queued.
    final preview = replyToPreview == null ? null : truncateAtGrapheme(replyToPreview, replyPreviewMaxCodeUnits);
    // SC-39 §2.1-4: a link preview that would make the message too large is
    // left out — the message goes without it. (Its wire object has one fixed
    // size: leaving out only its image would not make it smaller.)
    var link = linkPreview;
    if (link != null &&
        !sealedMessageFits(
          text: text,
          type: MessageType.text,
          ttlSeconds: ttlSeconds,
          replyToId: replyToId,
          replyToPreview: preview,
          replyToSenderId: replyToSenderId,
          linkPreview: link,
        )) {
      link = null;
    }
    if (!sealedMessageFits(
      text: text,
      type: MessageType.text,
      ttlSeconds: ttlSeconds,
      replyToId: replyToId,
      replyToPreview: preview,
      replyToSenderId: replyToSenderId,
    )) {
      debugPrint('[DirectOutbox] $messageId too large to send — failed');
      await _messages.updateOutgoingStatus(messageId, 'failed');
      return;
    }
    if (link != null) {
      await _messages.updateMetadata(messageId, jsonEncode(withLinkPreview(null, link)));
    }
    await _put(
      messageId: messageId,
      peer: peer,
      kind: MessageType.text,
      phase: DirectOutboxPhase.send,
      payload: {
        'text': text,
        'ttl': ?ttlSeconds,
        'replyToId': ?replyToId,
        'replyToPreview': ?preview,
        'replyToSenderId': ?replyToSenderId,
        linkPreviewMetadataKey: ?link?.toStored(),
      },
    );
  }

  /// Queue the file or voice message [messageId] (already stored and shown
  /// as `sending`, its plaintext kept at [relativePath] under the app
  /// documents directory) for [peer]: the job uploads it, then sends.
  Future<void> enqueueAttachment({
    required String messageId,
    required String peer,
    required MessageType kind,
    required String text,
    required String relativePath,
    required String fileName,
    required String mimeType,
    required int size,
    int? durationSeconds,
    int? ttlSeconds,
  }) async {
    assert(kind == MessageType.file || kind == MessageType.voice);
    // SC-40 §2.2: measured with the metadata the send will carry (ids, key and
    // hash at their fixed sizes).
    if (!sealedMessageFits(
      text: text,
      type: kind,
      ttlSeconds: ttlSeconds,
      metadata: _attachmentMetadataEstimate(fileName, mimeType, size, durationSeconds),
    )) {
      debugPrint('[DirectOutbox] $messageId too large to send — failed');
      await _messages.updateOutgoingStatus(messageId, 'failed');
      return;
    }
    await _put(
      messageId: messageId,
      peer: peer,
      kind: kind,
      phase: DirectOutboxPhase.upload,
      payload: {
        'text': text,
        'ttl': ?ttlSeconds,
        'relativePath': relativePath,
        'fileName': fileName,
        'mimeType': mimeType,
        'size': size,
        'duration': ?durationSeconds,
      },
    );
  }

  /// Queue the contact notice [notice] for [peer]: a control job with no
  /// message row, sent in order with the peer's messages. A contact_added
  /// takes this account's name certificate when it is sent.
  Future<void> enqueueNotice({
    required String peer,
    required ContactNotice notice,
  }) async {
    if (!IdentityBindingV1.isValidSnowId(peer)) {
      throw ArgumentError('outbox: not an account');
    }
    if (!notice.isAdded) {
      // "I removed you" after an "I added you" that did not leave yet (the
      // user requested and cancelled while offline): the peer never needs to
      // see the request. (One already on its way is followed by this.)
      for (final job in await _jobs.forPeer(peer)) {
        if (job.kind == controlKind && _isAddedNotice(job)) {
          await _jobs.remove(job.messageId);
        }
      }
    }
    await _jobs.put(DirectOutboxJobsCompanion.insert(
      // A control job has no row: a random UUID is its id.
      messageId: const Uuid().v4(),
      peer: peer,
      kind: controlKind,
      phase: DirectOutboxPhase.send,
      payload: jsonEncode({
        'inner': notice.inner,
        'control': notice.isControl,
        'nameCert': notice.carriesNameCert,
      }),
      createdAtMs: _nowMs,
      attempts: const Value(0),
      nextAttemptAtMs: const Value(0),
    ));
    unawaited(drain());
  }

  /// Queue the sealed control [inner] for [peer] — e.g. a community join
  /// request (roster_join_request, design 2026-12-08 §3.5): a control job
  /// with no message row, sent in order with the peer's messages, silent (a
  /// sealed_control row, no push), with this account's name certificate when
  /// [nameCert] (the peer sees who asks).
  Future<void> enqueueControl({
    required String peer,
    required Map<String, Object?> inner,
    bool nameCert = false,
  }) async {
    if (!IdentityBindingV1.isValidSnowId(peer)) {
      throw ArgumentError('outbox: not an account');
    }
    if (inner['type'] is! String) throw ArgumentError('outbox: a control names its type');
    await _jobs.put(DirectOutboxJobsCompanion.insert(
      messageId: const Uuid().v4(),
      peer: peer,
      kind: controlKind,
      phase: DirectOutboxPhase.send,
      payload: jsonEncode({'inner': inner, 'control': true, 'nameCert': nameCert}),
      createdAtMs: _nowMs,
      attempts: const Value(0),
      nextAttemptAtMs: const Value(0),
    ));
    unawaited(drain());
  }

  static bool _isAddedNotice(DirectOutboxRow job) {
    try {
      final payload = jsonDecode(job.payload);
      final inner = payload is Map ? payload['inner'] : null;
      return inner is Map && inner['type'] == contactAddedType;
    } catch (_) {
      return false;
    }
  }

  /// [peer] was blocked: every job of it goes — nothing more is sent to it.
  /// A message among them reads `failed` (the user can send it again after
  /// an unblock). Never throws.
  Future<void> dropPeer(String peer) async {
    try {
      final jobs = await _jobs.forPeer(peer);
      for (final job in jobs) {
        if (job.kind != controlKind) {
          await _messages.updateOutgoingStatus(job.messageId, 'failed');
        }
      }
      await _jobs.removeForPeer(peer);
      await _dropFiles(jobs);
    } catch (e) {
      debugPrint('[DirectOutbox] jobs of a blocked account not dropped: '
          '${e.runtimeType}');
    }
  }

  /// Send the failed message [messageId] again: a new job built from its
  /// stored row (and, for an attachment never uploaded, its kept copy). False
  /// when it is not a failed 1:1 message of this device or there is nothing
  /// to send it from.
  Future<bool> retry(String messageId) async {
    final row = await _messages.getMessageById(messageId);
    if (row == null || row.outgoingStatus != 'failed') return false;
    final peer = row.conversationId;
    if (!IdentityBindingV1.isValidSnowId(peer)) return false;
    final ttl = row.expiresIn > 0 ? row.expiresIn : null;
    final kind = MessageType.values.asNameMap()[row.type];
    if (kind == null || kind == MessageType.system) return false;

    final String phase;
    final Map<String, Object?> payload;
    if (kind == MessageType.text) {
      phase = DirectOutboxPhase.send;
      payload = {
        'text': row.plaintext,
        'ttl': ?ttl,
        'replyToId': ?row.replyToId,
        'replyToPreview': ?row.replyToPreview,
        'replyToSenderId': ?row.replyToSenderId,
        // The preview the row keeps (SC-39): never fetched again.
        linkPreviewMetadataKey: ?_storedLinkPreview(row.metadata, row.plaintext)?.toStored(),
      };
    } else {
      Map<String, dynamic>? meta;
      try {
        final raw = row.metadata;
        if (raw != null) meta = jsonDecode(raw) as Map<String, dynamic>;
      } catch (_) {
        meta = null;
      }
      if (meta != null && meta['fileId'] is String && meta['fileKey'] is String) {
        phase = DirectOutboxPhase.send;
        payload = {'text': row.plaintext, 'ttl': ?ttl, 'metadata': meta};
      } else {
        final atts = await _attachments.getForMessage(messageId);
        final kept = atts.where((a) => a.localPath != null).firstOrNull;
        if (kept == null) return false;
        phase = DirectOutboxPhase.upload;
        payload = {
          'text': row.plaintext,
          'ttl': ?ttl,
          'relativePath': kept.localPath,
          'fileName': (meta?['fileName'] as String?) ?? kept.fileName ?? 'file',
          'mimeType': kept.contentType,
          'size': kept.fileSize,
          'duration': ?(meta?['duration'] as int?),
        };
      }
    }
    await _messages.updateOutgoingStatus(messageId, 'sending');
    await _put(
      messageId: messageId,
      peer: peer,
      kind: kind,
      phase: phase,
      payload: payload,
    );
    return true;
  }

  /// The link preview a message row keeps in its metadata, or null.
  static LinkPreview? _storedLinkPreview(String? metadata, String text) {
    if (metadata == null) return null;
    try {
      final json = jsonDecode(metadata);
      return json is Map<String, dynamic> ? LinkPreview.fromMetadata(json, text) : null;
    } catch (_) {
      return null;
    }
  }

  Future<void> _put({
    required String messageId,
    required String peer,
    required MessageType kind,
    required String phase,
    required Map<String, Object?> payload,
  }) async {
    await _jobs.put(DirectOutboxJobsCompanion.insert(
      messageId: messageId,
      peer: peer,
      kind: kind.name,
      phase: phase,
      payload: jsonEncode(payload),
      createdAtMs: _nowMs,
      attempts: const Value(0),
      nextAttemptAtMs: const Value(0),
    ));
    unawaited(drain());
  }

  /// Send what may go now. Concurrent calls fold into the running one (it
  /// passes over the jobs again before it ends).
  Future<void> drain() {
    if (_stopped) return Future.value();
    if (_draining) {
      _drainAgain = true;
      return _drainDone ?? Future.value();
    }
    _draining = true;
    final done = _drainLoop();
    _drainDone = done;
    return done;
  }

  Future<void> _drainLoop() async {
    try {
      while (!_stopped) {
        _drainAgain = false;
        final progressed = await _pass();
        _failures = 0;
        if (!progressed && !_drainAgain) break;
      }
    } catch (e) {
      // This device could not read or write its jobs: tried again soon (_armTimer), also without a reconnect.
      _failures++;
      debugPrint('[DirectOutbox] drain failed: ${errorLabel(e)}');
    } finally {
      _draining = false;
      await _armTimer();
    }
  }

  /// One pass: fail what is too old, then try the oldest job of each peer
  /// that is due. True when a job ended (so the next of its peer may go).
  Future<bool> _pass() async {
    final now = _nowMs;
    var progressed = false;
    final peersSeen = <String>{};
    for (final job in await _jobs.allJobs()) {
      if (_stopped) return progressed;
      if (now - job.createdAtMs > _maxAgeOf(job).inMilliseconds) {
        debugPrint('[DirectOutbox] ${job.messageId} too old — failed');
        await _fail(job);
        progressed = true;
        continue;
      }
      // Only the oldest job of a peer may go: its messages keep their order.
      if (!peersSeen.add(job.peer)) continue;
      if (job.nextAttemptAtMs > now) continue;
      if (!_isConnected()) continue;
      DirectSendOutcome outcome;
      try {
        outcome = await _attempt(job);
      } catch (e) {
        // This device failed. A message the server took goes out once more: the server and the peer know its id.
        debugPrint('[DirectOutbox] ${job.messageId} not finished (${errorLabel(e)}) — later');
        outcome = DirectSendOutcome.later;
      }
      switch (outcome) {
        case DirectSendOutcome.done:
          progressed = true;
        case DirectSendOutcome.refused:
          await _fail(job);
          progressed = true;
        case DirectSendOutcome.later:
          final attempts = job.attempts + 1;
          await _jobs.postpone(
            job.messageId,
            attempts: attempts,
            nextAttemptAtMs: _nowMs + backoff(attempts).inMilliseconds,
          );
      }
    }
    return progressed;
  }

  static Duration _maxAgeOf(DirectOutboxRow job) =>
      job.kind == controlKind ? controlMaxAge : maxAge;

  Future<DirectSendOutcome> _attempt(DirectOutboxRow job) async {
    if (job.kind == controlKind) return _sendControl(job);
    // The message went away (deleted, expired) or was settled under the
    // server's id already (a status event swapped it): nothing to send.
    if (await _messages.getMessageById(job.messageId) == null) {
      await _jobs.remove(job.messageId);
      final kept = (jsonDecode(job.payload) as Map)['relativePath'];
      if (kept is String) await AttachmentStorage.deleteStored([kept], usedNames: _attachments.usedFileNames);
      return DirectSendOutcome.done;
    }
    final kind = MessageType.values.asNameMap()[job.kind];
    if (kind == null) return DirectSendOutcome.refused;
    var payload = (jsonDecode(job.payload) as Map).cast<String, dynamic>();
    if (job.phase == DirectOutboxPhase.upload) {
      final (uploaded, outcome) = await _uploadAttachment(job, payload);
      if (uploaded == null) return outcome;
      payload = uploaded;
    }
    return _send(job, kind, payload);
  }

  /// Upload the kept copy of [job]'s attachment. Returns the payload with
  /// the E2EE metadata, or null with why not (`later`: no network / server;
  /// `refused`: the kept copy is gone).
  Future<(Map<String, dynamic>?, DirectSendOutcome)> _uploadAttachment(
    DirectOutboxRow job,
    Map<String, dynamic> payload,
  ) async {
    final relativePath = payload['relativePath'] as String?;
    final fileName = payload['fileName'] as String? ?? 'file';
    final mimeType = payload['mimeType'] as String? ?? 'application/octet-stream';
    if (relativePath == null) return (null, DirectSendOutcome.refused);
    final Uint8List bytes;
    try {
      final file = File('${await _documentsPath()}/$relativePath');
      if (!await file.exists()) {
        debugPrint('[DirectOutbox] ${job.messageId} kept copy is gone — failed');
        return (null, DirectSendOutcome.refused);
      }
      bytes = await file.readAsBytes();
    } on FileSystemException catch (e) {
      // It is there; this device cannot read it now.
      debugPrint('[DirectOutbox] ${job.messageId} kept copy not read (${errorLabel(e)}) — later');
      return (null, DirectSendOutcome.later);
    }
    final String fileId;
    final EncryptedFileResult enc;
    try {
      // XSalsa20-Poly1305 with a fresh key per upload: the server stores
      // only ciphertext; the key travels inside the E2EE payload.
      enc = await FileEncryptor.encryptFile(bytes);
      fileId = await _upload(enc.encryptedData, enc.contentHash);
    } catch (e) {
      debugPrint('[DirectOutbox] ${job.messageId} upload not done '
          '(${e.runtimeType}) — later');
      return (null, DirectSendOutcome.later);
    }
    final size = (payload['size'] as int?) ?? bytes.length;
    final duration = payload['duration'] as int?;
    final metadata = <String, dynamic>{
      'fileId': fileId,
      'fileName': fileName,
      'mimeType': mimeType,
      'size': size,
      'duration': ?duration,
      'fileKey': base64Encode(enc.fileKey),
      'contentHash': enc.contentHash,
      // The multi-attachment shape the receiver's queue consumes.
      'attachments': [
        {'fileId': fileId, 'fileName': fileName, 'mimeType': mimeType, 'size': size},
      ],
    };
    final next = {...payload, 'metadata': metadata};
    await _messages.updateMetadata(job.messageId, jsonEncode(metadata));
    await _attachments.markUploaded('att_${job.messageId}_0', fileId);
    await _jobs.toSend(job.messageId, jsonEncode(next));
    return (next, DirectSendOutcome.done);
  }

  Future<DirectSendOutcome> _send(
    DirectOutboxRow job,
    MessageType kind,
    Map<String, dynamic> payload,
  ) async {
    final text = payload['text'] as String? ?? '';
    final ttl = payload['ttl'] as int?;
    final metadata = (payload['metadata'] as Map?)?.cast<String, dynamic>();
    final ack = Completer<Object?>();
    var waiting = true;
    void onAck(dynamic response) {
      if (waiting) {
        if (!ack.isCompleted) ack.complete(response);
      } else {
        // An ack after the wait gave up still settles the message.
        unawaited(_settle(job.messageId, response).catchError((Object e) {
          debugPrint('[DirectOutbox] ${job.messageId} late ack not stored (${errorLabel(e)})'); // the job stays
        }));
      }
    }

    final handler = _handler();
    if (!handler.isSealedSenderAvailable) {
      // Sealed only (SC-05, 2026-11-10 report): never a non-sealed send that
      // names the sender to the server. Sealed Sender is active as soon as
      // an account is signed in (the server keys are pinned in the build) —
      // until then the message waits.
      debugPrint('[DirectOutbox] ${job.messageId} sealed sender not active — later');
      return DirectSendOutcome.later;
    }
    // This account's name goes with the first message to a peer and with
    // the next one after it changed (NameCertService) — never asked for.
    final cert = await _nameCertFor(job.peer);
    try {
      await handler.sendSealedMessage(
        conversationId: job.peer,
        recipientId: job.peer,
        text: text,
        clientMessageId: job.messageId,
        type: kind,
        metadata: metadata,
        ttlSeconds: ttl,
        replyToId: payload['replyToId'] as String?,
        replyToPreview: payload['replyToPreview'] as String?,
        replyToSenderId: payload['replyToSenderId'] as String?,
        nameCert: cert?.base64,
        linkPreview: kind == MessageType.text ? LinkPreview.accept(payload[linkPreviewMetadataKey], text) : null,
        onAck: onAck,
      );
    } on IdentityBindingInvalidException {
      // B-2: the peer's identity binding is forged / downgraded / replayed —
      // terminal for this message (the security notice was emitted).
      waiting = false;
      return DirectSendOutcome.refused;
    } on SealedPlaintextTooLargeException {
      // SC-40: too large to seal — final (as later it would block this peer's
      // lane for a day). Nothing left the device; the ratchet did not move.
      waiting = false;
      return DirectSendOutcome.refused;
    } on RecipientAccountNotFound {
      // QA-25: no session could be set up because the account does not exist
      // (the server answered the key fetch with USER_NOT_FOUND) — final, as a
      // refused send; the friend list is told.
      waiting = false;
      await _recipientChecked(job.peer, notFound: true);
      return DirectSendOutcome.refused;
    } catch (e) {
      // No session yet (prekeys not reachable), no certificate: later.
      waiting = false;
      debugPrint('[DirectOutbox] ${job.messageId} not sent (${e.runtimeType}) — later');
      return DirectSendOutcome.later;
    }

    final response = await ack.future.timeout(ackTimeout, onTimeout: () => null);
    waiting = false;
    if (response is! Map) {
      debugPrint('[DirectOutbox] ${job.messageId} no ack in time — later');
      return DirectSendOutcome.later;
    }
    final error = response['error'];
    if (error != null) {
      final code = error is Map ? error['code'] as String? : null;
      debugPrint('[DirectOutbox] ${job.messageId} refused by the server ($code)');
      if (code == 'USER_NOT_FOUND') await _recipientChecked(job.peer, notFound: true);
      return refusedCodes.contains(code)
          ? DirectSendOutcome.refused
          : DirectSendOutcome.later;
    }
    await _settle(job.messageId, response);
    if (cert != null) await _announced(job.peer, cert);
    await _recipientChecked(job.peer, notFound: false);
    return DirectSendOutcome.done;
  }

  /// This account's certificate when [peer] should get it with the next
  /// envelope, or null. Never throws.
  Future<NameCertificate?> _nameCertFor(String peer, {bool always = false}) async {
    try {
      return await _nameCerts?.certToAttach(peer, always: always);
    } catch (_) {
      return null;
    }
  }

  Future<void> _announced(String peer, NameCertificate cert) async {
    try {
      await _nameCerts?.markAnnounced(peer, cert.issuedAtMs);
    } catch (_) {
      // Sent again with the next message: harmless.
    }
  }

  /// One attempt of a control job: seal its inner payload (with this
  /// account's name certificate when it carries one) after the peer's
  /// identity was refreshed, and wait for the server's ack.
  Future<DirectSendOutcome> _sendControl(DirectOutboxRow job) async {
    final Map<String, dynamic> payload;
    try {
      payload = (jsonDecode(job.payload) as Map).cast<String, dynamic>();
    } catch (_) {
      return DirectSendOutcome.refused;
    }
    final inner = payload['inner'];
    if (inner is! Map) return DirectSendOutcome.refused;
    final body = inner.cast<String, dynamic>();
    final handler = _handler();
    if (!handler.isSealedSenderAvailable) return DirectSendOutcome.later;
    NameCertificate? cert;
    if (payload['nameCert'] == true) {
      cert = await _nameCertFor(job.peer, always: true);
      if (cert != null) {
        body['nameCert'] = cert.base64;
      } else if (job.attempts < noticeCertAttempts) {
        // A contact notice names its sender by the certificate: it waits a
        // little for one (the server may be back in a moment)...
        debugPrint('[DirectOutbox] ${job.messageId} no name certificate — later');
        return DirectSendOutcome.later;
      }
      // ...but never holds the peer's lane for long: without one the peer
      // shows this account by its chat name, and the next message to it
      // carries the certificate (nothing was announced).
    }

    final ack = Completer<Object?>();
    var waiting = true;
    void onAck(dynamic response) {
      if (waiting && !ack.isCompleted) ack.complete(response);
    }

    try {
      await handler.sendSealedPayload(
        recipientId: job.peer,
        payload: body,
        control: payload['control'] == true,
        onAck: onAck,
      );
    } on IdentityBindingInvalidException {
      waiting = false;
      return DirectSendOutcome.refused;
    } on SealedPlaintextTooLargeException {
      waiting = false;
      return DirectSendOutcome.refused;
    } on RecipientAccountNotFound {
      waiting = false; // QA-25: the account does not exist
      await _recipientChecked(job.peer, notFound: true);
      return DirectSendOutcome.refused;
    } on SignalProtocolException {
      waiting = false; // the identity directory cannot be reached
      return DirectSendOutcome.later;
    } catch (e) {
      waiting = false;
      debugPrint('[DirectOutbox] ${job.messageId} control not sent '
          '(${e.runtimeType}) — later');
      return DirectSendOutcome.later;
    }
    final response = await ack.future.timeout(ackTimeout, onTimeout: () => null);
    waiting = false;
    if (response is! Map) {
      debugPrint('[DirectOutbox] ${job.messageId} control: no ack in time — later');
      return DirectSendOutcome.later;
    }
    final error = response['error'];
    if (error != null) {
      final code = error is Map ? error['code'] as String? : null;
      debugPrint('[DirectOutbox] ${job.messageId} control refused ($code)');
      if (code == 'USER_NOT_FOUND') await _recipientChecked(job.peer, notFound: true);
      return refusedCodes.contains(code)
          ? DirectSendOutcome.refused
          : DirectSendOutcome.later;
    }
    if (response['messageId'] is! String) return DirectSendOutcome.later;
    await _jobs.remove(job.messageId);
    if (cert != null) await _announced(job.peer, cert);
    await _recipientChecked(job.peer, notFound: false);
    return DirectSendOutcome.done;
  }

  /// Tell the contact list what the server said about [peer]. Never throws
  /// (the send's outcome does not depend on it).
  Future<void> _recipientChecked(String peer, {required bool notFound}) async {
    try {
      await _onRecipientChecked?.call(peer, notFound);
    } catch (e) {
      debugPrint('[DirectOutbox] recipient check not noted: ${e.runtimeType}');
    }
  }

  /// The server took [messageId] ([response] is its ack): the row takes the
  /// server's id (its attachment and expiry timer too) and `sent`, and the
  /// job ends — both or neither: a row that still reads `sending` keeps its
  /// job. Idempotent — a status event may have swapped the id first.
  Future<void> _settle(String messageId, Object? response) async {
    if (response is! Map || response['error'] != null) return;
    final id = response['messageId'];
    // None: taken without a row (a recipient that cannot receive this kind).
    final serverId = id is String && id.isNotEmpty ? id : null;
    final job = await _jobs.job(messageId);
    await _jobs.transaction(() async {
      await _messages.updateOutgoingStatus(messageId, 'sent', serverMessageId: serverId);
      await _jobs.remove(messageId);
    });
    if (serverId != null) _expiring?.rekey(messageId, serverId);
    await _dropFiles([?job]);
  }

  /// The kept copies of the attachments [ended] jobs named: they go when nothing else names them — the message was
  /// deleted while its send waited. Call it once the jobs are gone.
  Future<void> _dropFiles(Iterable<DirectOutboxRow> ended) async {
    final paths = <String>[];
    for (final job in ended) {
      try {
        if ((jsonDecode(job.payload) as Map)['relativePath'] case final String path) paths.add(path);
      } catch (_) {
        // No payload to read: no file it names.
      }
    }
    await AttachmentStorage.deleteStored(paths, usedNames: _attachments.usedFileNames);
  }

  /// [job] ends without the server having taken it: a message row reads
  /// `failed`; a control job is dropped.
  Future<void> _fail(DirectOutboxRow job) async {
    if (job.kind != controlKind) {
      await _messages.updateOutgoingStatus(job.messageId, 'failed');
    }
    await _jobs.remove(job.messageId);
    await _dropFiles([job]);
  }

  /// Wake up for what is due next: a postponed peer head (only while
  /// connected — a reconnect drains by itself) or the age limit of the
  /// oldest job. Never sooner than [_minWake], so a job that cannot go now
  /// is never spun on.
  Future<void> _armTimer() async {
    _timer?.cancel();
    _timer = null;
    if (_stopped) return;
    final List<DirectOutboxRow> jobs;
    try {
      jobs = await _jobs.allJobs();
    } catch (e) {
      if (_failures == 0) _failures = 1;
      _timer = Timer(backoff(_failures), () => unawaited(drain()));
      return;
    }
    if (_stopped || jobs.isEmpty) return;
    final now = _nowMs;
    // The age limit of every job is a deadline in any case.
    var next = jobs
        .map((j) => j.createdAtMs + _maxAgeOf(j).inMilliseconds + 1)
        .reduce((a, b) => a < b ? a : b);
    if (_isConnected()) {
      final heads = <String>{};
      for (final j in jobs) {
        if (!heads.add(j.peer)) continue;
        // One that became due during the pass counts too.
        if (j.nextAttemptAtMs < next) {
          next = j.nextAttemptAtMs;
        }
      }
    }
    if (_failures > 0) {
      final retry = now + backoff(_failures).inMilliseconds;
      if (retry < next) next = retry;
    }
    var delay = Duration(milliseconds: next - now);
    if (delay < _minWake) delay = _minWake;
    _timer = Timer(delay, () => unawaited(drain()));
  }

  static const Duration _minWake = Duration(seconds: 1);
}
