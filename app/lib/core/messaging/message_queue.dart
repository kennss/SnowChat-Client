/// @file        message_queue.dart
/// @description Phase 6 — Single serial processing queue for incoming 1:1 messages
///              (sealed, sealed control). Group messages are rows of the group
///              queue (core/group_v2); this queue hands them to it (onGv2Rows) and runs the
///              follow-ups of a stored v2 message. Eliminates race conditions by ensuring
///              every message goes through one worker, in order, with atomic state mutation.
///              ACKs the server only after successful processing.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-04-07
/// @lastUpdated 2026-12-22 (P-19: a failure of this device keeps the message for a retry; what it left on the server is
///              fetched once it works again, also after a failed fetch, and rows beyond the limit keep their order; storageTrouble). Earlier 2026-12-11 (QA-19: a join request is a MainIsolateProbe phase). Earlier 2026-12-10 (R-06: F-08 — a stored row sent again is recorded consumed in the stored row's sender's
///              name when its envelope unseals to that sender; no ACK without the record on the placeholder and
///              copy paths, and a copy is recorded. F-10 — a control's local effect and its consumed record (the
///              durable "applied" mark) are written in one transaction (_applyControlOnce); a record that cannot be
///              written applies nothing and leaves the row unacknowledged with its kept plaintext. F-11 — the kept
///              plaintext is forgotten before the record, and on every terminal branch (blocked, refused payload).
///              A1 — a malformed message is acknowledged with no record, retry, placeholder or reset; a prekey
///              message no new session opens never resets (resetsAfterFailedDecrypt). An unsend reads the documents
///              directory only for an attachment it deletes). Earlier 2026-12-10 (Sealed Sender v3 design §15: '_' keys of a server row are dropped; handlers acknowledge
///              nothing — the drain acknowledges after the consumed record, and not at all when it could not be
///              written; a record only once its placeholder is stored; the kept plaintext is dropped once the
///              result is stored; SPK self-heal only for an attributed failure; consumedTagKey). Earlier 2026-12-09
///              (Sealed Sender v3 design §6.2, §7: a consumed 1:1 envelope is dropped before it is opened;
///              one is recorded once its outcome is committed — opened, or an attributed failure handled — before its
///              ACK; a copy (SealedDuplicateException) and an envelope that did not unseal (SealedUnopenedException) are
///              acknowledged silently; a failure not attributable to its sender leaves no placeholder, reset or record).
///              Earlier 2026-12-09 (F-14: a prekey message its base key's state cannot open leaves a placeholder unless it is a
///              copy of one seen before). Earlier 2026-12-08 (a community join request — sealed control roster_join_request — is kept for the group actions before it is acknowledged: onJoinRequest / onJoinRequestKept; its name certificate names the requester). Earlier 2026-12-06 (a queued VoIP signal goes to injectVoipEnvelope with its row's
///              serverTimestamp — the missed-call row shows when the server took the call_end in, not
///              when this device got to it; §3.5-1 of the 1130 fixes design).
///              Earlier 2026-12-01 (comments translated to English; SC-38 §1.3-5: a duplicate prekey message is acknowledged and dropped — no retry, placeholder
///              or reset; SC-44 §3.1: a peer's read receipt is not shown while read receipts are off; SC-43 §2.5: a failed decrypt resets only with an account this user chose (recoverAfterFailedDecrypt),
///              any other's sessions are archived locally and nothing is sent; SC-40 §2.2-6: the 1:1 fetch follows `more` while a page brings ids not seen in the round).
///              Earlier 2026-12-01 (SC-37: a 1:1 message that is not seen gets the OS notification while the
///              app is in the background OR the app lock covers it — the in-app banner is not
///              shown under the lock). Earlier 2026-11-29 (A-15: a stored 1:1 message — and a repeat of one — goes to the delivery
///              receipt batcher (deliveryReceipts, wired by providers: a sealed delivery receipt to
///              its sender, only to accounts this user chose; not when a read receipt goes at once);
///              a peer's delivery receipt flips this user's messages to that peer from sent to
///              delivered (_applyDeliveryReceipt), on the control path and, defensively, the message
///              path). Earlier 2026-11-27 (wallet removed: no transfer-control branch — an old build's transfer_*
///              notice reaches the queue as an unknown inner type and is consumed). Earlier
///              2026-11-22 (no account or conversation id in a log line — logRef). Earlier 2026-11-22 (review fixes: a contact notice is handed on with whether it answers one of
///              this user's (onContactNotice's isAnswer), and its row id is remembered for a while —
///              wasContactNotice() — so a tap on its "New message" push opens the Friends tab; a read
///              receipt flips only this user's messages in the room of its authenticated sender; a
///              message whose room has no name yet is shown under the name this device knows for the
///              sender (peerName — the contact list, name certificates) before the short snowId; no
///              account id in a log line). Earlier 2026-11-22 (friend graph off the server — design 2026-11-22 §5.2, §12.4: a sealed
///              contact_added / contact_removed goes to onContactNotice (the contact store) and is
///              consumed — no room, no bubble, no unread; a message's name certificate is handed to
///              onPeerNameCert before the message is stored, so the room and the notification carry
///              the verified name; an inner type this build does not know is consumed and never
///              shown; a wallet transfer notice on the control path is consumed. Part 3 E: the
///              non-sealed 1:1 path (`e2ee_text`, `session_reset`, _processPrivate1to1) is gone — an
///              envelope of any other wire type is acknowledged and dropped — and so are the retry
///              request and the retry answer's placeholder fill (the server relays no retry
///              requests)). Earlier 2026-11-22 (SC-05: a sealed message that fails to decrypt resets the session and
///              sends no message_retry_request — the server refused it and it only named the sender;
///              a sealed session_reset control is consumed). Earlier 2026-11-21 (a 1:1 message whose sender's own id (`cid`) is stored already — the
///              sender's outbox sent it again after a lost ack — is acked and not stored again;
///              peerClientId is stored with each received 1:1 message). Earlier 2026-11-21 (X1: what an account this user blocked sent — BlockedSenderException from the decrypt — is acknowledged and dropped for good, never retried or answered; P5.6: fetchPending during a fetch shares it and fetches once more after — it returned at once, and the rows it was called for waited for a later trigger; P5.6: a received attachment is written only under a checked file id and extension (AttachmentStorage.relativePathFor) — a sender-supplied `../` could write anywhere in the container). Earlier 2026-11-21 (P5.6: a v2 invite is kept in the group inbox's table (onGv2Invite, wired when the queue is made) before its message is acknowledged — it was lost while the group runtime was not up). Earlier 2026-11-21 (no identity re-verification hold — the legacy key change it waited for cannot happen with mandatory bindings; no unused identityChangeHandler field). Earlier 2026-11-21 (comment: the sealed delete_chat is the only deletion signal). Earlier 2026-11-20 (v1 groups removed: no SKDM / v1 group message / GMK / server system
///              line processing, no SKDM parking, no groupsSynced; a retry response that fills
///              its placeholder is a consumed envelope (it has no row of its own — the commit
///              verify used to fail on it, retry and dead-letter it); a 1:1 message is stored in the
///              room of its authenticated sender — never in a conversation the envelope names —
///              and a retry response fills only a placeholder of the same sender; an envelope of
///              type 'system' is acknowledged and nothing stored. Earlier: group protocol v2: every
///              envelope that names a v2 group id is refused on the
///              v1 paths — also system lines and name keys; gv2GroupChanged() tells the Chats
///              list that a group changed).
///              Earlier 2026-11-13 (group protocol v2: fetchPending hands the `gv2` rows of a fetch to
///              the local inbox (onGv2Rows) and repeats while the group queue has more; an
///              envelope whose id was acknowledged in this session is acknowledged again
///              instead of processed again; the v1 Sender Key and group paths refuse a v2
///              group id; gv2MessageStored() runs the follow-ups of a stored v2 group
///              message; a sealed 1:1 message that is a v2 invite goes to onGv2Invite and
///              is consumed without a chat row). Earlier 2026-11-12 (a received GMK is stored as an unverified candidate —
///              GroupMetadataCrypto.offerCandidate — instead of overwriting the active key;
///              any 1:1 peer could previously replace the GMK of any group id).
///              Earlier 2026-11-11 (at-rest level 1: received attachments are written via AttachmentStorage.ensureDirectory() (iOS backup-excluded, CompleteUnlessOpen)). Earlier 2026-11-10 (B-2 Identity Binding v1: the identity dead-letter is replaced by the Signal-style policy — an IdentityKeyChangedException (legacy peer the user had verified) is NOT ACKed and NOT retried in-process: the server keeps the envelope and redelivers it on the next fetchPending after the user re-verifies (M2: an in-memory held set skips redelivered ids without decrypting until releaseHeldForPeer()); an IdentityBindingInvalidException (forged / downgraded / replayed binding) is terminal: ACK, no retry request, no session reset. User-visible notices come from VerifiedIdentityStore events. SKDM/GMK decrypts pass the envelope deviceId and never cache it before a verified decrypt; GMK no longer swallows the two identity failures). Earlier 2026-09-04 (sealed delete-chat: _processSealedControl dispatches inner type 'delete_chat' to the new onPeerDeletedChat callback (wired by ConversationListNotifier), so a peer's room deletion applied while this device was offline is honoured on the next queue drain). Earlier 2026-08-12 (bug #34 residue: added `groupsSynced` (wired by ConversationListNotifier.loadFromServer) — the sealed 1:1 receive path now passes trustServerCuidRows: groupsSynced so a pre-302 mis-typed group row cannot capture a queued 1:1 during the cold-start window before the heal runs; _insertDecryptionFailedPlaceholder's sender_key branch now retypeToGroup()s on the proof (and sets groupId) instead of relying on findOrCreate, which returns an existing mis-typed row untouched). Earlier 2026-08-06 (conversation-preview sync: added onGroupMessageDecoded callback — fired in _processGroupMessage after decrypt so the in-memory Chats-list group preview gets the real plaintext (the live wire listener only had a null-text "[New message]" placeholder → "No messages yet" until restart). Added onConversationPreviewStale callback — fired from _applyUnsend per affected conversation so an unsent last message's preview is recomputed instead of lingering. Earlier 2026-07-15 (sealed unsend: _processSealedControl dispatches inner type 'delete' → _applyUnsend physically removes rows, guarded by senderSnowchatId match (can't delete others' messages) + 5-min window. Sealed read receipt: _processSealedControl() consumes wire type 'sealed_control' — applies outgoingStatus='read' via markOutgoingAsRead, ACKs, never inserts; defense-in-depth _isReadReceipt skip in _processSealedMessage before the drift insert; live-read receipts now sealed E2EE instead of plaintext message_read). Earlier 2026-05-14 (sealed routing, the right way: decrypted.conversationId is the sender's server-CUID — meaningless to the receiver and the source of phantom rows when both canonical + foreign-id rows coexist post-dedupe. Stop trusting it; always resolve by findDirectByParticipant, deterministic snow-id fallback when no row yet.)
///
/// @functions
///  - MessageQueue: Single-worker FIFO queue for incoming message envelopes
///  - enqueue(envelope): Add an envelope to the queue (called by GlobalMessageRouter)
///  - fetchPending(): Pull all pending+delivered messages from server queue and enqueue
///  - _processNext(): Worker loop — drains queue serially
///  - _processOne(envelope): Dispatch a single envelope by type
///  - _processSealedMessage(envelope): Sealed Sender unseal + DR decrypt → drift insert
///  - _processSealedControl(envelope): silent sealed controls (receipts, unsend, delete chat,
///    session reset, contact_removed)
///  - _applyContactNotice(): a contact notice to the contact store (onContactNotice)
///  - _applyDeliveryReceipt(): a peer's delivery receipt — this user's sent rows to it become delivered
///  - _noteStored(): a stored message to the delivery receipt batcher (deliveryReceipts)
///  - wasContactNotice(): whether a row id was a contact notice handled lately (push taps)
///  - _downloadAttachment(): Download + decrypt + persist a single file attachment
///  - _insertDecryptionFailedPlaceholder(): insert placeholder row on dead-letter (required before ACK)
///  - _applyControlOnce(): a control's local effect and its consumed record in one transaction (F-10)
///  - resetsAfterFailedDecrypt(): whether a dead-lettered decrypt failure resets the session with its sender
///  - _resetAfterFailedDecrypt(): after dead-letter, reset the session with the authenticated sender
///  - _enqueueAck(messageId): Buffer ACK for batch send
///  - _flushAcks(): Flush pending ACKs to server (debounced)

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:drift/drift.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show WidgetsBinding, AppLifecycleState;

import '../blocking/block_list.dart' show BlockedSenderException;
import '../security/app_lock.dart' show AppLockView;
import '../../features/chat/models/message.dart' show Message, MessageType;
import '../../features/chat/providers/expiring_message_manager.dart';
import '../privacy/privacy_switches.dart';
import '../../features/chat/providers/mark_read_helper.dart';
import '../crypto/encrypted_message_handler.dart';
import '../crypto/double_ratchet.dart' show MessageGapException, MessageKeyEvictedException;
import '../crypto/signal_protocol_service.dart'
    show
        DuplicatePreKeyMessageException,
        MalformedMessageException,
        RefusedFirstMessage,
        SignalProtocolException,
        noSessionOpensCode,
        prekeyNotDecryptedCode,
        signedPreKeyNotHeldCode;
import '../errors/device_failure.dart';
import '../crypto/identity_binding_exception.dart';
import '../crypto/signal_session_manager.dart';
import '../group_v2/gv2_codec.dart' show gv2IsGroupId;
import '../group_v2/gv2_roster_link.dart' show gv2RosterLinkFromText;
import 'attachment_downloader.dart';
import 'delivery_receipts.dart';
import '../network/api_client.dart';
import '../network/api_endpoints.dart';
import '../network/socket_manager.dart';
import '../notifications/notification_service.dart';
import '../storage/daos/attachment_dao.dart';
import '../storage/local_file_protection.dart';
import '../storage/daos/conversation_dao.dart';
import '../storage/daos/message_dao.dart';
import '../storage/database.dart';
import '../storage/sealed_consumed_store.dart';
import '../../shared/services/message_banner_service.dart';
import '../../shared/widgets/message_banner.dart';
import '../diagnostics/log_ref.dart';
import '../diagnostics/main_isolate_probe.dart';

/// Type alias for the message envelope JSON map.
typedef Envelope = Map<String, dynamic>;

class _QueuedItem {
  final Envelope envelope;
  final DateTime enqueuedAt;

  /// Attempts whose failure is the message's, or not known.
  int retryCount = 0;

  /// Attempts whose failure is this device's.
  int deviceFailures = 0;

  /// Came with a fetch, in the server's order — not live.
  final bool fetched;

  _QueuedItem(this.envelope, this.enqueuedAt, {this.fetched = false});

  String? get id => (envelope['id'] ?? envelope['messageId']) as String?;

  bool get isControl => envelope['type'] == 'sealed_control';
}

/// Items that wait for a time of their own while the queue goes on.
class _Held {
  final List<_QueuedItem> items;

  /// Held for this device's sake: tried again on [MessageQueue.wake] too.
  final bool forDevice;
  final Timer timer;
  _Held(this.items, this.timer, {required this.forDevice});
}

/// How long [MessageQueue] waits (tests shorten it).
class MessageQueueTiming {
  /// Between two attempts at a message that fails for its own or an unknown reason.
  final List<Duration> retry;

  /// The queue's wait after a failure of this device: the first, doubling up to the longest.
  final Duration pauseFirst;
  final Duration pauseLongest;

  /// How long that lasts before the user is told ([MessageQueue.storageTrouble]).
  final Duration troubleAfter;

  const MessageQueueTiming({
    this.retry = const [
      Duration(milliseconds: 200),
      Duration(seconds: 1),
      Duration(seconds: 3),
      Duration(seconds: 8),
      Duration(seconds: 20),
    ],
    this.pauseFirst = const Duration(seconds: 30),
    this.pauseLongest = const Duration(minutes: 10),
    this.troubleAfter = const Duration(minutes: 5),
  });
}

class MessageQueue {
  final SignalSessionManager _sessionMgr;
  final EncryptedMessageHandler _e2eeHandler;
  final MessageDao _messageDao;
  final ConversationDao _conversationDao;
  final AttachmentDao _attachmentDao;

  /// Called AFTER a peer's sealed delete-chat control has already wiped the
  /// drift room, so ConversationListNotifier can drop it from in-memory state.
  /// UI-only by design: the durable work happens in [_applyDeleteChat], which
  /// must not depend on this being wired (the queue drains on cold start before
  /// the notifier is constructed).
  Future<void> Function(String peerSnowchatId, String roomId)?
      onPeerDeletedChat;

  /// Called when MessageQueue creates a new conversation in drift.
  /// ConversationListNotifier subscribes to merge it into in-memory state.
  void Function(String convId, String senderSnowId)? onNewConversation;

  /// Called after a Sealed Sender message has been unsealed and inserted
  /// into drift. The wire-level envelope hides the sender (zero-knowledge),
  /// so the live socket listener in ConversationListNotifier skips sealed
  /// envelopes ("SKIP own/null sender=null"). Without this callback the
  /// in-memory list never increments unread or refreshes the last-message
  /// preview for the remapped conversation. ConversationListNotifier wires
  /// this and runs the same UPDATE branch that non-sealed messages get.
  void Function(
    String convId,
    String senderSnowId,
    String preview,
    DateTime msgTime,
  )? onSealedMessageDecoded;

  /// Called after a group message (group protocol v2) has been stored
  /// ([gv2MessageStored]). ConversationListNotifier wires this to refresh the
  /// in-memory group row's last-message preview with the actual plaintext
  /// (drift is already updated by the v2 message sink).
  void Function(
    String groupId,
    String senderSnowId,
    String preview,
    DateTime msgTime,
  )? onGroupMessageDecoded;

  /// Called after a message row is physically removed (sealed 1:1 unsend /
  /// delete-for-everyone) so the denormalized conversation preview can be
  /// recomputed from the durable store. The queue has no conversationList ref,
  /// so ConversationListNotifier wires this to refreshPreviewAfterDelete().
  void Function(String conversationId)? onConversationPreviewStale;

  /// Group protocol v2: the rows of the group queue in a REST fetch (the
  /// `gv2` list) are handed to the local inbox (wired by providers to
  /// Gv2Runtime.receive). Returns true when the rows are stored and
  /// acknowledged — only then does the next fetch bring the rows after them.
  /// Null while group protocol v2 is off: the rows stay on the server.
  Future<bool> Function(List<dynamic> rows)? onGv2Rows;

  /// Group protocol v2: a 1:1 invite message arrived from [senderSnowId]
  /// (the sender its sealed envelope certified) in the 1:1 message
  /// [messageId]. Wired by providers when the queue is made — not by the
  /// group runtime, which may not be up yet — to keep the invite in the
  /// group inbox's table; returns once it is on disk, and only then is the
  /// message acknowledged. Taking it in happens later, in the group runtime.
  Future<void> Function(String senderSnowId, Uint8List invite, String messageId)?
  onGv2Invite;

  /// Group protocol v2: an invite was kept (wired by the group runtime: it
  /// drains). Null while the runtime is not up: it drains when it starts.
  void Function()? onGv2InviteKept;

  /// A community join request (design 2026-12-08 §3.5): kept on disk for the
  /// group actions with the authenticated sender as the requester and the
  /// 1:1 message id; returns once it is stored, and only then is the message
  /// acknowledged. Wired by providers when the queue is made.
  Future<void> Function(String senderSnowId, Uint8List link, String messageId)?
  onJoinRequest;

  /// A join request was kept (wired by the group runtime: it handles them on
  /// a pump). Null while the runtime is not up: it handles them when it starts.
  void Function()? onJoinRequestKept;

  /// Group protocol v2: a group changed on this device (wired by the
  /// conversation list to ConversationListNotifier.syncGv2Group).
  void Function(String groupId)? onGv2GroupChanged;

  /// A contact notice ([notice]: contact_added / contact_removed) from
  /// [senderSnowId] (the certified sender of its sealed envelope), with the
  /// name certificate it carried and whether it is the answer to one of this
  /// user's ([isAnswer]). Wired by providers when the queue is made (the
  /// contact store); awaited before the envelope is acknowledged.
  Future<void> Function(
    String senderSnowId,
    String notice,
    String? nameCert,
    bool isAnswer,
  )? onContactNotice;

  /// The name this device knows for an account (the contact list, its
  /// name certificates — NameCertService.nameOf), or null. Wired by
  /// providers; used when a message's room has no name yet.
  Future<String?> Function(String snowId)? peerName;

  /// Server row ids of the contact notices handled lately (newest last,
  /// at most [_noticeIdsKept]): a tap on the "New message" push of one finds
  /// no message row — it opens the Friends tab instead.
  final Set<String> _contactNoticeIds = {};
  static const int _noticeIdsKept = 64;

  /// Whether the server row [messageId] was a contact notice handled by
  /// this queue lately.
  bool wasContactNotice(String messageId) =>
      _contactNoticeIds.contains(messageId);

  /// A name certificate [cert] (base64) a message of [senderSnowId]
  /// carried: checked and applied (NameCertService.receive) before the
  /// message is stored and notified. Wired by providers.
  Future<void> Function(String senderSnowId, String cert)? onPeerNameCert;

  /// Sends the delivery receipts of stored messages (A-15). Wired by
  /// providers; null sends none.
  DeliveryReceiptBatcher? deliveryReceipts;
  final AttachmentDownloader _downloader;
  final ExpiringMessageManager _expiringManager;
  final ApiClient _apiClient;
  final SocketManager _socketManager;
  final String Function() _myIdResolver;

  /// FIFO queue of pending envelopes.
  final List<_QueuedItem> _queue = [];

  /// Worker is currently draining the queue.
  bool _processing = false;

  /// Completes when the worker transitions from draining → idle. Created
  /// lazily in [_kickWorker]; resolved in [_drain]'s finally block. Used
  /// by [waitForIdle] so callers (e.g. ConversationListNotifier) can know
  /// when all enqueued messages have been processed and conversation rows
  /// have landed in drift.
  Completer<void>? _idleCompleter;

  /// Pending ACK message IDs (batched).
  final List<String> _pendingAcks = [];
  Timer? _ackFlushTimer;

  /// Debounce window for ACK flushing.
  ///
  /// Phase 8.7 round 3: shortened from 500ms → 50ms. The longer window was
  /// designed to coalesce ACKs for batch processing throughput, but it also
  /// widened the failure window between drift commit and the network ACK
  /// being on the wire. With drift now running synchronous=FULL the commit
  /// itself dominates the latency budget, so we can afford a tighter
  /// debounce. The flush is also called explicitly by [_drain] after the
  /// queue empties (see _kickWorker / fetchPending paths) so even this
  /// short timer is just a safety net.
  static const Duration _ackFlushDelay = Duration(milliseconds: 50);

  /// Attempts at a message that fails for its own or an unknown reason.
  static const int _maxRetries = 5;

  final MessageQueueTiming _timing;

  /// Ids whose outcome is final without a stored row: not processed again in
  /// this session. Added only once the outcome is on disk.
  final Set<String> _deadLetters = {};

  /// 2026-05-04 — Signal-style VoIP signaling persistence (Phase 8.2).
  /// Server enqueues mid-call sealed envelopes (call_answer / rtc_answer /
  /// ICE / call_end) into MessageQueue with metadata.voip=true when the
  /// recipient is offline. On reconnect-fetch, [_processSealedMessage]
  /// surfaces these via this callback to CallSignaling.injectEnvelope —
  /// reusing the existing Sealed Sender unseal + DR decrypt pipeline so
  /// CallService state machine sees the same events as the live socket
  /// path. Without this hook, mid-call signaling to a briefly-offline
  /// peer is permanently lost (user report 2026-05-04: outgoing iPhone
  /// disconnects during long-idle Galaxy cold launch → Galaxy's
  /// call_answer never reaches iPhone → infinite ringback).
  ///
  /// [queuedAt] is the row's serverTimestamp (when the server took the
  /// signal in); null when the row carries none that parses.
  final Future<void> Function(String envelopeBase64, DateTime? queuedAt)?
      injectVoipEnvelope;

  MessageQueue({
    required SignalSessionManager sessionManager,
    required EncryptedMessageHandler e2eeHandler,
    required MessageDao messageDao,
    required ConversationDao conversationDao,
    required AttachmentDao attachmentDao,
    required AttachmentDownloader downloader,
    required ExpiringMessageManager expiringManager,
    required SnowDatabase database, // the consumed 1:1 sealed envelopes (SealedConsumedStore)
    required ApiClient apiClient,
    required SocketManager socketManager,
    required String Function() myIdResolver,
    required Future<Uint8List> Function() consumedTagKey,
    this.injectVoipEnvelope,
    MessageQueueTiming timing = const MessageQueueTiming(),
  })  : _timing = timing,
        _sessionMgr = sessionManager,
        _e2eeHandler = e2eeHandler,
        _messageDao = messageDao,
        _conversationDao = conversationDao,
        _attachmentDao = attachmentDao,
        _downloader = downloader,
        _expiringManager = expiringManager,
        _apiClient = apiClient,
        _socketManager = socketManager,
        _myIdResolver = myIdResolver,
        _database = database,
        _consumedStore = SealedConsumedStore(database, tagKey: consumedTagKey);

  /// The database the consumed records live in — a control's effect and its record share one transaction (F-10).
  final SnowDatabase _database;

  /// The consumed 1:1 sealed envelopes (Sealed Sender v3 design §7.1).
  final SealedConsumedStore _consumedStore;

  /// Whether a dead-lettered decrypt failure [e] resets the session with its sender (who then gets one only under
  /// the SC-43 rules of recoverAfterFailedDecrypt). Not, A1 (R-06), for a message that does not parse or a prekey
  /// message no new session opens: a reset changes nothing it was encrypted with. Nor for a message whose key was
  /// dropped (P-15): the session is healthy.
  @visibleForTesting
  static bool resetsAfterFailedDecrypt(Object e) {
    final cause = e is SealedDecryptException ? e.cause : e;
    return switch (cause) {
      MalformedMessageException() || MessageKeyEvictedException() => false,
      SignalProtocolException(:final code) => code != prekeyNotDecryptedCode,
      MessageGapException() => true,
      _ => false,
    };
  }

  /// Current queue depth (for diagnostics / backpressure).
  int get depth => _queue.length;

  // ---------------------------------------------------------------------------
  // Public API
  // ---------------------------------------------------------------------------

  /// Ids acknowledged in this session, oldest first. An envelope that comes
  /// again under one of them (fetched again before the server applied the
  /// acknowledgement — fetchPending repeats while the group queue has more)
  /// is acknowledged again, not processed again: a control envelope (sealed
  /// control, session reset) leaves no row behind to de-duplicate on, and
  /// decrypting it twice would break its 1:1 session.
  final Set<String> _acked = <String>{}; // a set literal keeps insertion order
  static const int _ackedLimit = 4000;

  /// Fetches in a row while the group queue says it has more.
  static const int _maxFetchRounds = 20;


  /// Enqueue an envelope. Called by GlobalMessageRouter for socket events
  /// and by [fetchPending] for REST API results.
  void enqueue(Envelope envelope, {bool fetched = false}) {
    final messageId = (envelope['id'] ?? envelope['messageId']) as String?;
    if (messageId == null) {
      debugPrint('[DIAG:Queue] enqueue REJECTED: missing id, '
          'envelope keys=${envelope.keys.toList()}');
      return;
    }
    if (_acked.contains(messageId)) {
      debugPrint('[DIAG:Queue] enqueue SKIPPED: acknowledged before, '
          'acknowledging again $messageId');
      _enqueueAck(messageId);
      return;
    }
    if (_deadLetters.contains(messageId)) {
      debugPrint('[DIAG:Queue] enqueue REJECTED: dead letter $messageId');
      return;
    }
    // Dedup: skip if already here (prevents fetchPending race re-enqueue).
    if (_everyItem.any((q) => q.id == messageId)) {
      debugPrint('[DIAG:Queue] enqueue REJECTED: already queued $messageId');
      return;
    }
    // Keys starting with '_' are this queue's own marks (_sealedFrom,
    // _consumed, _refused): a row from the server cannot carry them
    // (Sealed Sender v3 design §15.6).
    final own = Map<String, dynamic>.of(envelope)..removeWhere((key, _) => key.startsWith('_'));
    _queue.add(_QueuedItem(own, DateTime.now(), fetched: fetched));
    debugPrint('[DIAG:Queue] enqueued $messageId '
        '(type=${envelope['type']} depth=${_queue.length})');
    _kickWorker();
  }

  /// The fetch under way: a caller during it shares it, and makes it fetch
  /// once more when it is done — not a duplicate request at the same time
  /// (that returned the same un-ACK'd messages twice), and not nothing (a
  /// fetch that started before the group runtime was there left its group
  /// rows on the server, and the runtime's own fetch was then skipped).
  Future<void>? _fetching;
  bool _fetchAgain = false;

  /// Fetch all pending+delivered messages from the server queue and enqueue them.
  /// Called on app start, socket reconnect, and chat re-entry.
  Future<void> fetchPending() {
    _fetchAgain = true;
    return _fetching ??= _fetchLoop().whenComplete(() => _fetching = null);
  }

  Future<void> _fetchLoop() async {
    while (_fetchAgain && !_disposed) {
      _fetchAgain = false;
      _leftOnServer = false;
      _samePage = const {};
      _fetchTimer?.cancel();
      await _purgeConsumed();
      try {
        // The group queue hands out a page at a time; rows this device has
        // stored and acknowledged are gone from it, so the same request
        // brings the next page. (No parameter of its own for that: the
        // access log must not tell a group fetch from any other.) 1:1 rows
        // that come again meanwhile are recognised by enqueue().
        _seenThisRound.clear();
        var more = true;
        for (var round = 0; more && round < _maxFetchRounds; round++) {
          more = await _fetchOnce();
        }
        if (more) _leftOnServer = true;
      } catch (e) {
        debugPrint('[DIAG:Queue] fetchPending FAILED: ${errorLabel(e)}');
        _leftOnServer = true;
      }
      if (_leftOnServer) {
        _fetchLater();
      } else {
        _fetchWait = null;
      }
    }
  }

  /// One REST fetch: the group queue's rows go to the local inbox, the 1:1
  /// rows into this queue (and are processed before this returns). Returns
  /// true when the group queue has more rows and the ones just fetched are
  /// acknowledged.
  Future<bool> _fetchOnce() async {
    debugPrint('[DIAG:Queue] fetchPending: starting REST fetch');
    final response = await _apiClient.get(ApiEndpoints.fetchMessages);
    final data = response.data;
    if (data is! Map || data['messages'] is! List) {
      debugPrint('[DIAG:Queue] fetchPending: empty/malformed response');
      return false;
    }

    // Group protocol v2. Nothing of a row is logged.
    var gv2Acknowledged = false;
    final gv2 = data['gv2'];
    final toInbox = onGv2Rows;
    if (toInbox != null && gv2 is List && gv2.isNotEmpty) {
      try {
        gv2Acknowledged = await toInbox(gv2);
      } catch (_) {
        // Not stored: the server hands the rows out again.
      }
    }

    final list = (data['messages'] as List)
        .map((m) => Map<String, dynamic>.from(m as Map))
        .toList();

    // Server returns ASC order, but enforce defensively.
    list.sort((a, b) {
      final ta = DateTime.tryParse(
              (a['serverTimestamp'] ?? a['timestamp'] ?? '') as String? ??
                  '') ??
          DateTime(1970);
      final tb = DateTime.tryParse(
              (b['serverTimestamp'] ?? b['timestamp'] ?? '') as String? ??
                  '') ??
          DateTime(1970);
      return ta.compareTo(tb);
    });

    debugPrint('[DIAG:Queue] fetchPending: server returned ${list.length} messages');
    // SC-40 §2.2-6: the 1:1 page is cut by bytes; `more` asks for another
    // fetch. It is followed only while a page brings rows not seen in this
    // fetch round — an empty page or one with no new id ends it (rows that are
    // never acknowledged would otherwise come back for ever).
    final ids = list.map((m) => (m['id'] ?? m['messageId'])?.toString()).whereType<String>().toSet();
    final freshIds = ids.difference(_seenThisRound);
    _seenThisRound.addAll(ids);
    for (final env in list) {
      final id = env['id'] ?? env['messageId'];
      final type = env['type'];
      debugPrint('[DIAG:Queue] fetchPending: re-enqueuing $id type=$type');
      enqueue(env, fetched: true);
    }
    // Wait for the worker to finish processing the just-enqueued items
    // so that callers can read drift state immediately after.
    await waitForIdle();
    debugPrint('[DIAG:Queue] fetchPending: completed (worker idle)');
    final waits = _isPaused || _waitingForSessions;
    final hasMore = data['more'] == true;
    final directMore = hasMore && !waits && freshIds.isNotEmpty;
    if (hasMore && !directMore) {
      _leftOnServer = true;
      _samePage = ids;
    }
    // Everything the server had is here, and nothing was turned away again.
    if (!hasMore && !waits && !_leftOnServer) _overflowed.clear();
    return directMore || (gv2Acknowledged && data['gv2More'] == true);
  }

  /// 1:1 row ids already fetched in the current fetch round (§2.2-6).
  final Set<String> _seenThisRound = {};

  /// The server has rows this device did not take: the last fetch failed or ended early, or rows came beyond
  /// [_heldLimit].
  bool _leftOnServer = false;

  /// The ids of the page the last fetch could not get past (empty: it did not end that way).
  Set<String> _samePage = const {};

  /// The next fetch for [_leftOnServer], and the wait before it (null once a fetch took everything).
  Timer? _fetchTimer;
  Duration? _fetchWait;

  void _fetchLater() {
    final last = _fetchWait;
    final doubled = last == null ? _timing.pauseFirst : last * 2;
    final wait = _fetchWait = doubled > _timing.pauseLongest ? _timing.pauseLongest : doubled;
    _fetchTimer?.cancel();
    _fetchTimer = Timer(wait, _fetchWhatIsLeft);
  }

  /// Fetch them, unless the same page would come again: all of it still waits here. The end of that wait calls this
  /// again (the end of [_drain]), as a reconnect fetches by itself.
  void _fetchWhatIsLeft() {
    if (!_leftOnServer || _disposed || _isPaused || _waitingForSessions || _queue.isNotEmpty) return;
    if (!_socketManager.isConnected || _heldCount >= _heldLimit) return;
    if (_samePage.isNotEmpty) {
      final here = {for (final item in _everyItem) item.id};
      if (_samePage.every(here.contains)) return;
    }
    unawaited(fetchPending());
  }

  /// Senders with rows turned away beyond [_heldLimit]: what comes live from them waits on the server too, until a
  /// fetch has brought the earlier ones — a chat deletion must not overtake the messages before it.
  final Set<String> _overflowed = {};

  // ---------------------------------------------------------------------------
  // Worker
  // ---------------------------------------------------------------------------

  void _kickWorker() {
    if (_processing || _isPaused || _disposed || _queue.isEmpty) return;
    if (!_sessionMgr.isInitialized) {
      _waitForSessions();
      return;
    }
    _processing = true;
    _idleCompleter ??= Completer<void>();
    // Detach from current call stack so the caller's await chain doesn't
    // wait for queue drain.
    Future(() => _drain());
  }

  /// Before the Signal layer is ready no failure says anything about a
  /// message (P-19): nothing is taken from the queue.
  void _waitForSessions() {
    if (_waitingForSessions) return;
    _waitingForSessions = true;
    _noteTrouble();
    unawaited(_sessionMgr.whenReady.then((_) {
      _waitingForSessions = false;
      _noteTrouble();
      _kickWorker();
      _fetchWhatIsLeft();
    }));
  }

  /// Returns a Future that completes once the worker has drained any
  /// currently-queued items. If the queue is already idle — or waits for this
  /// device — completes immediately. Used by callers that need to read from
  /// drift AFTER fetchPending's results have been processed.
  Future<void> waitForIdle() {
    if (!_processing) return Future.value();
    return (_idleCompleter ??= Completer<void>()).future;
  }

  // ---------------------------------------------------------------------------
  // Waiting (design 2026-12-22-audit-fixes-design §3.3)
  // ---------------------------------------------------------------------------

  bool _disposed = false;
  bool _waitingForSessions = false;

  /// The item in work.
  _QueuedItem? _current;

  /// The queue waits as a whole: this device failed, and with it every message
  /// would. [_pause] is the last wait (null once an item went through).
  Timer? _pauseTimer;
  Duration? _pause;
  bool get _isPaused => _pauseTimer != null;

  /// By sender — its later items wait here too, so that one sender's messages
  /// keep their order — or by 'id:' and the item's id when only it waits.
  final Map<String, _Held> _held = {};

  /// Items kept in [_held]; the ones beyond it are fetched again ([_leftOnServer]).
  static const int _heldLimit = 200;
  int get _heldCount => _held.values.fold(0, (n, h) => n + h.items.length);

  /// Failures of this device in a row before its storage is tried on its own.
  static const int _probeAfter = 5;

  Iterable<_QueuedItem> get _everyItem =>
      [if (_current != null) _current!, ..._queue, for (final h in _held.values) ...h.items];

  /// The app came to the front or the socket is back: what waits for this
  /// device is tried now.
  void wake() {
    _pauseTimer?.cancel();
    _pauseTimer = null;
    for (final key in [for (final e in _held.entries) if (e.value.forDevice) e.key]) {
      _release(key);
    }
    _kickWorker();
    _fetchWhatIsLeft();
  }

  void _hold(String key, _QueuedItem item, Duration wait, {required bool forDevice}) {
    _held[key] = _Held([item], Timer(wait, () {
      _release(key);
      _kickWorker();
    }), forDevice: forDevice);
  }

  void _release(String key) {
    final held = _held.remove(key);
    if (held == null) return;
    held.timer.cancel();
    _queue.insertAll(0, held.items);
  }

  /// Puts [item] behind an earlier one of its sender that waits.
  bool _waitsBehindItsSender(_QueuedItem item) {
    if (_overflowed.isEmpty && _held.keys.every((k) => k.startsWith('id:'))) return false;
    final sender = _certifiedSenderOf(item.envelope);
    if (sender == null) return false;
    final held = _held[sender];
    if (_overflowed.contains(sender) && !item.fetched) {
      _leftOnServer = true;
      return true;
    }
    if (held == null) return false;
    if (_heldCount < _heldLimit) {
      held.items.add(item);
    } else {
      _overflowed.add(sender);
      _leftOnServer = true;
    }
    return true;
  }

  /// Who sent [envelope], from its certificate — known without opening the
  /// message.
  String? _certifiedSenderOf(Envelope envelope) =>
      envelope['_sealedFrom'] as String? ?? _e2eeHandler.sealedSenderOf(envelope);

  /// This device could not do its part for [item]. That is never a reason to
  /// give a message up: the queue waits with it in front. After five times the
  /// storage is tried on its own; when it works, it is only this item that
  /// fails — it waits with its sender's later ones, and the others go on.
  Future<void> _deviceFailed(_QueuedItem item, Object e) async {
    item.envelope.removeWhere((key, _) => key.startsWith('_'));
    item.deviceFailures++;
    final aside = item.deviceFailures >= _probeAfter && await _storageWorks();
    debugPrint('[DIAG:Queue] ${item.id} this device failed (${item.deviceFailures}, ${errorLabel(e)}) — '
        '${aside ? 'set aside' : 'the queue waits'}');
    if (aside) {
      _hold(_certifiedSenderOf(item.envelope) ?? 'id:${item.id}', item, _timing.pauseLongest, forDevice: true);
    } else {
      _queue.insert(0, item);
      final last = _pause;
      final wait = _pause = last == null
          ? _timing.pauseFirst
          : (last * 2 > _timing.pauseLongest ? _timing.pauseLongest : last * 2);
      _pauseTimer = Timer(wait, () {
        _pauseTimer = null;
        _kickWorker();
      });
    }
    _noteTrouble();
  }

  /// A small write and read of the database, and a read of secure storage.
  Future<bool> _storageWorks() async {
    if (!_sessionMgr.isInitialized) return false;
    try {
      await _database.transaction(() async {
        await _database.customStatement('INSERT OR REPLACE INTO signal_state (kind, "key", value, updated_at_ms) '
            "VALUES ('probe', 'probe', 'x', 0)");
        await _database.customSelect("SELECT value FROM signal_state WHERE kind = 'probe'").get();
        await _database.customStatement("DELETE FROM signal_state WHERE kind = 'probe'");
      });
      await _consumedStore.tagOf('probe');
      return true;
    } catch (e) {
      debugPrint('[DIAG:Queue] storage does not work: ${errorLabel(e)}');
      return false;
    }
  }

  /// True when messages have waited for this device for five minutes: the user
  /// is told (StorageTroubleBanner).
  final ValueNotifier<bool> storageTrouble = ValueNotifier(false);
  Timer? _troubleTimer;

  void _noteTrouble() {
    if (_disposed) return;
    final troubled = _pause != null || _waitingForSessions || _held.values.any((h) => h.forDevice);
    if (troubled) {
      _troubleTimer ??= Timer(_timing.troubleAfter, () => storageTrouble.value = true);
    } else {
      _troubleTimer?.cancel();
      _troubleTimer = null;
      storageTrouble.value = false;
    }
  }

  void dispose() {
    _disposed = true;
    _pauseTimer?.cancel();
    _troubleTimer?.cancel();
    _ackFlushTimer?.cancel();
    _fetchTimer?.cancel();
    for (final h in _held.values) {
      h.timer.cancel();
    }
    storageTrouble.dispose();
  }

  /// Phase X (2026-04-26) — show top in-app banner when an incoming
  /// message belongs to a conversation the user is NOT actively viewing.
  /// Mirrors Signal/WhatsApp behaviour. Active conversation → silent
  /// (caller's `isViewing` flag is the same MarkReadHelper check the
  /// banner service repeats internally — no double check, just signature
  /// passthrough). Empty plaintext (system / metadata-only) → skip.
  void _maybeShowMessageBanner({
    required bool isViewing,
    required String conversationId,
    required String senderId,
    required String? plaintext,
  }) {
    if (isViewing) return;
    final preview = (plaintext ?? '').replaceAll('\n', ' ').trim();
    if (preview.isEmpty) return;
    MessageBannerService.instance.maybeShow(
      BannerMessageData(
        conversationId: conversationId,
        senderName: senderId, // MVP: snow id; contact name lookup later
        preview: preview,
        snowId: senderId,
      ),
    );
  }

  Future<void> _drain() async {
    try {
      while (_queue.isNotEmpty && !_isPaused && !_disposed) {
        final item = _queue.removeAt(0);
        final messageId = item.id;
        if (messageId == null || _waitsBehindItsSender(item)) continue;
        _current = item;
        Object? failure;
        try {
          await _process(item, messageId);
        } catch (e) {
          failure = e;
        }
        if (failure != null && failure is! _RecordUnavailable && !isDeviceFailure(failure)) {
          try {
            await _failed(item, messageId, failure);
            failure = null;
          } catch (e) {
            failure = e; // what it had to store could not be
          }
        }
        _current = null;
        if (failure == null) {
          _pause = null;
          _noteTrouble();
        } else if (isDeviceFailure(failure is _RecordUnavailable ? failure.cause : failure)) {
          await _deviceFailed(item, failure is _RecordUnavailable ? failure.cause : failure);
        } else {
          // Not acknowledged, not tried again here: the server sends it again
          // on the next fetch, and what was stored for it completes it then.
          debugPrint('[DIAG:Queue] $messageId outcome not written (${errorLabel(failure)}) — not acknowledged');
        }
      }
    } finally {
      _current = null;
      _processing = false;
      // Phase 8.7 round 3: every drain → ack burst is forced through the
      // wire immediately. The 50ms debounce timer is only a safety net for
      // single-message bursts; the common case (fetchPending batch on
      // reconnect) flushes synchronously here so the server learns about
      // every committed drift row before any subsequent process kill can
      // strand them as 'delivered' on the server with no client copy.
      flushAcks();
      // Resolve any pending idle waiters now that the worker is done.
      final completer = _idleCompleter;
      if (completer != null && !completer.isCompleted) {
        completer.complete();
      }
      _idleCompleter = null;
      _fetchWhatIsLeft();
    }
  }

  /// [item] to its end: stored, or refused for good. Throws what kept it from
  /// that.
  Future<void> _process(_QueuedItem item, String messageId) async {
    final envelope = item.envelope;
    try {
      await _processOne(envelope);
      // Phase 8.7 round 3 — ack/drift atomicity guarantee:
      // 1. _processOne has fully awaited drift insert + commit. Drift now
      //    runs under PRAGMA synchronous=FULL + journal_mode=WAL, so the
      //    commit() return guarantees the row is fsync'd to disk.
      // 2. Defensively re-read the row before acking. If the read miss
      //    (row absent / different id), we treat it as a processing
      //    failure and let the retry path handle it instead of acking
      //    a phantom message — protects against drift schema mismatches
      //    or partial writes that survived synchronous=FULL.
      // 3. Only after the verify do we enqueue the ack.
      // Consumed envelopes (a sealed control, a group invite) and refused ones
      // leave no row of their own in localMessages.
      if (envelope['_consumed'] != true && envelope['_refused'] != true) {
        final committed = await _messageDao.getMessageById(messageId);
        if (committed == null) {
          throw StateError(
            'drift commit verify FAILED for $messageId — row absent '
            'after _processOne returned. Refusing to ack; will retry.',
          );
        }
      }
      // The outcome is committed: its kept plaintext goes first (F-11 —
      // so a redelivery after a failed record is a plain copy, never
      // applied again: F-10), then the envelope is consumed (design §7.1),
      // and only then acknowledged — the handlers acknowledge nothing
      // themselves (§15.6). A record that could not be written leaves
      // the row unacknowledged: it is processed again, and the id
      // check (a stored row) or the copy path records it (F-08).
      _forgetOpened(envelope);
      await _recordConsumed(envelope, envelope['_sealedFrom']);
      _enqueueAck(messageId);
      debugPrint('[DIAG:Queue] $messageId PROCESSED OK (type=${envelope['type']})');
    } on BlockedSenderException {
      // X1: from an account this user blocked — dropped for good:
      // acknowledged, never retried or answered, nothing stored, and no
      // plaintext kept for it (F-11).
      debugPrint('[DIAG:Queue] $messageId from a blocked account — ACK, dropped');
      _forgetOpened(envelope);
      _enqueueAck(messageId);
    } on IdentityBindingInvalidException catch (rejected) {
      // B-2 §5.7 hard failure: forged / downgraded / replayed identity
      // binding. Terminal — ACK so the server stops redelivering, never
      // retry, never request a resend, never reset the session (all of
      // which would just repeat the rejection or burn our prekeys). The
      // security notice was emitted by VerifiedIdentityStore.
      _dropped(messageId, 'identity binding rejected (${rejected.reason.name})');
    } on SealedDuplicateException catch (copy) {
      // Sealed Sender v3 design §7.2: a copy of a message already opened
      // (the ratchet or the prekey base key says so) — dropped silently,
      // and recorded in its certified sender's name before the ACK
      // (F-08): a later copy under a new row id is dropped before unseal.
      await _recordConsumed(envelope, copy.senderSnowchatId);
      _dropped(messageId, 'copy of a message opened before');
    } on SealedMalformedException {
      // A1 (R-06): a message that does not parse says nothing about its
      // sender — no record, no retry (it parses no better later), nothing
      // in anyone's name.
      _dropped(messageId, 'malformed message');
    } on SealedPayloadRefusedException catch (refused) {
      // F-11 (R-06): it decrypted, but its payload cannot be read. Final
      // and the sender's: forgotten (the handler did), recorded, then
      // acknowledged — no retry, placeholder or reset.
      _forgetOpened(envelope);
      await _recordConsumed(envelope, refused.senderSnowchatId);
      _dropped(messageId, 'payload refused');
    } on SealedUnopenedException {
      // Design §6.2: it did not unseal — no sender is known, so nothing
      // in anyone's name: no placeholder, no retry, no reset.
      _dropped(messageId, 'did not unseal');
    }
  }

  void _dropped(String messageId, String why) {
    _deadLetters.add(messageId);
    debugPrint('[DIAG:Queue] $messageId $why — ACK, dropped');
    _enqueueAck(messageId);
  }

  /// [e] kept [item] from its end and is not this device's: the message does
  /// not decrypt ([SealedDecryptException]), or the reason is not known. Tried
  /// five times, then given up. Throws when this device could not store that.
  Future<void> _failed(_QueuedItem item, String messageId, Object e) async {
    final undecryptable = e is SealedDecryptException;
    final cause = undecryptable ? e.cause : e;
    // The authenticated sender of a failed decrypt — null when it may not be
    // attributed to it (design §6.2). An unknown failure says nothing about
    // the message: its sender is the certificate's.
    final sender = undecryptable ? e.senderSnowchatId : _certifiedSenderOf(item.envelope);

    // Final at once: trying again changes nothing.
    switch (cause) {
      case DuplicatePreKeyMessageException(:final refusal):
        // SC-38 §1.3-5: a prekey message whose base key already made a state
        // that cannot open it (a message nobody read — out of order past the
        // skipped-key window, a state kept only as its hash). Never
        // a session reset (a replayer must not be able to drive our
        // sessions); the placeholder goes into the sender's chat once (the
        // service remembers it). A copy of a message seen before is a
        // SealedDuplicateException (_process).
        return _giveUp(item, messageId, 'DUPLICATE_PREKEY', sender, refusal: refusal);
      case MessageKeyEvictedException():
        // P-15: its key was dropped for newer ones. The session is healthy.
        return _giveUp(item, messageId, 'MESSAGE_KEY_EVICTED', sender);
      case MessageGapException():
        // P-14: too many messages before it never came. The session cannot
        // follow; a new one can.
        return _giveUp(item, messageId, 'MESSAGE_GAP', sender, reset: true);
    }

    item.retryCount++;
    final code = cause is SignalProtocolException ? cause.code : null;
    // Phase 8.7 Bug C: no session of the sender opens it — the local ratchet
    // state has diverged from the peer. An automatic session reset on the
    // second attempt; the next one may find a fresh X3DH session.
    if (undecryptable && code == noSessionOpensCode && item.retryCount == 2 && sender != null) {
      debugPrint('[DIAG:Queue] $messageId no session of ${logRef(sender)} opens it → session reset');
      unawaited(_resetAfterFailedDecrypt(messageId, sender));
    }
    if (item.retryCount < _maxRetries) {
      final delay = _timing.retry[item.retryCount - 1];
      debugPrint('[DIAG:Queue] $messageId RETRY in ${delay.inMilliseconds}ms '
          '(attempt ${item.retryCount}): ${errorLabel(cause)}');
      // The others go on meanwhile — but not the sender's later ones when
      // nothing is known to be wrong with this one.
      final alone = 'id:$messageId';
      _hold(undecryptable ? alone : sender ?? alone, item, delay, forDevice: false);
      return;
    }

    debugPrint('[DIAG:Queue] $messageId DEAD LETTER after $_maxRetries attempts: ${errorLabel(cause)}');
    if (item.isControl) {
      // A control shows nothing; a lost one is logged by its kind.
      _forgetOpened(item.envelope);
      await _recordConsumed(item.envelope, item.envelope['_sealedFrom']);
      _dropped(messageId, 'control given up');
      return;
    }
    // SPK self-heal (2026-08-05): our LOCAL signed prekey is missing — re-arm
    // our bundle in the background, so the worker isn't blocked by the keygen.
    // This heals the account for FUTURE receive-first messages (the server
    // then advertises an SPK we hold); it does NOT recover this message —
    // that's the visible placeholder (INV-4): there is no retry channel.
    if (undecryptable && code == signedPreKeyNotHeldCode && sender != null) {
      debugPrint('[DIAG:Queue] $messageId missing local signed prekey → SPK self-heal (background)');
      unawaited(_sessionMgr.reconcileSignedPreKey().catchError((Object healErr) {
        debugPrint('[DIAG:Queue] $messageId SPK self-heal failed: ${errorLabel(healErr)}');
      }));
    }
    await _giveUp(item, messageId, code ?? errorLabel(cause), sender,
        reset: undecryptable && resetsAfterFailedDecrypt(e));
  }

  /// [item] cannot be read: the placeholder in the sender's chat, then what
  /// makes it final — in that order, so nothing is lost without a trace.
  Future<void> _giveUp(_QueuedItem item, String messageId, String errorCode, String? sender,
      {RefusedFirstMessage? refusal, bool reset = false}) async {
    final placeholder = await _insertDecryptionFailedPlaceholder(item.envelope, messageId, errorCode, sender);
    if (placeholder == _Placeholder.stored && refusal != null) await _sessionMgr.refusalShown(refusal);
    if (reset) await _resetAfterFailedDecrypt(messageId, sender);
    // Given up: a plaintext kept for it is of no further use.
    _forgetOpened(item.envelope);
    // Consumed (design §7.1) once its placeholder is stored (§15.6), and
    // acknowledged only once consumed (F-08) — otherwise it is processed again,
    // finds the placeholder by its id and records it then. An unattributed
    // one leaves no record.
    if (placeholder == _Placeholder.stored) await _recordConsumed(item.envelope, sender);
    _dropped(messageId, 'cannot be read ($errorCode)');
  }

  // ---------------------------------------------------------------------------
  // Dispatch
  // ---------------------------------------------------------------------------

  Future<void> _processOne(Envelope envelope) async {
    final messageId =
        (envelope['id'] ?? envelope['messageId']) as String;
    final type = (envelope['type'] ?? '') as String;
    final isSealed = type == 'sealed' || type == 'sealed_control';

    // A row names no sender (every 1:1 row is sealed; the server keeps
    // neither its sender nor its reply fields): who sent it is known only
    // after the unseal.

    // Dedup BEFORE decryption — same message via socket + REST fetch must
    // not consume two ratchet steps.
    final existing = await _messageDao.getMessageById(messageId);
    if (existing != null) {
      debugPrint('[DIAG:Queue] $messageId DEDUP (already in drift)');
      // F-08 (R-06): the row was stored, perhaps with no consumed record (one
      // that could not be written left it unacknowledged). It is recorded now,
      // in the stored row's sender's name — only when the envelope unseals
      // (no decrypt, no state) to that sender: a server reusing a stored row's
      // id for another envelope records nothing in anyone's name.
      if (isSealed && _e2eeHandler.sealedSenderOf(envelope) == existing.senderSnowchatId) {
        envelope['_sealedFrom'] = existing.senderSnowchatId;
      }
      return;
    }

    // Group protocol v2: the messages and keys of a v2 group travel its own
    // queue and are judged by its own roster (core/group_v2). An envelope of
    // this queue that names a v2 group id in any field is the server's word
    // about that group: terminal, acknowledged, nothing stored. (A 1:1
    // message is stored in its authenticated sender's room whatever the
    // envelope names — see _processSealedMessage — so this is a second line.)
    if (gv2IsGroupId(envelope['groupChatId']) ||
        gv2IsGroupId(envelope['groupId']) ||
        gv2IsGroupId(envelope['conversationId'])) {
      debugPrint('[DIAG:Queue] $messageId REFUSED (names a v2 group)');
      envelope['_refused'] = true;
      return;
    }

    // Sealed Sender v3 design §7.1: an envelope this device consumed before
    // (a new server row of it, after a restart) is dropped before it is
    // opened. A VoIP row carries no 1:1 envelope here (its call envelope is
    // judged by CallSignaling).
    if (isSealed) {
      final ekHash = _ekHashOf(envelope);
      if (ekHash != null &&
          await _consumedStore.isConsumed(ekHash, DateTime.now().millisecondsSinceEpoch)) {
        debugPrint('[DIAG:Queue] $messageId consumed before — ACK, dropped');
        envelope['_consumed'] = true;
        return;
      }
    }

    debugPrint('[DIAG:Queue] $messageId dispatching to handler type=$type');
    switch (type) {
      case 'sealed':
        await _processSealedMessage(envelope);
        break;
      case 'sealed_control':
        await _processSealedControl(envelope);
        break;
      default:
        // Every 1:1 envelope is sealed (Part 3 E — the non-sealed path is
        // gone on both sides). Anything else — a server system line, an old
        // `e2ee_text` row — is acknowledged and nothing is stored.
        debugPrint('[DIAG:Queue] $messageId REFUSED (wire type $type)');
        envelope['_refused'] = true;
        break;
    }
  }

  // ---------------------------------------------------------------------------
  // Type handlers
  // ---------------------------------------------------------------------------

  /// Whether [senderId]'s message with its own id [peerClientId] (`cid`) is
  /// stored already: the sender's 1:1 outbox sent it again after a lost ack.
  /// A payload without `cid` is never a repeat.
  Future<bool> _isRepeatFromPeer(String senderId, String? peerClientId) async {
    if (peerClientId == null || peerClientId.isEmpty) return false;
    return _messageDao.hasMessageFromPeer(senderId, peerClientId);
  }

  /// Sealed control (2026-07-15): process a silent E2EE control envelope
  /// (wire type 'sealed_control'): a read receipt, an unsend, a chat
  /// deletion, a session reset, a contact_removed. Controls never insert a
  /// drift message, bump unread, show a banner, or fire a notification.
  ///
  /// A control that does not decrypt is ACKed and dropped — a lost receipt only
  /// costs a blue check, and routing a status flip into the retry/session-reset
  /// machinery risks reset storms (2026-05-13 lesson). What this device could
  /// not do for one it does later (a lost unsend or invite is not a receipt).
  Future<void> _processSealedControl(Envelope envelope) async {
    final messageId =
        (envelope['id'] ?? envelope['messageId']) as String;
    try {
      final decrypted = await _e2eeHandler.decryptSealedMessage(envelope);
      final sender = decrypted.senderSnowchatId;
      envelope['_sealedFrom'] = sender;
      // F-10 (R-06): the controls whose effect is this queue's rows are applied
      // with their consumed record, in one transaction (_applyControlOnce).
      if (decrypted.metadata?['_isReadReceipt'] == true) {
        await _applyControlOnce(envelope, sender,
            inTransaction: () => _applyReadReceipt(decrypted.metadata!, sender, messageId));
      } else if (decrypted.metadata?['_isDeliveryReceipt'] == true) {
        await _applyControlOnce(envelope, sender,
            inTransaction: () => _applyDeliveryReceipt(decrypted.metadata!, sender, messageId));
      } else if (decrypted.metadata?['_isUnsend'] == true) {
        await _applyUnsendOnce(envelope, decrypted.metadata!, sender, messageId);
      } else if (decrypted.metadata?['_isGroupInviteV2'] == true) {
        await _applyGv2Invite(decrypted);
      } else if (decrypted.metadata?['_isSessionReset'] == true) {
        // The peer re-established the session (archiveAndResetSession): the
        // decrypt above — a prekey message — already built it here. Nothing
        // else to do.
        debugPrint('[DIAG:SealedControl] $messageId session_reset consumed');
      } else if (decrypted.metadata?['_isDeleteChat'] == true) {
        // The peer deleted this 1:1 on their side — the only signal of it
        // (the server sends none). Queued like a message, so this also fires
        // for a delete that happened while we were offline.
        debugPrint('[DIAG:SealedControl] $messageId delete_chat');
        await _applyDeleteChat(envelope, sender);
      } else if (decrypted.metadata?['_isContactNotice'] == true) {
        await _applyContactNotice(decrypted, messageId);
      } else if (decrypted.metadata?['_isRosterJoinRequest'] == true) {
        await MainIsolateProbe.phase('queue.joinRequest', () => _applyJoinRequest(decrypted));
      } else if (decrypted.metadata?['_isUnknownType'] == true) {
        // A type this build does not know: consumed, nothing shown.
        debugPrint('[DIAG:SealedControl] $messageId consumed (no row)');
      } else {
        debugPrint('[DIAG:SealedControl] $messageId unknown control type — dropped');
      }
    } on _RecordUnavailable {
      // F-10: neither the effect nor its record was written — the drain leaves
      // the row unacknowledged.
      rethrow;
    } on BlockedSenderException {
      // X1: a control of an account this user blocked (a read receipt, an
      // unsend, a group invite, a chat deletion) — dropped for good. Its kept
      // plaintext is gone already (the handler forgot it — F-11).
      debugPrint('[DIAG:SealedControl] $messageId from a blocked account — dropped');
    } on SealedDecryptException catch (e) {
      // Final at once: consumed when attributable to its sender (design §7.1).
      // A device failure or one nobody knows is not wrapped in this: the drain
      // tries the control again.
      if (isDeviceFailure(e)) rethrow;
      debugPrint('[DIAG:SealedControl] $messageId does not decrypt — dropped '
          '(no retry by design): ${errorLabel(e)}');
      envelope['_sealedFrom'] = e.senderSnowchatId;
    }
    envelope['_consumed'] = true;
  }

  /// Apply a decrypted read receipt: batch-flip our own outgoing rows to
  /// 'read'. Zero matched rows is a benign no-op (already read, expired, or
  /// racing the local→server id swap) — never an error.
  Future<void> _applyReadReceipt(
      Map<String, dynamic> metadata, String sender, String messageId) async {
    final rawIds = metadata['readIds'];
    final readIds =
        rawIds is List ? rawIds.whereType<String>().toList() : <String>[];
    if (readIds.isEmpty) return;
    // SC-44 §3.1 / D8: with read receipts off, the peer's are not shown either.
    if (!await PrivacySwitches.readReceipts()) return;
    // A 1:1 room's id is the peer's snowId: only this user's messages to
    // the receipt's authenticated sender are flipped.
    final updated = await _messageDao.markOutgoingAsRead(
      readIds,
      myId: _myIdResolver(),
      conversationId: sender,
    );
    debugPrint('[DIAG:SealedControl] $messageId read receipt applied '
        '($updated/${readIds.length} rows -> read)');
  }

  /// Apply a decrypted delivery receipt (A-15): this user's messages to the
  /// receipt's authenticated sender go from 'sent' to 'delivered'. Zero
  /// matched rows is a benign no-op (already read, or racing the
  /// local→server id swap).
  Future<void> _applyDeliveryReceipt(
      Map<String, dynamic> metadata, String sender, String messageId) async {
    final rawIds = metadata['deliveredIds'];
    final ids =
        rawIds is List ? rawIds.whereType<String>().toList() : <String>[];
    if (ids.isEmpty) return;
    final updated = await _messageDao.markOutgoingAsDelivered(
      ids,
      myId: _myIdResolver(),
      conversationId: sender,
    );
    debugPrint('[DIAG:SealedControl] $messageId delivery receipt applied '
        '($updated/${ids.length} rows -> delivered)');
  }

  /// Hand a stored message of [sender] to the delivery receipt batcher.
  /// Never throws, never waits.
  void _noteStored(String sender, String messageId) {
    final receipts = deliveryReceipts;
    if (receipts == null) return;
    unawaited(receipts.add(sender, messageId));
  }

  /// Apply a decrypted unsend ("delete for everyone"): physically remove the
  /// referenced rows. Mirrors GlobalMessageRouter._handleMessageDeleted
  /// (attachment files + attachment rows + message row) so drift watchers
  /// update the UI.
  ///
  /// SECURITY guard: only delete a row actually sent BY the unsend's
  /// authenticated sender. The sealed envelope's sender certificate + TOFU
  /// session pinning make [unsendSender] trustworthy; without this check a peer
  /// could reference a row id of a message we received from someone else and
  /// force us to delete it. senderSnowchatId mismatch → skip.
  ///
  /// The 5-minute unsend window is enforced on the SENDER side only (best-
  /// effort UX convention, mirroring read receipts). The recipient cannot
  /// robustly re-enforce it: the only timestamp the sender controls is
  /// `deletedAt`, and deleting one's own older message is a UX-policy matter,
  /// not a security boundary. The senderSnowchatId guard above is the real
  /// protection.
  ///
  /// A missing / mismatched row is a benign no-op (already gone / id-swap race).
  /// Apply a peer's sealed delete-chat: wipe this device's copy of the 1:1
  /// room (messages + conversation row) and the peer's Signal session.
  ///
  /// The drift work happens HERE rather than in [onPeerDeletedChat] because the
  /// queue drains on cold start BEFORE ConversationListNotifier is constructed
  /// and wires its callbacks: the control was decrypted, dispatched and ACKed
  /// while the callback was still null, so the room survived and the delete was
  /// lost for good (the ACK means the server drops its copy). Measured on the
  /// rig 2026-09-04. Same rule as [_applyUnsend] — the queue owns durable state
  /// changes; callbacks only refresh in-memory UI.
  ///
  /// Wiping the session mirrors ConversationListNotifier.applyPeerChatDeletion:
  /// the peer deleting the chat means both sides want a fresh start, and a
  /// retained ratchet would spin session_reset on the next exchange.
  ///
  /// F-10 (R-06): the session wipe runs first (outside the database, and
  /// harmless when repeated at once); the room's rows go with the control's
  /// consumed record in one transaction, so a redelivery never wipes a room —
  /// or a session — started after it; the UI callback runs last.
  Future<void> _applyDeleteChat(Envelope envelope, String peerSnowchatId) async {
    // A 1:1 room's id is the peer's snowId.
    final roomId = peerSnowchatId;
    var files = const <String>[];
    await _applyControlOnce(
      envelope,
      peerSnowchatId,
      before: () async {
        try {
          await _sessionMgr.deleteSessionForPeer(peerSnowchatId);
        } catch (e) {
          if (isDeviceFailure(e)) rethrow;
          debugPrint('[DIAG:SealedControl] delete_chat session wipe failed: ${errorLabel(e)}');
        }
      },
      inTransaction: () async {
        files = await _conversationDao.deleteConversation(roomId);
        debugPrint('[DIAG:SealedControl] delete_chat wiped the room');
      },
    );
    await _deleteFiles(files);
    await onPeerDeletedChat?.call(peerSnowchatId, roomId);
  }

  Future<void> _deleteFiles(List<String> files) =>
      AttachmentStorage.deleteStored(files, usedNames: _attachmentDao.usedFileNames);

  /// F-10 (R-06): apply a control's local effect once. The sender's tag is read
  /// first — when it cannot be, nothing is applied. Then [before] (work outside
  /// the database that may run again at once), and one transaction holding
  /// [inTransaction] and the envelope's consumed record — the durable "applied"
  /// mark: a redelivery is dropped by the consumed check before it is opened.
  /// When the record cannot be written neither is the effect, and
  /// [_RecordUnavailable] leaves the row unacknowledged with its kept
  /// plaintext, which opens the redelivery. The same for an effect this device
  /// could not write; any other failure of the effect is logged and the control
  /// consumed. Nothing here may wait on the network or on other database
  /// users: it runs inside the transaction.
  Future<void> _applyControlOnce(
    Envelope envelope,
    String sender, {
    Future<void> Function()? before,
    required Future<void> Function() inTransaction,
  }) async {
    final ekHash = _ekHashOf(envelope);
    final Uint8List? tag;
    try {
      tag = ekHash == null ? null : await _consumedStore.tagOf(sender);
    } catch (e) {
      debugPrint('[DIAG:Queue] control record key unavailable: ${errorLabel(e)}');
      throw _RecordUnavailable(e);
    }
    if (before != null) await before();
    try {
      await _database.transaction(() async {
        try {
          await inTransaction();
        } catch (e) {
          // Thrown on, it undoes the transaction: tried again whole.
          if (isDeviceFailure(e)) rethrow;
          debugPrint('[DIAG:Queue] control effect failed: ${errorLabel(e)}');
        }
        if (ekHash != null && tag != null) {
          await _consumedStore.recordTagged(ekHash, tag, DateTime.now().millisecondsSinceEpoch);
        }
      });
    } catch (e) {
      debugPrint('[DIAG:Queue] control record FAILED: ${errorLabel(e)}');
      throw _RecordUnavailable(e);
    }
  }

  /// An unsend applied once ([_applyControlOnce]); the rooms whose preview it
  /// may have changed are refreshed after the commit.
  Future<void> _applyUnsendOnce(
      Envelope envelope, Map<String, dynamic> metadata, String sender, String messageId) async {
    var affected = const <String>{};
    final files = <String>[];
    await _applyControlOnce(envelope, sender,
        inTransaction: () async => affected = await _applyUnsend(metadata, sender, messageId, files));
    await _deleteFiles(files);
    // Recompute the denormalized conversation preview for each affected room —
    // the unsent message may have been its newest, and the drift/in-memory
    // snippet would otherwise keep showing the now-deleted text.
    for (final convId in affected) {
      onConversationPreviewStale?.call(convId);
    }
  }

  /// Group protocol v2: keep a decrypted invite message (onGv2Invite)
  /// before the envelope is acknowledged. Nothing of it is logged (it
  /// carries a group's master key). An invite this device could not store is
  /// tried again (its plaintext is kept with the session until then).
  Future<void> _applyGv2Invite(Message decrypted) async {
    final keep = onGv2Invite;
    final encoded = decrypted.metadata?['invite'];
    if (keep == null || encoded is! String) return;
    final Uint8List invite;
    try {
      invite = base64Decode(encoded);
    } on FormatException {
      return;
    }
    try {
      await keep(decrypted.senderSnowchatId, invite, decrypted.id);
    } catch (e) {
      if (isDeviceFailure(e)) rethrow;
      debugPrint('[Queue] gv2 invite not kept: ${errorLabel(e)}');
    }
  }

  /// A community join request: kept for the group actions (onJoinRequest),
  /// and its name certificate names the requester. A request whose link is
  /// not even base64url is consumed and dropped.
  Future<void> _applyJoinRequest(Message decrypted) async {
    final cert = decrypted.peerNameCert;
    if (cert != null) await _applyNameCert(decrypted.senderSnowchatId, cert);
    final keep = onJoinRequest;
    final encoded = decrypted.metadata?['link'];
    if (keep == null || encoded is! String) return;
    final link = gv2RosterLinkFromText(encoded);
    if (link == null) return;
    try {
      await keep(decrypted.senderSnowchatId, link, decrypted.id);
    } catch (e) {
      if (isDeviceFailure(e)) rethrow;
      debugPrint('[Queue] join request not kept: ${errorLabel(e)}');
    }
  }

  /// A contact notice: handed to the contact store (onContactNotice) with
  /// the name certificate it carried.
  Future<void> _applyContactNotice(Message decrypted, String messageId) async {
    _contactNoticeIds.add(messageId);
    if (_contactNoticeIds.length > _noticeIdsKept) {
      _contactNoticeIds.remove(_contactNoticeIds.first);
    }
    final notice = decrypted.metadata?['notice'];
    final apply = onContactNotice;
    if (apply == null || notice is! String) return;
    try {
      await apply(
        decrypted.senderSnowchatId,
        notice,
        decrypted.peerNameCert,
        decrypted.metadata?['answer'] == true,
      );
    } catch (e) {
      if (isDeviceFailure(e)) rethrow;
      debugPrint('[Queue] contact notice not applied: ${errorLabel(e)}');
    }
  }

  /// A message's name certificate: checked and applied (onPeerNameCert).
  /// Never throws — the message is stored either way.
  Future<void> _applyNameCert(String sender, String cert) async {
    final apply = onPeerNameCert;
    if (apply == null) return;
    try {
      await apply(sender, cert);
    } catch (e) {
      debugPrint('[Queue] name certificate not applied: ${e.runtimeType}');
    }
  }

  ///
  /// Returns the rooms whose last-message preview may now be stale; the caller
  /// refreshes them once the deletion is committed.
  /// The attachments' files are added to [files], deleted after the commit.
  Future<Set<String>> _applyUnsend(Map<String, dynamic> metadata,
      String unsendSender, String messageId, List<String> files) async {
    final rawIds = metadata['deleteIds'];
    final deleteIds =
        rawIds is List ? rawIds.whereType<String>().toList() : <String>[];
    if (deleteIds.isEmpty) return const {};
    var removed = 0;
    // Conversations whose last-message preview may now be stale (the removed
    // row could have been their newest message). Captured before deletion.
    final affectedConvIds = <String>{};
    for (final id in deleteIds) {
      try {
        final row = await _messageDao.getMessageById(id);
        if (row == null) continue; // already gone / id-swap race
        if (row.senderSnowchatId != unsendSender) {
          debugPrint('[DIAG:SealedControl] unsend $id rejected — sender '
              'mismatch');
          continue;
        }
        files.addAll(await _attachmentDao.takeForMessages([id]));
        affectedConvIds.add(row.conversationId);
        await _messageDao.deleteMessage(id);
        removed++;
      } catch (e) {
        if (isDeviceFailure(e)) rethrow;
        debugPrint('[DIAG:SealedControl] unsend $id failed: ${errorLabel(e)}');
      }
    }
    debugPrint('[DIAG:SealedControl] $messageId unsend applied '
        '($removed/${deleteIds.length} rows removed)');
    return affectedConvIds;
  }

  /// Phase 10.1: Process a Sealed Sender message.
  ///
  /// Routes to EncryptedMessageHandler.decryptSealedMessage() which:
  /// 1. Unseals the envelope (learns sender identity)
  /// 2. Decrypts the inner DR ciphertext
  /// 3. Returns the same Message object as regular 1:1 decrypt
  Future<void> _processSealedMessage(Envelope envelope) async {
    final messageId =
        (envelope['id'] ?? envelope['messageId']) as String;

    // 2026-05-04 Signal-style VoIP signaling delivery — server enqueues
    // mid-call sealed envelopes with metadata.voip=true when recipient is
    // offline (callHandler.ts orphan branch). Route to CallSignaling
    // instead of the chat decrypt + drift insert path. The inner envelope
    // is the raw base64 Sealed Sender ciphertext; CallSignaling.injectEnvelope
    // runs the same unseal + DR decrypt + dispatch pipeline that the live
    // socket fast-path uses, so CallService sees the same events.
    final outerMeta = envelope['metadata'];
    final isVoip = outerMeta is Map && outerMeta['voip'] == true;
    if (isVoip) {
      final encContent = envelope['encryptedContent'];
      final voipEnvelope =
          encContent is Map ? encContent['envelope'] as String? : null;
      if (voipEnvelope != null && voipEnvelope.isNotEmpty &&
          injectVoipEnvelope != null) {
        debugPrint('[DIAG:Sealed] $messageId VOIP route to CallSignaling');
        final queuedAtStr =
            envelope['serverTimestamp'] ?? envelope['createdAt'];
        final queuedAt =
            queuedAtStr is String ? DateTime.tryParse(queuedAtStr) : null;
        try {
          await injectVoipEnvelope!(voipEnvelope, queuedAt);
        } catch (e) {
          if (isDeviceFailure(e)) rethrow;
          debugPrint('[DIAG:Sealed] $messageId VOIP inject failed: ${errorLabel(e)}');
          // Fall through to ack — re-delivery would just retry the same
          // failure (retry receipt path inside CallSignaling handles
          // session-state errors separately).
        }
      } else {
        debugPrint('[DIAG:Sealed] $messageId VOIP marker but '
            'envelope/handler missing — skip + ack');
      }
      envelope['_consumed'] = true;
      return;
    }

    debugPrint('[DIAG:Sealed] $messageId start');
    final decrypted = await _e2eeHandler.decryptSealedMessage(envelope);
    final senderId = decrypted.senderSnowchatId;
    // Recorded as consumed by the drain once the outcome is committed.
    envelope['_sealedFrom'] = senderId;
    // Sealed Sender routing: the room of a 1:1 message is its sender's —
    // the certificate-authenticated sender of the unsealed envelope — whose
    // snowId is the room id (1:1 rooms are peer-keyed since 2026-08-07). The
    // conversation id the sender embedded is its own perspective and never
    // used.
    final convId = senderId;
    debugPrint('[DIAG:Sealed] $messageId decrypted');

    // Sealed read receipt (2026-07-15): normally arrives as wire type
    // 'sealed_control' (handled by _processSealedControl). This branch is
    // defense-in-depth — MUST run before the drift insert below so a
    // receipt can never render as a phantom empty bubble or bump unread.
    if (decrypted.metadata != null &&
        decrypted.metadata!['_isReadReceipt'] == true) {
      debugPrint('[DIAG:Sealed] $messageId READ_RECEIPT via sealed path — drift skip');
      await _applyControlOnce(envelope, senderId,
          inTransaction: () => _applyReadReceipt(decrypted.metadata!, senderId, messageId));
      envelope['_consumed'] = true;
      return;
    }

    // The same for a delivery receipt on the non-control path.
    if (decrypted.metadata != null &&
        decrypted.metadata!['_isDeliveryReceipt'] == true) {
      debugPrint('[DIAG:Sealed] $messageId DELIVERY_RECEIPT via sealed path — drift skip');
      await _applyControlOnce(envelope, senderId,
          inTransaction: () => _applyDeliveryReceipt(decrypted.metadata!, senderId, messageId));
      envelope['_consumed'] = true;
      return;
    }

    // Same defense-in-depth for unsend: a control payload arriving on the
    // non-control (control:false) sealed path must NOT insert a phantom empty
    // system bubble. Apply (senderSnowchatId-guarded, so harmless) and skip.
    if (decrypted.metadata != null &&
        decrypted.metadata!['_isUnsend'] == true) {
      debugPrint('[DIAG:Sealed] $messageId UNSEND via sealed path — drift skip');
      await _applyUnsendOnce(envelope, decrypted.metadata!, senderId, messageId);
      envelope['_consumed'] = true;
      return;
    }

    // A session_reset control on the non-control sealed path: the decrypt
    // already built the session — consume it, never a phantom bubble.
    if (decrypted.metadata != null &&
        decrypted.metadata!['_isSessionReset'] == true) {
      debugPrint('[DIAG:Sealed] $messageId SESSION_RESET via sealed path — drift skip');
      envelope['_consumed'] = true;
      return;
    }

    // Group protocol v2 invite: handed to the v2 group actions and consumed.
    // No conversation row, no message row, no banner, no notification — an
    // invite is not a 1:1 message, and must not open a 1:1 room with the
    // inviter.
    if (decrypted.metadata != null &&
        decrypted.metadata!['_isGroupInviteV2'] == true) {
      await _applyGv2Invite(decrypted);
      envelope['_consumed'] = true;
      return;
    }

    // A contact notice (contact_added — pushed like a message): to the
    // contact store. No conversation row, no message row, no unread.
    if (decrypted.metadata != null &&
        decrypted.metadata!['_isContactNotice'] == true) {
      await _applyContactNotice(decrypted, messageId);
      envelope['_consumed'] = true;
      return;
    }

    // An inner type this build does not know: consumed, never shown — no
    // room, no bubble, no notification (contract §12.4).
    if (decrypted.metadata != null &&
        decrypted.metadata!['_isUnknownType'] == true) {
      debugPrint('[DIAG:Sealed] $messageId unknown inner type — consumed');
      envelope['_consumed'] = true;
      return;
    }

    // The same message sent again by the sender's outbox (its ack was lost):
    // stored already under the first copy's id — this copy is only acked.
    if (await _isRepeatFromPeer(senderId, decrypted.peerClientId)) {
      debugPrint('[DIAG:Sealed] $messageId repeat of a stored message — ACK, not stored');
      // The sender's row carries this copy's server id (the first copy's
      // ack was lost), so the receipt names this copy.
      _noteStored(senderId, messageId);
      envelope['_consumed'] = true;
      return;
    }

    final tsStr = (envelope['serverTimestamp'] ?? envelope['createdAt']) as String?;
    final timestamp = DateTime.tryParse(tsStr ?? '') ?? DateTime.now();
    final ttl = decrypted.ttlSeconds;

    // Ensure the conversation row exists.
    // Note: in-memory state sync is handled exclusively by
    // onSealedMessageDecoded below — firing onNewConversation here as well
    // would double-count unread (the new-conv branch sets unreadCount=1,
    // then the message-arrived branch adds +1 on top).
    final myId = _myIdResolver();
    await _conversationDao.findOrCreate(
      id: convId,
      type: 'direct',
      participantIds: [myId, senderId],
      title: senderId,
    );
    // The sender's name certificate (first message, or a renamed sender):
    // checked and applied before the room, the banner and the notification
    // read the name — never a lookup on the server.
    final cert = decrypted.peerNameCert;
    if (cert != null) await _applyNameCert(senderId, cert);

    final companion = LocalMessagesCompanion(
      id: Value(messageId),
      conversationId: Value(convId),
      senderSnowchatId: Value(senderId),
      plaintext: Value(decrypted.plaintext),
      dateSent: Value(timestamp.millisecondsSinceEpoch),
      dateReceived: Value(DateTime.now().millisecondsSinceEpoch),
      type: Value(decrypted.type.name),
      metadata:
          Value(decrypted.metadata != null ? jsonEncode(decrypted.metadata) : null),
      expiresIn: Value(ttl ?? 0),
      expireStarted: const Value(0),
      read: const Value(false),
      outgoingStatus: const Value('delivered'),
      replyToId: Value(decrypted.replyToId),
      replyToPreview: Value(decrypted.replyToPreview),
      replyToSenderId: Value(decrypted.replyToSenderId),
      peerClientId: Value(decrypted.peerClientId),
    );

    final isViewing = MarkReadHelper.isConversationActive(convId);
    final now = DateTime.now().millisecondsSinceEpoch;
    await _messageDao.insertIncomingMessage(
      message: isViewing
          ? companion.copyWith(
              read: const Value(true),
              expireStarted: Value(ttl != null ? now : 0),
            )
          : companion,
      conversationId: convId,
      snippetText: decrypted.plaintext,
      receivedTimestamp: now,
      senderId: senderId,
      mentionsSelf: false,
      isCurrentlyViewing: isViewing,
    );
    debugPrint('[DIAG:Sealed] $messageId INSERTED into drift');

    // Sealed envelopes carry no senderDisplayName (zero-knowledge). The
    // room's title holds the name from the sender's verified name
    // certificate (NameCertService, applied above) — reuse it. A title equal
    // to the snowId is unresolved (findOrCreate writes the snowId until a
    // certificate names the sender).
    final convRow = await _conversationDao.getConversation(convId);
    final convTitle = convRow?.title;
    final resolvedSenderName = (convTitle != null &&
            convTitle.isNotEmpty &&
            convTitle != senderId)
        ? convTitle
        : (await _knownName(senderId) ?? _truncateSnowId(senderId));

    _maybeShowMessageBanner(
      isViewing: isViewing,
      conversationId: convId,
      senderId: resolvedSenderName,
      plaintext: decrypted.plaintext,
    );

    // Live-read receipt (sealed path) — same fire-and-forget as 1:1 above.
    // Read includes delivered: a message read at once gets no delivery
    // receipt of its own.
    if (isViewing) {
      unawaited(_e2eeHandler
          .sendSealedReadReceipt(recipientId: senderId, readIds: [messageId])
          .catchError((Object e) {
        debugPrint('[DIAG:Sealed] live read receipt failed (dropped): ${errorLabel(e)}');
      }));
    } else {
      _noteStored(senderId, messageId);
    }

    if (ttl != null && ttl > 0 && isViewing) {
      _expiringManager.schedule(messageId, ttl);
    }

    if (decrypted.metadata != null &&
        (decrypted.type == MessageType.file ||
            decrypted.type == MessageType.voice)) {
      unawaited(_downloader.take(messageId, decrypted.metadata!));
    }

    // Drive ConversationListNotifier's unread + preview update. The socket
    // listener can't do this for sealed envelopes — sender is null at the
    // wire level — so the in-memory state would otherwise stay stale and
    // the unread badge never appears.
    onSealedMessageDecoded?.call(
      convId,
      senderId,
      decrypted.plaintext,
      timestamp,
    );

    // OS-level notification when the app is NOT in the foreground, or when
    // the app lock covers it (SC-37: no banner under the lock — the OS
    // notification, worded by the A-16 level, takes its place). Otherwise
    // the in-app banner above covers the FG case; firing both produces the
    // duplicate "banner + toast" the user observed.
    if (!isViewing && (!_isAppInForeground() || AppLockView.contentHidden)) {
      NotificationService().showMessageNotification(
        senderName: resolvedSenderName,
        preview: _notificationPreview(decrypted),
        conversationId: convId,
      );
    }
  }

  /// The name this device knows for [snowId] (peerName), or null. Never
  /// throws.
  Future<String?> _knownName(String snowId) async {
    try {
      final name = await peerName?.call(snowId);
      return (name != null && name.isNotEmpty) ? name : null;
    } catch (_) {
      return null;
    }
  }

  /// True when the app's UI is active and the in-app banner can be shown.
  /// AppLifecycleState.resumed = visible & receiving input. inactive/paused/
  /// hidden/detached all mean the OS notification path should win.
  bool _isAppInForeground() {
    final s = WidgetsBinding.instance.lifecycleState;
    return s == AppLifecycleState.resumed;
  }

  // ---------------------------------------------------------------------------
  // Decryption failure placeholder (Phase 10 P0-B)
  // ---------------------------------------------------------------------------

  /// Insert a placeholder row into drift for a message that could not be
  /// decrypted after exhausting all retries. This MUST be called BEFORE
  /// the corresponding ACK is sent — once the server receives the ACK it
  /// deletes its copy of the ciphertext, making the message permanently
  /// unrecoverable without the placeholder.
  ///
  /// The placeholder carries:
  /// - type = 'system' (renders as a system bubble in the UI)
  /// - outgoingStatus = 'decryption_failed' (drives the placeholder UI)
  /// - metadata = { retryState, error } — a code, never an exception's text:
  ///   a database error's holds the statement's parameters
  /// - plaintext = '' (no cleartext available)
  ///
  /// Throws the device failure when it could not be stored.
  Future<_Placeholder> _insertDecryptionFailedPlaceholder(
    Envelope envelope,
    String messageId,
    String errorCode,
    String? authedSender,
  ) async {
    try {
      // The sender is the certificate-authenticated one of a sealed unseal
      // (authedSender): the envelope names none.
      final senderSnow = authedSender ?? '';

      // The placeholder goes into the sender's 1:1 room — never into a
      // conversation the envelope names (see _processSealedMessage).
      final conversationId = senderSnow;

      final tsStr =
          (envelope['serverTimestamp'] ?? envelope['createdAt']) as String?;
      final timestamp =
          tsStr != null ? DateTime.tryParse(tsStr) : null;
      final dateSent = timestamp?.millisecondsSinceEpoch ??
          DateTime.now().millisecondsSinceEpoch;

      // No authenticated sender (the envelope did not even unseal): there is
      // no room to put a placeholder in. A sealed message that unsealed to a
      // certificate-authenticated sender is a genuine first contact, so its
      // room and placeholder are made (INV-4: the loss must be visible).
      if (senderSnow.isEmpty) {
        debugPrint('[DIAG:Queue] $messageId no authenticated sender — no placeholder');
        return _Placeholder.notApplicable;
      }

      // Ensure the conversation row exists.
      final myId = _myIdResolver();
      await _conversationDao.findOrCreate(
        id: conversationId,
        type: 'direct',
        participantIds: [myId, senderSnow],
        title: senderSnow,
      );

      final companion = LocalMessagesCompanion(
        id: Value(messageId),
        conversationId: Value(conversationId),
        senderSnowchatId: Value(senderSnow),
        plaintext: const Value(''),
        dateSent: Value(dateSent),
        dateReceived: Value(DateTime.now().millisecondsSinceEpoch),
        type: const Value('system'),
        metadata: Value(jsonEncode({
          'retryState': 'pending',
          'error': errorCode,
        })),
        read: const Value(false),
        outgoingStatus: const Value('decryption_failed'),
      );

      // Use upsertMessage (insertOnConflictUpdate) so we don't crash if a
      // partial row already exists from a previous failed attempt.
      await _messageDao.upsertMessage(companion);
      debugPrint('[DIAG:Queue] $messageId placeholder INSERTED '
          'convId=${logRef(conversationId)} sender=${logRef(senderSnow)}');
      return _Placeholder.stored;
    } catch (e) {
      if (isDeviceFailure(e)) rethrow;
      // Not this device's storage: it would fail the same way again, and the
      // server would send the message for ever.
      debugPrint('[DIAG:Queue] $messageId placeholder INSERT FAILED: ${errorLabel(e)}');
      return _Placeholder.notApplicable;
    }
  }

  // ---------------------------------------------------------------------------
  // Session reset after a failed decrypt
  // ---------------------------------------------------------------------------

  /// A sealed message from [authedSender] (certificate-authenticated at
  /// unseal) could not be decrypted: archive and reset the session so the
  /// sender's FUTURE messages decrypt — the peer learns of the new session
  /// from a sealed session_reset control. Nothing asks the sender to send it
  /// again: the server relays no retry requests (they named the sealed
  /// sender, SC-05); the stuck message is the visible placeholder (INV-4).
  Future<void> _resetAfterFailedDecrypt(
      String messageId, String? authedSender) async {
    if (authedSender == null || authedSender.isEmpty) return;
    try {
      // SC-43 §2.5: an account this user did not choose gets nothing back —
      // its sessions are only archived locally.
      await _sessionMgr.recoverAfterFailedDecrypt(authedSender);
      debugPrint('[DIAG:Queue] $messageId session reset after a failed decrypt');
    } catch (e) {
      // Must not block the ACK path.
      debugPrint('[DIAG:Queue] $messageId session reset FAILED: ${errorLabel(e)}');
    }
  }

  // ---------------------------------------------------------------------------
  // ACK batching
  // ---------------------------------------------------------------------------

  /// The consumed-record key of a 1:1 row's sealed envelope (null for a row without one).
  static Uint8List? _ekHashOf(Envelope envelope) {
    final sealed = EncryptedMessageHandler.sealedEnvelopeOf(envelope);
    return sealed == null ? null : SealedConsumedStore.ekHashOf(sealed);
  }

  /// Sealed Sender v3 design §7.1: record [envelope] as consumed once its outcome is final and committed — opened,
  /// or an attributed failure handled — before its ACK. [sender] null (not attributable, or no sealed envelope): no
  /// record.
  ///
  /// Throws [_RecordUnavailable] when a record was due and could not be written (the row is then not acknowledged).
  Future<void> _recordConsumed(Envelope envelope, Object? sender) async {
    if (sender is! String || sender.isEmpty) return;
    final ekHash = _ekHashOf(envelope);
    if (ekHash == null) return;
    try {
      await _consumedStore.record(ekHash, sender, DateTime.now().millisecondsSinceEpoch);
    } catch (e) {
      throw _RecordUnavailable(e);
    }
  }

  /// The result of [envelope] is stored (or given up): drop the plaintext kept for it with the ratchet state
  /// (Sealed Sender v3 design §15.3).
  void _forgetOpened(Envelope envelope) {
    final ekHash = _ekHashOf(envelope);
    if (ekHash != null) _sessionMgr.forgetOpened(ekHash);
  }

  /// Drop the expired consumed records (design §7.1) — called once per fetch.
  Future<void> _purgeConsumed() async {
    try {
      await _consumedStore.purgeExpired(DateTime.now().millisecondsSinceEpoch);
    } catch (e) {
      debugPrint('[DIAG:Queue] consumed purge FAILED: ${errorLabel(e)}');
    }
  }

  void _enqueueAck(String messageId) {
    _acked.remove(messageId);
    _acked.add(messageId);
    if (_acked.length > _ackedLimit) _acked.remove(_acked.first);
    _pendingAcks.add(messageId);
    _ackFlushTimer ??= Timer(_ackFlushDelay, _flushAcks);
  }

  void _flushAcks() {
    _ackFlushTimer = null;
    if (_pendingAcks.isEmpty) return;
    final batch = List<String>.from(_pendingAcks);
    _pendingAcks.clear();

    // Send via socket (preferred — lower latency).
    if (_socketManager.isConnected) {
      _socketManager.sendMessageAck(batch);
      return;
    }

    // Fallback: REST endpoint.
    _apiClient
        .post(ApiEndpoints.ackMessages, data: {'messageIds': batch})
        .then((_) {})
        .catchError((e) {
      debugPrint('[MessageQueue] REST ACK failed: ${errorLabel(e)}');
      // Re-buffer for next attempt
      _pendingAcks.addAll(batch);
    });
  }

  /// Force flush pending ACKs (used on dispose / chat exit).
  void flushAcks() {
    _ackFlushTimer?.cancel();
    _ackFlushTimer = null;
    _flushAcks();
  }

  // ---------------------------------------------------------------------------
  // Notification helpers
  // ---------------------------------------------------------------------------

  /// Notification preview text based on decrypted message type.
  String _notificationPreview(Message msg) {
    switch (msg.type) {
      case MessageType.voice:
        return 'Voice message';
      case MessageType.file:
        final mime = msg.metadata?['mimeType'] as String? ?? '';
        if (mime.startsWith('image/')) return 'Photo';
        return 'File';
      case MessageType.text:
      case MessageType.system:
        return msg.plaintext;
    }
  }

  /// Group protocol v2: a message of a v2 group was stored by the local
  /// inbox (Gv2AppMessageSink, after its transaction committed). The same
  /// follow-ups as the v1 group path: the Chats-list preview, the in-app
  /// banner, the attachment rows and downloads, the expiry timer when the
  /// chat is open, and the local notification. [type] is a MessageType name.
  void gv2MessageStored({
    required String groupId,
    required String messageId,
    required String senderSnowId,
    required String plaintext,
    required String type,
    required Map<String, dynamic>? metadata,
    required int ttlSeconds,
    required bool viewing,
    required String? groupName,
    required String? senderName,
    required int receivedAtMs,
  }) {
    onGroupMessageDecoded?.call(
      groupId,
      senderSnowId,
      plaintext,
      DateTime.fromMillisecondsSinceEpoch(receivedAtMs),
    );
    // The preview callback above does not count unread messages (for a v1
    // room the socket listener does); the list's entry is read again from
    // the stored row, which has the count.
    onGv2GroupChanged?.call(groupId);
    _maybeShowMessageBanner(
      isViewing: viewing,
      conversationId: groupId,
      senderId: senderSnowId,
      plaintext: plaintext,
    );
    if (ttlSeconds > 0 && viewing) {
      _expiringManager.schedule(messageId, ttlSeconds);
    }
    final isFile = type == MessageType.file.name;
    final isVoice = type == MessageType.voice.name;
    if (metadata != null && (isFile || isVoice)) {
      unawaited(_downloader.take(messageId, metadata));
    }
    if (!viewing) {
      final String preview;
      if (isVoice) {
        preview = 'Voice message';
      } else if (isFile) {
        final mime = metadata?['mimeType'] as String? ?? '';
        preview = mime.startsWith('image/') ? 'Photo' : 'File';
      } else {
        preview = plaintext;
      }
      NotificationService().showGroupNotification(
        groupName: groupName ?? 'Group Chat',
        senderName: senderName ?? _truncateSnowId(senderSnowId),
        preview: preview,
        conversationId: groupId,
      );
    }
  }

  /// Group protocol v2: messages of [groupId] were removed (an unsend, a
  /// cleared history): its Chats-list preview is recomputed.
  void gv2MessagesRemoved(String groupId) =>
      onConversationPreviewStale?.call(groupId);

  /// Group protocol v2: [groupId] changed on this device (its conversation
  /// row and system lines are written): the Chats list follows.
  void gv2GroupChanged(String groupId) => onGv2GroupChanged?.call(groupId);

  /// Truncate a SnowChat ID for display in notifications.
  String _truncateSnowId(String snowId) {
    if (snowId.length > 12) {
      return '${snowId.substring(0, 8)}...${snowId.substring(snowId.length - 4)}';
    }
    return snowId;
  }
}

enum _Placeholder { stored, notApplicable }

/// F-10 (R-06): a consumed record — for a control the mark that it was applied, and its effect with it — could not be
/// written. The row stays unacknowledged; processed again, the kept plaintext opens it.
class _RecordUnavailable implements Exception {
  final Object cause;
  const _RecordUnavailable(this.cause);

  @override
  String toString() => '_RecordUnavailable';
}
