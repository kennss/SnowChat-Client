/// @file        org_peer_proofs_table.dart
/// @description Organisation account proofs other accounts sent this device (design 2026-12-08 §6.4, stage 4): one
///              per account, kept only after it verified for that account's key — the key confirmed by identity
///              binding (1:1) or by the member check (a group's member payload). Judged again with the organisation
///              keys in force whenever it is read (OrgProofService), so a revoked key makes it "not confirmed" by
///              itself. Organisation builds only; never a name, never a list from the server.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-09
/// @lastUpdated 2026-12-09
///
/// @functions
///  - OrgPeerProofs: snowId → account key, proof bytes, when it arrived (data class OrgPeerProofRow)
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

  /// When it arrived (local clock, ms).
  IntColumn get receivedAtMs => integer()();

  @override
  Set<Column> get primaryKey => {snowId};
}
