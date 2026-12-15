/// @file        signal_protocol_service.dart
/// @description Pure Dart implementation of Signal Protocol. X3DH, Double Ratchet, Sender Key, PreKey management built on pinenacl
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-03-29
/// @lastUpdated 2026-12-15 (clearIdentity(): the whole Signal identity leaves memory — W-21, the deleted identity's Ed25519
///              key is not reused by the next account; W-20 D1, an identity another account holds is replaced).
///              Earlier 2026-12-11 (QA-19: the store's encode and seal are MainIsolateProbe phases). Earlier 2026-12-10 (R-06: the unused _archiveDecryptDirty flag removed — SignalSessionManager now retries a failed store write; F-09 — base-key states kept 2 x the largest Sealed Sender window (16 days), derived
///              from the windows; F-11 — the opened journal capped at 4 MiB as well as 2,000 entries, an entry living
///              the largest window (8 days), a dropped plaintext zeroed, also on clearAllSessions and a reload (A4);
///              A1 — a message that does not parse is a MalformedMessageException (strict JSON object, strict hex,
///              key and ciphertext lengths, counters, prekey ids, an X3DH key X3DH refuses), a prekey message a new
///              session cannot open a SignalProtocolException PREKEY_NOT_DECRYPTED; A5 — no prekey ids in a log line
///              or an error text; A6 — the second base-key check, which could never find anything, removed).
///              Earlier 2026-12-10 (Sealed Sender v3 §15: the opened journal kept with the ratchet state (keepOpenedAs,
///              openedFor, forgetOpened); a prekey message without a binding is refused with no directory lookup).
///              Earlier 2026-12-09 (F-14: each retained base key remembers the prekey messages seen under it — a copy of one is
///              dropped silently, a message its state cannot open is reported (DuplicatePreKeyMessageException.alreadySeen)).
///              Earlier 2026-12-09 (a prekey message replayed after the ratchet moved on is still refused, and the live
///              session is left as it was — the active-session trial restored its state only in a throw-away list).
///              Earlier 2026-12-01 (isVouched() for SC-43 §2.5; SC-38 §1.3-4: signed prekeys record when the server accepted them and when a later one
///              was; retireSignedPreKeys() deletes a superseded private key 30 days on; archiveAllSessions(). §1.3-5: a session made from an incoming prekey message records the sender's base
///              key; a later prekey message with that base key is opened only by that state — active, archived or
///              retained here for 48 h from its creation, whatever evicted it (LRU, archive cap, archive TTL); what
///              it cannot open throws DuplicatePreKeyMessageException (callers drop it: no session, reset or
///              receipt); a per-peer cap of 64 keeps older states as hashes only; retained base keys persist in the
///              session store). Earlier 2026-11-30 (comment: the missing-Ed25519 refusal no longer waits for a server poke (Stage B/C) — the server hands out only bound devices). Earlier 2026-11-29 (A-14 / SC-32: decryptMessage() takes the sealed certificate's identity key
///              (certifiedIdentityKey, required) — only sessions whose remote IK equals it, compared in constant
///              time, are tried (active and archived), and a prekey message whose X3DH IK differs is refused;
///              SC-23: the session store is never read as plaintext — no key, no load; a store that does not
///              decrypt is refused (no migration branch, no "was encrypted" flag)). Earlier 2026-11-22 (no message send log: nothing asks for a 1:1 message again — the server relays no retry requests, Part 3 E). Earlier 2026-11-21 (legacy TOFU removed: the identity store is required — a null store no longer switches admission off; admission results are always bound; a session without a stored remote IK is treated as not matching the bound identity (no inference / labelling for pre-B-2 sessions); no legacy IK seeding; no remoteIdentityKeySnapshot; no IdentityKeyChangedException). Earlier 2026-11-20 (a peer without an identity binding is refused at every admission point — refuseUnbound(); v1 groups removed: no Sender Key manager, SKDM tracker or group encrypt/decrypt here — group protocol v2 keeps its keys in the database; the session store no longer writes `senderKeys`. archiveSessionsOf(): archive the sessions with every device of a peer — used when the peer states that its sessions are gone). Earlier 2026-11-10 (B-2 Identity Binding v1: the TOFU IdentityPinStore is replaced by VerifiedIdentityStore + IdentityAdmission. createSession() verifies the account-signed binding of the bundle (or applies the Signal-style legacy policy) BEFORE X3DH; type-2 messages carry our binding (identityBinding) and decryptMessage() verifies the sender's binding offline BEFORE _receiveSession (header IK + envelope deviceId + epoch latch), falling back to the non-consuming identity directory only for binding-less senders. Sessions persist remoteIdentityKey; sessions (active + archived) that do not match a bound peer's IK are purged and never used (§5.6)). Earlier 2026-08-04 (Tier 2 persistent-PreKey re-arm: stop clearing isPreKeySession after the first SEND; instead retire the pending-prekey state (_clearPrekeyState) only when we DECRYPT an inbound message on the session — matching libsignal, which keeps emitting PreKey/type-2 until the peer replies. Fixes receive-first bootstrap failure (group GMK delivery + sealed first-contact): a lost single type-2 could previously leave the peer unable to establish the inbound session. Clear targets only the specific decrypting session (never blanket per-peer → glare safety) and nulls all X3DH metadata fields; type-2 _receiveSession failures now consult the archive fallback like type-1, preserving IdentityKeyChangedException propagation). Earlier 2026-08-03 (F3: resolveSealedMessageType() — recover Signal messageType from the unsealed DR ciphertext itself). Earlier 2026-05-05 (P0 fail-loud: throw when sender-named OPK missing locally)
///
/// @functions
///  - SignalProtocolService: Pure Dart Signal Protocol implementation class
///  - SignalProtocolService.generateIdentityKeyPair(): Generate X25519 identity keypair
///  - SignalProtocolService.clearIdentity(): Drop the identity, its prekeys, sessions, binding and store key from memory
///  - SignalProtocolService.generateSignedPreKey(): Generate a signed prekey
///  - SignalProtocolService.generateOneTimePreKeys(): Generate a batch of one-time prekeys
///  - SignalProtocolService.hasOneTimePreKey(keyId): whether a one-time prekey is still held (tests)
///  - SignalProtocolService.openedFor(key) / forgetOpened(key): the opened journal (Sealed Sender v3 §15.3)
///  - SignalProtocolService.getPreKeyBundle(): Get the server-upload PreKey bundle
///  - SignalProtocolService.createSession(): Create a new session via X3DH
///  - SignalProtocolService.hasSession(): Check whether a session exists
///  - SignalProtocolService.deleteSession(): Delete a session
///  - SignalProtocolService.archiveSessionsOf(): Archive the sessions with every device of a peer
///  - SignalProtocolService.archiveSession(): Archive a session (temporary retention instead of delete, 1h TTL)
///  - SignalProtocolService.encryptMessage(): Double Ratchet message encryption
///  - SignalProtocolService.decryptMessage(): Double Ratchet message decryption (with archived-session fallback)
///  - SignalProtocolService.saveSessionStore(): JSON-serialize and save session state (including archived sessions)
///  - SignalProtocolService.loadSessionStore(): JSON-deserialize and load session state (restore archived sessions + TTL check)
///  - SignalProtocolService.setLocalIdentityBinding(): install our binding for type-2 embedding
///  - SignalProtocolService.enforceBoundSessions(): purge sessions not matching a bound peer IK
///  - SignalProtocolException: Signal Protocol exception class
///  - MalformedMessageException: a Double Ratchet or prekey message that does not parse (says nothing of its sender)

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto_hash;
import 'package:flutter/foundation.dart';
import 'package:pinenacl/ed25519.dart' as ed;
import 'package:pinenacl/x25519.dart' as nacl_api;

import 'double_ratchet.dart';
import 'identity_admission.dart';
import 'identity_binding.dart';
import 'identity_binding_exception.dart';
import 'prekey_bundle.dart';
import 'sealed_sender.dart' show SealingIdentity, sealedMaxWindowMs;
import 'verified_identity_store.dart';
import 'x25519.dart';
import 'x3dh.dart';
import '../diagnostics/main_isolate_probe.dart';

/// Pure-Dart implementation of the Signal Protocol, replacing the
/// previous Platform Channel / native bridge approach.
///
/// Uses pinenacl for all cryptographic primitives:
/// - X25519 for Diffie-Hellman key exchange
/// - Ed25519 for signing prekeys
/// - XSalsa20-Poly1305 for message encryption (via Double Ratchet)
/// - HMAC-SHA256 HKDF for key derivation
class SignalProtocolService {
  /// Phase 6.8: Multi-session storage. Each peer can have multiple Double
  /// Ratchet sessions to handle X3DH concurrent initiation.
  /// Key: "recipientId:deviceId" → list of sessions, MRU at the end.
  /// On decrypt, every session is tried (snapshot/restore on failure) until
  /// one succeeds. On encrypt, [list.last] (most recently used) is selected.
  final Map<String, List<DoubleRatchetSession>> _sessions = {};

  /// Maximum sessions kept per peer. Older sessions are LRU-evicted.
  /// 5 covers concurrent X3DH bursts; in normal sequential use this is 1-2.
  static const int _maxSessionsPerPeer = 5;

  // ---------------------------------------------------------------------------
  // Phase 10 Mechanism 0: Session Archiving
  // ---------------------------------------------------------------------------

  /// Archived sessions for in-flight message decryption after session reset.
  /// Key: "recipientId:deviceId" → list of archived session entries.
  /// Signal pattern: archive instead of hard-delete, allowing in-flight
  /// messages encrypted under the old ratchet to still be decryptable.
  /// TTL: 1 hour from archive time. Purged on load and periodically.
  final Map<String, List<_ArchivedSessionEntry>> _archivedSessions = {};


  /// Maximum time an archived session is kept before purge (1 hour).
  static const Duration _archiveTtl = Duration(hours: 1);

  // ---------------------------------------------------------------------------
  // SC-38 §1.3-5: base keys of incoming prekey messages (replay protection)
  // ---------------------------------------------------------------------------

  /// How long the state made from an incoming prekey message is kept, from
  /// its creation (F-09): the sealed timestamp check is symmetric (|now - ts|
  /// within the window, 8 days for 1:1), so an envelope dated a window ahead
  /// still passes a window after it first arrived — twice the largest window
  /// (16 days). Derived from the windows: a longer window moves it.
  static const Duration _baseKeyRetention = Duration(milliseconds: 2 * sealedMaxWindowMs);

  /// How long the state made from an incoming prekey message is kept.
  static Duration get baseKeyRetention => _baseKeyRetention;

  /// Per-peer cap on retained states (storage guard only). Past it the oldest
  /// keeps just its base-key hash until its retention ends.
  static const int _maxRetainedBaseKeyStates = 64;

  /// "recipientId:deviceId" → the base keys of incoming prekey messages that
  /// made a session, newest last. While its session is active or archived the
  /// entry is only the hash; once the session leaves both (LRU eviction,
  /// archive cap or TTL) its state moves here, so nothing within the retention
  /// can be dropped and a replay can never make a new session.
  final Map<String, List<_RetainedBaseKey>> _retainedBaseKeys = {};

  /// The time source of the retention and signed-prekey timers (tests move it).
  @visibleForTesting
  static DateTime Function() clock = DateTime.now;

  static String _baseKeyHash(Uint8List baseKey) =>
      crypto_hash.sha256.convert(baseKey).toString();

  /// Record the base key of a session just made from an incoming prekey message,
  /// with the message it [opened] (F-14: a later copy of it is a plain duplicate).
  void _recordBaseKey(String sessionKey, DoubleRatchetSession session, {required EncryptedMessage opened}) {
    final baseKey = session.remoteBaseKey;
    if (baseKey == null) return;
    final list = _retainedBaseKeys.putIfAbsent(sessionKey, () => []);
    list.add(_RetainedBaseKey(hash: _baseKeyHash(baseKey), createdAt: clock())..remember(_messageDigest(opened)));
    _purgeExpiredBaseKeys();
  }

  /// F-14 (R-09): what names one prekey message under its base key — its ratchet key, counters and ciphertext.
  static String _messageDigest(EncryptedMessage m) {
    final counters = ByteData(8)
      ..setUint32(0, m.messageNumber)
      ..setUint32(4, m.previousChainLength);
    return crypto_hash.sha256
        .convert([...m.ratchetPublicKey, ...counters.buffer.asUint8List(), ...m.ciphertext])
        .toString();
  }

  /// A session is leaving the active list or the archive: inside its base key's
  /// retention, its state is kept here.
  void _retainLeaving(String sessionKey, Map<String, dynamic> sessionJson) {
    final hex = sessionJson['remoteBaseKey'];
    if (hex is! String) return;
    final hash = _baseKeyHash(_hexToBytes(hex));
    final entry = _retainedBaseKeys[sessionKey]?.where((e) => e.hash == hash).firstOrNull;
    if (entry == null || entry.expired(_baseKeyRetention, clock())) return;
    entry.sessionJson = Map<String, dynamic>.from(sessionJson);
    final kept = _retainedBaseKeys[sessionKey]!.where((e) => e.sessionJson != null).toList();
    // Storage guard: the oldest states beyond the cap keep only their hash —
    // that base key's prekey messages are then dropped as duplicates.
    for (var i = 0; i < kept.length - _maxRetainedBaseKeyStates; i++) {
      kept[i].sessionJson = null;
      kept[i].hashOnly = true;
    }
  }

  void _purgeExpiredBaseKeys() {
    final empty = <String>[];
    for (final entry in _retainedBaseKeys.entries) {
      entry.value.removeWhere((e) => e.expired(_baseKeyRetention, clock()));
      if (entry.value.isEmpty) empty.add(entry.key);
    }
    for (final key in empty) {
      _retainedBaseKeys.remove(key);
    }
  }

  /// The prekey message with base key [baseKey] arrived again (or for the
  /// first time after its state was made): only that state may open it.
  /// Returns the plaintext, or throws [DuplicatePreKeyMessageException] —
  /// never a new session, a reset or a receipt (design §1.3-5). Null when no
  /// state was ever made from this base key (the caller goes on as usual).
  ///
  /// F-14 (R-09): the exception says whether this exact message was seen under
  /// the base key before (opened, or already reported lost) — a plain copy,
  /// dropped silently — or not: a real message the state could not open (out
  /// of order past the skipped-key window, a state kept only as its hash), which
  /// the caller shows as lost. Either way it is remembered, so it is shown once.
  Uint8List? _decryptWithBaseKeyState(
    String sessionKey,
    Uint8List baseKey,
    EncryptedMessage encrypted,
    Uint8List certifiedIdentityKey,
  ) {
    final hash = _baseKeyHash(baseKey);
    final entry = _retainedBaseKeys[sessionKey]
        ?.where((e) => e.hash == hash && !e.expired(_baseKeyRetention, clock()))
        .firstOrNull;
    if (entry == null) return null;
    bool same(Uint8List? k) => k != null && _baseKeyHash(k) == hash;
    final digest = _messageDigest(encrypted);
    if (entry.seen.contains(digest)) throw const DuplicatePreKeyMessageException(alreadySeen: true);
    // From here the message is remembered whatever happens to it.
    entry.remember(digest);

    // Active: the state itself, with snapshot / restore on failure.
    final active = _sessions[sessionKey];
    if (active != null) {
      final i = active.indexWhere((s) => same(s.remoteBaseKey));
      if (i >= 0) {
        // _trialDecrypt restores a failed trial inside the list it is given:
        // the restored state goes back in place — the live list, not only a
        // throw-away one (the ratchet moves before the AEAD check, so a
        // replayed prekey message left the live session broken).
        final probe = [active[i]];
        final _TrialDecryptResult? result;
        try {
          result = _trialDecrypt(probe, encrypted, certifiedIdentityKey);
        } on DuplicateMessageException {
          active[i] = probe.single;
          throw const DuplicatePreKeyMessageException(alreadySeen: true);
        }
        active[i] = probe.single;
        if (result != null) {
          _markMostRecentlyUsed(sessionKey, active[i]);
          return result.plaintext;
        }
        throw const DuplicatePreKeyMessageException(alreadySeen: false);
      }
    }
    // Archived.
    final archived = _archivedSessions[sessionKey];
    if (archived != null) {
      for (var i = archived.length - 1; i >= 0; i--) {
        final hex = archived[i].sessionJson['remoteBaseKey'];
        if (hex is! String || _baseKeyHash(_hexToBytes(hex)) != hash) continue;
        final session = DoubleRatchetSession.fromJson(archived[i].sessionJson);
        if (!_sessionIsCertified(session, certifiedIdentityKey)) throw const DuplicatePreKeyMessageException(alreadySeen: false);
        try {
          final plaintext = session.decrypt(encrypted);
          archived[i] = _ArchivedSessionEntry(sessionJson: session.toJson(), archivedAt: archived[i].archivedAt);
          return plaintext;
        } on DuplicateMessageException {
          throw const DuplicatePreKeyMessageException(alreadySeen: true);
        } catch (_) {
          throw const DuplicatePreKeyMessageException(alreadySeen: false);
        }
      }
    }
    // Retained here after it left both.
    final json = entry.sessionJson;
    if (json != null) {
      final session = DoubleRatchetSession.fromJson(json);
      if (!_sessionIsCertified(session, certifiedIdentityKey)) throw const DuplicatePreKeyMessageException(alreadySeen: false);
      try {
        final plaintext = session.decrypt(encrypted);
        entry.sessionJson = session.toJson();
        return plaintext;
      } on DuplicateMessageException {
        throw const DuplicatePreKeyMessageException(alreadySeen: true);
      } catch (_) {
        throw const DuplicatePreKeyMessageException(alreadySeen: false);
      }
    }
    throw const DuplicatePreKeyMessageException(alreadySeen: false);
  }

  /// Archive all sessions for [recipientId]:[deviceId] instead of deleting.
  /// The archived sessions are kept for [_archiveTtl] to decrypt in-flight
  /// messages that were encrypted under the old ratchet state.
  ///
  /// After archiving, the active session list for this peer is cleared,
  /// ready for a fresh X3DH session to be created by the caller.
  Future<void> archiveSession(String recipientId, String deviceId) async {
    final sessionKey = '$recipientId:$deviceId';
    final activeSessions = _sessions.remove(sessionKey);
    if (activeSessions == null || activeSessions.isEmpty) {
      debugPrint('[SignalProtocolService] archiveSession: no active sessions '
          'for ${_maskSessionKey(sessionKey)} — nothing to archive');
      return;
    }

    final now = DateTime.now();
    final archived = _archivedSessions.putIfAbsent(sessionKey, () => []);
    for (final session in activeSessions) {
      archived.add(_ArchivedSessionEntry(
        sessionJson: session.toJson(),
        archivedAt: now,
      ));
    }
    // Per-peer cap: keep only the 5 most recent entries
    const maxArchivedPerPeer = 5;
    if (archived.length > maxArchivedPerPeer) {
      for (final dropped in archived.sublist(0, archived.length - maxArchivedPerPeer)) {
        _retainLeaving(sessionKey, dropped.sessionJson);
      }
      archived.removeRange(0, archived.length - maxArchivedPerPeer);
    }

    debugPrint('[SignalProtocolService] Archived ${activeSessions.length} '
        'sessions for ${_maskSessionKey(sessionKey)} (total archived: ${archived.length})');

    // Cleanup expired entries across all peers while we're at it
    _cleanupExpiredArchives();
  }

  /// Archive the sessions with EVERY device of [recipientId] (see
  /// [archiveSession]) — for when the device id the peer now uses is not
  /// known. Returns how many devices had sessions. A snowId has a fixed
  /// length, so the prefix matches that account only.
  Future<int> archiveSessionsOf(String recipientId) async {
    final prefix = '$recipientId:';
    final keys = [
      for (final key in _sessions.keys)
        if (key.startsWith(prefix)) key,
    ];
    for (final key in keys) {
      await archiveSession(recipientId, key.substring(prefix.length));
    }
    return keys.length;
  }

  /// Purge archived sessions older than [_archiveTtl].
  /// Called on archive, on load, and can be called periodically.
  void _cleanupExpiredArchives() {
    final now = DateTime.now();
    final expiredKeys = <String>[];
    for (final entry in _archivedSessions.entries) {
      for (final a in entry.value) {
        if (now.difference(a.archivedAt) > _archiveTtl) _retainLeaving(entry.key, a.sessionJson);
      }
      entry.value.removeWhere(
        (a) => now.difference(a.archivedAt) > _archiveTtl,
      );
      if (entry.value.isEmpty) {
        expiredKeys.add(entry.key);
      }
    }
    for (final key in expiredKeys) {
      _archivedSessions.remove(key);
    }
    if (expiredKeys.isNotEmpty) {
      debugPrint('[SignalProtocolService] Purged archived sessions for '
          '${expiredKeys.length} peers (TTL expired)');
    }
  }

  /// Try decrypting [encrypted] using archived sessions for [sessionKey].
  /// Uses snapshot/restore to avoid corrupting archived session state on
  /// failed attempts. Returns the plaintext on success, null if no archived
  /// session could decrypt. Only sessions whose remote identity key is
  /// [certifiedIdentityKey] are tried (A-14).
  Uint8List? _tryDecryptFromArchive(
    String sessionKey,
    EncryptedMessage encrypted,
    Uint8List certifiedIdentityKey,
  ) {
    final archived = _archivedSessions[sessionKey];
    if (archived == null || archived.isEmpty) return null;

    for (var i = archived.length - 1; i >= 0; i--) {
      final entry = archived[i];
      try {
        final session = DoubleRatchetSession.fromJson(entry.sessionJson);
        if (!_sessionIsCertified(session, certifiedIdentityKey)) continue;
        final plaintext = session.decrypt(encrypted);
        // Success — update the archived entry's session state (ratchet advanced)
        archived[i] = _ArchivedSessionEntry(
          sessionJson: session.toJson(),
          archivedAt: entry.archivedAt,
        );
        debugPrint('[SignalProtocolService] Decrypted using archived session '
            'for ${_maskSessionKey(sessionKey)} (archived ${DateTime.now().difference(entry.archivedAt).inSeconds}s ago)');
        return plaintext;
      } on DuplicateMessageException {
        // Sealed Sender v3 design §7.2: this session's own chain has seen the message — a copy. Stop here
        // (libsignal session_management.rs): no other session may open it, and it is no failure.
        rethrow;
      } catch (_) {
        // This archived session couldn't decrypt — try next
        continue;
      }
    }
    return null;
  }

  /// Local identity key pair (X25519).
  X25519KeyPair? _identityKeyPair;

  /// Whether an identity key pair has been loaded or generated.
  bool get hasIdentityKey => _identityKeyPair != null;

  /// X25519 identity public key (for comparison).
  Uint8List? get identityPublicKey =>
      _identityKeyPair != null ? Uint8List.fromList(_identityKeyPair!.publicKey) : null;

  /// This device's identity for Sealed Sender seal / unseal — its public key and DH with it. The private key
  /// never leaves this service (Sealed Sender v3 design §4). Null before the identity exists.
  SealingIdentity? get sealingIdentity {
    final pair = _identityKeyPair;
    return pair == null ? null : _ServiceSealingIdentity(pair);
  }

  /// Remote identity keys learned during X3DH session establishment.
  /// Key: recipientSnowchatId → their X25519 identity public key (32 bytes).
  /// Used by Sealed Sender seal() to encrypt the outer envelope.
  final Map<String, Uint8List> _remoteIdentityKeys = {};

  /// Get a remote peer's X25519 identity public key (learned during session creation).
  Uint8List? getRemoteIdentityKey(String recipientId) =>
      _remoteIdentityKeys[recipientId];

  /// B-2: our own Identity Binding, embedded in every type-2 (PreKey) message
  /// so the receiver can verify us offline. Installed by SignalSessionManager.
  LocalIdentityBinding? _localBinding;

  /// Install (or clear) our binding. Only embedded while it covers the
  /// current identity + Ed keys (a stale binding is never sent).
  void setLocalIdentityBinding(LocalIdentityBinding? binding) {
    _localBinding = binding;
  }

  LocalIdentityBinding? get localIdentityBinding => _localBinding;

  /// Access Ed25519 signing seed (for secure storage backup).
  Uint8List? get signingKeySeed => _identitySigningKeySeed;

  /// Access Ed25519 verify key (for secure storage backup).
  Uint8List? get verifyKey => _identityVerifyKey;

  /// Access registration ID (for secure storage backup).
  int? get registrationId => _registrationId;

  /// Restore identity key pair from external storage (secure storage).
  void setIdentityKeyPair(Uint8List publicKey, Uint8List privateKey) {
    _identityKeyPair = X25519KeyPair(
      publicKey: publicKey,
      privateKey: privateKey,
    );
  }

  /// Restore registration ID from external storage.
  void setRegistrationId(int id) {
    _registrationId = id;
  }

  /// Clear all sessions (but keep PreKeys for incoming prekey messages).
  /// Called when identity keys change and all sessions become invalid.
  void clearAllSessions() {
    _sessions.clear();
    _archivedSessions.clear();
    _retainedBaseKeys.clear();
    _clearOpenedJournal();
    // Do NOT clear _signedPreKeys and _oneTimePreKeys — they are needed
    // by _deriveReceivedSession() to process incoming prekey messages.
    debugPrint('[SignalProtocolService] All sessions cleared (prekeys kept)');
  }

  /// Drop this device's Signal identity from memory: the X25519 pair and the
  /// Ed25519 signing key (both zeroed), the registration id, every signed and
  /// one-time prekey with its acceptance record, every session and the peer
  /// keys learned from them, our binding, and the store key derived from the
  /// old private key. The next [generateIdentityKeyPair] makes each of them
  /// anew — it reuses an Ed25519 key only while one is held here.
  ///
  /// W-21: an identity deleted with its account must not leave its Ed25519 key
  /// to the next account made on this install (the directory would link the
  /// two). W-20 D1: an identity key another account holds is replaced.
  void clearIdentity() {
    clearAllSessions();
    _remoteIdentityKeys.clear();
    _signedPreKeys.clear();
    _spkAcceptedAtMs.clear();
    _spkSupersededAtMs.clear();
    _oneTimePreKeys.clear();
    _identityKeyPair?.privateKey.fillRange(0, _identityKeyPair!.privateKey.length, 0);
    _identityKeyPair = null;
    _identitySigningKeySeed?.fillRange(0, _identitySigningKeySeed!.length, 0);
    _identitySigningKeySeed = null;
    _identityVerifyKey = null;
    _registrationId = null;
    _localBinding = null;
    _storeEncryptionKey = null;
    debugPrint('[SignalProtocolService] Identity cleared');
  }

  // ---------------------------------------------------------------------------
  // Phase 6.8: Multi-session helpers
  // ---------------------------------------------------------------------------

  /// Append a new session to the peer's list, evicting oldest if over limit.
  /// Used by both [createSession] (outgoing X3DH) and [_deriveReceivedSession]
  /// (incoming prekey message).
  void _appendSession(String sessionKey, DoubleRatchetSession session) {
    final list = _sessions.putIfAbsent(sessionKey, () => []);
    list.add(session);
    while (list.length > _maxSessionsPerPeer) {
      // LRU eviction (oldest at front); a state made from an incoming prekey
      // message stays retained for its base key's window (§1.3-5).
      _retainLeaving(sessionKey, list.removeAt(0).toJson());
    }
  }

  /// Move [session] to the back of [sessionKey]'s list (most recently used).
  /// Called after a successful encrypt/decrypt so the next encrypt picks it.
  void _markMostRecentlyUsed(String sessionKey, DoubleRatchetSession session) {
    final list = _sessions[sessionKey];
    if (list == null) return;
    if (!list.remove(session)) return;
    list.add(session);
  }

  /// Constant-time byte comparison. Used by Vuln 2 (Stage A) TOFU pin check
  /// so a timing side-channel cannot leak information about which prefix of
  /// a forged identity key matches the pinned one.
  static bool _constantTimeBytesEqual(List<int> a, List<int> b) {
    if (a.length != b.length) return false;
    var diff = 0;
    for (var i = 0; i < a.length; i++) {
      diff |= a[i] ^ b[i];
    }
    return diff == 0;
  }

  /// P1-6 (2026-04-18): mask sessionKey ("recipientId:deviceId") for
  /// log + exception messages so PII (the full SnowChat ID + device ID)
  /// does not leak into stack traces, crash reports, or device logs.
  ///
  /// Format: first 8 chars + "..." + last 4 chars. SnowChat IDs are
  /// 36 chars ("snow" + 32 hex), so the prefix preserves enough to
  /// distinguish peers in a small contact set without exposing the
  /// full identifier. Device IDs (typically UUID v4) are reduced to
  /// the last segment.
  ///
  /// Example: "snowabcdef0123456789...:deviceXYZ" → "snowabcd...eXYZ"
  static String _maskSessionKey(String sessionKey) {
    if (sessionKey.length <= 12) return sessionKey;
    return '${sessionKey.substring(0, 8)}...${sessionKey.substring(sessionKey.length - 4)}';
  }

  // ---------------------------------------------------------------------------
  // B-2 Identity Binding v1 — admission + bound-session enforcement
  // ---------------------------------------------------------------------------

  /// Send-side admission for the bundle of [snowId]:[deviceId].
  Future<AdmittedIdentity> _admitForSend({
    required String snowId,
    required String deviceId,
    required Uint8List identityKey,
    required Uint8List ed25519,
    required Map<String, dynamic> bundle,
  }) async {
    final store = _identityStore;
    final admission = IdentityAdmission(store);
    try {
      if (bundle['identityBindingUnparseable'] == true) {
        throw admission.reject(snowId, IdentityBindingFailure.badFormat);
      }
      final binding = bundle['identityBinding'] as IdentityBinding?;
      final account = bundle['accountPublicKey'] as Uint8List?;
      if (binding != null) {
        final acct = account ?? (await store.get(snowId))?.accountPublicKey;
        if (acct == null) {
          throw admission.reject(snowId, IdentityBindingFailure.badFormat);
        }
        return await admission.admitBound(
          snowId: snowId,
          deviceId: deviceId,
          identityKey: identityKey,
          ed25519: ed25519,
          accountPublicKey: acct,
          epoch: binding.epoch,
          signature: binding.signature,
        );
      }
      throw await admission.refuseUnbound(snowId);
    } on SignalProtocolException {
      rethrow;
    } catch (e) {
      throw SignalProtocolException(
        'Identity store failure for ${_maskSessionKey('$snowId:$deviceId')}: '
        '${e.runtimeType}',
      );
    }
  }

  /// Receive-side admission for a PreKey message: the embedded binding, verified offline. A prekey message without
  /// one is refused at once — every build since 1000 binds its prekey messages, and asking the identity directory
  /// about the sender would tell the server whether this device knows that account (Sealed Sender v3 design
  /// §15.8). Never touches the network.
  Future<AdmittedIdentity> _admitForReceive({
    required String snowId,
    required String sessionDeviceId,
    required String? envelopeDeviceId,
    required _PreKeyMessageData parsed,
  }) async {
    final store = _identityStore;
    final admission = IdentityAdmission(store);
    final headerIk = parsed.identityKey;
    try {
      if (parsed.bindingUnparseable) {
        throw admission.reject(snowId, IdentityBindingFailure.badFormat);
      }
      final emb = parsed.binding;
      if (emb != null) {
        // The binding must name the device the envelope / sealed certificate
        // names. When the transport carried no deviceId there is nothing to
        // compare against; the signature + epoch latch still apply.
        if (envelopeDeviceId != null &&
            envelopeDeviceId.isNotEmpty &&
            emb.deviceId != envelopeDeviceId) {
          throw admission.reject(snowId, IdentityBindingFailure.deviceMismatch);
        }
        // The signature is checked over the X3DH HEADER IK: a header carrying
        // any other IK than the one the account signed fails here.
        return await admission.admitBound(
          snowId: snowId,
          deviceId: emb.deviceId,
          identityKey: headerIk,
          ed25519: emb.ed25519,
          accountPublicKey: emb.accountPublicKey,
          epoch: emb.epoch,
          signature: emb.signature,
        );
      }

      // No embedded binding: refused (downgrade when latched, else binding
      // required) — no directory lookup.
      throw await admission.refuseUnbound(snowId);
    } on SignalProtocolException {
      rethrow;
    } catch (e) {
      throw SignalProtocolException(
        'Identity store failure for ${_maskSessionKey('$snowId:$sessionDeviceId')}: '
        '${e.runtimeType}',
      );
    }
  }

  /// §5.6: if [snowId] is bound, purge every session (active + archived)
  /// whose remote IK differs from the bound IK. Returns the purge count.
  /// Store read failures are non-fatal here (nothing is purged).
  Future<int> enforceBoundSessions(String snowId) async {
    final store = _identityStore;
    try {
      final rec = await store.get(snowId);
      if (rec == null || !rec.bound || rec.identityKey == null) return 0;
      if (!_hasSessionsNotMatching(snowId, rec.identityKey!)) return 0;
      // Destructive path: confirm against storage, not the in-memory cache —
      // another isolate may have accepted a newer bound identity.
      final fresh = await store.getFresh(snowId);
      if (fresh == null || !fresh.bound || fresh.identityKey == null) return 0;
      return _purgeSessionsNotMatching(snowId, fresh.identityKey!);
    } catch (e) {
      debugPrint('[SignalProtocolService] enforceBoundSessions skipped: '
          '${e.runtimeType}');
      return 0;
    }
  }

  /// Whether a session's stored remote IK is the bound IK. A session with no
  /// stored remote IK does not match: every session made or restored by this
  /// build stores it (createSession / _receiveSession, toJson / fromJson);
  /// only sessions from before identity bindings lacked it.
  static bool _sessionMatchesBound(Uint8List? sessionIk, Uint8List boundIk) =>
      sessionIk != null && _constantTimeBytesEqual(sessionIk, boundIk);

  bool _hasSessionsNotMatching(String snowId, Uint8List boundIk) {
    final prefix = '$snowId:';
    for (final e in _sessions.entries) {
      if (!e.key.startsWith(prefix)) continue;
      for (final sess in e.value) {
        if (!_sessionMatchesBound(sess.remoteIdentityKey, boundIk)) {
          return true;
        }
      }
    }
    for (final e in _archivedSessions.entries) {
      if (!e.key.startsWith(prefix)) continue;
      for (final a in e.value) {
        final hex = a.sessionJson['remoteIdentityKey'];
        if (!_sessionMatchesBound(
            hex is String ? _hexToBytes(hex) : null, boundIk)) {
          return true;
        }
      }
    }
    return false;
  }

  /// §5.6 purge for a bound peer: every session (active or archived) whose
  /// stored remote IK is not the bound IK is removed.
  int _purgeSessionsNotMatching(String snowId, Uint8List boundIk) {
    final prefix = '$snowId:';
    var removed = 0;
    for (final key in _sessions.keys.toList()) {
      if (!key.startsWith(prefix)) continue;
      final list = _sessions[key]!;
      final before = list.length;
      list.removeWhere(
          (sess) => !_sessionMatchesBound(sess.remoteIdentityKey, boundIk));
      removed += before - list.length;
      if (list.isEmpty) _sessions.remove(key);
    }
    for (final key in _archivedSessions.keys.toList()) {
      if (!key.startsWith(prefix)) continue;
      final list = _archivedSessions[key]!;
      final before = list.length;
      list.removeWhere((a) {
        final hex = a.sessionJson['remoteIdentityKey'];
        return !_sessionMatchesBound(
            hex is String ? _hexToBytes(hex) : null, boundIk);
      });
      removed += before - list.length;
      if (list.isEmpty) _archivedSessions.remove(key);
    }
    if (removed > 0) {
      _remoteIdentityKeys[snowId] = Uint8List.fromList(boundIk);
      debugPrint('[SignalProtocolService] Purged $removed session(s) not '
          'matching the bound identity of ${_maskSessionKey(prefix)}');
    }
    return removed;
  }

  /// Try every session in [sessions] (newest first) to decrypt [encrypted].
  /// Uses snapshot/restore via [DoubleRatchetSession.toJson]/[fromJson] to
  /// roll back state mutations from failed attempts — critical because
  /// [DoubleRatchetSession.decrypt] mutates rootKey, chain keys, ratchet
  /// keypair, and message numbers during DH ratchet steps.
  ///
  /// Returns [_TrialDecryptResult] on success or null if no session worked.
  _TrialDecryptResult? _trialDecrypt(
    List<DoubleRatchetSession> sessions,
    EncryptedMessage encrypted,
    Uint8List certifiedIdentityKey,
  ) {
    for (var i = sessions.length - 1; i >= 0; i--) {
      final session = sessions[i];
      // A-14: a session with another identity is never tried — its ratchet
      // does not move for a message it must not open.
      if (!_sessionIsCertified(session, certifiedIdentityKey)) continue;
      final snapshot = session.toJson();
      try {
        final plaintext = session.decrypt(encrypted);
        return _TrialDecryptResult(session, plaintext);
      } on DuplicateMessageException {
        // Sealed Sender v3 design §7.2: a copy of a message this session already opened. The check runs before
        // the ratchet moves; restore anyway, then stop — the message is this session's, and it is no failure.
        sessions[i] = DoubleRatchetSession.fromJson(snapshot);
        rethrow;
      } catch (_) {
        // Restore the mutated state in-place. The freshly deserialized
        // instance replaces the corrupted one at the same index.
        sessions[i] = DoubleRatchetSession.fromJson(snapshot);
        continue;
      }
    }
    return null;
  }

  /// A-14 (SC-32): whether [session] was established with the identity the
  /// sealed sender certificate vouches for — its remote X25519 identity key
  /// equals [certifiedIdentityKey] (constant time). A session without a
  /// stored remote identity key never qualifies.
  static bool _sessionIsCertified(
    DoubleRatchetSession session,
    Uint8List certifiedIdentityKey,
  ) {
    final ik = session.remoteIdentityKey;
    return ik != null &&
        ik.length == certifiedIdentityKey.length &&
        _constantTimeBytesEqual(ik, certifiedIdentityKey);
  }

  /// Generate Ed25519 signing key ONLY if missing. Does NOT touch _identityKeyPair.
  void generateSigningKeyIfMissing() {
    if (_identitySigningKeySeed != null) return;
    final signingKey = ed.SigningKey.generate();
    _identitySigningKeySeed = Uint8List.fromList(signingKey.seed);
    _identityVerifyKey = Uint8List.fromList(signingKey.verifyKey.toList());
    _registrationId ??= _rng.nextInt(0xFFFF);
  }

  /// Ed25519 identity key seed (for signing prekeys).
  Uint8List? _identitySigningKeySeed;

  /// Ed25519 identity public key (for prekey bundle).
  Uint8List? _identityVerifyKey;

  /// Generated signed prekeys (private keys kept for session establishment).
  final Map<int, SignedPreKey> _signedPreKeys = {};

  /// SC-38 §1.3-4: when the server accepted each signed prekey (POST
  /// /keys/prekeys answered 200), and when a later one was accepted — the
  /// private key of a superseded signed prekey is deleted [_spkRetireAfter]
  /// after that. Without it every old private key stays, and a recorded
  /// OPK-less first message plus a later device extraction would open.
  final Map<int, int> _spkAcceptedAtMs = {};
  final Map<int, int> _spkSupersededAtMs = {};
  static const Duration _spkRetireAfter = Duration(days: 30);

  /// The server accepted signed prekey [keyId] at [at]: every other signed
  /// prekey not yet superseded is superseded now.
  void markSignedPreKeyAccepted(int keyId, DateTime at) {
    final ms = at.millisecondsSinceEpoch;
    _spkAcceptedAtMs[keyId] = ms;
    for (final id in _signedPreKeys.keys) {
      if (id != keyId) _spkSupersededAtMs.putIfAbsent(id, () => ms);
    }
  }

  /// When the newest accepted signed prekey was accepted (null: none recorded).
  DateTime? get lastSignedPreKeyAcceptedAt {
    if (_spkAcceptedAtMs.isEmpty) return null;
    return DateTime.fromMillisecondsSinceEpoch(_spkAcceptedAtMs.values.reduce(max));
  }

  /// Delete the private keys of signed prekeys superseded more than
  /// [_spkRetireAfter] before [now]. Returns how many went; the caller saves
  /// the store.
  int retireSignedPreKeys(DateTime now) {
    final cutoff = now.subtract(_spkRetireAfter).millisecondsSinceEpoch;
    final retired = [
      for (final e in _spkSupersededAtMs.entries)
        if (e.value < cutoff) e.key,
    ];
    for (final id in retired) {
      _signedPreKeys.remove(id);
      _spkSupersededAtMs.remove(id);
      _spkAcceptedAtMs.remove(id);
    }
    return retired.length;
  }

  /// Archive the sessions with every peer (see [archiveSession]). Returns how
  /// many peer devices had sessions.
  Future<int> archiveAllSessions() async {
    final keys = _sessions.keys.toList();
    for (final key in keys) {
      final i = key.lastIndexOf(':');
      if (i <= 0) continue;
      await archiveSession(key.substring(0, i), key.substring(i + 1));
    }
    return keys.length;
  }

  /// Generated one-time prekeys (private keys kept for session establishment).
  final Map<int, OneTimePreKey> _oneTimePreKeys = {};

  /// Public key of the locally-held signed prekey [keyId], or null if we do not
  /// hold its private key. Used by SPK self-heal to reconcile the local store
  /// against the server's advertised signed prekey (compare-by-pubkey).
  Uint8List? signedPreKeyPublicKey(int keyId) => _signedPreKeys[keyId]?.publicKey;

  /// Whether any signed prekey private key is held locally (old-server fallback
  /// signal for SPK self-heal).
  bool get hasAnySignedPreKey => _signedPreKeys.isNotEmpty;

  /// Registration ID for this device.
  int? _registrationId;

  /// Random generator for registration IDs.
  static final _rng = Random.secure();

  /// B-2: verified identity store. Required: every session goes through
  /// identity admission — there is no configuration without it.
  final VerifiedIdentityStore _identityStore;

  /// SC-43 §2.5: whether this user chose [snowId] on this device (friend
  /// request, a 1:1 message written, safety number verified) — the only
  /// accounts automatic recovery may answer.
  Future<bool> isVouched(String snowId) => _identityStore.isVouched(snowId);

  SignalProtocolService({
    bool? useMockFallback,
    required VerifiedIdentityStore identityStore,
  }) : _identityStore = identityStore;

  VerifiedIdentityStore get identityStore => _identityStore;

  // ---------------------------------------------------------------------------
  // Key Management
  // ---------------------------------------------------------------------------

  /// Generate a new X25519 identity key pair.
  /// Also generates an Ed25519 signing key for prekey signatures.
  ///
  /// Returns { 'publicKey': Uint8List, 'privateKey': Uint8List }.
  Future<Map<String, dynamic>> generateIdentityKeyPair() async {
    _identityKeyPair = X25519KeyPair.generate();
    _registrationId ??= _rng.nextInt(0xFFFF);

    // Also generate an Ed25519 key pair for signing prekeys.
    // In production, this would be the user's identity Ed25519 key from
    // key_derivation.dart — but for the Signal layer we generate a fresh one.
    // The caller (IdentityManager) can override with setSigningKey().
    if (_identitySigningKeySeed == null) {
      final signingKey = ed.SigningKey.generate();
      _identitySigningKeySeed = Uint8List.fromList(signingKey.seed);
      _identityVerifyKey =
          Uint8List.fromList(signingKey.verifyKey.toList());
    }

    return {
      'publicKey': Uint8List.fromList(_identityKeyPair!.publicKey),
      'privateKey': Uint8List.fromList(_identityKeyPair!.privateKey),
    };
  }

  /// Set the Ed25519 signing key seed from the user's identity (from KeyDerivation).
  /// Call this after identity creation to link the Signal keys to the user identity.
  void setSigningKey(Uint8List ed25519Seed, Uint8List ed25519PublicKey) {
    _identitySigningKeySeed = Uint8List.fromList(ed25519Seed);
    _identityVerifyKey = Uint8List.fromList(ed25519PublicKey);
  }

  /// Generate a signed pre-key with the given [keyId].
  /// Returns { 'keyId': int, 'publicKey': Uint8List, 'signature': Uint8List }.
  Future<Map<String, dynamic>> generateSignedPreKey(int keyId) async {
    _ensureIdentity();

    final spk = PreKeyGenerator.generateSignedPreKey(
      keyId,
      _identitySigningKeySeed!,
    );
    _signedPreKeys[keyId] = spk;

    return {
      'keyId': keyId,
      'publicKey': Uint8List.fromList(spk.publicKey),
      'signature': Uint8List.fromList(spk.signature),
    };
  }

  /// Generate a batch of one-time pre-keys starting from [startId].
  /// Returns a list of { 'keyId': int, 'publicKey': Uint8List }.
  ///
  /// Perf: The X25519 keypair generation loop (~7.9s for 100 keys on
  /// Galaxy S25 FE) is offloaded to an Isolate via `compute()` so the main
  /// isolate stays responsive — critical during restore/register where the
  /// user is about to interact with the PIN setup screen.
  /// Sealed Sender v3 design §15.3 — plaintexts of 1:1 messages opened but not yet committed by the queue, keyed by
  /// the hex SHA-256 of the sealed envelope's ephemeral key. Saved with the ratchet state (saveSessionStore); an
  /// entry goes when the queue has stored the result ([forgetOpened]), after [openedJournalLifetimeMs], or beyond
  /// [openedJournalMax] entries or [openedJournalMaxBytes] bytes (oldest first). A dropped plaintext is zeroed.
  final Map<String, ({Uint8List plaintext, int keptAtMs})> _openedJournal = {};

  /// The plaintext bytes the journal holds (F-11 cap).
  int _openedJournalBytes = 0;

  /// Entries kept at most.
  static const int openedJournalMax = 2000;

  /// Plaintext bytes kept at most (F-11): a sender cannot grow the session store — saved whole on every write — past
  /// this. A plaintext larger than it is not kept (a copy of its message then reads as a plain duplicate).
  static const int openedJournalMaxBytes = 4 * 1024 * 1024;

  /// How long an entry is kept: the largest Sealed Sender window (8 days). The journal bridges "decrypted" and
  /// "stored"; a redelivery older than the window is refused by unseal anyway.
  static const int openedJournalLifetimeMs = sealedMaxWindowMs;

  /// The buffer the journal holds for [key] itself (not a copy) — tests check that a dropped one is zeroed.
  @visibleForTesting
  Uint8List? debugOpenedBuffer(Uint8List key) => _openedJournal[_bytesToHex(key)]?.plaintext;

  void _keepOpened(Uint8List key, Uint8List plaintext) {
    final nowMs = clock().millisecondsSinceEpoch;
    _purgeOpenedJournal(nowMs);
    final hex = _bytesToHex(key);
    _dropOpened(hex);
    if (plaintext.length > openedJournalMaxBytes) return;
    _openedJournal[hex] = (plaintext: Uint8List.fromList(plaintext), keptAtMs: nowMs);
    _openedJournalBytes += plaintext.length;
    _enforceOpenedJournalCaps();
  }

  /// Drop the entry [hex], zeroing its plaintext. Returns whether there was one.
  bool _dropOpened(String hex) {
    final gone = _openedJournal.remove(hex);
    if (gone == null) return false;
    _openedJournalBytes -= gone.plaintext.length;
    gone.plaintext.fillRange(0, gone.plaintext.length, 0);
    return true;
  }

  /// Drop every entry, zeroing the plaintexts (A4).
  void _clearOpenedJournal() {
    for (final e in _openedJournal.values) {
      e.plaintext.fillRange(0, e.plaintext.length, 0);
    }
    _openedJournal.clear();
    _openedJournalBytes = 0;
  }

  void _enforceOpenedJournalCaps() {
    while (_openedJournal.length > openedJournalMax || _openedJournalBytes > openedJournalMaxBytes) {
      _dropOpened(_openedJournal.keys.first);
    }
  }

  void _purgeOpenedJournal(int nowMs) {
    final expired = [
      for (final e in _openedJournal.entries)
        if (nowMs - e.value.keptAtMs >= openedJournalLifetimeMs) e.key,
    ];
    expired.forEach(_dropOpened);
  }

  /// The kept plaintext of the envelope whose ephemeral-key hash is [key], or null.
  Uint8List? openedFor(Uint8List key) {
    _purgeOpenedJournal(clock().millisecondsSinceEpoch);
    final entry = _openedJournal[_bytesToHex(key)];
    return entry == null ? null : Uint8List.fromList(entry.plaintext);
  }

  /// Drop the kept plaintext of [key] — its result is stored. Returns whether there was one.
  bool forgetOpened(Uint8List key) => _dropOpened(_bytesToHex(key));

  /// Whether the one-time prekey [keyId] is still held (Sealed Sender v3 design §8: it goes only when the first
  /// message that used it decrypts).
  @visibleForTesting
  bool hasOneTimePreKey(int keyId) => _oneTimePreKeys.containsKey(keyId);

  Future<List<Map<String, dynamic>>> generateOneTimePreKeys(
    int startId,
    int count,
  ) async {
    // Offload CPU-bound keygen to background isolate. pinenacl X25519KeyPair
    // and our OneTimePreKey class are both serializable across the isolate
    // boundary (primitive fields + Uint8List).
    final opks = await compute(
      generateOneTimePreKeysIsolateWorker,
      (startId, count),
    );

    final result = <Map<String, dynamic>>[];
    for (final opk in opks) {
      _oneTimePreKeys[opk.keyId] = opk;
      result.add({
        'keyId': opk.keyId,
        'publicKey': Uint8List.fromList(opk.publicKey),
      });
    }
    return result;
  }

  /// Build a PreKey bundle suitable for uploading to the server.
  Future<Map<String, dynamic>> getPreKeyBundle() async {
    _ensureIdentity();

    // Use the latest signed prekey
    final latestSpk = _signedPreKeys.values.isNotEmpty
        ? _signedPreKeys.values.last
        : null;

    if (latestSpk == null) {
      throw SignalProtocolException(
        'No signed prekey available. Call generateSignedPreKey() first.',
      );
    }

    return {
      'identityKey': Uint8List.fromList(_identityKeyPair!.publicKey),
      'identityKeyEd25519': _identityVerifyKey != null
          ? Uint8List.fromList(_identityVerifyKey!)
          : null,
      'signedPreKey': {
        'keyId': latestSpk.keyId,
        'publicKey': Uint8List.fromList(latestSpk.publicKey),
        'signature': Uint8List.fromList(latestSpk.signature),
      },
      'registrationId': _registrationId,
    };
  }

  // ---------------------------------------------------------------------------
  // Session Management (X3DH)
  // ---------------------------------------------------------------------------

  /// Create a new session with [recipientId]:[deviceId] using the
  /// provided [preKeyBundle] fetched from the server.
  ///
  /// Performs X3DH as the initiator (Alice).
  Future<void> createSession({
    required String recipientId,
    required String deviceId,
    required Map<String, dynamic> preKeyBundle,
  }) async {
    assert(
      recipientId.length == 36 && recipientId.startsWith('snow'),
      'Invalid SnowChat ID format',
    );
    _ensureIdentity();

    final sessionKey = '$recipientId:$deviceId';

    // Extract keys from prekey bundle
    final remoteIdentityKey = preKeyBundle['identityKey'] as Uint8List;
    final signedPreKeyData =
        preKeyBundle['signedPreKey'] as Map<String, dynamic>;
    final remoteSignedPreKey = signedPreKeyData['publicKey'] as Uint8List;
    final signedPreKeySignature = signedPreKeyData['signature'] as Uint8List;

    // Vuln 2 (Stage A): fail-closed if the remote bundle has no Ed25519
    // identity key. Previously we accepted a missing key as a "DB reset
    // timing gap" — the security agent flagged that as MITM-equivalent
    // because the server can omit the key to bypass signature verification.
    // The server hands out only devices bound to the account key (with their
    // Ed25519 key) since 2026-11-30; a bundle without one is a server that
    // breaks that rule — refuse it.
    final remoteIdentityKeyEd25519 =
        preKeyBundle['identityKeyEd25519'] as Uint8List?;
    if (remoteIdentityKeyEd25519 == null) {
      throw SignalProtocolException(
        'PreKey bundle missing Ed25519 identity key — refusing session '
        'establishment for ${_maskSessionKey(sessionKey)} (fail-closed)',
      );
    }
    final bundle = PreKeyBundle(
      identityKey: remoteIdentityKey,
      signedPreKey: remoteSignedPreKey,
      signedPreKeySignature: signedPreKeySignature,
      signedPreKeyId: signedPreKeyData['keyId'] as int,
      registrationId: preKeyBundle['registrationId'] as int? ?? 0,
    );
    // Ed25519 key present — MUST verify SPK signature (fail-closed on bad sig)
    if (!bundle.verifySignature(remoteIdentityKeyEd25519)) {
      throw SignalProtocolException(
        'Signed prekey signature verification failed for ${_maskSessionKey(sessionKey)}',
      );
    }

    // B-2 Identity Binding v1: admission BEFORE X3DH. A valid account-signed
    // binding (highest-epoch device already selected by the caller) is
    // verified and recorded; a missing binding is refused. The typed failure
    // (IdentityBindingInvalidException) propagates untouched; store IO
    // failures surface as a transient SignalProtocolException.
    final admitted = await _admitForSend(
      snowId: recipientId,
      deviceId: deviceId,
      identityKey: remoteIdentityKey,
      ed25519: remoteIdentityKeyEd25519,
      bundle: preKeyBundle,
    );
    _purgeSessionsNotMatching(recipientId, admitted.identityKey);

    // Extract optional one-time prekey
    Uint8List? remoteOneTimePreKey;
    final opkData = preKeyBundle['oneTimePreKey'] as Map<String, dynamic>?;
    if (opkData != null) {
      remoteOneTimePreKey = opkData['publicKey'] as Uint8List;
    }

    // Perform X3DH
    final x3dhResult = X3DH.initiateSession(
      identityKeyPrivate: _identityKeyPair!.privateKey,
      remoteIdentityKey: remoteIdentityKey,
      remoteSignedPreKey: remoteSignedPreKey,
      remoteOneTimePreKey: remoteOneTimePreKey,
    );

    // Initialize Double Ratchet as sender
    final session = DoubleRatchetSession.initSender(
      x3dhResult.sharedSecret,
      remoteSignedPreKey,
    );

    // Store prekey message metadata for the first encrypted message.
    session.ephemeralPublicKey = x3dhResult.ephemeralPublicKey;
    session.isPreKeySession = true;
    session.preKeySignedPreKeyId = signedPreKeyData['keyId'] as int;
    session.preKeyOneTimePreKeyId = opkData?['keyId'] as int?;
    session.remoteIdentityKey = Uint8List.fromList(remoteIdentityKey);

    // Phase 6.8: append to multi-session list (LRU eviction inside).
    _appendSession(sessionKey, session);

    // Phase 10.1: Cache remote identity key for Sealed Sender seal().
    _remoteIdentityKeys[recipientId] = Uint8List.fromList(remoteIdentityKey);

    debugPrint(
      '[SignalProtocolService] Session created with ${_maskSessionKey(sessionKey)} via X3DH '
      '(total ${_sessions[sessionKey]!.length} for peer)',
    );
  }

  /// Process an incoming pre-key message and establish a session as receiver.
  ///
  /// This is called internally during decryptMessage when messageType == 2.
  ///
  /// B-2: identity admission (binding verification or legacy policy) has
  /// already run in [decryptMessage] BEFORE this method touches any SPK/OPK
  /// material, so an attacker who triggers a rejection cannot burn our OPKs.
  _ReceivedSession _deriveReceivedSession({
    required Uint8List remoteIdentityKey,
    required Uint8List remoteEphemeralKey,
    required int signedPreKeyId,
    int? oneTimePreKeyId,
  }) {
    _ensureIdentity();

    final spk = _signedPreKeys[signedPreKeyId];
    if (spk == null) {
      throw SignalProtocolException(
        'Signed prekey $signedPreKeyId not found',
      );
    }

    // Sealed Sender v3 design §8: the one-time prekey is read here and removed
    // by the caller only once the first message decrypted (libsignal
    // session_management.rs) — a junk prekey message no longer burns it.
    Uint8List? opkPrivate;
    if (oneTimePreKeyId != null) {
      final opk = _oneTimePreKeys[oneTimePreKeyId];
      if (opk != null) {
        opkPrivate = opk.privateKey;
      } else {
        // P0 fail-loud (2026-05-05): the sender's bundle named an OPK we no
        // longer hold. Going ahead with opkPrivate=null silently drops X3DH
        // from 5-DH to 4-DH while the sender still ran the 5-DH path → both
        // sides derive different shared secrets → every message decrypts as
        // garbage. Fail loud instead.
        throw SignalProtocolException(
          'OPK #$oneTimePreKeyId requested by sender but not in local store. '
          'Refusing X3DH 4-DH fallthrough — would yield mismatched shared secret.',
        );
      }
    }

    final sharedSecret = X3DH.receiveSession(
      identityKeyPrivate: _identityKeyPair!.privateKey,
      signedPreKeyPrivate: spk.privateKey,
      oneTimePreKeyPrivate: opkPrivate,
      remoteIdentityKey: remoteIdentityKey,
      remoteEphemeralKey: remoteEphemeralKey,
    );

    final session = DoubleRatchetSession.initReceiver(
      sharedSecret,
      spk.privateKey,
      spk.publicKey,
    )
      ..remoteIdentityKey = Uint8List.fromList(remoteIdentityKey)
      ..remoteBaseKey = Uint8List.fromList(remoteEphemeralKey);
    return _ReceivedSession(session, oneTimePreKeyId);
  }

  /// Keep a session derived by [_deriveReceivedSession] whose first message decrypted: append it (existing
  /// sessions are KEPT for in-flight messages of an older shared secret, LRU at the limit), spend its one-time
  /// prekey, cache the peer's identity key for Sealed Sender seal().
  void _adoptReceivedSession(String sessionKey, _ReceivedSession received) {
    _appendSession(sessionKey, received.session);
    final opkId = received.oneTimePreKeyId;
    if (opkId != null) _oneTimePreKeys.remove(opkId);
    final peerId = sessionKey.split(':').first;
    _remoteIdentityKeys[peerId] = Uint8List.fromList(received.session.remoteIdentityKey!);
    debugPrint(
      '[SignalProtocolService] Session received from ${_maskSessionKey(sessionKey)} via X3DH '
      '(total ${_sessions[sessionKey]!.length} for peer)',
    );
  }

  /// Check whether we already have an active session with the given device.
  /// Phase 6.8: returns true if at least one session exists in the peer's list.
  Future<bool> hasSession(String recipientId, String deviceId) async {
    // B-2 §5.6: a session that does not match the peer's bound identity key
    // does not count (it is purged here, so the caller re-runs X3DH).
    await enforceBoundSessions(recipientId);
    final list = _sessions['$recipientId:$deviceId'];
    return list != null && list.isNotEmpty;
  }

  /// Delete ALL sessions for the given device (Phase 6.8: full peer wipe).
  Future<void> deleteSession(String recipientId, String deviceId) async {
    _sessions.remove('$recipientId:$deviceId');
  }

  // ---------------------------------------------------------------------------
  // Message Encryption / Decryption (Double Ratchet)
  // ---------------------------------------------------------------------------

  /// Encrypt [plaintext] for the session with [recipientId]:[deviceId].
  /// Returns { 'ciphertext': Uint8List, 'messageType': int }.
  ///
  /// messageType: 1 = normal ciphertext, 2 = pre-key message (first message).
  ///
  /// IMPORTANT: Never log the plaintext content.
  Future<Map<String, dynamic>> encryptMessage({
    required String recipientId,
    required String deviceId,
    required Uint8List plaintext,
  }) async {
    final sessionKey = '$recipientId:$deviceId';
    // B-2 §5.6 backstop: never encrypt on a session whose remote IK differs
    // from the peer's bound identity key.
    await enforceBoundSessions(recipientId);
    // Phase 6.8: use the most recently used session (list.last).
    final list = _sessions[sessionKey];
    if (list == null || list.isEmpty) {
      throw SignalProtocolException(
        'No session for ${_maskSessionKey(sessionKey)}. Call createSession() first.',
      );
    }
    final session = list.last;

    final encrypted = session.encrypt(plaintext);
    final isPreKey = session.isPreKeySession;

    // B-2: embed our account-signed binding in every PreKey message, but only
    // while it covers our CURRENT identity + Ed keys.
    EmbeddedIdentityBinding? embedded;
    final local = _localBinding;
    final ikNow = _identityKeyPair?.publicKey;
    final edNow = _identityVerifyKey;
    if (isPreKey &&
        local != null &&
        ikNow != null &&
        edNow != null &&
        constantTimeEquals(local.identityKey, ikNow) &&
        constantTimeEquals(local.ed25519, edNow)) {
      embedded = local.embedded;
    }

    // Serialize the encrypted message into a transport format
    final payload = _serializeEncryptedMessage(
      encrypted,
      isPreKey: isPreKey,
      identityKey: isPreKey ? _identityKeyPair?.publicKey : null,
      ephemeralKey: isPreKey ? session.ephemeralPublicKey : null,
      signedPreKeyId: isPreKey ? session.preKeySignedPreKeyId : null,
      oneTimePreKeyId: isPreKey ? session.preKeyOneTimePreKeyId : null,
      identityBinding: embedded,
    );

    // Do NOT clear the prekey state here. libsignal keeps emitting PreKey
    // (type-2) messages until the initiator DECRYPTS an inbound message from the
    // peer (proof the peer bootstrapped the session) — see _clearPrekeyState,
    // called from decryptMessage's inbound-success paths. Clearing after the
    // first SEND (the old behavior) made every later message type-1, so a
    // receive-first peer whose only bootstrap-capable (type-2) message was lost
    // could never establish the inbound session (broke group key delivery and
    // sealed first-contact). Emitting the same X3DH header repeatedly is safe:
    // the receiver consumes the OPK exactly once (decryptMessage trials the
    // existing session before _receiveSession) and the send chain advances
    // normally — only the wire wrapper differs.

    return {
      'ciphertext': payload,
      'messageType': isPreKey ? 2 : 1,
    };
  }

  /// Retire a session's pending-PreKey state once the peer has proven they
  /// bootstrapped it (i.e. we successfully decrypted an INBOUND message on it).
  /// After this, encryptMessage emits normal (type-1) messages for the session.
  /// Idempotent: a no-op on receiver sessions / already-established sessions.
  ///
  /// MUST be called ONLY on the specific session that decrypted the inbound
  /// message (never a blanket clear across a peer's sessions): in a concurrent-
  /// initiation (glare) race, blanket-clearing would flip an initiator session
  /// the peer has not yet received to type-1 and make it permanently
  /// undecryptable.
  void _clearPrekeyState(DoubleRatchetSession session) {
    if (!session.isPreKeySession) return;
    session.isPreKeySession = false;
    session.ephemeralPublicKey = null;
    session.preKeySignedPreKeyId = null;
    session.preKeyOneTimePreKeyId = null;
  }

  /// Decrypt [ciphertext] from [senderId]:[deviceId].
  /// [messageType] indicates the Signal message type
  /// (1 = ciphertext, 2 = pre-key message).
  ///
  /// B-2 receive-side identity verification (type 2), BEFORE any new
  /// session is derived:
  ///  - the sender's embedded binding is verified offline: signature over
  ///    (sender snowId, binding deviceId, epoch, X3DH header IK, binding Ed),
  ///    binding deviceId == [envelopeDeviceId] (envelope / sealed certificate),
  ///    epoch latch. Pass → recorded as bound.
  ///  - no embedded binding: latched peer → rejected (downgrade); otherwise
  ///    [identityDirectoryLookup] (non-consuming GET /keys/identity, cached by
  ///    the caller): a server-held binding for the header IK is verified and
  ///    admitted, anything else is refused.
  /// For a bound peer, sessions whose remote IK differs from the bound IK are
  /// purged before any trial decrypt (§5.6), including archived ones.
  ///
  /// A-14 (SC-32): [certifiedIdentityKey] is the X25519 identity key the
  /// sealed sender certificate vouches for (every inbound 1:1 path is
  /// sealed). Only sessions established with that identity are tried —
  /// active and archived — and a prekey message whose X3DH identity differs
  /// is refused before anything else. A mismatch reads as any other decrypt
  /// failure (`Sealed message rejected` / no session decrypted).
  ///
  /// IMPORTANT: Never log the returned plaintext.
  Future<Uint8List> decryptMessage({
    required String senderId,
    required String deviceId,
    required Uint8List ciphertext,
    required int messageType,
    required Uint8List certifiedIdentityKey,
    String? envelopeDeviceId,
    Uint8List? keepOpenedAs,
  }) async {
    final sessionKey = '$senderId:$deviceId';
    // Sealed Sender v3 design §15.3: the plaintext goes into the opened
    // journal in the same synchronous step as the ratchet state that produced
    // it, so no store snapshot holds the one without the other.
    Uint8List kept(Uint8List plaintext) {
      if (keepOpenedAs != null) _keepOpened(keepOpenedAs, plaintext);
      return plaintext;
    }

    if (messageType == 2) {
      // Phase 6.8: Pre-key message handling.
      // 1. Try every existing session first (snapshot/restore on failure).
      //    Handles the case where the sender retried a prekey msg and we've
      //    already processed it once — the inner message is decryptable by
      //    an existing session.
      // 2. If none works, derive a NEW session via _receiveSession (which
      //    appends, not replaces — see _appendSession). Then try the new
      //    session. If the new session also fails, remove it (broken).
      final parsed = _deserializePreKeyMessage(ciphertext);

      // Sealed Sender Step 9, enforced here as well as by the callers'
      // resolveSealedMessageType(): the X3DH initiator is the certified one.
      if (parsed.identityKey.length != certifiedIdentityKey.length ||
          !_constantTimeBytesEqual(parsed.identityKey, certifiedIdentityKey)) {
        throw SignalProtocolException('Sealed message rejected');
      }

      // B-2: offline admission (embedded binding) — a prekey message without
      // one is refused here.
      final admitted = await _admitForReceive(
        snowId: senderId,
        sessionDeviceId: deviceId,
        envelopeDeviceId: envelopeDeviceId,
        parsed: parsed,
      );
      _purgeSessionsNotMatching(senderId, admitted.identityKey);

      // SC-38 §1.3-5: a state was already made from this base key — only it
      // may open the message; anything it cannot open is a duplicate (a
      // replay, or a copy after the ratchet moved on) and is dropped.
      final byBaseKey = _decryptWithBaseKeyState(
          sessionKey, parsed.ephemeralKey, parsed.encryptedMessage, certifiedIdentityKey);
      if (byBaseKey != null) return kept(byBaseKey);

      final existing = _sessions[sessionKey];
      if (existing != null && existing.isNotEmpty) {
        final result = _trialDecrypt(
            existing, parsed.encryptedMessage, certifiedIdentityKey);
        if (result != null) {
          _markMostRecentlyUsed(sessionKey, result.session);
          // Defensive prekey retire on the specific decrypting session only.
          // In practice this is a no-op: a session that decrypts an INBOUND
          // type-2 is a receiver session (isPreKeySession=false); an initiator
          // prekey session cannot derive the peer's type-2 send chain. Kept for
          // symmetry with the type-1 primary clear below.
          _clearPrekeyState(result.session);
          return kept(result.plaintext);
        }
      }

      // Sealed Sender v3 design §8: from the base-key check above to the end of
      // this branch nothing awaits (the last await is the admission before it) —
      // the base-key check, the trial over the active sessions, the one-time
      // prekey read, the decrypt, the prekey removal and the base-key record are
      // one step, so two first messages of the same base key cannot both make a
      // session.

      // Persistent-PreKey (Tier 2) reset-race guard: a re-sent type-2 can arrive
      // after the peer reset the session and its one-time prekey was already
      // spent by the first copy — deriving then throws (OPK gone). Consult the
      // archive before rethrowing, as type-1 does. Identity rejections never
      // reach this point (admission ran above).
      final _ReceivedSession received;
      try {
        received = _deriveReceivedSession(
          remoteIdentityKey: parsed.identityKey,
          remoteEphemeralKey: parsed.ephemeralKey,
          signedPreKeyId: parsed.signedPreKeyId,
          oneTimePreKeyId: parsed.oneTimePreKeyId,
        );
      } catch (e) {
        final archivedResult =
            _tryDecryptFromArchive(
                sessionKey, parsed.encryptedMessage, certifiedIdentityKey);
        if (archivedResult != null) {
          return kept(archivedResult);
        }
        if (e is SignalProtocolException) rethrow;
        // A1: X3DH refused a key of the header (a small-order point).
        throw MalformedMessageException('Pre-key message carries an invalid X3DH key (${e.runtimeType})');
      }

      try {
        final plaintext = received.session.decrypt(parsed.encryptedMessage);
        _adoptReceivedSession(sessionKey, received);
        _recordBaseKey(sessionKey, received.session, opened: parsed.encryptedMessage);
        return kept(plaintext);
      } catch (_) {
        // The newly derived session cannot decrypt — it was never kept, and its
        // one-time prekey stays. Try archived sessions before giving up.
        final archivedResult =
            _tryDecryptFromArchive(
                sessionKey, parsed.encryptedMessage, certifiedIdentityKey);
        if (archivedResult != null) {
          return kept(archivedResult);
        }
        // A1: typed, never the raw StateError / RangeError / AEAD error of the ratchet.
        throw SignalProtocolException(
          'Pre-key message for ${_maskSessionKey(sessionKey)} did not decrypt '
          '(a new session and every archived session tried)',
          code: prekeyNotDecryptedCode,
        );
      }
    }

    // Normal ciphertext message: trial decrypt across all sessions (MRU first).
    final encrypted = _deserializeNormalMessage(ciphertext);

    // B-2 §5.6: a bound peer's sessions with a different remote IK (active or
    // archived) are purged before decrypting — never used.
    await enforceBoundSessions(senderId);

    final list = _sessions[sessionKey];
    if (list != null && list.isNotEmpty) {
      final result = _trialDecrypt(list, encrypted, certifiedIdentityKey);
      if (result != null) {
        _markMostRecentlyUsed(sessionKey, result.session);
        // Persistent-PreKey (Tier 2) PRIMARY retire point: decrypting an
        // INBOUND normal (type-1) message on this session is proof the peer
        // bootstrapped it and is now sending normal messages — so our initiator
        // prekey session no longer needs to advertise X3DH material. Retire the
        // pending-prekey state on THIS session only (never a blanket per-peer
        // clear: in a glare/concurrent-init race that would flip an initiator
        // session the peer has not yet received to type-1, making it
        // permanently undecryptable). Idempotent no-op on established sessions.
        _clearPrekeyState(result.session);
        return kept(result.plaintext);
      }
    }

    // Phase 10 Mechanism 0: Active sessions failed (or none exist) — try
    // archived sessions as fallback. This handles in-flight messages that
    // were encrypted under a ratchet state that has since been archived
    // due to a session reset.
    final archivedResult =
        _tryDecryptFromArchive(sessionKey, encrypted, certifiedIdentityKey);
    if (archivedResult != null) {
      return kept(archivedResult);
    }

    // Both active and archived sessions failed
    final activeCount = list?.length ?? 0;
    final archivedCount = _archivedSessions[sessionKey]?.length ?? 0;
    throw SignalProtocolException(
      'No session in ${_maskSessionKey(sessionKey)} could decrypt the message '
      '($activeCount active + $archivedCount archived sessions tried).',
    );
  }

  // ---------------------------------------------------------------------------
  // Session Store Persistence
  // ---------------------------------------------------------------------------

  /// Serialize all session state and save to [path].
  /// Persist the session store (identity, prekeys, sessions) to [path],
  /// encrypted at rest. Returns `true` iff the bytes were actually written to
  /// disk. Returns `false` when the store encryption key is not yet set (the
  /// caller must call setStoreEncryptionKey() first) or when the write fails —
  /// this lets persist-before-advertise callers fail closed instead of
  /// uploading prekeys whose private keys never reached disk (INV-2).
  Future<bool> saveSessionStore(String path) async {
    final store = <String, dynamic>{};

    // Phase 6.8: Sessions are now List<DoubleRatchetSession> per peer.
    // Serialize as a JSON array. fromJson handles both legacy (single Map)
    // and new (array) formats for backward compat.
    final sessionsMap = <String, dynamic>{};
    for (final entry in _sessions.entries) {
      sessionsMap[entry.key] =
          entry.value.map((s) => s.toJson()).toList();
    }
    store['sessions'] = sessionsMap;

    // Phase 10 Mechanism 0: Persist archived sessions with archivedAt timestamps.
    // This ensures archived sessions survive app kill/restart within TTL.
    _cleanupExpiredArchives(); // Purge before saving to avoid stale data on disk
    final archivedMap = <String, dynamic>{};
    for (final entry in _archivedSessions.entries) {
      archivedMap[entry.key] = entry.value
          .map((a) => {
                'sessionJson': a.sessionJson,
                'archivedAt': a.archivedAt.millisecondsSinceEpoch,
              })
          .toList();
    }
    if (archivedMap.isNotEmpty) {
      store['archivedSessions'] = archivedMap;
    }

    // SC-38 §1.3-5: base keys of incoming prekey messages, within retention.
    _purgeExpiredBaseKeys();
    final baseKeyMap = <String, dynamic>{};
    for (final entry in _retainedBaseKeys.entries) {
      baseKeyMap[entry.key] = entry.value.map((e) => e.toJson()).toList();
    }
    if (baseKeyMap.isNotEmpty) {
      store['retainedBaseKeys'] = baseKeyMap;
    }

    // Sealed Sender v3 §15.3: the opened journal, with the ratchet state.
    _purgeOpenedJournal(clock().millisecondsSinceEpoch);
    if (_openedJournal.isNotEmpty) {
      store['openedJournal'] = [
        for (final e in _openedJournal.entries)
          {'k': e.key, 'p': base64Encode(e.value.plaintext), 't': e.value.keptAtMs},
      ];
    }

    // Identity
    if (_identityKeyPair != null) {
      store['identityPublicKey'] = _bytesToHex(_identityKeyPair!.publicKey);
      store['identityPrivateKey'] = _bytesToHex(_identityKeyPair!.privateKey);
    }
    if (_identitySigningKeySeed != null) {
      store['identitySigningKeySeed'] = _bytesToHex(_identitySigningKeySeed!);
    }
    if (_identityVerifyKey != null) {
      store['identityVerifyKey'] = _bytesToHex(_identityVerifyKey!);
    }
    store['registrationId'] = _registrationId;

    // Signed prekeys
    final spkMap = <String, dynamic>{};
    for (final entry in _signedPreKeys.entries) {
      spkMap[entry.key.toString()] = {
        'keyId': entry.value.keyId,
        'privateKey': _bytesToHex(entry.value.privateKey),
        'publicKey': _bytesToHex(entry.value.publicKey),
        'signature': _bytesToHex(entry.value.signature),
      };
    }
    store['signedPreKeys'] = spkMap;
    store['signedPreKeyMeta'] = {
      for (final id in {..._spkAcceptedAtMs.keys, ..._spkSupersededAtMs.keys})
        id.toString(): {
          if (_spkAcceptedAtMs[id] != null) 'acceptedAt': _spkAcceptedAtMs[id],
          if (_spkSupersededAtMs[id] != null) 'supersededAt': _spkSupersededAtMs[id],
        },
    };

    // One-time prekeys
    final opkMap = <String, dynamic>{};
    for (final entry in _oneTimePreKeys.entries) {
      opkMap[entry.key.toString()] = {
        'keyId': entry.value.keyId,
        'privateKey': _bytesToHex(entry.value.privateKey),
        'publicKey': _bytesToHex(entry.value.publicKey),
      };
    }
    store['oneTimePreKeys'] = opkMap;

    // Phase 10.1: Remote identity keys for Sealed Sender
    final remoteIdMap = <String, String>{};
    for (final entry in _remoteIdentityKeys.entries) {
      remoteIdMap[entry.key] = _bytesToHex(entry.value);
    }
    store['remoteIdentityKeys'] = remoteIdMap;

    try {
      final jsonBytes = MainIsolateProbe.phaseSync(
          'store.encode', () => Uint8List.fromList(utf8.encode(jsonEncode(store))));
      // Encrypt session store with derived key (Zero-Knowledge: no plaintext on disk)
      if (_storeEncryptionKey != null) {
        final box = nacl_api.SecretBox(_storeEncryptionKey!);
        final nonce = Uint8List(nacl_api.EncryptedMessage.nonceLength);
        final rng = Random.secure();
        for (var i = 0; i < nonce.length; i++) {
          nonce[i] = rng.nextInt(256);
        }
        final encrypted = MainIsolateProbe.phaseSync(
            'store.seal', () => box.encrypt(jsonBytes, nonce: nonce));
        // Atomic write (INV-2): write to a UNIQUE temp file then rename over the
        // target. rename() is atomic on the same filesystem, so a process kill
        // mid-write leaves EITHER the previous store OR the new one — never a
        // torn ciphertext that would fail SecretBox.decrypt and wipe every live
        // session on the next load. The temp name MUST be unique per call:
        // saveSessionStore runs concurrently (a debounced save can fire while a
        // seconds-long prekey upload's persist is in flight), and a shared temp
        // path would let two writers interleave on one file and publish a torn
        // ciphertext anyway. With unique temps each writer produces a complete,
        // valid ciphertext and the last rename wins (both are valid).
        final suffix = List.generate(
            8, (_) => rng.nextInt(16).toRadixString(16)).join();
        final tmp = File('$path.$suffix.tmp');
        await tmp.writeAsBytes(encrypted.toList(), flush: true);
        try {
          await tmp.rename(path);
        } catch (renameErr) {
          await tmp.delete().catchError((_) => tmp);
          rethrow;
        }
        return true;
      } else {
        // P1-4 (2026-04-18): refuse plaintext fallback. The previous
        // behaviour wrote plaintext JSON to disk if `setStoreEncryptionKey`
        // had not yet been called — exposing identity + ratchet material on
        // any code path that called saveSessionStore before initialize().
        // The expected sequence is:
        //   SignalSessionManager.initialize()  ← derives + sets key
        //   → uploadPreKeys() / encrypt() / decrypt()
        //   → _saveSessionStore()              ← key already set
        // SignalSessionManager._doUploadPreKeys() now also calls
        // _setupStoreEncryptionKey() pre-emptively to cover the restore
        // flow that calls uploadPreKeys() before initialize().
        debugPrint('[SignalProtocolService] saveSessionStore SKIPPED — '
            'no encryption key set. Caller must invoke '
            'setStoreEncryptionKey() before persisting.');
        return false;
      }
    } catch (e) {
      debugPrint('[SignalProtocolService] Failed to save session store: $e');
      return false;
    }
  }

  /// Set the encryption key used for session store file protection.
  /// Should be derived from device-specific secure storage.
  Uint8List? _storeEncryptionKey;
  /// P1-4: Whether a store encryption key has been installed (does not require
  /// a successful save). Used by SignalSessionManager to short-circuit the
  /// `_setupStoreEncryptionKey()` call inside `_doUploadPreKeys()` once the
  /// key is in memory.
  bool get hasStoreEncryptionKey => _storeEncryptionKey != null;
  /// Install the key the session store is sealed with (SecretBox). Without
  /// it the store is neither saved nor loaded (SC-23).
  void setStoreEncryptionKey(Uint8List key) {
    _storeEncryptionKey = key;
  }

  /// Load previously saved session state from [path].
  Future<void> loadSessionStore(String path) async {
    try {
      final file = File(path);
      if (!await file.exists()) return;

      // SC-23: the store is only ever read encrypted. Without a key there
      // is no account to load it for; a file that does not decrypt under the
      // key (tampered, replaced, plaintext) is refused — never parsed.
      final key = _storeEncryptionKey;
      if (key == null) {
        debugPrint('[SignalProtocolService] Session store not loaded — '
            'no encryption key set');
        return;
      }
      final Map<String, dynamic> store;
      final rawData = await file.readAsBytes();
      try {
        final box = nacl_api.SecretBox(key);
        final nonceLen = nacl_api.EncryptedMessage.nonceLength;
        final decrypted = box.decrypt(nacl_api.EncryptedMessage(
          nonce: rawData.sublist(0, nonceLen),
          cipherText: rawData.sublist(nonceLen),
        ));
        store = jsonDecode(utf8.decode(decrypted)) as Map<String, dynamic>;
      } catch (_) {
        debugPrint('[SignalProtocolService] Session store does not decrypt '
            'under the store key — refused');
        return;
      }

      // Identity
      if (store['identityPublicKey'] != null &&
          store['identityPrivateKey'] != null) {
        _identityKeyPair = X25519KeyPair(
          publicKey: _hexToBytes(store['identityPublicKey'] as String),
          privateKey: _hexToBytes(store['identityPrivateKey'] as String),
        );
      }
      if (store['identitySigningKeySeed'] != null) {
        _identitySigningKeySeed =
            _hexToBytes(store['identitySigningKeySeed'] as String);
      }
      if (store['identityVerifyKey'] != null) {
        _identityVerifyKey =
            _hexToBytes(store['identityVerifyKey'] as String);
      }
      _registrationId = store['registrationId'] as int?;

      // Phase 6.8: Sessions deserialization with backward compat.
      // Legacy format: { "key": <single session JSON object> }
      // New format:    { "key": [<session JSON>, ...] }
      final sessionsMap = store['sessions'] as Map<String, dynamic>?;
      if (sessionsMap != null) {
        for (final entry in sessionsMap.entries) {
          final value = entry.value;
          if (value is List) {
            // New multi-session format
            _sessions[entry.key] = value
                .map((s) => DoubleRatchetSession.fromJson(
                    Map<String, dynamic>.from(s as Map)))
                .toList();
          } else if (value is Map) {
            // Legacy single-session format → wrap in list
            _sessions[entry.key] = [
              DoubleRatchetSession.fromJson(
                  Map<String, dynamic>.from(value)),
            ];
          }
        }
      }

      // Phase 10 Mechanism 0: Restore archived sessions + TTL expiry check.
      _archivedSessions.clear();
      final archivedMap = store['archivedSessions'] as Map<String, dynamic>?;
      if (archivedMap != null) {
        final now = DateTime.now();
        for (final entry in archivedMap.entries) {
          final entryList = entry.value as List<dynamic>;
          final validEntries = <_ArchivedSessionEntry>[];
          for (final item in entryList) {
            final map = Map<String, dynamic>.from(item as Map);
            final archivedAt = DateTime.fromMillisecondsSinceEpoch(
              map['archivedAt'] as int,
            );
            // Only restore if within TTL
            if (now.difference(archivedAt) <= _archiveTtl) {
              validEntries.add(_ArchivedSessionEntry(
                sessionJson: Map<String, dynamic>.from(
                    map['sessionJson'] as Map),
                archivedAt: archivedAt,
              ));
            }
          }
          if (validEntries.isNotEmpty) {
            _archivedSessions[entry.key] = validEntries;
          }
        }
        if (_archivedSessions.isNotEmpty) {
          final totalArchived = _archivedSessions.values
              .fold<int>(0, (sum, list) => sum + list.length);
          debugPrint('[SignalProtocolService] Restored $totalArchived archived '
              'sessions across ${_archivedSessions.length} peers');
        }
      }

      // Sealed Sender v3 §15.3: the opened journal.
      _clearOpenedJournal();
      final journal = store['openedJournal'];
      if (journal is List) {
        for (final item in journal) {
          if (item is! Map) continue;
          final k = item['k'], p = item['p'], t = item['t'];
          if (k is String && p is String && t is int) {
            final plaintext = Uint8List.fromList(base64Decode(p));
            _dropOpened(k);
            _openedJournal[k] = (plaintext: plaintext, keptAtMs: t);
            _openedJournalBytes += plaintext.length;
          }
        }
        _purgeOpenedJournal(clock().millisecondsSinceEpoch);
        _enforceOpenedJournalCaps();
      }

      // SC-38 §1.3-5: retained base keys.
      _retainedBaseKeys.clear();
      final baseKeyMap = store['retainedBaseKeys'] as Map<String, dynamic>?;
      if (baseKeyMap != null) {
        for (final entry in baseKeyMap.entries) {
          final list = [
            for (final item in entry.value as List<dynamic>)
              _RetainedBaseKey.fromJson(Map<String, dynamic>.from(item as Map)),
          ];
          if (list.isNotEmpty) _retainedBaseKeys[entry.key] = list;
        }
        _purgeExpiredBaseKeys();
      }

      // Signed prekeys
      final spkMap = store['signedPreKeys'] as Map<String, dynamic>?;
      if (spkMap != null) {
        for (final entry in spkMap.entries) {
          final data = entry.value as Map<String, dynamic>;
          _signedPreKeys[int.parse(entry.key)] = SignedPreKey(
            keyId: data['keyId'] as int,
            privateKey: _hexToBytes(data['privateKey'] as String),
            publicKey: _hexToBytes(data['publicKey'] as String),
            signature: _hexToBytes(data['signature'] as String),
          );
        }
      }

      // SC-38 §1.3-4: signed prekey acceptance / supersession times.
      _spkAcceptedAtMs.clear();
      _spkSupersededAtMs.clear();
      final spkMeta = store['signedPreKeyMeta'] as Map<String, dynamic>?;
      if (spkMeta != null) {
        for (final entry in spkMeta.entries) {
          final id = int.parse(entry.key);
          final m = Map<String, dynamic>.from(entry.value as Map);
          if (m['acceptedAt'] is int) _spkAcceptedAtMs[id] = m['acceptedAt'] as int;
          if (m['supersededAt'] is int) _spkSupersededAtMs[id] = m['supersededAt'] as int;
        }
      }

      // One-time prekeys
      final opkMap = store['oneTimePreKeys'] as Map<String, dynamic>?;
      if (opkMap != null) {
        for (final entry in opkMap.entries) {
          final data = entry.value as Map<String, dynamic>;
          _oneTimePreKeys[int.parse(entry.key)] = OneTimePreKey(
            keyId: data['keyId'] as int,
            privateKey: _hexToBytes(data['privateKey'] as String),
            publicKey: _hexToBytes(data['publicKey'] as String),
          );
        }
      }

      // Phase 10.1: Restore remote identity keys for Sealed Sender
      final remoteIdMap = store['remoteIdentityKeys'] as Map<String, dynamic>?;
      if (remoteIdMap != null) {
        for (final entry in remoteIdMap.entries) {
          _remoteIdentityKeys[entry.key] =
              _hexToBytes(entry.value as String);
        }
        debugPrint('[SignalProtocolService] Loaded ${_remoteIdentityKeys.length} '
            'remote identity keys for Sealed Sender');
      }

      final totalSessions =
          _sessions.values.fold<int>(0, (sum, list) => sum + list.length);
      debugPrint(
        '[SignalProtocolService] Loaded $totalSessions sessions across '
        '${_sessions.length} peers from store',
      );
    } catch (e) {
      debugPrint('[SignalProtocolService] Failed to load session store: $e');
    }
  }

  // ---------------------------------------------------------------------------
  // Internal: Message serialization
  // ---------------------------------------------------------------------------

  /// Serialize an encrypted message for transport.
  /// Pre-key messages include extra headers for X3DH.
  Uint8List _serializeEncryptedMessage(
    EncryptedMessage encrypted, {
    bool isPreKey = false,
    Uint8List? identityKey,
    Uint8List? ephemeralKey,
    int? signedPreKeyId,
    int? oneTimePreKeyId,
    EmbeddedIdentityBinding? identityBinding,
  }) {
    final msgJson = encrypted.toJson();
    if (isPreKey && identityKey != null && ephemeralKey != null) {
      msgJson['identityKey'] = _bytesToHex(identityKey);
      msgJson['ephemeralKey'] = _bytesToHex(ephemeralKey);
      if (signedPreKeyId != null) {
        msgJson['signedPreKeyId'] = signedPreKeyId;
      }
      if (oneTimePreKeyId != null) {
        msgJson['oneTimePreKeyId'] = oneTimePreKeyId;
      }
      // B-2: our account-signed binding. Old receivers ignore unknown keys.
      if (identityBinding != null) {
        msgJson['identityBinding'] = identityBinding.toJson();
      }
    }
    return Uint8List.fromList(utf8.encode(jsonEncode(msgJson)));
  }

  /// Parse a pre-key message to extract X3DH params and inner encrypted message. Anything that does not parse (not a
  /// UTF-8 JSON object, a field missing or of the wrong type, bad hex, a wrong key length) is a
  /// [MalformedMessageException] (A1) — never a TypeError, RangeError or FormatException.
  _PreKeyMessageData _deserializePreKeyMessage(Uint8List data) {
    try {
      final json = _decodeObject(data);
      final rawBinding = json['identityBinding'];
      final binding =
          rawBinding == null ? null : EmbeddedIdentityBinding.tryParse(rawBinding);
      final spkId = json['signedPreKeyId'];
      final opkId = json['oneTimePreKeyId'];
      if ((spkId != null && spkId is! int) || (opkId != null && opkId is! int)) {
        throw const FormatException('prekey id is not an integer');
      }
      return _PreKeyMessageData(
        binding: binding,
        bindingUnparseable: rawBinding != null && binding == null,
        identityKey: _strictKey(json['identityKey'], 'identityKey'),
        ephemeralKey: _strictKey(json['ephemeralKey'], 'ephemeralKey'),
        signedPreKeyId: spkId as int? ?? 1,
        oneTimePreKeyId: opkId as int?,
        encryptedMessage: EncryptedMessage.fromJson(json),
      );
    } on FormatException catch (e) {
      throw MalformedMessageException('Malformed pre-key message: ${e.message}');
    }
  }

  /// Parse a normal (non-prekey) encrypted message; anything malformed is a [MalformedMessageException] (A1).
  EncryptedMessage _deserializeNormalMessage(Uint8List data) {
    try {
      return EncryptedMessage.fromJson(_decodeObject(data));
    } on FormatException catch (e) {
      throw MalformedMessageException('Malformed ciphertext: ${e.message}');
    }
  }

  /// [data] as a UTF-8 JSON object, or [FormatException] (not UTF-8, not JSON, not an object).
  static Map<String, dynamic> _decodeObject(Uint8List data) {
    final Object? decoded = jsonDecode(utf8.decode(data));
    if (decoded is! Map<String, dynamic>) throw const FormatException('not a JSON object');
    return decoded;
  }

  /// A 32-byte key as strict hex, or [FormatException].
  static Uint8List _strictKey(Object? value, String field) {
    if (value is! String || value.length != 64) throw FormatException('$field is not a 32-byte hex key');
    return _hexToBytes(value);
  }

  /// Recover the Signal message type (1 = normal, 2 = prekey) from an unsealed
  /// Double Ratchet ciphertext WITHOUT trusting any transport-supplied field,
  /// and cross-check the sender's X3DH identity against the Sealed Sender
  /// certificate.
  ///
  /// Why not read messageType off the wire: Sealed Sender deliberately hides the
  /// inner message type from the transport. The server never receives it, does
  /// not relay it, and stores 0 for sealed rows, so the sealed receive path
  /// cannot trust `socketEvent['messageType']` — it must derive the type from
  /// the ciphertext itself. The DR ciphertext is self-describing JSON: a prekey
  /// message (X3DH bootstrap) carries both `identityKey` and `ephemeralKey` (see
  /// [_serializeEncryptedMessage]); a normal message never does
  /// ([EncryptedMessage.toJson] emits only ciphertext/ratchetPublicKey/
  /// messageNumber/previousChainLength — a disjoint key set). Presence of BOTH
  /// keys therefore identifies a prekey message with no false positives.
  ///
  /// Sealed Sender Step 9 (see sealed_sender.dart): for a prekey message the
  /// X25519 identity key embedded in the X3DH header MUST equal [certIdentityKey]
  /// (the identity the server-signed sender certificate vouches for). A mismatch
  /// means the authenticated sender and the X3DH initiator identity disagree —
  /// reject with the same opaque error every other sealed rejection uses
  /// (oracle-safe). Normal messages have no X3DH header to cross-check; their
  /// identity was already bound when the session was first established.
  ///
  /// Robustness: a non-JSON / structurally-unparseable ciphertext degrades to
  /// messageType 1 (treated as a normal message, so it rides the existing
  /// session trial-decrypt + retry path). A structurally-valid prekey header
  /// that fails validation — a malformed-hex `identityKey`, or an identity that
  /// fails the Step 9 cross-check — throws instead: that is a genuine
  /// rejection, not a normal message. Both callers invoke this INSIDE their own
  /// try, so any such throw lands on the normal decrypt-failure (dead-letter /
  /// retry) path, never a new uncaught path.
  int resolveSealedMessageType(
      Uint8List drCiphertext, Uint8List certIdentityKey) {
    final Map<String, dynamic> json;
    try {
      json = jsonDecode(utf8.decode(drCiphertext)) as Map<String, dynamic>;
    } catch (_) {
      // Malformed / non-JSON: treat as normal so it stays on the existing
      // session trial-decrypt + retry path instead of dead-lettering here.
      return 1;
    }
    final idHex = json['identityKey'];
    final ephHex = json['ephemeralKey'];
    if (idHex is! String || ephHex is! String) {
      return 1; // Normal message — no X3DH header present.
    }
    // Prekey message: bind the X3DH initiator identity to the certificate. A header whose identity key is not a
    // 32-byte hex key is a MalformedMessageException (A1).
    final Uint8List x3dhIdentity;
    try {
      x3dhIdentity = _strictKey(idHex, 'identityKey');
    } on FormatException catch (e) {
      throw MalformedMessageException('Malformed pre-key header: ${e.message}');
    }
    if (x3dhIdentity.length != certIdentityKey.length ||
        !_constantTimeBytesEqual(x3dhIdentity, certIdentityKey)) {
      throw StateError('Sealed message rejected');
    }
    return 2;
  }

  // ---------------------------------------------------------------------------
  // Internal helpers
  // ---------------------------------------------------------------------------

  void _ensureIdentity() {
    if (_identityKeyPair == null) {
      throw SignalProtocolException(
        'Identity key pair not generated. Call generateIdentityKeyPair() first.',
      );
    }
    if (_identitySigningKeySeed == null) {
      throw SignalProtocolException(
        'Ed25519 signing key not set. Call setSigningKey() or generateIdentityKeyPair() first.',
      );
    }
  }

  static Uint8List _randomBytes(int length) {
    final rng = Random.secure();
    final bytes = Uint8List(length);
    for (var i = 0; i < length; i++) {
      bytes[i] = rng.nextInt(256);
    }
    return bytes;
  }

  static String _bytesToHex(Uint8List bytes) {
    return bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  }

  static final RegExp _hexPattern = RegExp(r'^[0-9a-fA-F]*$');

  /// Strict hex: an even number of hex digits — no sign, no odd tail (A1: "-1" parsed as a byte before), else
  /// [FormatException].
  static Uint8List _hexToBytes(String hex) {
    if (hex.length.isOdd || !_hexPattern.hasMatch(hex)) throw const FormatException('not an even-length hex string');
    final bytes = Uint8List(hex.length ~/ 2);
    for (var i = 0; i < bytes.length; i++) {
      bytes[i] = int.parse(hex.substring(i * 2, i * 2 + 2), radix: 16);
    }
    return bytes;
  }
}

// =============================================================================
// Internal data classes
// =============================================================================

/// SC-38 §1.3-5: a base key of an incoming prekey message that made a session.
/// [sessionJson] is set once that session has left the active list and the
/// archive; [hashOnly] when the per-peer cap dropped the state (its prekey
/// messages are then all duplicates until [createdAt] + retention).
/// [SealingIdentity] over the service's identity key pair — the private key stays here (design §4).
class _ServiceSealingIdentity implements SealingIdentity {
  _ServiceSealingIdentity(this._pair);

  final X25519KeyPair _pair;

  @override
  Uint8List get publicKey => Uint8List.fromList(_pair.publicKey);

  @override
  Uint8List dh(Uint8List peerPublic) => x25519Dh(_pair.privateKey, peerPublic);
}

/// A session derived from an incoming prekey message, not kept yet, and the one-time prekey it used.
class _ReceivedSession {
  _ReceivedSession(this.session, this.oneTimePreKeyId);

  final DoubleRatchetSession session;
  final int? oneTimePreKeyId;
}

class _RetainedBaseKey {
  _RetainedBaseKey({
    required this.hash,
    required this.createdAt,
    this.sessionJson,
    this.hashOnly = false,
    List<String>? seen,
  }) : seen = seen ?? <String>[];

  /// Messages remembered per base key (F-14): a prekey message is sent until the first reply, so a burst before
  /// it fits. Past it the oldest is forgotten — a copy of it would then be shown as lost once more.
  static const int maxSeen = 256;

  final String hash;
  final DateTime createdAt;
  Map<String, dynamic>? sessionJson;
  bool hashOnly;

  /// F-14: digests of the prekey messages seen under this base key (opened or reported lost), oldest first.
  final List<String> seen;

  void remember(String digest) {
    if (seen.contains(digest)) return;
    seen.add(digest);
    if (seen.length > maxSeen) seen.removeAt(0);
  }

  bool expired(Duration retention, DateTime now) => now.difference(createdAt) > retention;

  Map<String, dynamic> toJson() => {
        'hash': hash,
        'createdAt': createdAt.millisecondsSinceEpoch,
        if (sessionJson != null) 'sessionJson': sessionJson,
        if (hashOnly) 'hashOnly': true,
        if (seen.isNotEmpty) 'seen': seen,
      };

  factory _RetainedBaseKey.fromJson(Map<String, dynamic> json) => _RetainedBaseKey(
        hash: json['hash'] as String,
        createdAt: DateTime.fromMillisecondsSinceEpoch(json['createdAt'] as int),
        sessionJson: json['sessionJson'] == null ? null : Map<String, dynamic>.from(json['sessionJson'] as Map),
        hashOnly: json['hashOnly'] as bool? ?? false,
        seen: (json['seen'] as List?)?.whereType<String>().toList(),
      );
}

/// Phase 10 Mechanism 0: An archived session entry with its timestamp.
/// Stored in [SignalProtocolService._archivedSessions] for in-flight message
/// decryption after session reset. Purged after 1 hour TTL.
class _ArchivedSessionEntry {
  /// Serialized session state (from DoubleRatchetSession.toJson()).
  /// Stored as JSON map rather than live object to avoid holding references
  /// to mutable ratchet state. Deserialized on-demand during decrypt attempts.
  final Map<String, dynamic> sessionJson;

  /// When this session was archived. Used for TTL expiry checks.
  final DateTime archivedAt;

  _ArchivedSessionEntry({
    required this.sessionJson,
    required this.archivedAt,
  });
}

class _PreKeyMessageData {
  /// B-2: sender's embedded binding (null when absent or unparseable).
  final EmbeddedIdentityBinding? binding;

  /// True when an `identityBinding` field was present but malformed.
  final bool bindingUnparseable;
  final Uint8List identityKey;
  final Uint8List ephemeralKey;
  final int signedPreKeyId;
  final int? oneTimePreKeyId;
  final EncryptedMessage encryptedMessage;

  _PreKeyMessageData({
    required this.binding,
    required this.bindingUnparseable,
    required this.identityKey,
    required this.ephemeralKey,
    required this.signedPreKeyId,
    this.oneTimePreKeyId,
    required this.encryptedMessage,
  });
}

/// Result of [SignalProtocolService._trialDecrypt] — the session that
/// successfully decrypted plus the resulting plaintext. Caller is expected
/// to call [_markMostRecentlyUsed] with the returned session.
class _TrialDecryptResult {
  final DoubleRatchetSession session;
  final Uint8List plaintext;
  _TrialDecryptResult(this.session, this.plaintext);
}

// =============================================================================
// Extensions for session metadata (pre-key tracking)
// =============================================================================

// =============================================================================
// Exceptions
// =============================================================================

class SignalProtocolException implements Exception {
  final String message;
  final String? code;
  final dynamic details;

  const SignalProtocolException(this.message, {this.code, this.details});

  @override
  String toString() => 'SignalProtocolException($code): $message';
}

/// SC-38 §1.3-5: a prekey message whose base key already made a state, which
/// could not open it — a replay, or a copy that arrived after the ratchet moved
/// on. Never a new session, a reset or a receipt.
///
/// F-14 (R-09): [alreadySeen] — this exact message was opened (or reported
/// lost) under its base key before: a plain copy, dropped silently. Otherwise
/// it is a message nobody read: the caller leaves a placeholder (once — it is
/// remembered now).
class DuplicatePreKeyMessageException extends SignalProtocolException {
  const DuplicatePreKeyMessageException({required this.alreadySeen})
      : super('Duplicate prekey message', code: 'DUPLICATE_PREKEY');

  final bool alreadySeen;
}

/// [SignalProtocolException.code] of a well-formed prekey message that neither a new session nor an archived one
/// can open (A1). The sender's state and this device's disagree; a session reset cannot change what this message
/// was encrypted with, so callers do not reset for it.
const String prekeyNotDecryptedCode = 'PREKEY_NOT_DECRYPTED';

/// A Double Ratchet or prekey message that does not parse (not UTF-8 JSON, a field missing or of the wrong type, bad
/// hex, a wrong key length, a ciphertext shorter than nonce + tag, a counter out of range, an X3DH key X3DH refuses)
/// — A1 of R-06. Nothing moved. It says nothing about its claimed sender: callers treat it as a refused message — no
/// retry, placeholder, record or session reset.
class MalformedMessageException extends SignalProtocolException {
  const MalformedMessageException(super.message) : super(code: 'MALFORMED_MESSAGE');
}
