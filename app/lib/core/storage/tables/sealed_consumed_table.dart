/// @file        sealed_consumed_table.dart
/// @description The 1:1 sealed envelopes this device consumed (Sealed Sender v3 design §7.1, §15): an envelope whose
///              outcome is final — opened, or an attributed failure handled — is recorded by the SHA-256 of its
///              ephemeral key, so the same envelope put in again (a new server row, after a restart) is dropped
///              before it is opened. Kept until the envelope's time window has surely closed; at most a fixed
///              number per sender, so one sender's flood pushes out only its own records.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-09
/// @lastUpdated 2026-12-10 (the sender is kept as a device-keyed HMAC tag, indexed — design §15.7)
///
/// @functions
///  - SealedConsumed: ekHash → senderTag, expiresAtMs (data class SealedConsumedRow)
///
/// Notes:
///  - ekHash = SHA-256(E_pub). For whoever holds the envelope it points to that envelope exactly as E_pub does;
///    the database encryption (SQLCipher) is what protects it.
///  - senderTag = HMAC-SHA256(device key, sender snowId) — the database file alone does not say who sent what; the
///    whole device (key included) does.
library;

import 'package:drift/drift.dart';

@DataClassName('SealedConsumedRow')
@TableIndex(name: 'idx_sealed_consumed_sender', columns: {#senderTag})
class SealedConsumed extends Table {
  @override
  String get tableName => 'sealed_consumed';

  /// SHA-256 of the envelope's ephemeral public key (32 bytes).
  BlobColumn get ekHash => blob()();

  /// HMAC-SHA256 of the attributed sender's snowId under this device's key (32 bytes).
  BlobColumn get senderTag => blob()();

  /// When the record may go (local clock, ms): the time it was written plus twice the envelope time window.
  IntColumn get expiresAtMs => integer()();

  @override
  Set<Column> get primaryKey => {ekHash};
}
