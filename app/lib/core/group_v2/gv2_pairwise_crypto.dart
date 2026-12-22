/// @file        gv2_pairwise_crypto.dart
/// @description Group protocol v2 — how a pairwise message is encrypted and
///              opened: on the 1:1 Double Ratchet session with the other
///              member, wrapped in the existing sealed sender envelope
///              (design §7.2: the session's headers stay hidden from anyone
///              holding the group key, and the server sees no sender). The
///              sessions themselves are the app's (SignalSessionManager);
///              this file only orders the steps and says why an envelope did
///              not open.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-11-13
/// @lastUpdated 2026-12-22 (design 2026-12-22-audit-fixes-design §3.4-3.5: a failure of this device is thrown as it is; the plaintext is kept with the session until the inbox row holds it). Earlier 2026-12-10 (R-06 A1: a Double Ratchet message that does not parse (MalformedMessageException) is not
///              opened — Gv2PairwiseOpenFailure.unsealed, never a session failure in the sender's name, which would
///              start a recovery). Earlier 2026-12-10 (open takes the server's receive time for the certificate; any failure to parse is a
///              failure kind, never raw; no in-memory consumed record — §15). Earlier 2026-12-09 (Sealed Sender v3: the sealing identity and a certificate for it before encrypt; unseal with
///              the identity, group context checked inside; duplicates are Gv2PairwiseOpenFailure.duplicate (no reset);
///              a session failure carries the sender only when attributable; takeRecoverySlot — design §5-§7).
///              Earlier 2026-12-09 (open() marks the sealed envelope consumed only after it decrypted). Earlier 2026-11-29 (A-14: Gv2SignalSessions.decrypt takes the certificate's identity key — only
///              a session with that identity opens the envelope). Earlier 2026-11-21 (no IdentityKeyChangedException (the legacy identity policy is gone)). Earlier 2026-11-20
///
/// @functions
///  - Gv2PairwiseCrypto: seal / open / reset / forget, as the pairwise layer
///    uses it
///  - Gv2SealedPairwiseCrypto: the implementation over the 1:1 sessions
///  - Gv2SignalSessions: the 1:1 sessions, narrowed to what is needed here
///  - Gv2SessionManagerSessions: Gv2SignalSessions over SignalSessionManager
///  - Gv2PairwiseOpened / Gv2PairwiseOpenException / Gv2PairwiseOpenFailure
///
/// Notes:
///  - Sealing fetches everything that can fail (session, certificate,
///    recipient identity key, device) BEFORE the ratchet moves: a failure
///    then burns no session counter (encrypted_message_handler.dart does the
///    same for 1:1).
///  - Opening tells three failures apart, because they call for different
///    reactions: [Gv2PairwiseOpenFailure.unsealed] (nothing to act on — not
///    for this device, a replay, a bad certificate), identity (the sender's
///    identity is not accepted — never reset a session over it), session
///    (certified, but the session did not decrypt it — the session is
///    broken and is reset).
///  - The sealed envelope carries the message context "group" (0x02): an
///    envelope of the 1:1 path that reached the group queue is not opened
///    here.
///  - Nothing here logs: envelopes, plaintexts and peers.
library;

import 'dart:typed_data';

import '../crypto/identity_binding_exception.dart';
import '../crypto/sealed_sender.dart';
import '../crypto/sender_certificate.dart';
import '../crypto/double_ratchet.dart' show DuplicateMessageException;
import '../crypto/signal_protocol_service.dart'
    show DuplicatePreKeyMessageException, MalformedMessageException, SignalProtocolException;
import '../crypto/signal_session_manager.dart';
import '../crypto/signal_state_store.dart' show SignalNotReady;
import '../errors/device_failure.dart';
import '../storage/sealed_consumed_store.dart';

/// Why a pairwise envelope did not open.
enum Gv2PairwiseOpenFailure {
  /// Not a sealed envelope for this device of the group context, a replay,
  /// outside the time window, a certificate that does not verify. Nothing to
  /// act on.
  unsealed,

  /// The sender's identity is not accepted (a changed key awaiting
  /// re-verification, a forged binding, a prekey message whose identity is
  /// not the certificate's). Dropped; a session reset cannot fix it.
  identity,

  /// Certified, but the 1:1 session with the sender did not decrypt it — and the failure may be attributed to the
  /// sender (Sealed Sender v3 design §6.2). Without that it is [unsealed]: nothing in the sender's name.
  session,

  /// A copy of a message the session already opened (design §7.2). Dropped, no reset.
  duplicate,
}

class Gv2PairwiseOpenException implements Exception {
  final Gv2PairwiseOpenFailure reason;

  /// The certified sender, known for [Gv2PairwiseOpenFailure.session] and
  /// [Gv2PairwiseOpenFailure.identity].
  final String? sender;

  const Gv2PairwiseOpenException(this.reason, [this.sender]);

  @override
  String toString() => 'Gv2PairwiseOpenException(${reason.name})';
}

/// An opened pairwise envelope.
class Gv2PairwiseOpened {
  /// From the verified sender certificate, and the 1:1 session that
  /// decrypted it.
  final String senderSnowId;
  final String senderDeviceId;
  final Uint8List plaintext;

  const Gv2PairwiseOpened({
    required this.senderSnowId,
    required this.senderDeviceId,
    required this.plaintext,
  });
}

abstract interface class Gv2PairwiseCrypto {
  /// Encrypt [plaintext] for [recipient] (snowId) and seal it. May fetch a
  /// prekey bundle and a sender certificate (network); throws when it
  /// cannot.
  Future<Uint8List> seal(String recipient, Uint8List plaintext);

  /// Open a sealed envelope. Throws [Gv2PairwiseOpenException], or the
  /// failure of this device that kept it from being opened. The 1:1 session
  /// moves, and the plaintext is kept with it until [forgetOpened]: until then
  /// the same envelope opens again. [receivedAtMs]:
  /// when the server took the envelope in (its queue row's day), for the
  /// certificate's expiry (Sealed Sender v3 §15.2); null — now.
  Future<Gv2PairwiseOpened> open(Uint8List envelope, {int? receivedAtMs});

  /// What [open] made of [envelope] is stored: its kept plaintext goes.
  void forgetOpened(Uint8List envelope);

  /// Give up the session with [peer] and start a new one, without telling
  /// the peer (the caller sends the first message of the new session).
  Future<void> resetSession(String peer);

  /// [peer] stated that its sessions are gone: put ours with it aside. The
  /// next [seal] for it starts a new session. Nothing is fetched or sent.
  /// Throws when it could not even be recorded (the caller tries again).
  Future<void> forgetSession(String peer);

  /// Take one slot of the device-wide automatic recovery budget (Sealed Sender v3 design §6.3 — the 1:1 budget,
  /// SC-43); false when this minute's are spent.
  bool takeRecoverySlot();
}

/// The 1:1 Signal sessions, narrowed to what the pairwise channel needs.
abstract interface class Gv2SignalSessions {
  /// This device's identity for seal / unseal — the private key stays in the session layer (Sealed Sender v3
  /// design §4). Null before onboarding.
  SealingIdentity? get sealingIdentity;

  /// Whether a failure to open [peer]'s message, whose certificate named [certifiedIdentityKey], may be attributed
  /// to [peer] (design §6.2).
  Future<bool> attributeFailure(String peer, Uint8List certifiedIdentityKey);

  /// One slot of the device-wide automatic recovery budget (SC-43).
  bool takeRecoverySlot();

  /// A session with [peer] exists afterwards (X3DH when needed).
  Future<void> ensureSession(String peer);

  /// [peer]'s X25519 identity key, once a session exists.
  Uint8List? remoteIdentityKey(String peer);

  Future<String> deviceIdFor(String peer);

  /// The Double Ratchet ciphertext of [plaintext] for [peer].
  Future<Uint8List> encrypt(String peer, String deviceId, Uint8List plaintext);

  /// 1 or 2 (prekey); throws when a prekey message's identity is not
  /// [certifiedIdentityKey].
  int messageTypeOf(Uint8List ciphertext, Uint8List certifiedIdentityKey);

  /// The plaintext of [ciphertext] from [peer]; only a session established
  /// with [certifiedIdentityKey] (the sealed certificate's identity) may
  /// open it (A-14).
  Future<Uint8List> decrypt(
    String peer,
    String deviceId,
    Uint8List ciphertext,
    int messageType,
    Uint8List certifiedIdentityKey, {
    Uint8List? keepOpenedAs,
  });

  /// The plaintext kept with the session under this key (keepOpenedAs), and
  /// its removal.
  Uint8List? openedFor(Uint8List key);
  void forgetOpened(Uint8List key);

  /// Archive the session with [peer] and set up a new one, telling no one.
  Future<void> archiveAndRestart(String peer);

  /// Archive the sessions with [peer] (any device of it) and nothing else.
  /// Throws when the archive could not be recorded.
  Future<void> archive(String peer);
}

class Gv2SealedPairwiseCrypto implements Gv2PairwiseCrypto {
  final SealedSenderService _sealed;
  final Future<SenderCertificate> Function(Uint8List identityPublicKey) _certificate;
  final Gv2SignalSessions _sessions;

  /// [certificate] returns a sender certificate for exactly the given identity key
  /// (SenderCertificateManager.certificateFor — design §5).
  Gv2SealedPairwiseCrypto({
    required SealedSenderService sealed,
    required Future<SenderCertificate> Function(Uint8List identityPublicKey) certificate,
    required Gv2SignalSessions sessions,
  }) : _sealed = sealed,
       _certificate = certificate,
       _sessions = sessions;

  @override
  Future<Uint8List> seal(String recipient, Uint8List plaintext) async {
    await _sessions.ensureSession(recipient);
    final sealing = _sessions.sealingIdentity;
    if (sealing == null) throw const SignalNotReady();
    final certificate = await _certificate(sealing.publicKey);
    final identityKey = _sessions.remoteIdentityKey(recipient);
    if (identityKey == null) {
      throw StateError('gv2 pairwise: no identity key for the recipient');
    }
    final deviceId = await _sessions.deviceIdFor(recipient);
    // Everything that can fail is behind us: the ratchet moves now.
    final ciphertext = await _sessions.encrypt(recipient, deviceId, plaintext);
    return _sealed.seal(
      recipientIdentityPubKey: identityKey,
      sender: sealing,
      drCiphertext: ciphertext,
      certificate: certificate,
      messageContext: sealedTypeGroup,
    );
  }

  @override
  Future<Gv2PairwiseOpened> open(Uint8List envelope, {int? receivedAtMs}) async {
    final receiver = _sessions.sealingIdentity;
    if (receiver == null) throw const SignalNotReady();
    final UnsealedMessage unsealed;
    try {
      // v3: one rejection for every failure, the group context checked inside.
      unsealed = _sealed.unseal(
        receiver: receiver,
        sealedEnvelope: envelope,
        expectedContext: sealedTypeGroup,
        receivedAtMs: receivedAtMs,
      );
    } on StateError {
      throw const Gv2PairwiseOpenException(Gv2PairwiseOpenFailure.unsealed);
    }
    final sender = unsealed.senderSnowchatId;

    final int messageType;
    try {
      messageType = _sessions.messageTypeOf(
        unsealed.drCiphertext,
        unsealed.senderIdentityKey,
      );
    } on MalformedMessageException {
      throw const Gv2PairwiseOpenException(Gv2PairwiseOpenFailure.unsealed);
    } on SignalProtocolException {
      // A prekey message whose identity is not the certificate's.
      throw Gv2PairwiseOpenException(Gv2PairwiseOpenFailure.identity, sender);
    } catch (_) {
      // A header that does not parse (FormatException, a TypeError from a
      // malformed field): dropped, nothing in the sender's name (§15.8).
      throw const Gv2PairwiseOpenException(Gv2PairwiseOpenFailure.unsealed);
    }
    final key = SealedConsumedStore.ekHashOf(envelope);
    try {
      Uint8List plaintext;
      try {
        plaintext = await _sessions.decrypt(
          sender,
          unsealed.senderDeviceId,
          unsealed.drCiphertext,
          messageType,
          unsealed.senderIdentityKey,
          keepOpenedAs: key,
        );
      } on DuplicateMessageException {
        final kept = key == null ? null : _sessions.openedFor(key);
        if (kept == null) rethrow;
        plaintext = kept;
      } on DuplicatePreKeyMessageException catch (e) {
        final kept = key == null || !e.alreadySeen ? null : _sessions.openedFor(key);
        if (kept == null) rethrow;
        plaintext = kept;
      }
      // No in-memory consumed record here: the group inbox's gv2_seen keeps
      // every envelope it handled (design §7.1).
      return Gv2PairwiseOpened(
        senderSnowId: sender,
        senderDeviceId: unsealed.senderDeviceId,
        plaintext: plaintext,
      );
    } on IdentityBindingInvalidException {
      throw Gv2PairwiseOpenException(Gv2PairwiseOpenFailure.identity, sender);
    } on DuplicateMessageException {
      // Design §7.2: a copy of a message already opened — no failure.
      throw const Gv2PairwiseOpenException(Gv2PairwiseOpenFailure.duplicate);
    } on DuplicatePreKeyMessageException {
      // Either kind (seen before, or a prekey message its base key's state cannot open): never a reset here — the
      // group inbox keeps no placeholder, and a replayer must not drive our sessions.
      throw const Gv2PairwiseOpenException(Gv2PairwiseOpenFailure.duplicate);
    } on MalformedMessageException {
      // A1 (R-06): it does not parse — it says nothing about its sender, and a
      // session recovery would not make it parse. Dropped, in no one's name.
      throw const Gv2PairwiseOpenException(Gv2PairwiseOpenFailure.unsealed);
    } catch (e) {
      if (isDeviceFailure(e)) rethrow; // nothing about the message or its sender
      // No session, a ratchet that does not open it, a ciphertext that does
      // not parse (including a TypeError from a malformed field): whatever
      // the session layer refuses (§15.8). Design §6.2: the sender's only
      // when attributable.
      if (await _sessions.attributeFailure(sender, unsealed.senderIdentityKey)) {
        throw Gv2PairwiseOpenException(Gv2PairwiseOpenFailure.session, sender);
      }
      throw const Gv2PairwiseOpenException(Gv2PairwiseOpenFailure.unsealed);
    }
  }

  @override
  void forgetOpened(Uint8List envelope) {
    final key = SealedConsumedStore.ekHashOf(envelope);
    if (key != null) _sessions.forgetOpened(key);
  }

  @override
  Future<void> resetSession(String peer) => _sessions.archiveAndRestart(peer);

  @override
  Future<void> forgetSession(String peer) => _sessions.archive(peer);

  @override
  bool takeRecoverySlot() => _sessions.takeRecoverySlot();
}

/// [Gv2SignalSessions] over the app's session manager.
class Gv2SessionManagerSessions implements Gv2SignalSessions {
  final SignalSessionManager _manager;
  Gv2SessionManagerSessions(this._manager);

  @override
  SealingIdentity? get sealingIdentity => _manager.signal.sealingIdentity;

  @override
  Future<bool> attributeFailure(String peer, Uint8List certifiedIdentityKey) =>
      _manager.attributeFailure(peer, certifiedIdentityKey);

  @override
  bool takeRecoverySlot() => _manager.takeAutoRecoverySlot();

  @override
  Future<void> ensureSession(String peer) => _manager.ensureSession(peer);

  @override
  Uint8List? remoteIdentityKey(String peer) =>
      _manager.signal.getRemoteIdentityKey(peer);

  @override
  Future<String> deviceIdFor(String peer) =>
      _manager.getDeviceIdForRecipient(peer);

  @override
  Future<Uint8List> encrypt(
    String peer,
    String deviceId,
    Uint8List plaintext,
  ) async =>
      (await _manager.encrypt(peer, deviceId, plaintext))['ciphertext']
          as Uint8List;

  @override
  int messageTypeOf(Uint8List ciphertext, Uint8List certifiedIdentityKey) =>
      _manager.signal.resolveSealedMessageType(
        ciphertext,
        certifiedIdentityKey,
      );

  @override
  Future<Uint8List> decrypt(
    String peer,
    String deviceId,
    Uint8List ciphertext,
    int messageType,
    Uint8List certifiedIdentityKey, {
    Uint8List? keepOpenedAs,
  }) => _manager.decrypt(
    peer,
    deviceId,
    ciphertext,
    messageType,
    certifiedIdentityKey: certifiedIdentityKey,
    envelopeDeviceId: deviceId,
    keepOpenedAs: keepOpenedAs,
  );

  @override
  Uint8List? openedFor(Uint8List key) => _manager.openedFor(key);

  @override
  void forgetOpened(Uint8List key) => _manager.forgetOpened(key);

  @override
  Future<void> archiveAndRestart(String peer) =>
      _manager.archiveAndResetSession(peer, notifyPeer: false);

  @override
  Future<void> archive(String peer) => _manager.archivePeerSessions(peer);
}
