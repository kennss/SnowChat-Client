/// @file        org_proof_service.dart
/// @description Organisation account proofs between accounts (design 2026-12-08 §6.4, stage 4): this account's own,
///              attached to what it sends (the 1:1 payloads that carry its name certificate, group invites, join
///              requests, call invites, its member payload), and the proofs other accounts sent — checked for the
///              account key this device confirmed (identity binding for a 1:1 peer, the member check for a group
///              member) and kept when well-formed — the one that verifies with the organisation keys in force, and the
///              latest one that does not verify yet (pending: signed by a key this device has not learnt) — and judged
///              again with the keys in force whenever they are read: a key the organisation revoked makes the account
///              "not confirmed" until it sends a carry-over proof; a key this device learns later confirms a pending
///              proof with no new message. Organisation builds only — on a public build nothing is sent, kept or
///              shown.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-09
/// @lastUpdated 2026-12-11 (R-03, F-03: a well-formed proof is kept even when it does not verify on arrival — as the
///              proof, or as pending beside one that verifies; statusOf() promotes a pending proof that verifies; a
///              proof that does not verify asks for a key refresh (refreshKeys, bounded) and is judged after it)
///
/// @functions
///  - OrgPeerStatus: confirmed / notConfirmed
///  - OrgProofService.ownProofB64(): this account's proof (base64), or null
///  - OrgProofService.receive(snowId, proofB64, {accountPub}): keep a well-formed proof another account sent for its
///    confirmed key; one that does not verify asks for a key refresh first
///  - OrgProofService.statusOf(snowId): the account's status now (null on a public build)
///  - OrgProofService.cachedStatus(snowId): the last status read, for a synchronous view
///  - OrgProofService.keysChanged(): the organisation key state moved — every status is judged again
///  - OrgProofService.policy / refuses(snowId): ORG_UNPROVEN_POLICY, and whether an account's sends are dropped
///  - OrgProofService.changes: a status may have changed (for the views)
///
/// Notes:
///  - Nothing here logs an account or a proof.
///  - The base64 of a proof is at most 228 characters (170 bytes, the invite proof).
library;

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:drift/drift.dart';

import '../config/server_profile.dart';
import '../crypto/key_derivation.dart';
import '../storage/database.dart';
import '../storage/secure_storage.dart';
import 'org_enrollment.dart';
import 'org_formats.dart';

/// The longest proof in base64 (170 bytes).
const int maxOrgProofBase64Length = 228;

/// How long [OrgProofService.receive] waits for the key refresh a proof that does not verify asks for.
const Duration orgProofRefreshWait = Duration(seconds: 5);

enum OrgPeerStatus { confirmed, notConfirmed }

class OrgProofService {
  OrgProofService({
    required SnowDatabase db,
    required SecureStorageService storage,
    required Future<Uint8List?> Function(String snowId) confirmedAccountKey,
    ServerProfile? profile,
    Future<void> Function()? refreshKeys,
  })  : _db = db,
        _storage = storage,
        _confirmedAccountKey = confirmedAccountKey,
        _profile = profile ?? activeServerProfile,
        _refreshKeys = refreshKeys;

  final SnowDatabase _db;
  final SecureStorageService _storage;
  final Future<Uint8List?> Function(String snowId) _confirmedAccountKey;
  final ServerProfile _profile;

  /// R-03: refresh the organisation key state (OrgKeysRefresher.forProof — single flight, at most once a minute
  /// over the network); awaited at most [orgProofRefreshWait]. Null: no refresh (tests, a public build).
  final Future<void> Function()? _refreshKeys;

  final Map<String, OrgPeerStatus> _cache = {};
  final StreamController<String> _changes = StreamController<String>.broadcast();

  /// The account whose status may have changed ('' = all of them).
  Stream<String> get changes => _changes.stream;

  bool get _enabled => _profile.isOrganisation;

  Future<String?> ownProofB64() async {
    if (!_enabled) return null;
    final proof = await OrgEnrollmentStore(_storage).accountProof();
    return proof == null ? null : base64Encode(proof.encode());
  }

  /// Keep the well-formed proof [proofB64] of [snowId] for its confirmed key — [accountPub] when the caller
  /// confirmed it (the member check), else the identity-binding key of a 1:1 peer. One that verifies with the keys
  /// in force becomes the proof; one that does not is kept as pending beside a proof that verifies (it never
  /// displaces it), or as the proof when none verifies — and asks for a key refresh, after which the account is
  /// judged again. A malformed proof, or one for an unconfirmed key, is dropped.
  Future<void> receive(String snowId, String proofB64, {Uint8List? accountPub}) async {
    if (!_enabled || proofB64.isEmpty || proofB64.length > maxOrgProofBase64Length) return;
    final key = accountPub ?? await _confirmedAccountKey(snowId);
    if (key == null || key.length != 32 || KeyDerivation.deriveSnowChatId(key) != snowId) return;
    final OrgAccountProof? proof;
    try {
      proof = OrgAccountProof.parse(base64Decode(proofB64));
    } on FormatException {
      return;
    }
    if (proof == null) return;
    final pins = await OrgPins.current(_storage, profile: _profile);
    if (pins == null) return;
    bool verifies(OrgAccountProof p, Uint8List account, OrgPins with_) =>
        verifyOrgAccountProof(proof: p, orgId: with_.orgId, accountPub: account, activeOrgKeys: with_.activeKeys);
    final bytes = proof.encode();
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    if (verifies(proof, key, pins)) {
      final row = await _row(snowId);
      // A pending proof for the same key stays (it may be a newer key's); for another key it goes.
      final keepPending = row != null && _same(row.accountPub, key) ? row.pendingProof : null;
      await _db.into(_db.orgPeerProofs).insertOnConflictUpdate(OrgPeerProofsCompanion.insert(
            snowId: snowId,
            accountPub: key,
            proof: bytes,
            pendingProof: Value(keepPending),
            receivedAtMs: nowMs,
          ));
      if (_cache[snowId] != OrgPeerStatus.confirmed) {
        _cache[snowId] = OrgPeerStatus.confirmed;
        _changes.add(snowId);
      }
      return;
    }
    // Not verifying with the keys in force: kept, never in place of a proof that verifies.
    final row = await _row(snowId);
    final current = row == null ? null : OrgAccountProof.parse(row.proof);
    final holdsVerifying =
        row != null && current != null && _same(row.accountPub, key) && verifies(current, row.accountPub, pins);
    if (holdsVerifying) {
      await (_db.update(_db.orgPeerProofs)..where((t) => t.snowId.equals(snowId)))
          .write(OrgPeerProofsCompanion(pendingProof: Value(bytes)));
    } else {
      await _db.into(_db.orgPeerProofs).insertOnConflictUpdate(OrgPeerProofsCompanion.insert(
            snowId: snowId,
            accountPub: key,
            proof: bytes,
            pendingProof: const Value(null),
            receivedAtMs: nowMs,
          ));
    }
    // This device may not know the key yet (a rotate, a carry-over after a revoke): refresh, then judge again.
    final refresh = _refreshKeys;
    if (refresh != null) {
      try {
        await refresh().timeout(orgProofRefreshWait);
      } on Object {
        // Judged with what is known; the next refresh (resume, reconnect) judges again.
      }
    }
    await statusOf(snowId);
  }

  Future<OrgPeerProofRow?> _row(String snowId) =>
      (_db.select(_db.orgPeerProofs)..where((t) => t.snowId.equals(snowId))).getSingleOrNull();

  /// The account's status with the organisation keys in force; null on a public build.
  /// A pending proof that verifies now takes the place of the proof (R-03).
  Future<OrgPeerStatus?> statusOf(String snowId) async {
    if (!_enabled) return null;
    final row = await _row(snowId);
    var status = OrgPeerStatus.notConfirmed;
    if (row != null && KeyDerivation.deriveSnowChatId(row.accountPub) == snowId) {
      final pins = await OrgPins.current(_storage, profile: _profile);
      bool verifies(Uint8List? bytes) {
        final proof = bytes == null ? null : OrgAccountProof.parse(bytes);
        return proof != null &&
            pins != null &&
            verifyOrgAccountProof(proof: proof, orgId: pins.orgId, accountPub: row.accountPub, activeOrgKeys: pins.activeKeys);
      }

      if (verifies(row.proof)) {
        status = OrgPeerStatus.confirmed;
      } else if (verifies(row.pendingProof)) {
        await (_db.update(_db.orgPeerProofs)..where((t) => t.snowId.equals(snowId)))
            .write(OrgPeerProofsCompanion(proof: Value(row.pendingProof!), pendingProof: const Value(null)));
        status = OrgPeerStatus.confirmed;
      }
    }
    if (_cache[snowId] != status) {
      _cache[snowId] = status;
      _changes.add(snowId);
    }
    return status;
  }

  OrgPeerStatus? cachedStatus(String snowId) => _enabled ? _cache[snowId] : null;

  /// Stage 4 (§6.4): the build's policy for accounts the organisation has not confirmed (null on a public build).
  OrgUnprovenPolicy? get policy => _enabled ? _profile.orgUnprovenPolicy : null;

  /// True when what [snowId] sends is to be dropped: the policy is block and the account is not confirmed.
  Future<bool> refuses(String snowId) async =>
      policy == OrgUnprovenPolicy.block && await statusOf(snowId) != OrgPeerStatus.confirmed;

  void keysChanged() {
    _cache.clear();
    _changes.add('');
  }

  Future<void> dispose() => _changes.close();
}

bool _same(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}
