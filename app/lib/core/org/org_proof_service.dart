/// @file        org_proof_service.dart
/// @description Organisation account proofs between accounts (design 2026-12-08 §6.4, stage 4): this account's own,
///              attached to what it sends (the 1:1 payloads that carry its name certificate, group invites, join
///              requests, call invites, its member payload), and the proofs other accounts sent — checked for the
///              account key this device confirmed (identity binding for a 1:1 peer, the member check for a group
///              member) and the organisation keys in force, kept, and judged again with the keys in force whenever
///              they are read: a key the organisation revoked makes the account "not confirmed" until it sends a
///              carry-over proof. Organisation builds only — on a public build nothing is sent, kept or shown.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-09
/// @lastUpdated 2026-12-09
///
/// @functions
///  - OrgPeerStatus: confirmed / notConfirmed
///  - OrgProofService.ownProofB64(): this account's proof (base64), or null
///  - OrgProofService.receive(snowId, proofB64, {accountPub}): check and keep a proof another account sent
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

enum OrgPeerStatus { confirmed, notConfirmed }

class OrgProofService {
  OrgProofService({
    required SnowDatabase db,
    required SecureStorageService storage,
    required Future<Uint8List?> Function(String snowId) confirmedAccountKey,
    ServerProfile? profile,
  })  : _db = db,
        _storage = storage,
        _confirmedAccountKey = confirmedAccountKey,
        _profile = profile ?? activeServerProfile;

  final SnowDatabase _db;
  final SecureStorageService _storage;
  final Future<Uint8List?> Function(String snowId) _confirmedAccountKey;
  final ServerProfile _profile;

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

  /// Keep [proofB64] for [snowId] when it verifies for its confirmed key — [accountPub] when the caller confirmed
  /// it (the member check), else the identity-binding key of a 1:1 peer. Anything else is dropped silently.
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
    if (pins == null ||
        !verifyOrgAccountProof(proof: proof, orgId: pins.orgId, accountPub: key, activeOrgKeys: pins.activeKeys)) {
      return;
    }
    await _db.into(_db.orgPeerProofs).insertOnConflictUpdate(OrgPeerProofsCompanion.insert(
          snowId: snowId,
          accountPub: key,
          proof: proof.encode(),
          receivedAtMs: DateTime.now().millisecondsSinceEpoch,
        ));
    if (_cache[snowId] != OrgPeerStatus.confirmed) {
      _cache[snowId] = OrgPeerStatus.confirmed;
      _changes.add(snowId);
    }
  }

  /// The account's status with the organisation keys in force; null on a public build.
  Future<OrgPeerStatus?> statusOf(String snowId) async {
    if (!_enabled) return null;
    final row = await (_db.select(_db.orgPeerProofs)..where((t) => t.snowId.equals(snowId))).getSingleOrNull();
    var status = OrgPeerStatus.notConfirmed;
    if (row != null) {
      final proof = OrgAccountProof.parse(row.proof);
      final pins = await OrgPins.current(_storage, profile: _profile);
      if (proof != null &&
          pins != null &&
          KeyDerivation.deriveSnowChatId(row.accountPub) == snowId &&
          verifyOrgAccountProof(proof: proof, orgId: pins.orgId, accountPub: row.accountPub, activeOrgKeys: pins.activeKeys)) {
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
