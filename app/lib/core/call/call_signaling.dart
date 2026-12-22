/// @file        call_signaling.dart
/// @description VoIP signaling Sealed Sender envelope E2EE (Phase 8.2 §24.2)
///              Server has no knowledge of envelope content nor sender ID.
///              Reuses messaging's sendSealedMessage pattern for signaling.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-04-17
/// @lastUpdated 2026-12-22 (design 2026-12-22-audit-fixes-design §3.5, §5.3: a failure of this device neither recovers nor records — the signal is tried again within the 5 minutes an invite is good for (one from the 1:1 queue is left to the queue); a signal names its recipient (`to`) and is dropped by anyone else). Earlier 2026-12-19 (device test P4, review round 7 (dynamic R7-2): every send is bound to the account it was
///              started for (actingAccount — the session's account when it is the provider container's); after the
///              connection wait and right before the ratchet moves, that account must still be the one the reader
///              gives, else the send ends gone with nothing sealed (a signal of a disposed signaling still goes when
///              the same account signed in again — only another account, or none, stops it). Review round 6 (static R6-2): every signal is handed on through one
///              delivery (_deliver) that does nothing once this signaling is disposed — the organisation-refused
///              invite added to the closed stream before, and its StateError was taken for a decrypt failure; a
///              disposed signaling recovers nothing (no session archive or reset, no retry receipt). Review round 5: injectEnvelope(onRead:) hands the decrypted event to the
///              reader that asked for it before the dispatch — a window's take keeps the invite's caller and call id
///              even when this signaling was disposed meanwhile (a sign-in state flip rebuilds it); a disposed
///              signaling dispatches nothing and no longer reports the closed stream as a dispatch error, which
///              reset the sender's session). Earlier 2026-12-15 (a call signal waits for the connection before it is sealed — the ratchet does not move
///              for a signal that never leaves; signals to one recipient go one at a time in order; a send whose
///              call is gone (cancel) stops and answers SendResult.gone(); call_answer / rtc_offer / rtc_answer sent
///              with no ack (ACK_TIMEOUT — the socket is dropped and made again first) or dropped after sealing go
///              once more as the same envelope. A PushKit wake found the socket dead and a call answered within the
///              5 s reconnect delay lost its call_answer and rtc_answer — design
///              Documentation/TO-DO/2026-12-15-call-signal-offline-send-design.md §5). Earlier 2026-12-11 (QA-13: a signal names the callee identity key it was sealed to; when the server answers
///              RECIPIENT_KEY_CHANGED — the callee restored its account on a new device and could never open it —
///              the callee's identity is looked up again (ensureFreshSession) and the signal sent once more, sealed
///              to the new key. The refused one was not relayed, so an invite does not ring twice). Earlier same day (R-03, F-27: parseEnvelope — the decline and ring-timeout path — applies the organisation's
///              block policy after taking the invite's proof (a refused caller is answered nothing); a refused
///              call_invite is reported as a local CallSignalingEvent.orgRefused so the app closes its system window).
///              Earlier 2026-12-10 (R-06 A1: a signal that does not parse — a MalformedMessageException from the Signal
///              layer, or a decrypted payload that is not a JSON object or has a field of the wrong type — is dropped
///              with no recovery: no session reset, no retry receipt). Earlier 2026-12-10 (§15: a queued signal's certificate is checked at the server's receive time; an
///              unattributed failure is not recorded). Earlier 2026-12-09 (Sealed Sender v3: the sealing identity and a certificate for it before encrypt, the call
///              context 0x03 on seal and unseal, a consumed-envelope check in memory, duplicates dropped, a recovery only
///              for a failure attributable to the sender — design §5, §6.2, §7). Earlier 2026-12-09 (a call_invite's organisation proof goes to onPeerOrgProof before the invite is
///              dispatched — §6.4; the sealed envelope is marked consumed only after the DR decrypt). Earlier 2026-12-09 (the sealed envelope is marked consumed only after the DR decrypt (SealedSenderService.markConsumed)). Earlier 2026-12-06 (CallSignalingEvent.queuedAt — the server's time a signal that waited in
///              the 1:1 queue was taken in (injectEnvelope(queuedAt:)); the missed-call row shows it
///              instead of the time the app got round to the signal — §3.5-1 of the 1130 fixes design).
///              Earlier 2026-12-01 (SC-43 §2.5: a decrypt failure recovers only towards a known peer —
///              SignalSessionManager.recoverAfterFailedDecrypt(knownPeer: the bound peer of the call in
///              progress, CallService.isCallPeer via knownCallPeer); the retry receipt goes only when a
///              reset ran; no force (the cooldown and the device-wide 6/min budget apply). SC-08: the
///              release-surviving diagLog channel is gone, no id in a log line; Korean comments
///              translated). Earlier 2026-12-01 (SC-08: no raw snowId in the missing-identity exception; SC-38 §1.3-5: a duplicate prekey message is dropped — no reset, no retry receipt). Earlier 2026-11-29 (W-14: the server's ack says nothing about the callee — SendResult is
///              accepted or error; an old server's relayed / offline both read as accepted). Earlier
///              2026-11-29 (A-14: both decrypt paths hand the certificate's identity key to decrypt() —
///              only a session with that identity opens the signal). Earlier 2026-11-23 (no account, conversation or community id in a log line — logRef). Earlier 2026-11-22 (no account or conversation id in a log line — logRef). Earlier 2026-11-21 (X1: the call signals of an account this user blocked are decrypted and go no further — not dispatched, not parsed for accept / decline, no recovery sent back; isBlocked). Earlier 2026-11-21 (no IdentityKeyChangedException (the legacy identity policy is gone)). Earlier 2026-11-10 (B-2 Identity Binding v1: decrypt() receives the sealed-certificate deviceId for binding.deviceId matching and caches it only after a verified decrypt; a hard identity rejection (IdentityBindingInvalidException) or a pending re-verification (IdentityKeyChangedException) skips the archive-reset + retry_receipt recovery — re-handshaking cannot fix an identity failure and would loop). Earlier 2026-08-03 (F3: dispatch now derives the DR messageType from the unsealed ciphertext via resolveSealedMessageType() instead of the cleartext data['messageType'] (which Sealed Sender never carries → always 1 → a prekey first-contact invite was misrouted as normal → _receiveSession never ran → first call to a brand-new contact rang forever). Also enforces Sealed Sender Step 9 identity cross-check on prekey invites). Earlier 2026-05-06 (Fix D + Fix E enabler — emit signalType='end' for call_end so server can selectively enqueue durable MessageQueue rows + fire sendVoipCancel FCM. Also emits envelope callId metadata for call_end (was invite-only) so server can thread the same Telecom Connection id into the cancel-wake FCM. Same plaintext class as recipientSnowchatId per §2.6.2). Earlier 2026-05-05 (Fix B: hoist envelopeBase64 + senderId out of try so catch never re-unseals — sealed envelope is one-shot and the previous catch died with "Sealed message rejected" before either archive_reset or retry_receipt could fire)
///
/// @functions
///  - CallSignaling.sendSealedSignaling(): wrap signaling event in Sealed envelope and send (waits for the
///    connection, one line per recipient, same-envelope resend)
///  - CallSignaling._seal() / _transmit(): the envelope, then the socket and its ack
///  - CallSignaling.onSignalingEvent: stream of unsealed inner events
///  - CallSignaling._dispatch(): decrypt incoming envelope + dispatch by type
///  - CallSignaling.injectEnvelope(): Phase I FCM Voice Push path — feed pending
///    envelope into same decrypt / dispatch logic as the socket path; onRead gets the event read (review round 5)
///  - CallSignaling._deliver(): hand a read signal on — nothing once disposed (review round 6)
///  - _SendBudget.accountGone: review 7 — the account a send was started for is not the one acting now

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' show sha256;
import 'package:flutter/foundation.dart';

import '../crypto/identity_binding_exception.dart';
import '../crypto/sealed_sender.dart';
import '../crypto/sender_certificate_manager.dart';
import '../crypto/double_ratchet.dart' show DuplicateMessageException;
import '../crypto/signal_protocol_service.dart' show DuplicatePreKeyMessageException, MalformedMessageException;
import '../crypto/signal_session_manager.dart';
import '../crypto/signal_state_store.dart' show SignalNotReady;
import '../errors/device_failure.dart';
import '../network/socket_manager.dart';
import '../diagnostics/log_ref.dart';

/// Signaling event type (inside the envelope — server cannot see).
class CallSignalingEvent {
  const CallSignalingEvent({
    required this.type,
    required this.senderSnowchatId,
    required this.data,
    required this.timestamp,
    this.queuedAt,
    this.orgRefused = false,
  });

  /// `call_invite` | `call_answer` | `call_end` | `rtc_offer` | `rtc_answer`
  /// | `retry_receipt`
  final String type;

  /// Sender ID confirmed after envelope decryption (inside the Sealed Sender certificate).
  final String senderSnowchatId;

  /// Per-event payload. Example: `{callId, sdp, fingerprint, fingerprintSignature}`.
  final Map<String, dynamic> data;

  /// Sender-side timestamp (ISO 8601). The sender's clock — never trusted
  /// for anything shown.
  final String timestamp;

  /// When the server took the signal in, for a signal that waited in the
  /// 1:1 queue (the queue row's serverTimestamp); null for a live one.
  final DateTime? queuedAt;

  /// R-03 (F-27): a `call_invite` this device refused under the organisation's block policy (its caller is not
  /// confirmed). Made here only, never read from the payload: CallService closes the system windows of its call
  /// id, silently — nothing rings on, nothing is answered.
  final bool orgRefused;
}

/// VoIP signaling Sealed Sender wrapper.
///
/// Design:
/// - All signaling events ride on a single socket event `sealed_call_signaling`
/// - Event type (invite/offer/answer/ICE/end) is inside the envelope
/// - Server only relays the envelope fully opaquely (§24.2)
/// - Receiver unseals and dispatches by type via `onSignalingEvent`
class CallSignaling {
  CallSignaling({
    required SignalSessionManager sessionManager,
    required SealedSenderService sealedSenderService,
    required SenderCertificateManager senderCertificateManager,
    required SocketManager socketManager,
    String? Function()? mySnowchatIdResolver,
    required Future<bool> Function(String snowId) isBlocked,
    this.onPeerOrgProof,
    this.refuseUnconfirmed,
    String? Function()? actingAccount,
  })  : _actingAccount = actingAccount,
        _sessionManager = sessionManager,
        _sealedSenderService = sealedSenderService,
        _senderCertificateManager = senderCertificateManager,
        _socketManager = socketManager,
        _mySnowchatIdResolver = mySnowchatIdResolver,
        _isBlocked = isBlocked {
    _subscription = _socketManager.onSealedCallSignaling.listen(_onIncoming);
  }

  final SignalSessionManager _sessionManager;

  /// Device test P4, review round 7 (dynamic R7-2): the account a signal may
  /// be sent for now — the session's account when it is the provider
  /// container's, else null (providers.dart, actingCallAccount). Each send is
  /// bound to the account read when it starts; it goes only while the reader
  /// still gives that account — after its connection wait and right before
  /// the ratchet moves (a signal of an account that is not signed in any more
  /// never goes out on a socket another login connected). Null: not checked
  /// (tests that model no account).
  final String? Function()? _actingAccount;

  /// Stage 4 (design 2026-12-08 §6.4): the organisation proof a call_invite
  /// carries, handed over (with its authenticated sender) before the invite is
  /// dispatched — OrgProofService.receive. Its failure does not stop the call.
  final Future<void> Function(String peer, String proofB64)? onPeerOrgProof;

  /// Stage 4 (§6.4): ORG_UNPROVEN_POLICY block — a caller the organisation
  /// has not confirmed rings nowhere; its signals go no further (like X1).
  final Future<bool> Function(String peer)? refuseUnconfirmed;

  /// X1: whether an account is blocked (BlockList.isBlocked). Its call
  /// signals are decrypted — the 1:1 session stays in step — and go no
  /// further: nothing rings, nothing is answered or recovered towards it.
  final Future<bool> Function(String snowId) _isBlocked;
  final SealedSenderService _sealedSenderService;
  final SenderCertificateManager _senderCertificateManager;
  final SocketManager _socketManager;

  /// 2026-05-04 fix: for the own-sender envelope block guard — the client-side
  /// defense for the user report "after a failed call, a callback to the
  /// caller". When an envelope this device sealed reaches it again by any leak
  /// path (a server routing bug, a PushKit redelivery, an exposed
  /// /calls/pending nonce, ...), every step of unseal / decrypt / emit is
  /// aborted. Wired as a closure over currentSnowIdProvider in providers.dart.
  final String? Function()? _mySnowchatIdResolver;

  // sync: true — listener (_dispatchRemoteEvent) for `call_invite` runs
  // handleIncomingInvite synchronously, which sets CallService._status=incoming
  // before add() returns. Without sync broadcast, acceptPendingVoipCall's
  // post-inject `_callService.status != incoming` check races and fires its
  // own endCall(nonce), tearing down the call user just answered.
  // Field-confirmed via iPhone Console v196 (acceptCall ENTER never logged).
  final _eventController = StreamController<CallSignalingEvent>.broadcast(sync: true);

  late final StreamSubscription<Map<String, dynamic>> _subscription;

  // Phase 8.2 §25 — Dual-delivery dedup (PushKit + socket).
  // For iOS recipients the server fires both a PushKit envelope (fetched via
  // /calls/pending/:nonce → injectEnvelope) and a sealed_call_signaling socket
  // relay carrying the same base64 envelope. Without this guard the same
  // envelope decrypts twice, fires handleIncomingInvite twice, and the second
  // call hits `_status != idle` → server gets a spurious `busy` decline that
  // tears down the in-flight call. Cleared on _cleanup() at call end.
  final Set<String> _processedEnvelopes = <String>{};
  static const int _processedEnvelopesCap = 64;

  /// 2026-05-04 — the Signal Retry Receipt pattern. A cache of the plaintext
  /// inputs of the sealed envelopes the sender sent (60 s TTL, 32 cap). When
  /// the recipient fails to decrypt and sends a retry_receipt envelope (with
  /// the envelope hash), the sender looks the cache up → bootstraps a fresh
  /// session with archive_reset → re-encrypts the same plaintext and resends.
  /// The first attempt itself self-heals.
  ///
  /// Cache key = SHA-256 hex of envelope_base64. The recipient sends its
  /// retry_receipt with the same hash, so they match.
  ///
  /// 60 s TTL — call signaling has a short lifecycle. The cache is lost on an
  /// app restart (in-memory only) — a retry_receipt right after a restart
  /// cannot be recovered, but the call itself is stale by then, so no big
  /// problem.
  final Map<String, _SentEnvelopeEntry> _sentCache = {};
  static const int _sentCacheCap = 32;
  static const Duration _sentCacheTtl = Duration(seconds: 60);

  /// SC-43 §2.5-1: whether [snowId] is the bound peer of the call in progress
  /// (outgoing / connecting / active) — CallService.isCallPeer, set by the
  /// provider. Such a peer counts as known for the automatic recovery even
  /// when this user never vouched for it. Null: no call peer is known.
  bool Function(String snowId)? knownCallPeer;

  /// Inner event stream after unseal + Double Ratchet decryption.
  Stream<CallSignalingEvent> get onSignalingEvent => _eventController.stream;

  /// 2026-05-04 — sessionManager exposed (for CallService's pre-warm decision).
  SignalSessionManager get sessionManager => _sessionManager;

  /// Send a signaling event wrapped in a Sealed Sender envelope.
  ///
  /// Sender-side flow (§24.2.2):
  /// 0. Wait for a connection (2026-12-15) — before the ratchet moves, so a
  ///    wait that runs out leaves nothing sealed behind
  /// 1. ensureSession(recipientSnowchatId) — guarantee X3DH session
  /// 2. Serialize inner payload JSON `{type, data, timestamp}`
  /// 3. Double Ratchet encrypt → drCiphertext
  /// 4. Obtain SenderCertificate (cache or reissue)
  /// 5. Look up recipient IK, then Sealed Sender seal
  /// 6. Send `sealed_call_signaling` over the socket (recipient ID + envelope base64 only)
  ///
  /// Signals to one recipient go one at a time, in the order asked
  /// ([_sendChains]): a call_answer and the rtc_answer after it keep their
  /// order through a wait, and two sends never set up the same session at once.
  ///
  /// [cancel]: completes when the call this signal belongs to is gone — the
  ///   send stops where it is and answers [SendResult.gone] (nothing sent, or
  ///   a sealed envelope not sent: the receiver's ratchet keeps the skipped key).
  /// [waitUntil]: the wait for a connection ends here (the call's signal
  ///   window), and in any case after [connectWait].
  ///
  /// A signal sent with no answer (ACK_TIMEOUT), or whose socket dropped
  /// after it was sealed (NOT_CONNECTED), is sent once more — the same
  /// envelope, after a new connection — for the signals in [resendableSignals].
  /// The receiver drops a copy (the envelope string, its consumed ephemeral
  /// key, the ratchet's duplicate check). An ACK_TIMEOUT first drops the
  /// socket: it looked connected, but nothing came back.
  ///
  /// Throws when the signal cannot be sealed (no session, no key).
  Future<SendResult> sendSealedSignaling({
    required String recipientSnowchatId,
    required String eventType,
    required Map<String, dynamic> innerPayload,
    Future<void>? cancel,
    Future<void>? waitUntil,
    Duration connectWait = defaultConnectWait,
  }) {
    final budget = _SendBudget(
      connectWait: connectWait,
      cancel: cancel,
      waitUntil: waitUntil,
      actingAccount: _actingAccount,
    );
    final previous = _sendChains[recipientSnowchatId] ?? Future<void>.value();
    final result = previous.then((_) => _sendInTurn(
          recipientSnowchatId: recipientSnowchatId,
          eventType: eventType,
          innerPayload: innerPayload,
          budget: budget,
        ));
    final tail = result.then<void>((_) {}, onError: (Object _) {});
    _sendChains[recipientSnowchatId] = tail;
    unawaited(tail.whenComplete(() {
      if (identical(_sendChains[recipientSnowchatId], tail)) {
        _sendChains.remove(recipientSnowchatId);
      }
    }));
    return result;
  }

  /// How long a signal waits for a connection when its sender names no
  /// shorter window.
  static const Duration defaultConnectWait = Duration(seconds: 10);

  /// The signals sent once more after ACK_TIMEOUT or a drop after sealing.
  /// Not call_invite: the server makes a new nonce and push for each, so the
  /// callee's window would come up twice. Not call_end: the server matches an
  /// end to the caller's pending invite for the Android cancel push, and a
  /// late copy must not reach a newer call. Not retry_receipt (no recursion).
  static const Set<String> resendableSignals = {'call_answer', 'rtc_offer', 'rtc_answer'};

  /// The per-recipient send lines (see [sendSealedSignaling]).
  final Map<String, Future<void>> _sendChains = {};

  /// The server's refusal of a signal sealed to a key the callee no longer
  /// has (QA-13).
  static const String recipientKeyChangedCode = 'RECIPIENT_KEY_CHANGED';

  /// No connection (before the signal was sealed: nothing went; after: the
  /// socket dropped before the send).
  static const String notConnectedCode = 'NOT_CONNECTED';

  /// The server did not answer within 5 s.
  static const String ackTimeoutCode = 'ACK_TIMEOUT';

  Future<SendResult> _sendInTurn({
    required String recipientSnowchatId,
    required String eventType,
    required Map<String, dynamic> innerPayload,
    required _SendBudget budget,
  }) async {
    try {
      if (budget.gone || budget.accountGone) return const SendResult.gone();
      if (!await _connected(budget)) return _notSent(budget);
      // Review round 7 (R7-2): the account it was started for, still.
      if (budget.accountGone) return _accountGoneResult(eventType);
      final first = await _seal(
        recipientSnowchatId: recipientSnowchatId,
        eventType: eventType,
        innerPayload: innerPayload,
        budget: budget,
      );
      if (first == null) return _accountGoneResult(eventType);
      if (budget.gone) return const SendResult.gone();
      final result = await _transmitWithResend(first, budget);
      if (result.errorCode != recipientKeyChangedCode) return result;
      // QA-13: the callee has other keys now. Look them up (the session with
      // the old identity is put aside) and send once more — encrypted again,
      // sealed to the new key. A failed lookup leaves the refusal as it was.
      debugPrint('[CallSignaling] $eventType: callee has new keys — looking them up');
      try {
        await _sessionManager.ensureFreshSession(recipientSnowchatId);
      } catch (e) {
        debugPrint('[CallSignaling] key lookup failed (${e.runtimeType})');
        return result;
      }
      if (budget.gone) return const SendResult.gone();
      if (!await _connected(budget)) return _notSent(budget);
      if (budget.accountGone) return _accountGoneResult(eventType);
      final second = await _seal(
        recipientSnowchatId: recipientSnowchatId,
        eventType: eventType,
        innerPayload: innerPayload,
        budget: budget,
      );
      if (second == null) return _accountGoneResult(eventType);
      if (budget.gone) return const SendResult.gone();
      return await _transmitWithResend(second, budget);
    } finally {
      budget.close();
    }
  }

  /// Whether a send can go now: at once when connected, else after waiting
  /// for a connection within [budget].
  Future<bool> _connected(_SendBudget budget) {
    if (budget.over) return Future.value(_socketManager.isReadyToSend);
    return _socketManager.waitConnected(timeout: budget.connectWait, cancel: budget.ended);
  }

  /// Review round 7 (R7-2): the account the send was started for is not the
  /// one acting now — nothing sealed, nothing sent.
  SendResult _accountGoneResult(String eventType) {
    debugPrint('[CallSignaling] $eventType: its account is not signed in any more — not sent');
    return const SendResult.gone();
  }

  SendResult _notSent(_SendBudget budget) => budget.gone
      ? const SendResult.gone()
      : const SendResult.error(code: notConnectedCode, message: 'No connection for the call signal');

  Future<SendResult> _transmitWithResend(_SealedSignal sealed, _SendBudget budget) async {
    final first = await _transmit(sealed);
    final code = first.errorCode;
    if (code == ackTimeoutCode) {
      // Sent on a socket that looked connected and answered nothing: it is
      // dead and the client has not noticed yet.
      _socketManager.reconnectNow('call signal ack timeout');
    }
    if (code != ackTimeoutCode && code != notConnectedCode) return first;
    if (!resendableSignals.contains(sealed.eventType)) return first;
    if (budget.gone) return const SendResult.gone();
    if (!await _connected(budget)) return budget.gone ? const SendResult.gone() : first;
    if (budget.accountGone) return _accountGoneResult(sealed.eventType);
    debugPrint('[CallSignaling] ${sealed.eventType}: sending the same envelope once more ($code)');
    final second = await _transmit(sealed);
    if (second.errorCode == ackTimeoutCode) {
      _socketManager.reconnectNow('call signal ack timeout');
    }
    return second;
  }

  /// Steps 1-5: everything up to the envelope. The ratchet moves here. Null
  /// (review round 7): the account the send was started for stopped acting
  /// before the ratchet moved — nothing sealed.
  Future<_SealedSignal?> _seal({
    required String recipientSnowchatId,
    required String eventType,
    required Map<String, dynamic> innerPayload,
    required _SendBudget budget,
  }) async {
    // Step 1: Ensure session
    await _sessionManager.ensureSession(recipientSnowchatId);

    // Step 1b (Sealed Sender v3 design §5): everything that can fail goes
    // before the ratchet moves — this device's sealing identity, a sender
    // certificate for exactly its identity key, the recipient's identity key.
    final sealing = _sessionManager.signal.sealingIdentity;
    if (sealing == null) throw const SignalNotReady();
    final certificate = await _senderCertificateManager.certificateFor(
        sealing.publicKey, await _sessionManager.ownAddress());
    final recipientIk =
        _sessionManager.signal.getRemoteIdentityKey(recipientSnowchatId);
    if (recipientIk == null) {
      throw StateError(
        'CallSignaling: no cached identity key for ${logRef(recipientSnowchatId)}',
      );
    }

    // Step 2: Build inner JSON
    final innerJson = jsonEncode({
      'type': eventType,
      // P-11: who it is for, inside the encryption.
      'to': recipientSnowchatId,
      'data': innerPayload,
      'timestamp': DateTime.now().toIso8601String(),
    });
    final innerBytes = Uint8List.fromList(utf8.encode(innerJson));

    // Step 3: Double Ratchet encrypt
    final deviceId =
        await _sessionManager.getDeviceIdForRecipient(recipientSnowchatId);
    // Review round 7 (R7-2): right before the ratchet moves, the account again
    // (the steps above awaited).
    if (budget.accountGone) return null;
    final drResult = await _sessionManager.encrypt(
      recipientSnowchatId,
      deviceId,
      innerBytes,
    );
    final drCiphertext = drResult['ciphertext'] as Uint8List;

    // Step 4: Seal — the call context (v3: checked by the receiver, so a call
    // signal cannot be put into the 1:1 or group path, nor the other way).
    final sealedEnvelope = _sealedSenderService.seal(
      recipientIdentityPubKey: recipientIk,
      sender: sealing,
      drCiphertext: drCiphertext,
      certificate: certificate,
      messageContext: sealedTypeCall,
    );

    // Step 6: Transport
    // Phase 8.2 Path B v4 (C2) + Fix D/E (2026-05-06):
    // - signalType: server push gating tag.
    //   'invite' → triggers always-push (PushKit + FCM voip).
    //   'end'    → reuse-branch enqueue1to1 (durable) + sendVoipCancel FCM
    //              (Android BG isolate dismisses Telecom Connection without
    //              waiting for main engine boot). Same threat class as
    //              recipientSnowchatId per §2.6.2.
    //   'other'  → offer/answer/ICE — redis rpush only, legacy path.
    // - callIdMetadata: envelope callId echoed to server for both invite and
    //   call_end. Server uses it as Telecom Connection id (Z-fix unification
    //   for invite, cancel-wake target for call_end). Other signal types still
    //   ride the existing nonce → no callId emit.
    final String signalType;
    if (eventType == 'call_invite') {
      signalType = 'invite';
    } else if (eventType == 'call_end') {
      signalType = 'end';
    } else {
      signalType = 'other';
    }
    String? callIdMetadata;
    if (eventType == 'call_invite' || eventType == 'call_end') {
      final candidate = innerPayload['callId'];
      if (candidate is String && candidate.isNotEmpty) {
        callIdMetadata = candidate;
      }
    }

    // 2026-05-04 Signal Retry Receipt — cache plaintext + envelope hash
    // BEFORE emit. When the recipient fails to decrypt and sends a
    // retry_receipt, it is looked up in this cache and re-encrypted.
    //
    // Excluded:
    //  - retry_receipt: no recursion
    //  - call_invite: the user-reported "the incoming banner shows again on
    //    5554" regression (+233). The recipient fails to decrypt the invite →
    //    retry_receipt → the caller re-encrypts and resends → the server makes
    //    a new nonce + a new push → the recipient raises CallKit again → an
    //    endless loop. The invite is best-effort, never resent automatically;
    //    the caller's 30 s outgoing timeout is the safety net against an
    //    endless ring. The next call's ratchets line up on both sides (the
    //    recipient's archive_reset makes it a prekey message).
    final envelopeBase64 = base64Encode(sealedEnvelope);
    if (eventType != 'retry_receipt' && eventType != 'call_invite') {
      final hash = sha256.convert(utf8.encode(envelopeBase64)).toString();
      _putSentCache(hash, _SentEnvelopeEntry(
        recipientSnowchatId: recipientSnowchatId,
        eventType: eventType,
        innerPayload: innerPayload,
        sentAt: DateTime.now(),
      ));
    }

    return _SealedSignal(
      recipientSnowchatId: recipientSnowchatId,
      eventType: eventType,
      envelopeBase64: envelopeBase64,
      recipientIdentityKey: recipientIk,
      signalType: signalType,
      callId: callIdMetadata,
    );
  }

  /// Step 6: hand the envelope to the socket and read the server's ack.
  Future<SendResult> _transmit(_SealedSignal sealed) {
    final eventType = sealed.eventType;
    final completer = Completer<SendResult>();
    _socketManager.sendSealedCallSignaling(
      recipientSnowchatId: sealed.recipientSnowchatId,
      envelope: sealed.envelopeBase64,
      recipientIdentityKey: sealed.recipientIdentityKey,
      signalType: sealed.signalType,
      callId: sealed.callId,
      onAck: (response) {
        if (completer.isCompleted) return;
        // The ack's error code is logged (debug builds only — SC-08: no
        // release-surviving channel, no ids).
        if (response is Map) {
          if (response['error'] != null) {
            final code = response['error']['code']?.toString() ?? 'UNKNOWN';
            final msg = response['error']['message']?.toString() ?? '';
            debugPrint('[CallSignaling] ack error $eventType code=$code');
            completer.complete(SendResult.error(code: code, message: msg));
          } else {
            // W-14: the server answers {accepted: true} for every signal it
            // takes — it says nothing about the callee (online, offline,
            // blocking). An older server's {relayed} / {offline} is the same.
            completer.complete(const SendResult.accepted());
          }
        } else {
          completer.complete(const SendResult.accepted());
        }
      },
    );
    // 2026-05-04 fix: the root cause of the user report "first attempt after a
    // long idle, the recipient declined / accepted but the caller rang
    // forever" — an emit at the moment the socket disconnected never gets its
    // onAck → the completer hangs → the caller of this hangs too → no call_end
    // goes out either → the caller rings forever. With a 5 s timeout, no
    // normal ack means an error result, fail-loud → the caller decides.
    return completer.future.timeout(
      const Duration(seconds: 5),
      onTimeout: () {
        debugPrint('[CallSignaling] ack timeout $eventType — likely socket disconnected');
        return const SendResult.error(
          code: ackTimeoutCode,
          message: 'Socket emit ack timeout (5s)',
        );
      },
    );
  }

  /// How long an incoming signal is tried again after failures of this device:
  /// as long as an invite is good for.
  static const Duration deviceRetryWindow = Duration(minutes: 5);

  /// The part of it a caller of [injectEnvelope] waits for.
  static const Duration _awaitedRetry = Duration(seconds: 10);

  /// Plaintexts opened by an attempt that this device then failed to finish:
  /// the ratchet opens a message once. By envelope, memory only.
  final Map<String, ({UnsealedMessage unsealed, Uint8List plaintext})> _openedButNotDone = {};

  /// One incoming signal, tried again while this device fails (design
  /// 2026-12-22-audit-fixes-design §3.5): such a failure says nothing about the
  /// signal or its sender — no recovery, no record, no retry request.
  ///
  /// A signal from the 1:1 queue ([queuedAt]) throws the failure instead: the
  /// row is still on the server and the queue tries it again.
  Future<void> _onIncoming(
    Map<String, dynamic> data, {
    DateTime? queuedAt,
    void Function(CallSignalingEvent event)? onRead,
  }) async {
    final watch = Stopwatch()..start();
    Future<void> attempts(Duration from, {required Duration until}) async {
      var wait = from;
      while (true) {
        try {
          return await _onIncomingOnce(data, queuedAt: queuedAt, onRead: onRead);
        } catch (e) {
          if (!isDeviceFailure(e)) rethrow;
          _processedEnvelopes.remove(data['envelope']);
          if (queuedAt != null) rethrow;
          debugPrint('[CallSignaling] this device failed (${errorLabel(e)}) — the signal is tried again');
          if (watch.elapsed + wait > until) {
            if (until == deviceRetryWindow) {
              _openedButNotDone.remove(data['envelope']);
              return;
            }
            unawaited(Future<void>.delayed(wait, () => attempts(wait * 2, until: deviceRetryWindow))
                .catchError((Object e) => debugPrint('[CallSignaling] signal given up: ${errorLabel(e)}')));
            return;
          }
          await Future<void>.delayed(wait);
          if (_disposed && onRead == null) return;
          wait = wait * 2 > _longestRetryWait ? _longestRetryWait : wait * 2;
        }
      }
    }

    await attempts(const Duration(milliseconds: 300), until: _awaitedRetry);
  }

  static const Duration _longestRetryWait = Duration(seconds: 15);

  void _keepOpened(String envelope, UnsealedMessage unsealed, Uint8List plaintext) {
    _sealedSenderService.markConsumed(unsealed);
    if (_openedButNotDone.length >= _processedEnvelopesCap) {
      _openedButNotDone.remove(_openedButNotDone.keys.first);
    }
    _openedButNotDone[envelope] = (unsealed: unsealed, plaintext: plaintext);
  }

  /// Incoming: envelope unseal → DR decrypt → parse inner JSON → emit on stream.
  /// Throws only what [isDeviceFailure] says is this device's.
  Future<void> _onIncomingOnce(
    Map<String, dynamic> data, {
    DateTime? queuedAt,
    void Function(CallSignalingEvent event)? onRead,
  }) async {
    // [Main thread yield — 2026-04-19]
    // If SocketManager calls this function immediately from the socket.on('sealed_call_signaling', ...)
    // callback, an envelope batch (e.g. ICE flood) holds the main thread serially →
    // platform events like CallKit accept get blocked. Insert one macrotask boundary so
    // IME / touch / OS events have a chance to dispatch in between.
    // (With Trickle ICE off the batch itself nearly disappears, but kept as a safety belt.)
    await Future<void>.delayed(Duration.zero);
    final sw = Stopwatch()..start();

    // 2026-05-05 Fix B: hoist envelopeBase64 + senderId out of the try so the
    // catch block can drive recovery without re-running unseal. Sealed
    // envelopes are one-shot — calling unseal a second time on the same bytes
    // throws "Sealed message rejected" (the previous catch did exactly that
    // and silently abandoned both archive_reset and retry_receipt, leaving
    // the caller stuck on infinite ringback). After this hoist, recovery
    // only depends on values that were already extracted before decrypt.
    final String? envelopeBase64 = data['envelope'] as String?;
    String? senderId;
    // Sealed Sender v3 design §6.2: the certificate's identity key (proved by
    // the static layer) — the failure is attributed to [senderId] only when
    // this device's bound record of it has this key.
    Uint8List? certifiedIk;
    UnsealedMessage? unsealedRecord;
    try {
      if (envelopeBase64 == null) return;

      // Dedup gate — same envelope arriving via socket + PushKit injectEnvelope.
      if (!_processedEnvelopes.add(envelopeBase64)) {
        debugPrint('[CallSignaling] envelope dedup — already processed');
        return;
      }
      // Cap memory: drop oldest when exceeding the bound.
      if (_processedEnvelopes.length > _processedEnvelopesCap) {
        _processedEnvelopes.remove(_processedEnvelopes.first);
      }

      final sealedEnvelope = Uint8List.fromList(base64Decode(envelopeBase64));
      // Consumed in this process already (memory only — a call leaves no
      // record on disk, design §7.1): a copy.
      final opened = _openedButNotDone[envelopeBase64];
      if (opened == null && _sealedSenderService.isConsumed(sealedEnvelope)) {
        debugPrint('[CallSignaling] envelope consumed already — dropped');
        return;
      }

      final receiver = _sessionManager.signal.sealingIdentity;
      if (receiver == null) throw const SignalNotReady();

      final unsealed = opened?.unsealed ?? _sealedSenderService.unseal(
        receiver: receiver,
        sealedEnvelope: sealedEnvelope,
        expectedContext: sealedTypeCall,
        // A signal that waited in the 1:1 queue: its certificate must have
        // been valid when the server took it in (design §15.2).
        receivedAtMs: queuedAt?.millisecondsSinceEpoch,
      );

      senderId = unsealed.senderSnowchatId;
      certifiedIk = unsealed.senderIdentityKey;
      unsealedRecord = unsealed;
      final senderDeviceId = unsealed.senderDeviceId;

      // 2026-05-04 fix: self-sender envelope block. The client-side defense
      // for the user report "after a failed call, a callback to the caller" —
      // when an envelope this device sealed comes back by a leak path (a
      // server routing bug, a PushKit replay, the same userId on several
      // devices, an exposed /calls/pending nonce, ...), _eventController.add
      // fires → CallNotifier handles it as incoming → CallKit fires = the
      // "callback" symptom. Aborting here blocks every leak path at once (a
      // second line of defense apart from the server fix).
      final mySnow = _mySnowchatIdResolver?.call();
      if (mySnow != null && senderId == mySnow) {
        debugPrint('[CallSignaling] SELF-SENDER envelope rejected — '
            'the sender is this account (leak path defense)');
        return;
      }

      // B-2: the certificate deviceId is cached by decrypt() only after the
      // DR decrypt + binding verification succeed.

      // DR cipher type — recover it from the unsealed ciphertext itself, never
      // from the cleartext `data`. Sealed Sender hides the inner message type
      // from the wire (VoIP CLAUDE.md §3.4: the outer envelope carries no
      // messageType), so `data['messageType']` was always absent and the old
      // `?? 1` misrouted a prekey first-contact invite as a normal message:
      // _receiveSession never ran → the very first call to a brand-new contact
      // failed to decrypt → caller rang forever. resolveSealedMessageType()
      // reads prekey-ness from the ciphertext and binds the X3DH identity to the
      // sender certificate identity (Sealed Sender Step 9) for prekey invites.
      final Uint8List plaintextBytes;
      if (opened != null) {
        plaintextBytes = opened.plaintext;
      } else {
        final messageType = _sessionManager.signal.resolveSealedMessageType(
          unsealed.drCiphertext,
          unsealed.senderIdentityKey,
        );
        plaintextBytes = await _sessionManager.decrypt(
          senderId,
          senderDeviceId,
          unsealed.drCiphertext,
          messageType,
          certifiedIdentityKey: unsealed.senderIdentityKey,
          envelopeDeviceId: senderDeviceId,
        );
        _keepOpened(envelopeBase64, unsealed, plaintextBytes);
      }

      // X1: an account this user blocked — dropped, not dispatched.
      if (await _isBlocked(senderId)) {
        _openedButNotDone.remove(envelopeBase64);
        debugPrint('[CallSignaling] from a blocked account — dropped');
        return;
      }

      // A1 (R-06): a payload that cannot be read is the sender's, not a
      // ratchet desync — dropped below with no recovery.
      final String type;
      final Map<String, dynamic> innerData;
      final String timestamp;
      final Object? to;
      try {
        final inner = jsonDecode(utf8.decode(plaintextBytes))
            as Map<String, dynamic>;
        to = inner['to'];
        type = inner['type'] as String? ?? '';
        innerData = inner['data'] == null
            ? const {}
            : Map<String, dynamic>.from(inner['data'] as Map);
        timestamp = inner['timestamp'] as String? ?? '';
      } catch (_) {
        _openedButNotDone.remove(envelopeBase64);
        throw const _UnreadableSignal();
      }
      // P-11: for another account. Builds up to 1031 name no recipient.
      if (to != null && to != (await _sessionManager.ownAddress()).snowId) {
        _openedButNotDone.remove(envelopeBase64);
        throw const _UnreadableSignal();
      }

      final orgProof = innerData['orgProof'];
      if (type == 'call_invite' && orgProof is String && onPeerOrgProof != null) {
        try {
          await onPeerOrgProof!(senderId, orgProof);
        } catch (e) {
          // Judged without it, the call could be refused.
          if (isDeviceFailure(e)) rethrow;
          // The call goes on; the proof comes again with the next invite.
        }
      }
      final refused = refuseUnconfirmed != null && await refuseUnconfirmed!(senderId);
      // Nothing below can fail on this device.
      _openedButNotDone.remove(envelopeBase64);
      if (refused) {
        debugPrint('[CallSignaling] from an account the organisation has not confirmed — dropped');
        // R-03 (F-27): a push may have raised the system window of this
        // invite already — the app closes it, silently (CallService).
        final callId = innerData['callId'];
        if (type == 'call_invite' && callId is String && callId.isNotEmpty) {
          _deliver(CallSignalingEvent(
            type: type,
            senderSnowchatId: senderId,
            data: {'callId': callId},
            timestamp: timestamp,
            queuedAt: queuedAt,
            orgRefused: true,
          ));
        }
        return;
      }

      final event = CallSignalingEvent(
        type: type,
        senderSnowchatId: senderId,
        data: innerData,
        timestamp: timestamp,
        queuedAt: queuedAt,
      );
      // Device test P4, review round 5: the reader that asked for this
      // envelope (a window's take, injectEnvelope(onRead:)) gets what was read
      // before the dispatch — a signaling disposed meanwhile (the sign-in state
      // flipped) dispatches nothing, and the invite it read must not vanish
      // with it (the pending list it came from is taken on the server).
      onRead?.call(event);
      _deliver(event);
    } catch (e) {
      if (isDeviceFailure(e)) rethrow; // tried again (_onIncoming)
      // Don't log event type/content — Zero-Trace §23
      debugPrint('[CallSignaling] dispatch error: ${errorLabel(e)} after ${sw.elapsedMilliseconds}ms');
      // Review round 6 (static R6-2): a disposed signaling (the sign-in state
      // flipped) recovers nothing — no session archive or reset, no retry
      // receipt: its session is gone, and what failed here may be the
      // teardown itself, not the sender's ratchet.
      if (_disposed) {
        debugPrint('[CallSignaling] signaling disposed — no recovery');
        return;
      }
      // X1: nothing goes back to an account this user blocked — no session
      // reset, no retry receipt.
      final from = senderId;
      if (from != null && await _isBlocked(from)) return;
      // B-2 §5.7: identity failures are not ratchet desyncs. A forged /
      // downgraded / missing binding must NOT trigger archive-reset +
      // retry_receipt — the fresh handshake would hit the same rejection and
      // the peer would resend forever. The user-visible notice comes from
      // VerifiedIdentityStore.
      if (e is IdentityBindingInvalidException) {
        debugPrint('[CallSignaling] identity rejection — recovery skipped');
        return;
      }
      // A1 (R-06): a signal that does not parse — its Double Ratchet message
      // (which says nothing of its sender) or its decrypted payload. A reset
      // would not make it parse: dropped, nothing goes out.
      if (e is MalformedMessageException || e is _UnreadableSignal) {
        debugPrint('[CallSignaling] signal does not parse — dropped');
        return;
      }
      // SC-38 §1.3-5: a prekey message whose base key already made a state
      // that cannot open it — a replay or a late copy. Dropped: no reset, no
      // retry receipt (either would let a replayer drive our sessions).
      if (e is DuplicatePreKeyMessageException || e is DuplicateMessageException) {
        // Sealed Sender v3 design §7.2: a copy of a message already opened.
        debugPrint('[CallSignaling] duplicate message — dropped');
        return;
      }
      // Note (F3): a Sealed Sender Step 9 identity mismatch from
      // resolveSealedMessageType() also surfaces here as a decrypt failure.
      // senderId comes from the verified certificate, so a recovery below
      // only ever targets the authenticated sender's own session.
      //
      // SC-43 §2.5: an automatic recovery (session reset + retry receipt)
      // only towards a known peer — an account this user vouched for, or the
      // bound peer of the call in progress (outgoing / connecting / active;
      // CallService.isCallPeer, wired by the provider). Anyone else's
      // sessions are archived locally and nothing goes out: an unknown sender
      // must not learn "this device is on" from our reply, nor make us fetch
      // its bundle. The cooldown is the session manager's (no force — the
      // 2026-05-05 P1 bypass is gone) and so is the device-wide budget of 6
      // a minute; the retry receipt goes only when a reset actually ran.
      if (envelopeBase64 == null || senderId == null || certifiedIk == null) {
        debugPrint('[CallSignaling] recovery skipped — unseal itself failed');
        return;
      }
      // Sealed Sender v3 design §6.2: nothing in [senderId]'s name unless the
      // failure may be attributed to it — and an unattributed failure is not
      // recorded either (§15.5: records are kept per sender).
      if (!await _sessionManager.attributeFailure(senderId, certifiedIk)) {
        debugPrint('[CallSignaling] failure not attributable — dropped');
        return;
      }
      // The outcome is final from here: this envelope is not handled again.
      final record = unsealedRecord;
      if (record != null) _sealedSenderService.markConsumed(record);
      try {
        final reset = await _sessionManager.recoverAfterFailedDecrypt(
          senderId,
          knownPeer: knownCallPeer?.call(senderId) ?? false,
        );
        if (!reset) return;
        // Signal Retry Receipt — the original envelope's hash, so the sender
        // finds the plaintext in its sent cache and resends it on the fresh
        // session (a prekey message after the reset).
        final envelopeHash =
            sha256.convert(utf8.encode(envelopeBase64)).toString();
        debugPrint('[CallSignaling] session reset — retry_receipt to ${logRef(senderId)}');
        unawaited(sendSealedSignaling(
          recipientSnowchatId: senderId,
          eventType: 'retry_receipt',
          innerPayload: {'envelopeHash': envelopeHash},
        ));
      } catch (recoveryError) {
        debugPrint('[CallSignaling] session reset / retry_receipt failed: '
            '${recoveryError.runtimeType}');
      }
    }
  }

  /// Phase I (Phase 8.2 §25): FCM Voice Push path.
  ///
  /// Background isolate shows CallKit → user Accept → MainActivity wakes → main isolate
  /// fetches base64 sealed envelope from `/api/v2/calls/pending/:nonce` and feeds it here.
  /// Reuses the same unseal + DR decrypt + dispatch logic as the existing socket path
  /// (`_onIncoming`) — no separate decryption path (keeps CI lint patterns consistent).
  ///
  /// Returns void. Decrypt results emit on the [onSignalingEvent] stream, so the caller
  /// can expect [CallService] state transition (incoming) after this Future completes.
  ///
  /// [queuedAt]: the server's time of a signal that waited in the 1:1 queue
  /// (MessageQueue); it rides on the event as [CallSignalingEvent.queuedAt].
  ///
  /// [onRead] (review round 5): called with the decrypted event just before it
  /// is dispatched — also when this signaling was disposed meanwhile and
  /// dispatches nothing (a window's take keeps the invite's caller and call id
  /// so the window's end can still be answered). Not called for a signal that
  /// is dropped (self-sent, blocked, refused by the organisation, unreadable).
  Future<void> injectEnvelope(
    String envelopeBase64, {
    DateTime? queuedAt,
    void Function(CallSignalingEvent event)? onRead,
  }) async {
    await _onIncoming({'envelope': envelopeBase64}, queuedAt: queuedAt, onRead: onRead);
  }

  /// Clear the envelope dedup cache. Called from CallService._cleanup() at
  /// call end (Phase 8.2 §28.5(a)). The Set has a 64-entry size cap that
  /// auto-trims, but never auto-clears — multi-call sessions can poison the
  /// next call if not reset between calls.
  void clearProcessedEnvelopes() {
    _processedEnvelopes.clear();
  }

  /// 2026-05-04 — only decrypts the envelope; nothing is emitted on the
  /// stream. Used when only the sender / inner event is wanted with no UI
  /// side effect (declinePendingVoipCall). None of _onIncoming's dedup,
  /// self-sender guard or retry_receipt trigger runs.
  ///
  /// Returns the inner CallSignalingEvent (decrypted), or null when decrypt fails.
  ///
  /// A failure of this device is tried again for [_awaitedRetry]: the decline
  /// this is read for would otherwise never reach the caller.
  Future<CallSignalingEvent?> parseEnvelope(String envelopeBase64) async {
    final watch = Stopwatch()..start();
    var wait = const Duration(milliseconds: 300);
    while (true) {
      try {
        final event = await _parseOnce(envelopeBase64);
        _openedButNotDone.remove(envelopeBase64);
        return event;
      } catch (e) {
        if (watch.elapsed + wait > _awaitedRetry) {
          _openedButNotDone.remove(envelopeBase64);
          debugPrint('[CallSignaling] parseEnvelope given up: ${errorLabel(e)}');
          return null;
        }
        await Future<void>.delayed(wait);
        wait *= 2;
      }
    }
  }

  /// Throws only what [isDeviceFailure] says is this device's.
  Future<CallSignalingEvent?> _parseOnce(String envelopeBase64) async {
    try {
      final receiver = _sessionManager.signal.sealingIdentity;
      if (receiver == null) throw const SignalNotReady();
      final opened = _openedButNotDone[envelopeBase64];
      final unsealed = opened?.unsealed ??
          _sealedSenderService.unseal(
            receiver: receiver,
            sealedEnvelope: Uint8List.fromList(base64Decode(envelopeBase64)),
            expectedContext: sealedTypeCall,
          );
      final senderId = unsealed.senderSnowchatId;
      // self-sender check
      final mySnow = _mySnowchatIdResolver?.call();
      if (mySnow != null && senderId == mySnow) return null;
      // The message type (the raw envelope carries none — default 1)
      // B-2 inventory note: this fixed type-1 path can never bootstrap a
      // session (no _receiveSession → no identity admission needed); a PreKey
      // envelope arriving here fails decrypt and returns null.
      final plaintextBytes = opened?.plaintext ??
          await _sessionManager.decrypt(
            senderId,
            unsealed.senderDeviceId,
            unsealed.drCiphertext,
            1,
            certifiedIdentityKey: unsealed.senderIdentityKey,
            envelopeDeviceId: unsealed.senderDeviceId,
          );
      if (opened == null) _keepOpened(envelopeBase64, unsealed, plaintextBytes);
      // X1: an account this user blocked — nothing to accept or decline
      // towards (a decline sends nothing to it).
      if (await _isBlocked(senderId)) return null;
      final inner = jsonDecode(utf8.decode(plaintextBytes)) as Map<String, dynamic>;
      final to = inner['to']; // P-11
      if (to != null && to != (await _sessionManager.ownAddress()).snowId) return null;
      final type = inner['type'] as String? ?? '';
      final data = (inner['data'] as Map?)?.cast<String, dynamic>() ?? const <String, dynamic>{};
      // R-03 (F-27): the organisation's block policy here too — the invite's
      // proof first, as on the ringing path; a refused caller gets nothing
      // (its window is only closed).
      final orgProof = data['orgProof'];
      if (type == 'call_invite' && orgProof is String && onPeerOrgProof != null) {
        try {
          await onPeerOrgProof!(senderId, orgProof);
        } catch (e) {
          if (isDeviceFailure(e)) rethrow;
          // Judged with what is kept.
        }
      }
      if (refuseUnconfirmed != null && await refuseUnconfirmed!(senderId)) return null;
      return CallSignalingEvent(
        type: type,
        senderSnowchatId: senderId,
        data: data,
        timestamp: inner['timestamp'] as String? ?? '',
      );
    } catch (e) {
      if (isDeviceFailure(e)) rethrow;
      debugPrint('[CallSignaling] parseEnvelope decrypt failed: ${errorLabel(e)}');
      return null;
    }
  }

  /// 2026-05-04 Signal Retry Receipt — called when the dispatcher receives a
  /// retry_receipt event. The cache is looked up by envelope hash → re-encrypted
  /// on a fresh session and resent — only to the account the original
  /// envelope went to.
  Future<void> handleRetryReceipt(String envelopeHash, String fromSnowId) async {
    final entry = _sentCache[envelopeHash];
    if (entry == null) {
      debugPrint('[CallSignaling] retry_receipt: unknown envelope hash '
          '(cache miss or TTL expired) — original send is permanently lost');
      return;
    }
    // The receipt must come from the cached recipient — one from another
    // account aborts (security guard).
    if (entry.recipientSnowchatId != fromSnowId) {
      debugPrint('[CallSignaling] retry_receipt: peer mismatch '
          '(cache.recipient=${logRef(entry.recipientSnowchatId)}, '
          'from=${logRef(fromSnowId)}) — abort');
      return;
    }
    debugPrint('[CallSignaling] retry_receipt: re-encrypting '
        'eventType=${entry.eventType} for ${logRef(fromSnowId)} (Signal-style retry)');
    // Force a fresh session with archive_reset (the recipient already reset,
    // so both sides start fresh). Inside archive_reset's 5 min cooldown the
    // reset is skipped and the current session is used.
    try {
      await _sessionManager.archiveAndResetSession(entry.recipientSnowchatId);
    } catch (e) {
      debugPrint('[CallSignaling] retry_receipt: session reset failed '
          '${e.runtimeType} — proceeding with current session');
    }
    // Resend the same plaintext. The new envelope goes into the cache again
    // (it can be retried again — a retry storm is stopped by the 5 min
    // cooldown + the cache TTL).
    try {
      final result = await sendSealedSignaling(
        recipientSnowchatId: entry.recipientSnowchatId,
        eventType: entry.eventType,
        innerPayload: entry.innerPayload,
      );
      debugPrint('[CallSignaling] retry_receipt: resent (error=${result.errorCode})');
    } catch (e) {
      debugPrint('[CallSignaling] retry_receipt: resend failed ${e.runtimeType}');
    }
    // The original entry leaves the cache — another retry_receipt for the
    // resent envelope uses the new entry.
    _sentCache.remove(envelopeHash);
  }

  void _putSentCache(String hash, _SentEnvelopeEntry entry) {
    // Drop expired entries + apply the cap.
    final now = DateTime.now();
    _sentCache.removeWhere((_, e) => now.difference(e.sentAt) > _sentCacheTtl);
    if (_sentCache.length >= _sentCacheCap) {
      // Drop the oldest entry
      String? oldestKey;
      DateTime? oldestAt;
      for (final entry in _sentCache.entries) {
        if (oldestAt == null || entry.value.sentAt.isBefore(oldestAt)) {
          oldestAt = entry.value.sentAt;
          oldestKey = entry.key;
        }
      }
      if (oldestKey != null) _sentCache.remove(oldestKey);
    }
    _sentCache[hash] = entry;
  }

  /// Review round 6 (static R6-2): every signal this signaling hands on goes
  /// through here — the main dispatch and the organisation-refused invite
  /// alike. Disposed: nobody listens any more — read but not dispatched, and
  /// no "dispatch error" either (an add to the closed stream threw, and the
  /// catch treated it as a decrypt failure and reset the sender's session).
  void _deliver(CallSignalingEvent event) {
    if (_disposed || _eventController.isClosed) {
      debugPrint('[CallSignaling] signaling disposed — signal read, not dispatched');
      return;
    }
    _eventController.add(event);
  }

  /// Set synchronously when [dispose] starts: a read still in flight then
  /// dispatches nothing and recovers nothing.
  bool _disposed = false;

  Future<void> dispose() async {
    _disposed = true;
    await _subscription.cancel();
    await _eventController.close();
  }
}

/// 2026-05-04 — Signal Retry Receipt cache entry. Keeps the plaintext input of
/// a sealed envelope the sender sent. When the recipient fails to decrypt:
/// looked up by hash → re-encrypted on a fresh session and resent.
class _SentEnvelopeEntry {
  const _SentEnvelopeEntry({
    required this.recipientSnowchatId,
    required this.eventType,
    required this.innerPayload,
    required this.sentAt,
  });

  final String recipientSnowchatId;
  final String eventType;
  final Map<String, dynamic> innerPayload;
  final DateTime sentAt;
}

/// Result status for sendSealedSignaling: the server took the signal, or refused
/// it (an error code). Whether the callee is online is not part of it (W-14).
class SendResult {
  const SendResult.accepted()
      : errorCode = null,
        errorMessage = null;

  const SendResult.error({
    required String code,
    required String message,
  })  : errorCode = code,
        errorMessage = message;

  /// The call the signal belonged to is gone: it was not sent (2026-12-15).
  /// Not a failure to report — the sender stops.
  const SendResult.gone()
      : errorCode = callGoneCode,
        errorMessage = 'The call ended before the signal could go';

  static const String callGoneCode = 'CALL_GONE';

  final String? errorCode;
  final String? errorMessage;

  bool get isError => errorCode != null;

  bool get isGone => errorCode == callGoneCode;
}

/// A call signal sealed and ready for the socket — kept to send the same
/// envelope once more.
class _SealedSignal {
  const _SealedSignal({
    required this.recipientSnowchatId,
    required this.eventType,
    required this.envelopeBase64,
    required this.recipientIdentityKey,
    required this.signalType,
    required this.callId,
  });

  final String recipientSnowchatId;
  final String eventType;
  final String envelopeBase64;
  final Uint8List recipientIdentityKey;
  final String signalType;
  final String? callId;
}

/// What one send may wait for a connection: until [connectWait] passes or
/// its `waitUntil` completes ([over]); its `cancel` completing means the call
/// is gone ([gone]) and ends every wait at once.
class _SendBudget {
  _SendBudget({
    required this.connectWait,
    Future<void>? cancel,
    Future<void>? waitUntil,
    String? Function()? actingAccount,
  })  : _actingAccount = actingAccount,
        _account = actingAccount?.call() {
    _timer = Timer(connectWait, _end);
    cancel?.then((_) => _cancel(), onError: (Object _) => _cancel());
    waitUntil?.then((_) => _end(), onError: (Object _) => _end());
  }

  final Duration connectWait;
  late final Timer _timer;

  /// Review round 7 (R7-2): the reader of the account acting now, and the one
  /// it gave when the send started (CallSignaling._actingAccount).
  final String? Function()? _actingAccount;
  final String? _account;

  /// Whether the send may not go: it was started with no account acting, or
  /// the account acting now is another one (or none). False with no reader.
  bool get accountGone {
    final reader = _actingAccount;
    if (reader == null) return false;
    final started = _account;
    return started == null || reader() != started;
  }
  final Completer<void> _ended = Completer<void>();
  bool _gone = false;

  bool get gone => _gone;
  bool get over => _ended.isCompleted;
  Future<void> get ended => _ended.future;

  void _cancel() {
    _gone = true;
    _end();
  }

  void _end() {
    if (!_ended.isCompleted) _ended.complete();
  }

  void close() => _timer.cancel();
}

/// A1 (R-06): a decrypted call signal whose payload cannot be read — dropped with no recovery.
class _UnreadableSignal implements Exception {
  const _UnreadableSignal();

  @override
  String toString() => '_UnreadableSignal';
}
