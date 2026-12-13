/// @file        encrypted_message_handler.dart
/// @description E2EE chat flow integration. Encrypt outgoing messages, decrypt incoming messages, 1:1 E2EE, file transfer handling. (Group messages are group protocol v2 — core/group_v2; only its invite travels here, as a sealed 1:1 message.)
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-03-29
/// @lastUpdated 2026-12-11 (QA-19: the receive steps are MainIsolateProbe phases. QA-13: every sealed send names the recipient identity key it was sealed to; when the
///              server answers RECIPIENT_KEY_CHANGED (the peer restored its account on a new device) the peer's
///              identity is looked up again (ensureFreshSession, one lookup per peer at a time) and the envelope
///              sent once more, sealed to the new key — a message, a sealed payload and a control; a group invite
///              is answered false and sent again by its outbox, which looks the identity up first).
///              Earlier 2026-12-10 (R-06: a blocked or unconfirmed sender's kept plaintext is forgotten before the refusal, and
///              a payload that cannot be read (_messageFromPayload, pure) is refused in its sender's name and forgotten
///              — SealedPayloadRefusedException (F-11); a message that does not parse is SealedMalformedException (A1);
///              a copy carries its certified sender (F-08); sealedSenderOf — the certified sender of a row's envelope,
///              unsealed only (F-08)). Earlier 2026-12-10 (Sealed Sender v3 §15: the plaintext is kept with the ratchet state and used when a copy
///              arrives before the result was stored; the certificate is checked at the server's receive time).
///              Earlier 2026-12-09 (Sealed Sender v3: sends take this device's sealing identity and a certificate for it before
///              they encrypt (_sealingReady); unseal with the identity, context 1:1; a copy of an opened message is
///              SealedDuplicateException; a blocked account's failure is BlockedSenderException; a failure carries the
///              sender only when attributeFailure allows it; the
///              consumed record is the queue's). Earlier 2026-12-09 (stage 4, design 2026-12-08 §6.4: the organisation account proof — `orgProof` — rides with
///              the name certificate and every group invite (ownOrgProof); a received one goes to onPeerOrgProof).
///              Earlier 2026-12-09 (the sealed envelope is marked consumed only after the DR decrypt — a retry after a passing failure opens it again). Earlier 2026-12-09 (comment: the sealed sender service is derived, not a StateProvider — B-1). Earlier 2026-12-08 (a sealed roster_join_request surfaces as metadata _isRosterJoinRequest — never a message; a group invite and a sealed payload ask the identity directory once). Earlier 2026-12-01 (SC-39 §2.1: a text message may carry the sender-built link preview — top-level
///              `linkPreview`, the fixed-size wire object (LinkPreview.toWire); sealedMessageFits() counts it; the
///              decrypt keeps it only when it passes LinkPreview.accept against the message body, stores it in the
///              message metadata without `pad`, and drops any `linkPreview` key of the peer's own metadata).
///              Earlier 2026-12-01 (SC-40 §2.2: encodeSealedPlaintext refuses a padded plaintext over 64 KiB with
///              SealedPlaintextTooLargeException before the ratchet moves; sealedMessageFits() is the check before a
///              message is queued; read receipts go 500 ids per envelope, and none when the switch is off — SC-44). Earlier 2026-11-29 (A-15: sendSealedDeliveryReceipt() — the silent sealed control telling a
///              sender its messages are stored on this device (inner type 'delivery_receipt'), surfaced
///              on decrypt as metadata `_isDeliveryReceipt`; a peer's read / delivery receipt is read
///              with at most maxReceiptIds ids; _sendSealedControl checks the live socket
///              (isReadyToSend) before the ratchet steps; no wire clientMessageId and no
///              newWireMessageId() — the server echoes nothing back any more, so sendSealedMessage takes
///              no wire id). Earlier 2026-11-29 (A-14: the sealed decrypt hands the certificate's identity key to decrypt() —
///              only a session with that identity opens the message). Earlier 2026-11-27 (wallet removed: no transfer_* dispatcher, validators or transfer bus
///              and no solana import — an inner transfer_* type is now an unknown type, consumed
///              and never shown (_isUnknownType)). Earlier 2026-11-22 (review fixes: every sealed 1:1 plaintext is padded with spaces to a multiple
///              of sealedPlaintextBlock (512 bytes — encodeSealedPlaintext), so a contact notice, a
///              short message with a name certificate and one without travel in envelopes of the same
///              size; sendSealedMessage takes the wire id from its caller (wireMessageId — the 1:1
///              outbox maps the server's status events back to its message); a contact_added marked
///              as an answer surfaces as metadata `answer`; a peer's metadata never carries a key of
///              this device's own (`_…`) and a peer's inner type is never `system`; onNewInboundSession
///              — a prekey message from a peer (a new session it started); no account id in a log
///              line). Earlier 2026-11-22 (friend graph off the server — design 2026-11-22 §5.2, §12.2, §12.4: every
///              sealed send carries a random UUID as its wire clientMessageId (no receipt_ / unsend_ /
///              delchat_ / reset_ / retry_ / gv2inv_ prefixes, SC-25); sendSealedPayload() seals a
///              raw inner payload after refreshing the peer's identity (the 1:1 outbox's control jobs
///              — contact_added / contact_removed — and the wallet's transfer notices); a message
///              may carry this account's name certificate (`nameCert`, top level) and the decrypt
///              returns a peer's as Message.peerNameCert; contact_added / contact_removed surface as
///              metadata `_isContactNotice`; an inner `type` this build does not know is consumed and
///              never shown (`_isUnknownType`). Part 3 E: the non-sealed 1:1 receive path
///              (decryptIncomingMessage) and the retry answer (sendSealedRetry — the server relays no
///              retry requests any more) are gone, and so is the send log record they read).
///              Earlier 2026-11-22 (SC-05: no non-sealed 1:1 send — sendEncryptedMessage and the unused
///              sendFileMessage / sendVoiceMessage are gone; session_reset and the retry answer are
///              sealed — sendSealedSessionReset / sendSealedRetry, and an inner `session_reset`
///              surfaces as metadata `_isSessionReset`; providers.dart sets sendSealedSessionReset as
///              the session manager's reset notifier). Earlier 2026-11-21 (1:1 payload carries `cid` — the sender's own message id — and decrypt
///              returns it as Message.peerClientId: the receiver stores a message the 1:1 outbox
///              sent again once). Earlier 2026-11-21 (X1: what an account this user blocked sent is decrypted — the session stays in step — and refused with BlockedSenderException before anything of it is acted on; isBlocked). Earlier 2026-11-21 (no IdentityKeyChangedException: the identity failure of a send or a sealed decrypt is IdentityBindingInvalidException alone). Earlier 2026-11-21 (comment: sendSealedDeleteChat is the only deletion signal — no server chat_deleted). Earlier 2026-11-20 (a decrypted 1:1 message's conversationId is its authenticated sender, never the envelope's. v1 groups removed: sendGroupMessage / decryptGroupMessage / sendGroupFileMessage / sendGroupVoiceMessage and the GroupSessionManager are gone. sendSealedGroupInvite() asks the identity directory first, so that an invite is never sealed to an identity the peer no longer has). Earlier 2026-11-13 (group protocol v2: sendSealedGroupInvite() — the 1:1 invite message, acknowledged by the server — and the sealed decrypt surfaces an incoming invite as metadata `_isGroupInviteV2` instead of a chat message). Earlier 2026-11-10 (B-2 Identity Binding v1: the send path no longer drops on an identity change — the Signal-style policy lives in IdentityAdmission (unverified legacy change → continue with notice; verified → IdentityKeyChangedException until re-verify; forged binding → IdentityBindingInvalidException) and both typed failures are rethrown untouched so callers mark the message failed without retry; user-visible notices come from VerifiedIdentityStore events. Receive paths pass the envelope / sealed-certificate deviceId to decrypt() for binding.deviceId matching and no longer cache an unverified incoming deviceId). Earlier 2026-09-04 (sealed delete-chat: sendSealedDeleteChat() sends inner type 'delete_chat' over the shared _sendSealedControl helper, and _doDecryptSealed surfaces it via metadata._isDeleteChat before the generic Message build so it never renders. Gives Delete-chat an offline-durable propagation path — the REST delete's chat_deleted socket event only reaches a peer connected at that instant). Earlier 2026-08-03 (F3: _doDecryptSealed now derives the Signal messageType from the unsealed DR ciphertext itself via resolveSealedMessageType() instead of the transport field socketEvent['messageType'] (which Sealed Sender never carries → always 1/0 → prekey first-contact messages misrouted as normal → X3DH responder session never built → first message to a brand-new contact lost). Also enforces Sealed Sender Step 9 identity cross-check on prekey messages). Earlier 2026-07-15 (sealed unsend: sendSealedUnsend() + inner type 'delete' over the shared _sendSealedControl helper (read-receipt path refactored onto it); _doDecryptSealed surfaces it via metadata._isUnsend. Sealed read receipt: sendSealedReadReceipt() sends a silent sealed_control envelope with inner type 'read_receipt'; surfaced via metadata._isReadReceipt before the generic Message build so it never renders). Earlier 2026-05-14 (decryptSealedMessage now accepts both 'sealedContent' (socket transport) and 'encryptedContent' (REST fetchPending) field names — swipe-killed cold-start sealed messages were silently lost because REST drain hit a StateError that placeholder + ACK swallowed)
///
/// @functions
///  - EncryptedMessageHandler: E2EE message encrypt/decrypt handler class (sealed 1:1 only)
///  - EncryptedMessageHandler.getDecryptedFileBytes(): Extract fileId/fileKey from message metadata, download and decrypt
///  - EncryptedMessageHandler.sendSealedMessage(): Send Sealed Sender 1:1 encrypted message (seal() wraps DR ciphertext)
///  - EncryptedMessageHandler.sendSealedPayload(): Seal a raw inner payload (contact notices) after refreshing the peer's identity
///  - EncryptedMessageHandler.sendSealedSessionReset(): Sealed control telling the peer this device re-established the session
///  - EncryptedMessageHandler.sendSealedReadReceipt() / sendSealedDeliveryReceipt() / sendSealedUnsend() / sendSealedDeleteChat(): silent sealed controls
///  - EncryptedMessageHandler.sendSealedGroupInvite(): the group protocol v2 invite over the sealed 1:1 path
///  - EncryptedMessageHandler.decryptSealedMessage(): Sealed Sender unseal + DR decrypt -> return Message
///  - EncryptedMessageHandler.sealedSenderOf(): the certified sender of a row's sealed envelope (unseal only), or null
///  - EncryptedMessageHandler._messageFromPayload(): the message / control / notice a decrypted payload stands for
///  - SealedDuplicateException / SealedMalformedException / SealedPayloadRefusedException: the queue's terminal outcomes
///  - maxReceiptIds: the most ids a peer's read / delivery receipt is read with
///  - encodeSealedPlaintext(): the inner JSON as UTF-8, padded with spaces to a multiple of
///    sealedPlaintextBlock

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto_hash;
import 'package:flutter/foundation.dart';

import '../blocking/block_list.dart' show BlockedSenderException;
import '../contacts/contact_notice.dart';
import '../../features/chat/models/message.dart';
import '../network/file_service.dart';
import '../group_v2/gv2_invite.dart' show gv2InviteInnerType;
import '../org/org_proof_service.dart' show maxOrgProofBase64Length;
import '../group_v2/gv2_roster_link.dart' show gv2JoinRequestInnerType, gv2JoinRequestVersion;
import '../link_preview/link_preview.dart';
import '../network/socket_manager.dart';
import '../privacy/privacy_switches.dart';
import 'file_encryptor.dart';
import 'identity_binding_exception.dart';
import 'sealed_sender.dart';
import 'sender_certificate_manager.dart';
import 'signal_protocol_service.dart'
    show DuplicatePreKeyMessageException, MalformedMessageException, SignalProtocolException;
import 'double_ratchet.dart' show DuplicateMessageException;
import 'sender_certificate.dart' show SenderCertificate;
import 'signal_session_manager.dart';
import '../diagnostics/log_ref.dart';
import '../diagnostics/main_isolate_probe.dart';

/// Thrown when a Sealed Sender message unsealed successfully (so the sender is
/// certificate-authenticated) but the inner Signal (X3DH/Double Ratchet)
/// decryption then failed. Carries the authenticated sender so the message
/// queue can issue a TARGETED retry request + a real (non-phantom) placeholder
/// and, when the cause is our own missing signed prekey, trigger SPK self-heal —
/// instead of the blind sender=null retry the server rejects (which left
/// first-contact sealed messages silently lost).
///
/// [cause] preserves the original decryption error (e.g. "Signed prekey N not
/// found") so the queue's existing corruption/recoverable classification still
/// applies via toString().
class SealedDecryptException implements Exception {
  /// The certificate-authenticated sender — null when the failure may not be attributed to it (Sealed Sender v3
  /// design §6.2): nothing then happens in that account's name.
  final String? senderSnowchatId;
  final String senderDeviceId;
  final Object cause;
  const SealedDecryptException(
      this.senderSnowchatId, this.senderDeviceId, this.cause);

  // The sender is not in the text: it ends up in log lines.
  @override
  String toString() => 'SealedDecryptException: $cause';
}

/// A sealed 1:1 envelope that did not unseal (not for this device, tampered, outside the time window, the wrong
/// context, a certificate that does not verify) — Sealed Sender v3 design §6.2: no sender is known, so the queue
/// acknowledges and drops it with no trace: no placeholder, retry or reset.
class SealedUnopenedException implements Exception {
  const SealedUnopenedException();

  @override
  String toString() => 'SealedUnopenedException';
}

/// A sealed 1:1 message that is a copy of one already opened (Sealed Sender v3 design §7.2) — the queue drops it,
/// with no placeholder, retry or reset. [senderSnowchatId] is its certified sender (null only from a source that does
/// not know it): the queue records the envelope consumed in that name before it acknowledges it (F-08, R-06).
class SealedDuplicateException implements Exception {
  const SealedDuplicateException([this.senderSnowchatId]);

  final String? senderSnowchatId;

  // The sender is not in the text: it ends up in log lines.
  @override
  String toString() => 'SealedDuplicateException';
}

/// A sealed 1:1 envelope that unsealed but whose Double Ratchet or prekey message does not parse
/// (MalformedMessageException — A1, R-06). It says nothing about its sender: the queue acknowledges it with no
/// record, retry, placeholder or session reset.
class SealedMalformedException implements Exception {
  const SealedMalformedException();

  @override
  String toString() => 'SealedMalformedException';
}

/// A sealed 1:1 message that decrypted but whose payload cannot be read (not a JSON object, a field of the wrong
/// type — F-11, R-06). Its kept plaintext is already forgotten. Final and its sender's: the queue records it and
/// acknowledges it, with no retry, placeholder or session reset.
class SealedPayloadRefusedException implements Exception {
  const SealedPayloadRefusedException(this.senderSnowchatId);

  final String senderSnowchatId;

  // The sender is not in the text: it ends up in log lines.
  @override
  String toString() => 'SealedPayloadRefusedException';
}

/// Every sealed 1:1 plaintext is padded to a multiple of this many bytes
/// (contract §12.4 "padding"). Measured (sealed_padding_test.dart): a contact
/// notice with this account's name certificate, a short message with the
/// certificate and a short message without it all fit one block, so their
/// envelopes are the same size — first contact (a prekey message) and later
/// alike.
const int sealedPlaintextBlock = 512;

/// The most message ids one read or delivery receipt may name: a peer's
/// receipt with more is cut to this many (an unbounded list made the
/// database update fail on the SQLite variable limit). This app's own
/// delivery receipts name at most 100.
const int maxReceiptIds = 1000;

/// Ids per read receipt this device sends (SC-40 §2.2) — below [maxReceiptIds].
const int readReceiptBatch = 500;

/// [payload] as the plaintext of a sealed 1:1 envelope: its UTF-8 JSON
/// followed by spaces (0x20) up to the next multiple of
/// [sealedPlaintextBlock]. A JSON reader skips the spaces (they are JSON
/// whitespace), so a receiver decodes it like an unpadded one.
///
/// SC-40 (design 2026-11-30-audit-1130-fixes §2.2): the last line of defence of
/// every 1:1 send — messages, controls, receipts, unsends, session resets,
/// group invites all pass here. Over [maxSealedPlaintextBytes] after padding it
/// throws [SealedPlaintextTooLargeException], before the ratchet moves.
Uint8List encodeSealedPlaintext(Map<String, dynamic> payload) {
  final json = utf8.encode(jsonEncode(payload));
  final blocks = (json.length + sealedPlaintextBlock - 1) ~/ sealedPlaintextBlock;
  final padded = (blocks == 0 ? 1 : blocks) * sealedPlaintextBlock;
  if (padded > maxSealedPlaintextBytes) {
    throw SealedPlaintextTooLargeException(json.length);
  }
  final out = Uint8List(padded)..setAll(0, json);
  out.fillRange(json.length, out.length, 0x20);
  return out;
}

/// Largest padded sealed 1:1 plaintext (SC-40): its sealedContent (≈ 2.667 × P
/// + ~0.8 KB, +0.6 KB for a prekey message) stays under the server's 176 KiB.
/// Equal to the largest group body, rounded to the padding block.
const int maxSealedPlaintextBytes = 65536;

/// The longest name certificate in base64: version 1 + time 8 + snowId length
/// 1 + snowId 36 + name length 2 + name 80 + signature 64 = 192 bytes.
const int maxNameCertBase64Length = 256;

/// A sealed 1:1 plaintext over [maxSealedPlaintextBytes]. Final for the
/// message (the 1:1 outbox reads it as refused): sending it again cannot help.
class SealedPlaintextTooLargeException implements Exception {
  /// The unpadded JSON size.
  final int bytes;
  const SealedPlaintextTooLargeException(this.bytes);

  @override
  String toString() => 'SealedPlaintextTooLargeException($bytes bytes)';
}

/// SC-40 §2.2: whether a message with these fields fits once the send adds
/// its own (cid, timestamp, the largest name certificate and organisation proof). A [linkPreview]
/// counts at its wire size (SC-39 §2.1-4: the caller drops the preview, not
/// the message, when only the preview does not fit). The check before a
/// message is queued, so the user is told at once; [encodeSealedPlaintext]
/// stays the hard check.
bool sealedMessageFits({
  required String text,
  required MessageType type,
  Map<String, dynamic>? metadata,
  int? ttlSeconds,
  String? replyToId,
  String? replyToPreview,
  String? replyToSenderId,
  LinkPreview? linkPreview,
}) {
  final payload = EncryptedMessageHandler._buildPayload(
    clientMessageId: '00000000-0000-4000-8000-000000000000',
    text: text,
    type: type,
    metadata: metadata,
    ttlSeconds: ttlSeconds,
    replyToId: replyToId,
    replyToPreview: replyToPreview,
    replyToSenderId: replyToSenderId,
    nameCert: 'A' * maxNameCertBase64Length,
    orgProof: 'A' * maxOrgProofBase64Length,
    linkPreview: linkPreview,
  );
  return utf8.encode(jsonEncode(payload)).length <= maxSealedPlaintextBytes;
}

/// Integrates E2EE with the chat flow — sealed 1:1 only (Part 3 E: the
/// non-sealed 1:1 path is gone on both sides).
///
/// - Encrypts and seals outgoing messages and controls before the socket
/// - Unseals and decrypts incoming sealed envelopes
/// - Carries the sealed invite of group protocol v2 and the contact notices
///
/// Socket send payload: { recipientId, sealedContent (base64), expiresIn?,
///   control? } — nothing else: the local message id travels only inside the
///   E2EE payload (`cid`).
///
/// IMPORTANT: This handler never logs plaintext message content.
class EncryptedMessageHandler {
  final SignalSessionManager _sessionManager;
  final SocketManager _socketManager;
  final FileService? _fileService;
  // Sealed Sender service + certificate manager are lazy-wired.
  // `sealedSenderServiceProvider` is null until an account is signed in —
  // it is derived from the sign-in and the server keys pinned in the build. Constructing this handler reads the
  // current (often still-null) snapshot; the wireSealedSender() setter
  // lets providers.dart push the activated instance in later without
  // rebuilding the handler (and every consumer depending on it).
  // Without the setter, _sealedSenderService stayed null forever and
  // isSealedSenderAvailable returned false — production +286/+287
  // landed 0 sealed messages even though the code path was wired.
  SealedSenderService? _sealedSenderService;
  SenderCertificateManager? _senderCertificateManager;

  /// Set or replace the sealed sender service + certificate manager.
  /// Called by providers.dart's ref.listen when the lazy-init completes.
  void wireSealedSender({
    required SealedSenderService? service,
    required SenderCertificateManager? manager,
  }) {
    _sealedSenderService = service;
    _senderCertificateManager = manager;
  }

  /// In-flight decrypt futures: prevents double-decryption when two callers
  /// ask decryptSealedMessage for the same envelope at the same time.
  ///
  /// The Signal Double Ratchet is stateful — decrypting the same ciphertext
  /// twice corrupts the session. Because both listeners start before either
  /// awaits, a simple result-cache misses the race. Instead, the first caller
  /// registers its Future synchronously (before await), so the second caller
  /// finds and reuses the same Future.
  final Map<String, Future<Message>> _inflightDecrypts = {};

  /// Public access for direct 1:1 encrypt/decrypt.
  SignalSessionManager get sessionManager => _sessionManager;

  EncryptedMessageHandler({
    required SignalSessionManager sessionManager,
    required SocketManager socketManager,
    FileService? fileService,
    SealedSenderService? sealedSenderService,
    SenderCertificateManager? senderCertificateManager,
    required Future<bool> Function(String snowId) isBlocked,
    this.onNewInboundSession,
    this.ownOrgProof,
    this.onPeerOrgProof,
    this.refuseUnconfirmed,
  })  : _sessionManager = sessionManager,
        _socketManager = socketManager,
        _fileService = fileService,
        _sealedSenderService = sealedSenderService,
        _senderCertificateManager = senderCertificateManager,
        _isBlocked = isBlocked;

  /// Whether an account is blocked (BlockList.isBlocked): what it sent is
  /// decrypted (the session stays in step) and then refused with
  /// [BlockedSenderException] — before anything of it is acted on.
  final Future<bool> Function(String snowId) _isBlocked;

  /// A peer started a new session with this device: what it sent was a
  /// prekey message (its first contact, a reinstall, a session reset). The
  /// peer may have lost what this device told it before — e.g. this
  /// account's name (NameCertService.forgetAnnounced). Awaited after the
  /// decrypt; its failure does not fail the message.
  final Future<void> Function(String peer)? onNewInboundSession;

  /// Stage 4 (design 2026-12-08 §6.4): this account's organisation account
  /// proof (base64) to attach — with every payload that carries its name
  /// certificate, and with every group invite — or null (a public build, or
  /// none kept). Read before the ratchet moves.
  final Future<String?> Function()? ownOrgProof;

  /// Stage 4: a proof a peer sent (`orgProof`, any 1:1 payload), handed over
  /// after the decrypt and the block check — OrgProofService.receive checks it
  /// for the peer's confirmed key. Its failure does not fail the message.
  final Future<void> Function(String peer, String proofB64)? onPeerOrgProof;

  /// Stage 4 (§6.4): ORG_UNPROVEN_POLICY block — true for a sender the
  /// organisation has not confirmed (asked after its own proof, if it carried
  /// one, was taken). What it sent is dropped like a blocked account's.
  final Future<bool> Function(String peer)? refuseUnconfirmed;

  // ---------------------------------------------------------------------------
  // Sealed Sender (Phase 10.1)
  // ---------------------------------------------------------------------------

  /// Whether Sealed Sender is available (service + certificate manager configured).
  bool get isSealedSenderAvailable =>
      _sealedSenderService != null && _senderCertificateManager != null;

  /// Encrypt and send a 1:1 text message via Sealed Sender.
  ///
  /// Flow:
  /// 1. Ensure session exists (X3DH if needed)
  /// 2. Build plaintext JSON payload
  /// 3. Encrypt with Double Ratchet -> DR ciphertext
  /// 4. Fetch/cache SenderCertificate
  /// 5. Get recipient's X25519 identity public key from session store
  /// 6. Wrap DR ciphertext with SealedSenderService.seal()
  /// 7. Send via socket 'sealed_message' event
  ///
  /// The server never learns the sender identity — only the recipient can
  /// unseal and discover who sent the message.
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
    // QA-13: one more attempt, sealed to the new key, when the server says
    // the recipient has other keys now. Encrypted again from scratch: the
    // refused envelope never reached anyone.
    Future<void> attempt({required bool mayRefresh}) => _sendSealedMessageOnce(
          recipientId: recipientId,
          text: text,
          clientMessageId: clientMessageId,
          attachmentFileKey: attachmentFileKey,
          type: type,
          metadata: metadata,
          ttlSeconds: ttlSeconds,
          replyToId: replyToId,
          replyToPreview: replyToPreview,
          replyToSenderId: replyToSenderId,
          nameCert: nameCert,
          linkPreview: linkPreview,
          onAck: _refreshOnKeyChange(
            recipientId,
            onAck,
            mayRefresh ? () => attempt(mayRefresh: false) : null,
          ),
        );
    await attempt(mayRefresh: true);
  }

  Future<void> _sendSealedMessageOnce({
    required String recipientId,
    required String text,
    required String clientMessageId,
    String? attachmentFileKey,
    required MessageType type,
    Map<String, dynamic>? metadata,
    int? ttlSeconds,
    String? replyToId,
    String? replyToPreview,
    String? replyToSenderId,
    String? nameCert,
    LinkPreview? linkPreview,
    required Function(dynamic) onAck,
  }) async {
    if (_sealedSenderService == null || _senderCertificateManager == null) {
      throw StateError('SealedSenderService or SenderCertificateManager not configured');
    }

    // Step 1: Ensure we have a session with the recipient
    await _sessionManager.ensureSession(recipientId);

    // Step 2: Pre-fetch every throw-capable dependency BEFORE encrypt.
    //
    // Original ordering put encrypt() at Step 3 and certificate fetch +
    // identity-key lookup at Step 4/5. That meant any HTTP failure on
    // getCertificate() or a missing cached IK left the Double Ratchet
    // advanced (counter N → N+1) with no message on the wire — the next
    // send would re-advance to N+2 and recipient's counter N+1 stayed
    // empty forever. The disable-comment in chat_provider documented
    // exactly that hazard. The architectural fix is to front-load every
    // operation that can throw so once encrypt() runs the only remaining
    // steps are in-memory crypto + socket emit (both effectively
    // throw-free; a message lost after that shows on the receiver as a
    // placeholder and the session is reset from there).
    // Sealed Sender v3 design §5: this device's identity and a certificate for
    // it — fetched before encrypt, so a mismatch never moves the ratchet.
    final sealing = await _sealingReady();
    final certificate = sealing.certificate;
    final recipientIdentityPubKey =
        _sessionManager.signal.getRemoteIdentityKey(recipientId);
    if (recipientIdentityPubKey == null) {
      throw StateError(
        'Sealed Sender: no cached identity key for the peer. '
        'Cannot seal without recipient IK.',
      );
    }
    final deviceId = await _sessionManager.getDeviceIdForRecipient(recipientId);
    // Stage 4: the organisation proof travels with the name certificate.
    final orgProof = nameCert != null ? await ownOrgProof?.call() : null;

    // Step 3: Build the plaintext payload (JSON-encoded, never logged)
    final payload = _buildPayload(
      clientMessageId: clientMessageId,
      text: text,
      type: type,
      attachmentFileKey: attachmentFileKey,
      metadata: metadata,
      ttlSeconds: ttlSeconds,
      replyToId: replyToId,
      replyToPreview: replyToPreview,
      replyToSenderId: replyToSenderId,
      nameCert: nameCert,
      orgProof: orgProof,
      linkPreview: linkPreview,
    );
    final plaintextBytes = encodeSealedPlaintext(payload);

    // Step 4: Encrypt with Double Ratchet (ratchet advances here).
    final encrypted = await _sessionManager.encrypt(
      recipientId,
      deviceId,
      plaintextBytes,
    );
    final drCiphertext = encrypted['ciphertext'] as Uint8List;

    // Step 5: Seal the DR ciphertext (in-memory crypto).
    final sealedEnvelope = _sealedSenderService!.seal(
      recipientIdentityPubKey: recipientIdentityPubKey,
      sender: sealing.identity,
      drCiphertext: drCiphertext,
      certificate: certificate,
      messageContext: sealedType1to1,
    );

    // Step 6: Send via socket 'sealed_message' event. [clientMessageId]
    // travels only inside the E2EE payload (`cid`, the receiver's duplicate
    // guard).
    _socketManager.sendSealedMessage(
      recipientId: recipientId,
      sealedContent: base64Encode(sealedEnvelope),
      recipientIdentityKey: recipientIdentityPubKey,
      expiresIn: ttlSeconds,
      onAck: onAck,
    );
  }

  /// QA-13: what the server answers for an envelope sealed to an identity
  /// key the recipient no longer has (it restored its account on a new
  /// device). The envelope was not stored: nobody could ever open it.
  static const String recipientKeyChanged = 'RECIPIENT_KEY_CHANGED';

  static bool _isRecipientKeyChanged(Object? response) =>
      response is Map &&
      response['error'] is Map &&
      (response['error'] as Map)['code'] == recipientKeyChanged;

  /// Directory lookups in progress after a RECIPIENT_KEY_CHANGED, one per
  /// peer: the refusals of several envelopes in flight share it.
  final Map<String, Future<void>> _keyRefreshes = {};

  Future<void> _refreshRecipientKeys(String recipientId) =>
      _keyRefreshes[recipientId] ??= _sessionManager
          .ensureFreshSession(recipientId)
          // A block body: a callback returning the removed future would make
          // whenComplete wait for itself.
          .whenComplete(() {
            _keyRefreshes.remove(recipientId);
          });

  /// The ack handler of one sealed send. A RECIPIENT_KEY_CHANGED looks the
  /// peer's identity up again (the session with the old identity is put
  /// aside) and runs [resend] — the same content, sealed to the new key —
  /// whose own ack then goes to [onAck]. Without [resend] (the second
  /// attempt), or when the lookup or the resend fails, [onAck] gets the
  /// refusal: the caller tries again later as for any refusal.
  Function(dynamic) _refreshOnKeyChange(
    String recipientId,
    Function(dynamic)? onAck,
    Future<void> Function()? resend,
  ) {
    return (response) {
      if (!_isRecipientKeyChanged(response) || resend == null) {
        onAck?.call(response);
        return;
      }
      debugPrint('[E2EE:Sealed] ${logRef(recipientId)} has new keys — looking them up');
      unawaited(() async {
        try {
          await _refreshRecipientKeys(recipientId);
          await resend();
        } catch (e) {
          debugPrint('[E2EE:Sealed] resend after new keys failed (${e.runtimeType})');
          onAck?.call(response);
        }
      }());
    };
  }

  /// Seal [payload] — a whole inner JSON object with its own `type` (a
  /// contact notice) — to [recipientId] and hand
  /// it to the socket; [onAck] gets the server's answer. [control] sends it
  /// as a silent `sealed_control` row (no push); otherwise as an ordinary
  /// sealed row, pushed like a message.
  ///
  /// The peer's identity is looked up in the directory first
  /// (SignalSessionManager.ensureFreshSession), like for a group invite: a
  /// notice is often the first envelope in a long while, and one sealed to an
  /// identity the peer no longer has (it reinstalled) could never be opened.
  ///
  /// Throws StateError when Sealed Sender is not active, the socket is down
  /// or the peer has no usable identity — nothing is encrypted then;
  /// SignalProtocolException when the directory cannot be reached;
  /// IdentityBindingInvalidException for a forged binding. The caller (the
  /// 1:1 outbox) decides what to try again.
  Future<void> sendSealedPayload({
    required String recipientId,
    required Map<String, dynamic> payload,
    required bool control,
    Function(dynamic)? onAck,
  }) async {
    // QA-13: one more attempt when the keys changed between the lookup and
    // the send.
    Future<void> attempt({required bool mayRefresh}) => _sendSealedPayloadOnce(
          recipientId: recipientId,
          payload: payload,
          control: control,
          onAck: _refreshOnKeyChange(
            recipientId,
            onAck,
            mayRefresh ? () => attempt(mayRefresh: false) : null,
          ),
        );
    await attempt(mayRefresh: true);
  }

  Future<void> _sendSealedPayloadOnce({
    required String recipientId,
    required Map<String, dynamic> payload,
    required bool control,
    required Function(dynamic) onAck,
  }) async {
    if (_sealedSenderService == null || _senderCertificateManager == null) {
      throw StateError('Sealed Sender not active');
    }
    if (!_socketManager.isReadyToSend) {
      throw StateError('Socket not connected');
    }
    await _sessionManager.ensureFreshSession(recipientId);
    // Sealed Sender v3 design §5: this device's identity and a certificate for
    // it — fetched before encrypt, so a mismatch never moves the ratchet.
    final sealing = await _sealingReady();
    final certificate = sealing.certificate;
    final recipientIdentityPubKey =
        _sessionManager.signal.getRemoteIdentityKey(recipientId);
    if (recipientIdentityPubKey == null) {
      throw StateError('Sealed Sender: no identity key for the peer');
    }
    final deviceId = await _sessionManager.getDeviceIdForRecipient(recipientId);
    // Stage 4: a payload that carries the name certificate, every contact_added
    // and every join request carry the organisation proof too (a join request
    // is judged on it — sent even when no name certificate could be had).
    final carriesProof = payload.containsKey('nameCert') ||
        payload['type'] == contactAddedType ||
        payload['type'] == gv2JoinRequestInnerType;
    final orgProof = carriesProof ? await ownOrgProof?.call() : null;
    final encrypted = await _sessionManager.encrypt(
      recipientId,
      deviceId,
      encodeSealedPlaintext({...payload, 'orgProof': ?orgProof}),
    );
    final sealedEnvelope = _sealedSenderService!.seal(
      recipientIdentityPubKey: recipientIdentityPubKey,
      sender: sealing.identity,
      drCiphertext: encrypted['ciphertext'] as Uint8List,
      certificate: certificate,
      messageContext: sealedType1to1,
    );
    _socketManager.sendSealedMessage(
      recipientId: recipientId,
      sealedContent: base64Encode(sealedEnvelope),
      recipientIdentityKey: recipientIdentityPubKey,
      control: control,
      onAck: onAck,
    );
  }

  /// Send a sealed E2EE read receipt to [recipientId] (1:1 only).
  ///
  /// Travels as a silent sealed_control envelope: the server cannot see that
  /// it is a read receipt (only an opaque control), never pushes or
  /// badge-counts it, and prunes it with the 7-day control cleanup. The
  /// peer's MessageQueue consumes it silently and flips outgoingStatus to
  /// 'read' on the referenced rows (blue double-check) — no chat bubble, no
  /// unread bump, no notification.
  ///
  /// [readIds] are server row ids — the drift PK both peers share for the
  /// same logical sealed message. Best-effort by design: a lost receipt only
  /// costs a blue check (the peer drops undecryptable controls without
  /// firing session-reset storms), and we bail before advancing the
  /// Double Ratchet when the socket is down instead of burning a counter on
  /// an envelope that can never leave the device.
  Future<void> sendSealedReadReceipt({
    required String recipientId,
    required List<String> readIds,
  }) async {
    if (readIds.isEmpty) return;
    // SC-44 §3.1 / D8: read receipts off — none is sent (every send site goes
    // through here).
    if (!await PrivacySwitches.readReceipts()) return;
    // SC-40 §2.2: at most readReceiptBatch ids per envelope (the receiver reads
    // [maxReceiptIds] at most; a long list would also outgrow the sealed size).
    final readAt = DateTime.now().millisecondsSinceEpoch;
    for (var i = 0; i < readIds.length; i += readReceiptBatch) {
      await _sendSealedControl(
        recipientId: recipientId,
        payload: {
          'type': 'read_receipt',
          'readIds': readIds.sublist(i, i + readReceiptBatch > readIds.length ? readIds.length : i + readReceiptBatch),
          'readAt': readAt,
        },
      );
    }
  }

  /// Send a sealed E2EE delivery receipt to [recipientId] (1:1 only): the
  /// messages [deliveredIds] (server row ids — the drift PK both peers share)
  /// are stored on this device. The only "delivered" a sender gets (A-15):
  /// the server says nothing about delivery. A silent sealed_control like the
  /// read receipt — never pushed, opaque to the server. Best effort: false
  /// when it could not be sent (socket down, no sealed channel yet) — a lost
  /// receipt costs only the delivered mark, and a read receipt still comes.
  /// Whom to send it to is the caller's (DeliveryReceiptBatcher: only
  /// accounts this user chose).
  Future<bool> sendSealedDeliveryReceipt({
    required String recipientId,
    required List<String> deliveredIds,
  }) async {
    if (deliveredIds.isEmpty) return false;
    return _sendSealedControl(
      recipientId: recipientId,
      payload: {
        'type': 'delivery_receipt',
        'deliveredIds': deliveredIds,
      },
    );
  }

  /// Send a sealed E2EE unsend ("delete for everyone") to [recipientId] (1:1
  /// only). Travels as the same silent sealed_control envelope as read
  /// receipts — the server cannot see it is a delete. The peer's MessageQueue
  /// physically removes the referenced drift rows (no tombstone).
  ///
  /// [deleteIds] are server row ids — the drift PK both peers share for the
  /// same logical sealed message (so the recipient self-locates its copy). The
  /// 5-minute unsend window is enforced client-side by the caller before this
  /// runs; there is no server row left to enforce it against. Best-effort like
  /// read receipts: if the recipient is on a pre-support build the server drops
  /// the control and the delete does not propagate until they upgrade. Group
  /// unsend stays on the server path — there is no shared row id per member.
  /// Returns `true` iff the sealed unsend control was actually dispatched to the
  /// socket. `false` means it could not be sent (socket down, or no sealed
  /// channel to this peer yet) — the caller must NOT then claim the peer's copy
  /// was removed.
  Future<bool> sendSealedUnsend({
    required String recipientId,
    required List<String> deleteIds,
  }) async {
    if (deleteIds.isEmpty) return false;
    return _sendSealedControl(
      recipientId: recipientId,
      payload: {
        'type': 'delete',
        'deleteIds': deleteIds,
        'deletedAt': DateTime.now().millisecondsSinceEpoch,
      },
    );
  }

  /// Tell the peer that this 1:1 conversation was deleted so their client
  /// removes its own copy — the "the other person will also lose this
  /// conversation" promise in the Delete-chat dialog.
  ///
  /// Travels over the same silent sealed_control channel as unsend / read
  /// receipts, which means it is QUEUED like any other message: an offline peer
  /// applies it on their next connect. It is the only signal a peer gets: the
  /// server says nothing about a deleted 1:1 (its old `chat_deleted` socket
  /// event reached only a connected peer, and was the server's word).
  ///
  /// Server-opaque: this is an ordinary sealed_control row (senderId=NULL +
  /// senderHash), so it adds no new metadata class — in particular it does NOT
  /// reintroduce the (user1,user2) pair row that metadata-min Batch 2 dropped.
  ///
  /// Best-effort like the other controls: false when the socket is down or no
  /// sealed channel to this peer exists yet, and the server drops it for a
  /// recipient on a build older than SEALED_CONTROL_MIN_BUILD.
  Future<bool> sendSealedDeleteChat({required String recipientId}) {
    return _sendSealedControl(
      recipientId: recipientId,
      payload: {
        'type': 'delete_chat',
        'deletedAt': DateTime.now().millisecondsSinceEpoch,
      },
    );
  }

  /// Tell [recipientId] that this device re-established the 1:1 session
  /// (SignalSessionManager.archiveAndResetSession): the control is the first
  /// message of the new session — a prekey message — so decrypting it builds
  /// the session on the peer's side. Sealed (SC-05): the server learns
  /// neither sender nor that it is a reset. Returns false when it could not
  /// be sent (Sealed Sender not active, socket down, no cached identity key):
  /// then nothing is sent at all — the next real message is a prekey message
  /// and does the same.
  Future<bool> sendSealedSessionReset(String recipientId) async {
    if (!isSealedSenderAvailable) return false;
    return _sendSealedControl(
      recipientId: recipientId,
      payload: {
        'type': 'session_reset',
        'timestamp': DateTime.now().millisecondsSinceEpoch,
      },
    );
  }

  /// Seal an inner control payload to [recipientId] over the sealed_control
  /// channel (server-opaque, no push, no badge, 7d cleanup). Shared by read
  /// receipts and unsend. Best-effort: bails before advancing the Double
  /// Ratchet when the socket is down or no session identity key is cached, so
  /// no counter is burned on an envelope that can never leave the device.
  /// Returns `true` iff the control envelope was dispatched to the socket;
  /// `false` on a best-effort bail (socket down / no cached identity key).
  Future<bool> _sendSealedControl({
    required String recipientId,
    required Map<String, dynamic> payload,
    bool mayRefresh = true,
  }) async {
    if (_sealedSenderService == null || _senderCertificateManager == null) {
      throw StateError(
          'SealedSenderService or SenderCertificateManager not configured');
    }
    // The live socket state, not the connection flag: a stale flag would let
    // the ratchet step and then the socket drop the envelope while this
    // still answered true.
    if (!_socketManager.isReadyToSend) return false;

    await _sessionManager.ensureSession(recipientId);

    // Sealed Sender v3 design §5: this device's identity and a certificate for
    // it — fetched before encrypt, so a mismatch never moves the ratchet.
    final sealing = await _sealingReady();
    final certificate = sealing.certificate;
    final recipientIdentityPubKey =
        _sessionManager.signal.getRemoteIdentityKey(recipientId);
    if (recipientIdentityPubKey == null) {
      // No cached IK means no sealed channel to this peer yet — controls are
      // an optimization on top of an existing conversation, so drop.
      return false;
    }
    final deviceId = await _sessionManager.getDeviceIdForRecipient(recipientId);

    final plaintextBytes = encodeSealedPlaintext(payload);

    final encrypted = await _sessionManager.encrypt(
      recipientId,
      deviceId,
      plaintextBytes,
    );
    final drCiphertext = encrypted['ciphertext'] as Uint8List;

    final sealedEnvelope = _sealedSenderService!.seal(
      recipientIdentityPubKey: recipientIdentityPubKey,
      sender: sealing.identity,
      drCiphertext: drCiphertext,
      certificate: certificate,
      messageContext: sealedType1to1,
    );

    _socketManager.sendSealedMessage(
      recipientId: recipientId,
      sealedContent: base64Encode(sealedEnvelope),
      recipientIdentityKey: recipientIdentityPubKey,
      control: true,
      // QA-13: sent once more, sealed to the new key, when the peer has
      // other keys now (a receipt, an unsend, a reset — best effort still).
      onAck: _refreshOnKeyChange(
        recipientId,
        null,
        mayRefresh
            ? () => _sendSealedControl(
                recipientId: recipientId, payload: payload, mayRefresh: false)
            : null,
      ),
    );
    return true;
  }

  /// Group protocol v2: send an invite message ([invite] — the bytes of a
  /// Gv2InviteMessage) to [recipientId] over the sealed 1:1 path. Not a
  /// control envelope: the recipient is pushed, like for a chat message, so
  /// that its app comes up and takes the invite in. The inner payload is
  /// `{type: 'group_invite_v2', invite: base64}`; the receiver intercepts
  /// it before any chat row is made.
  ///
  /// The peer's identity is looked up in the directory first
  /// (SignalSessionManager.ensureFreshSession): a session with an identity
  /// it no longer has is put aside, so the invite is sealed to the one it
  /// has now.
  ///
  /// Returns true only when the server acknowledged the envelope; false
  /// when the socket is down, the directory cannot be reached, the peer has
  /// no usable session identity, the
  /// server refused it or did not answer within [timeout] (the caller — the
  /// v2 outbox — sends it again later). Nothing is encrypted when the
  /// socket is down. An identity failure (IdentityBindingInvalidException)
  /// propagates.
  Future<bool> sendSealedGroupInvite({
    required String recipientId,
    required Uint8List invite,
    Duration timeout = const Duration(seconds: 15),
  }) async {
    if (_sealedSenderService == null || _senderCertificateManager == null) {
      return false;
    }
    if (!_socketManager.isConnected) return false;

    // An invite is often the first message to someone in a long while: the
    // session this device holds may be with an identity the peer no longer
    // has (it reinstalled, or registered again). Sealed to that, the invite
    // could not be opened and nobody would know. The directory is asked
    // first; a stale session is put aside and a new one set up.
    try {
      // One directory lookup for both: the identity and, when needed, the
      // session with it (P5.5 — it was two per invite).
      await _sessionManager.ensureFreshSession(recipientId);
    } on SignalProtocolException {
      return false; // the directory is not reachable: tried again later
    }
    // Sealed Sender v3 design §5: this device's identity and a certificate for
    // it — fetched before encrypt, so a mismatch never moves the ratchet.
    final sealing = await _sealingReady();
    final certificate = sealing.certificate;
    final recipientIdentityPubKey =
        _sessionManager.signal.getRemoteIdentityKey(recipientId);
    if (recipientIdentityPubKey == null) return false;
    final deviceId = await _sessionManager.getDeviceIdForRecipient(recipientId);

    // Stage 4: every invite carries the organisation proof — the invitee
    // decides on it.
    final orgProof = await ownOrgProof?.call();
    final plaintextBytes = encodeSealedPlaintext({
      'type': gv2InviteInnerType,
      'invite': base64Encode(invite),
      'orgProof': ?orgProof,
    });
    final encrypted = await _sessionManager.encrypt(
      recipientId,
      deviceId,
      plaintextBytes,
    );
    final sealedEnvelope = _sealedSenderService!.seal(
      recipientIdentityPubKey: recipientIdentityPubKey,
      sender: sealing.identity,
      drCiphertext: encrypted['ciphertext'] as Uint8List,
      certificate: certificate,
      messageContext: sealedType1to1,
    );

    final accepted = Completer<bool>();
    _socketManager.sendSealedMessage(
      recipientId: recipientId,
      sealedContent: base64Encode(sealedEnvelope),
      recipientIdentityKey: recipientIdentityPubKey,
      // A RECIPIENT_KEY_CHANGED (QA-13) is false like any refusal: the v2
      // outbox sends the invite again, after a fresh directory lookup.
      onAck: (response) {
        if (accepted.isCompleted) return;
        accepted.complete(response is Map && response['messageId'] is String);
      },
    );
    return accepted.future.timeout(timeout, onTimeout: () => false);
  }

  /// The sealed envelope of a 1:1 row or socket event — under 'sealedContent' from the live socket relay and
  /// 'encryptedContent' from the REST fetch (the two transports name it differently). Null when there is none or it
  /// is not base64 (a VoIP row carries a map there).
  static Uint8List? sealedEnvelopeOf(Map<String, dynamic> event) {
    final content = event['sealedContent'] ?? event['encryptedContent'];
    if (content is! String || content.isEmpty) return null;
    try {
      return Uint8List.fromList(base64Decode(content));
    } on FormatException {
      return null;
    }
  }

  /// When the server took a queued row in (its `serverTimestamp`), or null for a live relay with none — the sender
  /// certificate must be valid then (Sealed Sender v3 design §15.2).
  static int? _serverReceivedAtMs(Map<String, dynamic> event) {
    final raw = event['serverTimestamp'];
    if (raw is! String) return null;
    return DateTime.tryParse(raw)?.millisecondsSinceEpoch;
  }

  /// Sealed Sender v3 design §5: this device's sealing identity and a sender certificate for exactly its identity
  /// key — called by every send before it encrypts. Throws (nothing encrypted) when there is no identity yet or the
  /// server's certificate names another key after one refetch ([SealingIdentityMismatch]).
  Future<({SealingIdentity identity, SenderCertificate certificate})> _sealingReady() async {
    final identity = _sessionManager.signal.sealingIdentity;
    if (identity == null) {
      throw StateError('Sealed Sender: no identity key on this device');
    }
    final certificate = await _senderCertificateManager!.certificateFor(identity.publicKey);
    return (identity: identity, certificate: certificate);
  }

  /// Decrypt an incoming Sealed Sender message.
  ///
  /// Flow:
  /// 1. Parse sealed envelope from socket event
  /// 2. Get our own identity key pair
  /// 3. Unseal with SealedSenderService.unseal() -> sender identity + DR ciphertext
  /// 4. Feed DR ciphertext into existing _sessionManager.decrypt() pipeline
  /// 5. Return the Message (or a control / notice marked in its metadata)
  ///
  /// The sender identity is extracted from the verified SenderCertificate
  /// embedded inside the sealed envelope.
  Future<Message> decryptSealedMessage(
    Map<String, dynamic> socketEvent,
  ) async {
    if (_sealedSenderService == null) {
      throw StateError('SealedSenderService not configured');
    }

    final messageId =
        (socketEvent['messageId'] ?? socketEvent['id']) as String;

    // In-flight dedup: a second caller for the same envelope shares the
    // first decrypt (decrypting twice would break the session).
    final inflight = _inflightDecrypts[messageId];
    if (inflight != null) {
      debugPrint('[E2EE:Sealed] Joining in-flight decrypt for $messageId');
      return inflight;
    }

    final future = _doDecryptSealed(socketEvent, messageId);
    _inflightDecrypts[messageId] = future;

    try {
      return await future;
    } finally {
      _inflightDecrypts.remove(messageId);
      if (_inflightDecrypts.length > 50) {
        _inflightDecrypts.remove(_inflightDecrypts.keys.first);
      }
    }
  }

  /// Internal: performs Sealed Sender unseal + Signal decryption.
  Future<Message> _doDecryptSealed(
    Map<String, dynamic> socketEvent,
    String messageId,
  ) async {
    // Sealed payload arrives under two different field names depending on
    // transport: 'sealedContent' from the live socket relay (messageHandler
    // rebuilds the envelope explicitly) and 'encryptedContent' from the REST
    // fetchPending response (routes/messages.ts passes the raw DB column
    // through). Without this fallback, every swipe-killed cold-start sealed
    // message dead-letters on REST drain: the StateError fires, retries
    // exhaust, _insertDecryptionFailedPlaceholder is skipped (senderId+convId
    // both null on the wire — phantom guard returns early), and the ACK
    // still fires — server deletes the ciphertext, message permanently lost
    // while the push-driven badge sits at N with nothing in drift to clear
    // it with.
    final sealedEnvelope = sealedEnvelopeOf(socketEvent);
    if (sealedEnvelope == null) {
      throw StateError('Sealed message missing sealedContent/encryptedContent');
    }

    final timestamp = socketEvent['serverTimestamp'] != null
        ? DateTime.parse(socketEvent['serverTimestamp'] as String)
        : (socketEvent['timestamp'] != null
            ? DateTime.parse(socketEvent['timestamp'] as String)
            : DateTime.now());

    // Step 2: Our own identity (the private key stays in the service).
    final receiver = _sessionManager.signal.sealingIdentity;
    if (receiver == null) {
      throw StateError('Sealed Sender: local identity keys not available');
    }

    // Step 3: Unseal (v3: the static layer proves the certificate's identity
    // key made this envelope) — reveals sender identity + DR ciphertext.
    final UnsealedMessage unsealed;
    try {
      unsealed = MainIsolateProbe.phaseSync(
        'sealed.unseal',
        () => _sealedSenderService!.unseal(
          receiver: receiver,
          sealedEnvelope: sealedEnvelope,
          expectedContext: sealedType1to1,
          receivedAtMs: _serverReceivedAtMs(socketEvent),
        ),
      );
    } on StateError {
      // Design §6.2: no sender is known — nothing in anyone's name. It is not
      // retried: the envelope, this device's keys and the 8-day window decide,
      // and a retry seconds later changes none of them.
      throw const SealedUnopenedException();
    }

    // Design §15.3: the opened journal's key — SHA-256 of the envelope's
    // ephemeral key (the consumed record's key too).
    final ekHash = Uint8List.fromList(crypto_hash.sha256.convert(unsealed.ekSeal).bytes);

    final senderId = unsealed.senderSnowchatId;
    final senderDeviceId = unsealed.senderDeviceId;

    debugPrint('[E2EE:Sealed] Unsealed: context=${unsealed.messageContext}');

    // B-2: the certificate's deviceId is cached by decrypt() only after the
    // DR decrypt (and binding verification) succeeded.

    try {
      // Step 4: Recover the Signal message type from the unsealed DR ciphertext
      // itself — NEVER from socketEvent. Sealed Sender hides the inner message
      // type from the wire (the server relays no messageType and stores 0 for
      // sealed rows), so the old `socketEvent['messageType'] ?? 1` always
      // resolved to 1/0 and a prekey first-contact message was misrouted as a
      // normal message: the X3DH `if (messageType == 2)` branch never ran, the
      // responder session was never built, and the message dead-lettered (lost).
      // resolveSealedMessageType() reads prekey-ness from the ciphertext's own
      // self-describing header and also runs Sealed Sender Step 9 (binds the
      // X3DH identity to the certificate identity, rejecting a mismatch). Kept
      // INSIDE the try so a Step-9 rejection (or a malformed prekey header) is
      // logged + rethrown on the same handled path as any decrypt failure; a
      // non-JSON ciphertext instead degrades to messageType 1 inside the helper.
      final messageType = MainIsolateProbe.phaseSync(
        'sealed.messageType',
        () => _sessionManager.signal.resolveSealedMessageType(
          unsealed.drCiphertext,
          unsealed.senderIdentityKey,
        ),
      );

      // Step 5: Decrypt with Double Ratchet. The plaintext is kept with the
      // ratchet state until the queue has stored the result (design §15.3):
      // when the ratchet already moved past this envelope (a crash before the
      // row was stored, a retry after a later step failed) the kept plaintext
      // is used — only a copy with nothing kept is a real duplicate.
      Uint8List plaintextBytes;
      try {
        plaintextBytes = await MainIsolateProbe.phase(
          messageType == 2 ? 'sealed.decrypt.prekey' : 'sealed.decrypt',
          () => _sessionManager.decrypt(
            senderId,
            senderDeviceId,
            unsealed.drCiphertext,
            messageType,
            certifiedIdentityKey: unsealed.senderIdentityKey,
            envelopeDeviceId: senderDeviceId,
            keepOpenedAs: ekHash,
          ),
        );
      } on DuplicateMessageException {
        final kept = _sessionManager.openedFor(ekHash);
        if (kept == null) rethrow;
        plaintextBytes = kept;
      } on DuplicatePreKeyMessageException catch (e) {
        final kept = e.alreadySeen ? _sessionManager.openedFor(ekHash) : null;
        if (kept == null) rethrow;
        plaintextBytes = kept;
      }
      // The consumed record of a 1:1 envelope is the queue's (Sealed Sender v3
      // design §7.1 — written once the outcome is final, before the ACK).

      // X1: the certificate-authenticated sender is an account this user
      // blocked — refused before anything of it is acted on (a read
      // receipt, an unsend, a group invite, a contact notice, a message).
      // F-11 (R-06): its kept plaintext goes at once — a refused message leaves
      // no text behind.
      if (await _isBlocked(senderId)) {
        _sessionManager.forgetOpened(ekHash);
        throw const BlockedSenderException();
      }

      // A prekey message: the peer started a new session (first contact, a
      // reinstall, a reset) and may have lost what it knew of this account.
      if (messageType == 2) {
        try {
          final noteSession = onNewInboundSession;
          if (noteSession != null) {
            await MainIsolateProbe.phase('sealed.newInboundSession', () => noteSession(senderId));
          }
        } catch (e) {
          debugPrint('[E2EE:Sealed] new session not noted: ${e.runtimeType}');
        }
      }

      // Step 6: Parse the decrypted JSON payload. One that is not a JSON
      // object is refused in the sender's name (F-11, R-06): final, not a
      // decrypt failure — no retry, placeholder or reset.
      final Map<String, dynamic> payload;
      try {
        final decoded = jsonDecode(utf8.decode(plaintextBytes));
        if (decoded is! Map<String, dynamic>) throw const FormatException('not a JSON object');
        payload = decoded;
      } catch (_) {
        throw _refusePayload(senderId, ekHash);
      }

      // Stage 4 (§6.4): the sender's organisation proof, whatever the payload
      // is — checked for the sender's confirmed key, kept when it verifies.
      final orgProof = payload['orgProof'];
      if (orgProof is String && onPeerOrgProof != null) {
        try {
          await MainIsolateProbe.phase('sealed.orgProof', () => onPeerOrgProof!(senderId, orgProof));
        } catch (e) {
          debugPrint('[E2EE:Sealed] organisation proof not kept: ${e.runtimeType}');
        }
      }
      if (refuseUnconfirmed != null && await refuseUnconfirmed!(senderId)) {
        _sessionManager.forgetOpened(ekHash);
        throw const BlockedSenderException();
      }

      // The room is the certificate-authenticated sender's — never a
      // conversation id the envelope names.
      final resolvedConversationId = senderId;

      try {
        return _messageFromPayload(
          payload,
          messageId: messageId,
          senderId: senderId,
          resolvedConversationId: resolvedConversationId,
          timestamp: timestamp,
        );
      } catch (_) {
        // F-11 (R-06): a field of the wrong type — the payload is the sender's, the session is fine.
        throw _refusePayload(senderId, ekHash);
      }
    } on IdentityBindingInvalidException {
      // B-2 hard failure — must reach the queue unwrapped so it is ACKed as a
      // terminal rejection (no retry request, no session reset).
      rethrow;
    } on BlockedSenderException {
      // X1 — terminal as well: unwrapped, acknowledged, never answered.
      rethrow;
    } on SealedPayloadRefusedException {
      // F-11 (R-06) — terminal: recorded and acknowledged by the queue.
      rethrow;
    } catch (e, st) {
      // A1 (R-06): a Double Ratchet or prekey message that does not parse says
      // nothing about its sender — refused, nothing in anyone's name.
      if (e is MalformedMessageException) throw const SealedMalformedException();
      // Sealed Sender v3 design §7.2: a copy of a message already opened —
      // dropped silently by the queue, no failure of anyone's. It carries the
      // certified sender (F-08): a session established with that identity key
      // recognised it, so the queue records it before the ACK.
      if (e is DuplicateMessageException ||
          (e is DuplicatePreKeyMessageException && e.alreadySeen)) {
        throw SealedDuplicateException(senderId);
      }
      // X1 (Sealed Sender v3 design §6.3): a failure of an account this user
      // blocked leaves no trace either — no placeholder, retry or reset.
      if (await _isBlocked(senderId)) throw const BlockedSenderException();
      debugPrint('[EncryptedMessageHandler:Sealed] Decryption failed for '
          'message $messageId: $e\n$st');
      // Sealed Sender v3 design §6.2: the failure carries the sender only when
      // it may be attributed to it (this device's bound record of the account
      // has the certificate's identity key). Otherwise the queue retries as
      // usual and, at the end, drops it without a placeholder or a reset.
      final attributed = await _sessionManager.attributeFailure(senderId, unsealed.senderIdentityKey);
      throw SealedDecryptException(attributed ? senderId : null, senderDeviceId, e);
    }
  }

  /// F-11 (R-06): a decrypted payload that cannot be read — forgotten from the opened journal at once (the refused
  /// plaintext is not kept), refused in its sender's name: the outcome is final, so the queue records it and
  /// acknowledges it, with no retry, placeholder or session reset (the session is fine; the payload is not).
  SealedPayloadRefusedException _refusePayload(String senderId, Uint8List ekHash) {
    _sessionManager.forgetOpened(ekHash);
    return SealedPayloadRefusedException(senderId);
  }

  /// The message, control or notice a decrypted 1:1 [payload] of [senderId] stands for (contract §12.4). Pure: it
  /// reads the payload only, so whatever it throws (a field of the wrong type) is the payload's — the caller refuses
  /// it ([_refusePayload]).
  Message _messageFromPayload(
    Map<String, dynamic> payload, {
    required String messageId,
    required String senderId,
    required String resolvedConversationId,
    required DateTime timestamp,
  }) {
    // Sealed read receipt (2026-07-15): silent E2EE control — the peer
    // read our messages. Surfaced via metadata so MessageQueue's control
    // branch can flip outgoingStatus='read' and ACK. Detected BEFORE the
    // generic Message build so it can never render as a phantom bubble.
    if (payload['type'] == 'read_receipt') {
      final rawIds = payload['readIds'];
      final readIds = rawIds is List
          ? rawIds.whereType<String>().take(maxReceiptIds).toList()
          : <String>[];
      return Message(
        id: messageId,
        conversationId: resolvedConversationId,
        senderSnowchatId: senderId,
        plaintext: '',
        timestamp: timestamp,
        type: MessageType.system,
        status: MessageStatus.delivered,
        metadata: {
          '_isReadReceipt': true,
          'readIds': readIds,
        },
      );
    }

    // Sealed delivery receipt (A-15): the peer stored our messages. Silent
    // like the read receipt; surfaced via metadata so MessageQueue's control
    // branch flips outgoingStatus 'sent' → 'delivered' and ACKs.
    if (payload['type'] == 'delivery_receipt') {
      final rawIds = payload['deliveredIds'];
      final deliveredIds = rawIds is List
          ? rawIds.whereType<String>().take(maxReceiptIds).toList()
          : <String>[];
      return Message(
        id: messageId,
        conversationId: resolvedConversationId,
        senderSnowchatId: senderId,
        plaintext: '',
        timestamp: timestamp,
        type: MessageType.system,
        status: MessageStatus.delivered,
        metadata: {
          '_isDeliveryReceipt': true,
          'deliveredIds': deliveredIds,
        },
      );
    }

    // Sealed unsend (2026-07-15): the sender is deleting-for-everyone. Silent
    // E2EE control — surfaced via metadata so MessageQueue's control branch
    // physically removes the referenced rows. Detected BEFORE the generic
    // Message build so it can never render as a phantom bubble.
    if (payload['type'] == 'delete') {
      final rawIds = payload['deleteIds'];
      final deleteIds =
          rawIds is List ? rawIds.whereType<String>().toList() : <String>[];
      return Message(
        id: messageId,
        conversationId: resolvedConversationId,
        senderSnowchatId: senderId,
        plaintext: '',
        timestamp: timestamp,
        type: MessageType.system,
        status: MessageStatus.delivered,
        metadata: {
          '_isUnsend': true,
          'deleteIds': deleteIds,
        },
      );
    }

    // Sealed session reset (2026-11-22): the peer re-established the
    // session; decrypting this prekey message built it here. Surfaced via
    // metadata so MessageQueue consumes it silently — never a bubble.
    if (payload['type'] == 'session_reset') {
      return Message(
        id: messageId,
        conversationId: resolvedConversationId,
        senderSnowchatId: senderId,
        plaintext: '',
        timestamp: timestamp,
        type: MessageType.system,
        status: MessageStatus.delivered,
        metadata: const {'_isSessionReset': true},
      );
    }

    // Sealed delete-chat (2026-09-04): the peer deleted the whole 1:1 room.
    // Silent E2EE control — surfaced via metadata so MessageQueue's control
    // branch wipes the room + Signal session. Detected BEFORE the generic
    // Message build so it can never render as a phantom bubble.
    if (payload['type'] == 'delete_chat') {
      return Message(
        id: messageId,
        conversationId: resolvedConversationId,
        senderSnowchatId: senderId,
        plaintext: '',
        timestamp: timestamp,
        type: MessageType.system,
        status: MessageStatus.delivered,
        metadata: const {'_isDeleteChat': true},
      );
    }

    // Group protocol v2 invite: not a chat message. Surfaced via metadata
    // so MessageQueue hands it to the v2 group actions and consumes it —
    // detected BEFORE the generic Message build so it can never render as
    // a bubble or create a 1:1 room.
    if (payload['type'] == gv2InviteInnerType) {
      final invite = payload['invite'];
      return Message(
        id: messageId,
        conversationId: resolvedConversationId,
        senderSnowchatId: senderId,
        plaintext: '',
        timestamp: timestamp,
        type: MessageType.system,
        status: MessageStatus.delivered,
        metadata: {
          '_isGroupInviteV2': true,
          'invite': ?(invite is String ? invite : null),
        },
      );
    }

    // A community join request (design 2026-12-08 §3.5, appendix A.9):
    // never a chat message — MessageQueue keeps it for the group actions,
    // which check it. The requester is the authenticated sender; the name
    // certificate rides along.
    if (payload['type'] == gv2JoinRequestInnerType) {
      final link = payload['link'];
      final cert = payload['nameCert'];
      return Message(
        id: messageId,
        conversationId: resolvedConversationId,
        senderSnowchatId: senderId,
        plaintext: '',
        timestamp: timestamp,
        type: MessageType.system,
        status: MessageStatus.delivered,
        metadata: {
          '_isRosterJoinRequest': true,
          'link': ?(link is String && payload['v'] == gv2JoinRequestVersion ? link : null),
        },
        peerNameCert: cert is String ? cert : null,
      );
    }

    // Contact notices (design 2026-11-22 §5.2): the peer added this user
    // (a request, or the acceptance of this user's request) or removed
    // them. Never a chat message: surfaced via metadata so MessageQueue
    // hands it to the contact store and consumes it — no room, no bubble,
    // no unread. The name certificate rides along (§12.4).
    final innerType = payload['type'];
    if (innerType == contactAddedType || innerType == contactRemovedType) {
      final cert = payload['nameCert'];
      return Message(
        id: messageId,
        conversationId: resolvedConversationId,
        senderSnowchatId: senderId,
        plaintext: '',
        timestamp: timestamp,
        type: MessageType.system,
        status: MessageStatus.delivered,
        metadata: {
          '_isContactNotice': true,
          'notice': innerType,
          'answer': contactNoticeIsAnswer(payload),
        },
        peerNameCert: cert is String ? cert : null,
      );
    }

    // A message. An inner `type` this build does not know (a later build's
    // structured payload) is consumed and never shown — no room, no
    // bubble, no notification (§12.4).
    final msgType =
        innerType == null ? MessageType.text : _parseMessageType(innerType);
    if (msgType == null) {
      return Message(
        id: messageId,
        conversationId: resolvedConversationId,
        senderSnowchatId: senderId,
        plaintext: '',
        timestamp: timestamp,
        type: MessageType.system,
        status: MessageStatus.delivered,
        metadata: const {'_isUnknownType': true},
      );
    }
    final text = payload['text'] as String? ?? '';
    // SC-39 §2.1-3: the link preview the sender built, kept only when it
    // passes the receiver's rules (a text message, an https url written in
    // the body, the field limits, a JPEG of at most 16 KiB) — otherwise only
    // the preview goes. Stored in the metadata without `pad`; a key of that
    // name in the peer's own metadata never survives.
    final msgMetadata = withLinkPreview(
      _peerMetadata(payload['metadata']),
      msgType == MessageType.text ? LinkPreview.accept(payload[linkPreviewWireKey], text) : null,
    );
    final ttlSeconds = payload['ttl'] as int?;
    final replyToId = payload['replyToId'] as String?;
    final replyToPreview = payload['replyToPreview'] as String?;
    final replyToSenderId = payload['replyToSenderId'] as String?;
    final peerClientId = payload['cid'] as String?;
    final cert = payload['nameCert'];

    return Message(
      id: messageId,
      conversationId: resolvedConversationId,
      senderSnowchatId: senderId,
      plaintext: text,
      timestamp: timestamp,
      type: msgType,
      status: MessageStatus.delivered,
      metadata: msgMetadata,
      expiresAt: ttlSeconds != null
          ? timestamp.add(Duration(seconds: ttlSeconds))
          : null,
      ttlSeconds: ttlSeconds,
      replyToId: replyToId,
      replyToPreview: replyToPreview,
      replyToSenderId: replyToSenderId,
      peerClientId: peerClientId,
      peerNameCert: cert is String ? cert : null,
    );
  }

  /// F-08 (R-06): the certified sender of a 1:1 row's sealed envelope — unsealed only, no decrypt and no state
  /// change — or null when it does not unseal (or there is no envelope, no service or no identity yet). The queue
  /// checks a redelivered row's envelope against the sender of the row it stored before it records it consumed.
  String? sealedSenderOf(Map<String, dynamic> event) {
    final service = _sealedSenderService;
    final receiver = _sessionManager.signal.sealingIdentity;
    if (service == null || receiver == null) return null;
    try {
      final envelope = sealedEnvelopeOf(event);
      if (envelope == null) return null;
      return service
          .unseal(
            receiver: receiver,
            sealedEnvelope: envelope,
            expectedContext: sealedType1to1,
            receivedAtMs: _serverReceivedAtMs(event),
          )
          .senderSnowchatId;
    } catch (_) {
      return null;
    }
  }

  // ---------------------------------------------------------------------------
  // File Download & Decryption
  // ---------------------------------------------------------------------------

  /// Download and decrypt a file attachment from a received message.
  ///
  /// [metadata] should contain: fileId, fileKey (base64), contentHash.
  Future<Uint8List> downloadAndDecryptFile(
    Map<String, dynamic> metadata,
  ) async {
    if (_fileService == null) {
      throw StateError('FileService not configured');
    }

    final fileId = metadata['fileId'] as String;
    final fileKeyB64 = metadata['fileKey'] as String;
    final contentHash = metadata['contentHash'] as String?;

    final fileKey = Uint8List.fromList(base64Decode(fileKeyB64));

    // Download encrypted blob
    final encryptedData = await _fileService.downloadEncryptedFile(fileId);

    // Decrypt with fileKey (verifies contentHash if provided)
    return FileEncryptor.decryptFile(
      encryptedData,
      fileKey,
      expectedHash: contentHash,
    );
  }

  // ---------------------------------------------------------------------------
  // Convenience: Decrypt file from Message
  // ---------------------------------------------------------------------------

  /// Extract fileId/fileKey from a message's metadata, download, and decrypt.
  ///
  /// This is a convenience wrapper around [downloadAndDecryptFile] that
  /// takes a [Message] directly. Useful for UI components that need to
  /// display decrypted file content (e.g., image previews).
  ///
  /// Throws if the message has no metadata or is missing required fields.
  Future<Uint8List> getDecryptedFileBytes(Message message) async {
    final metadata = message.metadata;
    if (metadata == null) {
      throw ArgumentError('Message has no metadata');
    }
    if (metadata['fileId'] == null || metadata['fileKey'] == null) {
      throw ArgumentError('Message metadata missing fileId or fileKey');
    }
    return downloadAndDecryptFile(metadata);
  }

  // ---------------------------------------------------------------------------
  // Private helpers
  // ---------------------------------------------------------------------------

  /// [clientMessageId] travels as `cid`: this device's own id for the
  /// message. The 1:1 outbox sends a message again when the server's ack did
  /// not come back; the receiver stores it once per (sender, cid). Inside the
  /// E2EE payload only — the server never sees it. [nameCert] (base64) is
  /// this account's name certificate, at the top level (§12.4).
  /// [linkPreview] goes at the top level as its fixed-size wire object
  /// (SC-39 §2.1-2): every preview adds the same number of bytes.
  static Map<String, dynamic> _buildPayload({
    required String clientMessageId,
    required String text,
    required MessageType type,
    String? attachmentFileKey,
    Map<String, dynamic>? metadata,
    int? ttlSeconds,
    String? replyToId,
    String? replyToPreview,
    String? replyToSenderId,
    String? nameCert,
    String? orgProof,
    LinkPreview? linkPreview,
  }) {
    return {
      'cid': clientMessageId,
      'text': text,
      'type': type.name,
      'timestamp': DateTime.now().toIso8601String(),
      if (attachmentFileKey != null) 'fileKey': attachmentFileKey,
      if (metadata != null) 'metadata': metadata,
      if (ttlSeconds != null) 'ttl': ttlSeconds,
      if (replyToId != null) 'replyToId': replyToId,
      if (replyToPreview != null) 'replyToPreview': replyToPreview,
      if (replyToSenderId != null) 'replyToSenderId': replyToSenderId,
      if (nameCert != null) 'nameCert': nameCert,
      if (orgProof != null) 'orgProof': orgProof,
      if (linkPreview != null) linkPreviewWireKey: linkPreview.toWire(),
    };
  }

  /// The message type an inner `type` names, or null for one this build
  /// does not know (consumed, never shown). `system` is never a peer's: it
  /// is this device's own kind (its controls, its notices) — a peer naming it
  /// gets nothing shown.
  static MessageType? _parseMessageType(Object? type) {
    switch (type) {
      case 'text':
        return MessageType.text;
      case 'file':
        return MessageType.file;
      case 'voice':
        return MessageType.voice;
      default:
        return null;
    }
  }

  /// A message's metadata as the peer sent it, without the keys that start
  /// with `_` — this device's own flags (`_isReadReceipt`, `_isUnsend`, …)
  /// that only the decrypt sets. A peer that put one there would otherwise
  /// make an ordinary message act as a control. Null when it is not a map.
  static Map<String, dynamic>? _peerMetadata(Object? raw) {
    if (raw is! Map) return null;
    return {
      for (final e in raw.entries)
        if (e.key is String && !(e.key as String).startsWith('_'))
          e.key as String: e.value,
    };
  }
}
