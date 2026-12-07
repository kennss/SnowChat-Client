/// @file        identity_verification_dao.dart
/// @description DAO for the IdentityVerifications table. Reads, writes, and
///              streams the per-peer Safety Number verification record.
///              Used by:
///                - VerifyIdentityScreen (read + manual mark/unmark)
///                - IdentityChangeHandler (identity-rejection latch)
///                - ChatScreen banner (watchByPeer for live UI)
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-04-18
/// @lastUpdated 2026-12-07 (design 2026-12-07-peer-trust-shield §3: markIdentityRejected keeps the verified mark —
///              the refused thing is a device key not signed by the account, and the safety number
///              (account keys) is unchanged — and records in wasPreviouslyVerified whether the peer
///              was verified at that moment; acknowledgeRejection() is the only way the warning goes
///              (the user read what happened); watchAll() for the list's trust map). Earlier 2026-11-21 (legacy TOFU removed: no markMismatch, isVerified or dropPreV2Rows (old data); markKeyChange → markIdentityRejected — the only latch left is a rejected or missing identity binding, always shown in red). Earlier 2026-11-10 (B-2 Safety Number v2: currentVersion=2 over ACCOUNT public keys; dropPreV2Rows() invalidates every cached v1 number and resets every v1 verified=true (SC-14 made them meaningless); getCurrentByPeer()/isVerified() ignore pre-v2 rows; markKeyChange() latches a key-change event without needing a Safety Number (it does not change under v2 for same-account device-key changes); markMismatch() can force critical severity)
///
/// @functions
///  - getByPeer(snowchatId): Read the current verification row, or null.
///  - watchByPeer(snowchatId): Reactive single-row stream for UI.
///  - upsertVerification(...): Create or update a row (used by Verify
///                             screen on first load).
///  - markVerified(snowchatId): Set verified=true + verifiedAt=now.
///  - markUnverified(snowchatId): Set verified=false (clears verifiedAt).
///  - deleteByPeer(snowchatId): Remove a peer's verification row (P2 cleanup
///                              on removeContact / blockContact / deleteChat).
///  - getCurrentByPeer(snowchatId): Row only if computed with the current algorithm
///  - markIdentityRejected(snowchatId): latch the identity-rejection warning (the verified mark stays)
///  - acknowledgeRejection(snowchatId): the user read the warning — it goes
///  - watchAll(): every row, for the trust marks of the conversation list
library;

import 'dart:convert';

import 'package:drift/drift.dart';

import '../database.dart';
import '../tables/identity_verifications_table.dart';

part 'identity_verification_dao.g.dart';

@DriftAccessor(tables: [IdentityVerifications])
class IdentityVerificationDao extends DatabaseAccessor<SnowDatabase>
    with _$IdentityVerificationDaoMixin {
  IdentityVerificationDao(super.db);

  /// B-2 Safety Number algorithm version (account-key fingerprint).
  static const int currentVersion = 2;

  /// Row for [snowchatId] only if it was computed with [currentVersion].
  Future<IdentityVerification?> getCurrentByPeer(String snowchatId) async {
    final row = await getByPeer(snowchatId);
    if (row == null || row.algorithmVersion < currentVersion) return null;
    return row;
  }

  /// Latch an identity rejection for [snowchatId] (the red warning): a
  /// binding of this contact failed verification, or they presented none.
  /// The verified mark stays — what was refused is a device key the account
  /// did not sign; the safety number is over the account keys and did not
  /// change. `wasPreviouslyVerified` records whether the peer was verified at
  /// this moment (the explanation says so). The warning stays until
  /// [acknowledgeRejection]. Creates a placeholder row (empty key / number —
  /// recomputed by the verify screen) when absent.
  Future<void> markIdentityRejected({required String snowchatId}) async {
    if (snowchatId.isEmpty) return;
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    // Any row of the peer (an older algorithm's too — the primary key is the
    // peer); only a current one's verified mark counts.
    final existing = await getByPeer(snowchatId);
    if (existing == null) {
      await into(identityVerifications).insert(
        IdentityVerificationsCompanion.insert(
          peerSnowchatId: snowchatId,
          pinnedEd25519: '',
          safetyNumber: '',
          verified: const Value(false),
          lastChangedAt: Value(nowMs),
          wasPreviouslyVerified: const Value(false),
          algorithmVersion: const Value(currentVersion),
          createdAt: nowMs,
          updatedAt: nowMs,
        ),
      );
      return;
    }
    await (update(identityVerifications)
          ..where((v) => v.peerSnowchatId.equals(snowchatId)))
        .write(IdentityVerificationsCompanion(
      lastChangedAt: Value(nowMs),
      wasPreviouslyVerified: Value(
          existing.verified && existing.algorithmVersion >= currentVersion),
      updatedAt: Value(nowMs),
    ));
  }

  /// The user read the warning of a rejected identity of [snowchatId] (the
  /// explanation on the verify screen): it goes. The verified mark is not
  /// touched. Idempotent.
  Future<void> acknowledgeRejection(String snowchatId) async {
    if (snowchatId.isEmpty) return;
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    await (update(identityVerifications)
          ..where((v) => v.peerSnowchatId.equals(snowchatId)))
        .write(IdentityVerificationsCompanion(
      lastChangedAt: const Value(null),
      wasPreviouslyVerified: const Value(false),
      updatedAt: Value(nowMs),
    ));
  }

  // -------------------------------------------------------------------------
  // Reads
  // -------------------------------------------------------------------------

  /// Single-row lookup. Returns null if no verification row exists yet.
  Future<IdentityVerification?> getByPeer(String snowchatId) {
    if (snowchatId.isEmpty) return Future.value(null);
    return (select(identityVerifications)
          ..where((v) => v.peerSnowchatId.equals(snowchatId)))
        .getSingleOrNull();
  }

  /// Every row, each time one changes (the trust marks of the conversation
  /// list are read from one query, not one per row).
  Stream<List<IdentityVerification>> watchAll() =>
      select(identityVerifications).watch();

  /// Reactive single-row stream — drift fires on any write to the table
  /// affecting this peer. Drives the chat-screen banner and verify screen.
  Stream<IdentityVerification?> watchByPeer(String snowchatId) {
    if (snowchatId.isEmpty) return const Stream.empty();
    return (select(identityVerifications)
          ..where((v) => v.peerSnowchatId.equals(snowchatId)))
        .watchSingleOrNull();
  }

  // -------------------------------------------------------------------------
  // Writes
  // -------------------------------------------------------------------------

  /// Insert or update the row for [snowchatId]. Used by the Verify screen
  /// on first open (caches the freshly computed Safety Number) and after
  /// any code path that needs to refresh the cached display value without
  /// raising a mismatch.
  ///
  /// Does NOT clear [wasPreviouslyVerified] / [lastChangedAt] — those are
  /// owned by [markIdentityRejected] and never silently reset by this method.
  Future<void> upsertVerification({
    required String snowchatId,
    required Uint8List ed25519Key,
    required String safetyNumber,
    int algorithmVersion = currentVersion,
  }) async {
    if (snowchatId.isEmpty) {
      throw ArgumentError('upsertVerification: snowchatId must not be empty');
    }
    if (ed25519Key.length != 32) {
      throw ArgumentError(
          'upsertVerification: Ed25519 key must be 32 bytes');
    }
    if (safetyNumber.length != 60) {
      throw ArgumentError(
          'upsertVerification: safetyNumber must be 60 digits');
    }

    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final keyB64 = base64Encode(ed25519Key);

    final existing = await getByPeer(snowchatId);
    if (existing == null) {
      await into(identityVerifications).insert(
        IdentityVerificationsCompanion.insert(
          peerSnowchatId: snowchatId,
          pinnedEd25519: keyB64,
          safetyNumber: safetyNumber,
          algorithmVersion: Value(algorithmVersion),
          createdAt: nowMs,
          updatedAt: nowMs,
        ),
      );
      return;
    }

    await (update(identityVerifications)
          ..where((v) => v.peerSnowchatId.equals(snowchatId)))
        .write(IdentityVerificationsCompanion(
      pinnedEd25519: Value(keyB64),
      safetyNumber: Value(safetyNumber),
      algorithmVersion: Value(algorithmVersion),
      updatedAt: Value(nowMs),
    ));
  }

  /// User confirmed the displayed Safety Number matches the peer's screen.
  /// Idempotent.
  Future<void> markVerified(String snowchatId) async {
    if (snowchatId.isEmpty) return;
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    await (update(identityVerifications)
          ..where((v) => v.peerSnowchatId.equals(snowchatId)))
        .write(IdentityVerificationsCompanion(
      verified: const Value(true),
      verifiedAt: Value(nowMs),
      updatedAt: Value(nowMs),
    ));
  }

  /// User toggled verification off (without a mismatch event).
  Future<void> markUnverified(String snowchatId) async {
    if (snowchatId.isEmpty) return;
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    await (update(identityVerifications)
          ..where((v) => v.peerSnowchatId.equals(snowchatId)))
        .write(IdentityVerificationsCompanion(
      verified: const Value(false),
      verifiedAt: const Value(null),
      updatedAt: Value(nowMs),
    ));
  }

  /// P2: Delete the verification row for [snowchatId]. Used by removeContact /
  /// blockContact / deleteChat (1:1) flows so stale rows do not accumulate.
  /// Idempotent — no-op if row absent.
  Future<void> deleteByPeer(String snowchatId) async {
    if (snowchatId.isEmpty) return;
    await (delete(identityVerifications)
          ..where((v) => v.peerSnowchatId.equals(snowchatId)))
        .go();
  }
}
