/// @file        org_peer_proofs_table.dart
/// @description Organisation account proofs other accounts sent this device (design 2026-12-08 §6.4, stage 4): per
///              account, for the key confirmed by identity binding (1:1) or by the member check (a group's member
///              payload), the proof that last verified (or the first well-formed one) and the latest well-formed one
///              that did not verify when it arrived (pending — signed by a key this device may learn later, R-03).
///              Judged again with the organisation keys in force whenever it is read (OrgProofService), so a revoked
///              key makes it "not confirmed" by itself and a newly learnt key confirms a pending one. Organisation
///              builds only; never a name, never a list from the server.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-09
/// @lastUpdated 2026-12-11 (pendingProof — the latest well-formed proof that did not verify on arrival; schema v27,
///              R-03 / F-03)
///
/// @functions
///  - OrgPeerProofs: snowId → account key, proof bytes, pending proof bytes, when it arrived (data class OrgPeerProofRow)
library;

import 'package:drift/drift.dart';

@DataClassName('OrgPeerProofRow')
class OrgPeerProofs extends Table {
  @override
  String get tableName => 'org_peer_proofs';

  /// The account ("snow" + 32 hex).
  TextColumn get snowId => text().withLength(min: 36, max: 36)();

  /// Its Ed25519 account public key (32 bytes) — the one the proof was checked for.
  BlobColumn get accountPub => blob()();

  /// The OrgAccountProof bytes (appendix A.6: 170 / 66 / 78).
  BlobColumn get proof => blob()();

  /// The latest well-formed proof that did not verify with the keys in force when it arrived, kept beside a
  /// [proof] that did (R-03): promoted when it verifies. Null when none.
  BlobColumn get pendingProof => blob().nullable()();

  /// When it arrived (local clock, ms).
  IntColumn get receivedAtMs => integer()();

  @override
  Set<Column> get primaryKey => {snowId};
}
