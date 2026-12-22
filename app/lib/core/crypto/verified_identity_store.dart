/// @file        verified_identity_store.dart
/// @description B-2 Identity Binding v1 — per-peer store of the remote
///              identity we have verified. Bindings are mandatory, so a record
///              is either BOUND (account key, device, epoch, IK, Ed, binding
///              signature — written by IdentityAdmission.admitBound) or holds
///              only a pinned ACCOUNT key (pinAccountKey /
///              rememberAccountKey). No record carries keys that were not
///              proven by a binding.
///
///              Storage layout (SecureStorageService — app-global
///              flutter_secure_storage config, never a second instance):
///                verified_identity_v1:<snowId>  → JSON record (schema 1)
///                identity_bound_latch:<snowId>  → decimal max accepted epoch
///                                                 (presence = latched; NEVER
///                                                 deleted by remove())
///                identity_latch_keys:<snowId>   → "epoch:digest" of the keys
///                                                 accepted at that epoch; no
///                                                 meaning at another latch
///                                                 (NEVER deleted by remove())
///                identity_vouched:<snowId>      → the first way this user
///                                                 vouched (VouchSource name)
///                                                 (NEVER deleted by remove())
///
///              The latch says the account proved its key; it is raised by
///              every 1:1 session, whoever started it. Being VOUCHED says
///              this user chose the account by an action of their own on
///              this device (VouchSource) — what the group pickers treat as
///              "known" (design 2026-11-20-community-roster §4).
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-11-10
/// @lastUpdated 2026-12-22 (lanes: one operation at a time with an account, section() for several reads and writes that
///              belong together; the digest of the keys of the latched epoch, identity_latch_keys: (L-23) — design
///              2026-12-22-audit-fixes-design §2.2, §5.2). Earlier 2026-11-27 (comment: the Ed25519 key signs SPKs and call fingerprints — no wallet).
///              Earlier 2026-11-22 (friend graph off the server: the nickname lookup names the account,
///              so a request is vouched for when it is made — rememberNickRequest /
///              settleNickRequests are gone; VouchSource.restored — an account of this user's list
///              restored from the sealed contact backup; pinFromInviteLink → pinAccountKey (a link,
///              a QR, or the backup pin the account key)). Earlier 2026-11-21 (rememberNickRequest / settleNickRequests: a friend request sent by
///              nickname vouches once the accepted friend list shows that nickname — that path
///              never names the account at send time). Earlier 2026-11-21 (vouch() / isVouched(): accounts this user chose by an action of their own — the "known" accounts of the group pickers). Earlier same day (legacy TOFU removed: no legacy pin migration and readiness gate, no IK seeding, no pending key changes or acceptPendingChange, no edLegacySourced, no isPeerVerified / verifiedLookup, no legacyKeyChanged / legacyKeyChangeBlocked / interceptionSuspected events; rememberAccountKey only fills a missing record). Earlier 2026-11-20 (comment: no GMK signatures). Earlier 2026-11-10 (review fixes: M1 ambiguous device pins migrate no Ed, migrated Eds flagged legacy-sourced, IK seeding carries the deviceId; L6 a keychain-locked deferral is retried on a later read)
///
/// @functions
///  - VerifiedIdentityRecord: per-peer record (+ JSON codec)
///  - IdentityStoreEvent / IdentityEventKind: user-visible identity events
///  - VerifiedIdentityStore.get(): record for a snowId
///  - VerifiedIdentityStore.getFresh(): cache-bypassing read (cross-isolate safety)
///  - VerifiedIdentityStore.latchedEpoch(): highest bound epoch, null if never bound
///  - VerifiedIdentityStore.section() / IdentitySection: several steps with one account, nothing in between
///  - VerifiedIdentityStore.put(): persist a record
///  - VerifiedIdentityStore.raiseLatch(): monotonic latch update
///  - VerifiedIdentityStore.remove(): drop the record (latch is kept)
///  - VerifiedIdentityStore.pinAccountKey(): pin an account key from a link / QR / the contact backup
///  - VerifiedIdentityStore.rememberAccountKey(): store a derive-checked account key
///  - VerifiedIdentityStore.vouch(): this user vouched for an account (kept)
///  - VerifiedIdentityStore.isVouched(): whether this user ever did
///  - VouchSource: the actions of the user that vouch
///  - VerifiedIdentityStore.emit()/events: identity event broadcast
library;

import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart' show sha256;
import 'package:flutter/foundation.dart';

import '../concurrency/lanes.dart';
import '../storage/secure_storage.dart';
import 'identity_binding.dart';
import 'identity_binding_exception.dart';

/// One remote identity, keyed by snowId.
class VerifiedIdentityRecord {
  static const int schema = 1;

  final String snowId;

  /// Peer ACCOUNT public key (snowId root). Present when a binding verified,
  /// when an invite link pinned it, or when the server supplied a key that
  /// derives the snowId (the verify screen).
  final Uint8List? accountPublicKey;

  /// Device the current keys belong to.
  final String? deviceId;

  /// Epoch of the accepted binding (bound records only).
  final int? epoch;

  /// X25519 identity key used in X3DH.
  final Uint8List? identityKey;

  /// Signal-layer Ed25519 signing key (SPK signatures, call fingerprints).
  final Uint8List? ed25519;

  /// Binding signature (bound records only).
  final Uint8List? bindingSignature;

  /// True once a valid binding was accepted for the current keys.
  final bool bound;

  /// ms since epoch of the last write.
  final int updatedAt;

  const VerifiedIdentityRecord({
    required this.snowId,
    this.accountPublicKey,
    this.deviceId,
    this.epoch,
    this.identityKey,
    this.ed25519,
    this.bindingSignature,
    this.bound = false,
    required this.updatedAt,
  });

  /// The record with [accountPublicKey] set (the only field a non-binding
  /// write changes).
  VerifiedIdentityRecord copyWith({Uint8List? accountPublicKey}) {
    return VerifiedIdentityRecord(
      snowId: snowId,
      accountPublicKey: accountPublicKey ?? this.accountPublicKey,
      deviceId: deviceId,
      epoch: epoch,
      identityKey: identityKey,
      ed25519: ed25519,
      bindingSignature: bindingSignature,
      bound: bound,
      updatedAt: DateTime.now().millisecondsSinceEpoch,
    );
  }

  Map<String, dynamic> toJson() => {
        'schema': schema,
        'snowId': snowId,
        if (accountPublicKey != null)
          'accountPub': bytesToHexLower(accountPublicKey!),
        if (deviceId != null) 'deviceId': deviceId,
        if (epoch != null) 'epoch': epoch.toString(),
        if (identityKey != null) 'ik': base64Encode(identityKey!),
        if (ed25519 != null) 'ed': base64Encode(ed25519!),
        if (bindingSignature != null) 'sig': base64Encode(bindingSignature!),
        'bound': bound,
        'updatedAt': updatedAt,
      };

  /// Strict decode; throws [FormatException] on any inconsistency so the
  /// caller can treat the entry as corrupt.
  factory VerifiedIdentityRecord.fromJson(Map<String, dynamic> j) {
    if (j['schema'] != schema) {
      throw const FormatException('unknown record schema');
    }
    Uint8List? b64(String k, {int len = 32}) {
      final v = j[k];
      if (v == null) return null;
      final out = base64Decode(v as String);
      if (out.length != len) throw FormatException('bad length for $k');
      return out;
    }

    final accountHex = j['accountPub'] as String?;
    final account = accountHex == null
        ? null
        : IdentityBindingV1.parseAccountKeyHex(accountHex);
    if (accountHex != null && account == null) {
      throw const FormatException('bad accountPub');
    }
    final epochStr = j['epoch'] as String?;
    final epoch =
        epochStr == null ? null : IdentityBindingV1.parseEpoch(epochStr);
    if (epochStr != null && epoch == null) {
      throw const FormatException('bad epoch');
    }
    final rec = VerifiedIdentityRecord(
      snowId: j['snowId'] as String,
      accountPublicKey: account,
      deviceId: j['deviceId'] as String?,
      epoch: epoch,
      identityKey: b64('ik'),
      ed25519: b64('ed'),
      bindingSignature: b64('sig', len: 64),
      bound: j['bound'] as bool? ?? false,
      updatedAt: j['updatedAt'] as int? ?? 0,
    );
    if (rec.bound &&
        (rec.identityKey == null ||
            rec.ed25519 == null ||
            rec.accountPublicKey == null ||
            rec.epoch == null)) {
      throw const FormatException('bound record missing fields');
    }
    return rec;
  }
}

/// Kinds of user-visible identity events (rendered by IdentityChangeHandler).
enum IdentityEventKind {
  /// Bound peer, same account, new device keys (reinstall) — non-blocking
  /// notice (a clue if the peer's recovery phrase leaked).
  deviceKeysChanged,

  /// A binding failed verification, or the peer presented none (see
  /// [IdentityStoreEvent.reason]).
  bindingRejected,
}

class IdentityStoreEvent {
  final IdentityEventKind kind;
  final String peerSnowchatId;
  final IdentityBindingFailure? reason;
  final DateTime at;

  IdentityStoreEvent({
    required this.kind,
    required this.peerSnowchatId,
    this.reason,
  }) : at = DateTime.now();
}

/// The actions of this user, on this device, that vouch for an account.
/// Nothing the network does — a message, a session, a key — vouches.
enum VouchSource {
  /// Sent a friend request to it (typed, scanned or from its invite link).
  friendRequest,

  /// Accepted its friend request.
  friendAccepted,

  /// Wrote it a message in a 1:1 chat.
  message,

  /// Marked its safety number as verified.
  safetyNumber,

  /// Restored into this user's list from the account's own sealed contact
  /// backup — it was chosen on an earlier install (the backup is
  /// authenticated with the recovery phrase's key: the server cannot add to
  /// it).
  restored,
}

/// What may be done to one account inside [VerifiedIdentityStore.section]. Reads bypass the cache: another isolate
/// (VoIP background) may have changed the store.
class IdentitySection {
  final VerifiedIdentityStore _store;
  final String snowId;
  IdentitySection._(this._store, this.snowId);

  Future<VerifiedIdentityRecord?> record() => _store._readRecord(snowId);
  Future<int?> latch() => _store._readLatch(snowId);
  Future<void> put(VerifiedIdentityRecord record) => _store._writeRecordRaw(record);

  /// Monotonic latch: stores max(current, [epoch]). Never lowers.
  Future<void> raiseLatch(int epoch) async {
    final current = await latch();
    if (current != null && current >= epoch) return;
    _store._latchCache.remove(snowId);
    await _store._storage.write('${VerifiedIdentityStore.latchPrefix}$snowId', epoch.toString());
    _store._latchCache[snowId] = epoch;
  }

  /// The digest of the keys accepted at [epoch], or null.
  Future<String?> keysAt(int epoch) async {
    final raw = await _store._storage.read('${VerifiedIdentityStore.latchKeysPrefix}$snowId');
    return raw != null && raw.startsWith('$epoch:') ? raw.substring('$epoch:'.length) : null;
  }

  Future<void> writeKeysAt(int epoch, String digest) =>
      _store._storage.write('${VerifiedIdentityStore.latchKeysPrefix}$snowId', '$epoch:$digest');

  static String digestOf(String deviceId, Uint8List identityKey, Uint8List ed25519) =>
      sha256.convert([...identityKey, ...ed25519, ...utf8.encode(deviceId)]).toString();

  /// What should follow a bound record and is missing: the digest of its keys (a write that failed, a record of a
  /// build up to 1031), then the latch (L-02, L-23).
  Future<void> settle(VerifiedIdentityRecord record) async {
    final epoch = record.epoch;
    if (!record.bound || epoch == null) return;
    final latched = await latch();
    if (latched != null && latched > epoch) return;
    if (await keysAt(epoch) == null) {
      await writeKeysAt(epoch, digestOf(record.deviceId!, record.identityKey!, record.ed25519!));
    }
    await raiseLatch(epoch);
  }
}

/// Its lanes come last in the lock order (concurrency/lanes.dart): nothing here calls out.
class VerifiedIdentityStore {
  final SecureStorageService _storage;
  final OperationLanes _lanes = OperationLanes(LockRank.identity);

  static const String recordPrefix = 'verified_identity_v1:';
  static const String latchPrefix = 'identity_bound_latch:';
  static const String latchKeysPrefix = 'identity_latch_keys:';
  static const String vouchedPrefix = 'identity_vouched:';

  final Map<String, VerifiedIdentityRecord?> _recordCache = {};
  final Map<String, int?> _latchCache = {};
  final Map<String, bool> _vouchedCache = {};

  final StreamController<IdentityStoreEvent> _events =
      StreamController<IdentityStoreEvent>.broadcast();

  VerifiedIdentityStore(this._storage);

  /// Identity event stream (device key change, rejection).
  Stream<IdentityStoreEvent> get events => _events.stream;

  /// Broadcast an identity event. Never throws.
  void emit(IdentityStoreEvent event) {
    if (!_events.isClosed) _events.add(event);
  }

  // ---------------------------------------------------------------------------
  // Reads
  // ---------------------------------------------------------------------------

  /// [body] with nothing else done to [snowId] meanwhile.
  Future<T> section<T>(String snowId, Future<T> Function(IdentitySection s) body) =>
      _lanes.run(snowId, () => body(IdentitySection._(this, snowId)));

  /// Record for [snowId], or null.
  Future<VerifiedIdentityRecord?> get(String snowId) async {
    if (snowId.isEmpty) return null;
    if (_recordCache.containsKey(snowId)) return _recordCache[snowId];
    return getFresh(snowId);
  }

  /// Like [get] but bypasses the in-memory cache (re-reads secure storage).
  /// Used before destructive decisions (session purge) so a record changed by
  /// another isolate (VoIP background isolate) is never acted on stale.
  Future<VerifiedIdentityRecord?> getFresh(String snowId) async {
    if (snowId.isEmpty) return null;
    return section(snowId, (s) => s.record());
  }

  /// Highest accepted binding epoch for [snowId]; null when the peer never
  /// proved a binding. A corrupt latch value fails closed (latched at 0).
  /// [fresh] bypasses the in-memory cache (cross-isolate safety for
  /// admission decisions and latch writes).
  Future<int?> latchedEpoch(String snowId, {bool fresh = false}) async {
    if (snowId.isEmpty) return null;
    if (!fresh && _latchCache.containsKey(snowId)) return _latchCache[snowId];
    return section(snowId, (s) => s.latch());
  }

  Future<int?> _readLatch(String snowId) async {
    final raw = await _storage.read('$latchPrefix$snowId');
    final int? value =
        raw == null ? null : (IdentityBindingV1.parseEpoch(raw) ?? 0);
    _latchCache[snowId] = value;
    return value;
  }

  // ---------------------------------------------------------------------------
  // Writes
  // ---------------------------------------------------------------------------

  Future<void> put(VerifiedIdentityRecord record) => section(record.snowId, (s) => s.put(record));

  /// Monotonic latch: stores max(current, [epoch]). Never lowers.
  Future<void> raiseLatch(String snowId, int epoch) => section(snowId, (s) => s.raiseLatch(epoch));

  /// Drop the record for [snowId] (contact removed / chat deleted). The latch
  /// is intentionally KEPT so a peer that once proved a binding can never be
  /// silently downgraded to an unbound key afterwards, and so is the digest of
  /// its keys: other keys of the same epoch are not taken later (L-23).
  Future<void> remove(String snowId) async {
    if (snowId.isEmpty) return;
    await section(snowId, (s) async {
      final record = await s.record();
      if (record != null) await s.settle(record);
      _recordCache.remove(snowId);
      await _storage.delete('$recordPrefix$snowId');
      _recordCache[snowId] = null;
    });
  }

  /// Pin [accountPublicKey] for [snowId] — from an invite link / QR the peer
  /// generated, or from this account's own sealed contact backup. Latches
  /// the peer so a server can never downgrade this contact to unbound keys.
  /// Returns false when the key does not derive [snowId] or conflicts with an
  /// already pinned key.
  Future<bool> pinAccountKey(
      String snowId, Uint8List accountPublicKey) async {
    if (!IdentityBindingV1.accountKeyMatchesSnowId(accountPublicKey, snowId)) {
      return false;
    }
    return section(snowId, (s) async {
      final existing = await s.record();
      if (existing?.accountPublicKey != null &&
          !constantTimeEquals(existing!.accountPublicKey, accountPublicKey)) {
        return false;
      }
      await s.put(existing == null
          ? VerifiedIdentityRecord(
              snowId: snowId,
              accountPublicKey: accountPublicKey,
              updatedAt: DateTime.now().millisecondsSinceEpoch,
            )
          : existing.copyWith(accountPublicKey: accountPublicKey));
      if (await s.latch() == null) await s.raiseLatch(0);
      return true;
    });
  }

  /// Remember a server-supplied account key for a peer this device has no
  /// record of yet, only if it derives [snowId]. Used for the account-key
  /// Safety Number of a peer not met yet. (Every existing record already
  /// holds the account key: a binding carries it, a pin is one.)
  Future<void> rememberAccountKey(
      String snowId, Uint8List? accountPublicKey) async {
    if (!IdentityBindingV1.accountKeyMatchesSnowId(accountPublicKey, snowId)) {
      return;
    }
    await section(snowId, (s) async {
      if (await s.record() != null) return;
      await s.put(VerifiedIdentityRecord(
        snowId: snowId,
        accountPublicKey: accountPublicKey,
        updatedAt: DateTime.now().millisecondsSinceEpoch,
      ));
    });
  }

  // ---------------------------------------------------------------------------
  // Vouching
  // ---------------------------------------------------------------------------

  /// This user vouched for [snowId] by [source]. The first source is kept;
  /// the mark survives remove() (a deleted chat) and goes only with the
  /// whole store (an account reset). Not a snowId: ignored.
  Future<void> vouch(String snowId, VouchSource source) async {
    if (!IdentityBindingV1.isValidSnowId(snowId)) return;
    await _lanes.run(snowId, () async {
      if (await _readVouched(snowId)) return;
      await _storage.write('$vouchedPrefix$snowId', source.name);
      _vouchedCache[snowId] = true;
    });
  }

  /// Whether this user ever vouched for [snowId] on this device.
  Future<bool> isVouched(String snowId) async {
    if (!IdentityBindingV1.isValidSnowId(snowId)) return false;
    return _vouchedCache[snowId] ?? await _lanes.run(snowId, () => _readVouched(snowId));
  }

  Future<bool> _readVouched(String snowId) async {
    final value = await _storage.read('$vouchedPrefix$snowId') != null;
    _vouchedCache[snowId] = value;
    return value;
  }

  /// Drop in-memory caches (tests / account wipe).
  void clearCache() {
    _recordCache.clear();
    _latchCache.clear();
    _vouchedCache.clear();
  }

  void dispose() {
    if (!_events.isClosed) _events.close();
  }

  // ---------------------------------------------------------------------------
  // Internal — raw IO
  // ---------------------------------------------------------------------------

  Future<VerifiedIdentityRecord?> _readRecord(String snowId) async {
    _recordCache.remove(snowId);
    return _recordCache[snowId] = await _readRecordRaw(snowId);
  }

  Future<VerifiedIdentityRecord?> _readRecordRaw(String snowId) async {
    final raw = await _storage.read('$recordPrefix$snowId');
    if (raw == null || raw.isEmpty) return null;
    try {
      final rec = VerifiedIdentityRecord.fromJson(
          Map<String, dynamic>.from(jsonDecode(raw) as Map));
      if (rec.snowId != snowId) return null;
      return rec;
    } catch (_) {
      // Corrupt entry: treat as absent. The separate latch key still blocks
      // a downgrade for peers that had proven a binding.
      debugPrint('[VerifiedIdentityStore] corrupt record ignored');
      return null;
    }
  }

  Future<void> _writeRecordRaw(VerifiedIdentityRecord rec) async {
    // A failed write may have happened: the next read asks the storage.
    _recordCache.remove(rec.snowId);
    await _storage.write(
        '$recordPrefix${rec.snowId}', jsonEncode(rec.toJson()));
    _recordCache[rec.snowId] = rec;
  }
}
