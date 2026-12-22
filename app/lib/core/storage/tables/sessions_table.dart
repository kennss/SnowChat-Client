/// @file        sessions_table.dart
/// @description Drift tables of the Signal state: SignalState holds it (one row per record); SignalSessions and
///              SignalPreKeys are empty since v29 and stay only for build 1031 installed over a newer one.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-03-29
/// @lastUpdated 2026-12-22 (v29: SignalState — design 2026-12-22-audit-fixes-design §2.3). Earlier 2026-04-26 (header English translation; previous: 2026-03-29)
///
/// @functions
///  - SignalState: the Signal state of this device, one row per record (SignalStateStore)
///  - SignalSessions: emptied by v29, not used
///  - SignalPreKeys: emptied by v29, not used

import 'package:drift/drift.dart';

/// The Signal state of this device (core/crypto/signal_state_store.dart): sessions, prekeys with their private keys,
/// plaintexts not handled yet. No second encryption: the database is encrypted, and the Sender Keys of the groups are
/// kept the same way. This device's identity private key is not here — it stays in secure storage.
@TableIndex(name: 'idx_signal_state_peer', columns: {#peer})
class SignalState extends Table {
  TextColumn get kind => text()(); // StateKind
  TextColumn get key => text()();
  TextColumn get peer => text().nullable()(); // the account the record is about; null: this device's own
  TextColumn get value => text()(); // never logged
  IntColumn get updatedAtMs => integer()();

  @override
  Set<Column> get primaryKey => {kind, key};
}

/// Empty since v29 and not used. Kept because build 1031, installed over a newer one, writes a row on every encrypt.
class SignalSessions extends Table {
  TextColumn get recipientDeviceId =>
      text()(); // format: "recipientSnowId:deviceId"
  BlobColumn get sessionState => blob()(); // libsignal serialized session
  DateTimeColumn get updatedAt => dateTime()();

  @override
  Set<Column> get primaryKey => {recipientDeviceId};
}

/// Empty since v29 and not used; kept with [SignalSessions].
class SignalPreKeys extends Table {
  IntColumn get keyId => integer()();
  BlobColumn get publicKey => blob()();
  BoolColumn get isUsed =>
      boolean().withDefault(const Constant(false))();
  DateTimeColumn get createdAt => dateTime()();

  @override
  Set<Column> get primaryKey => {keyId};
}
