/// @file        signal_state_store.dart
/// @description The Signal state of this device as records in the encrypted database (table signal_state) — sessions,
///              archived sessions, base keys seen, peers' identity keys, prekeys and opened plaintexts (design
///              Documentation/TO-DO/2026-12-22-audit-fixes-design.md §2). The database is the original, the caller's
///              memory a copy: SignalProtocolService computes on copies, writes one [StateBatch], and only then
///              publishes to memory and returns.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-22
/// @lastUpdated 2026-12-22
///
/// @functions
///  - StateKind: the kinds of records
///  - StateRecord: one record as read
///  - StateBatch.put / delete / deletedKinds / isEmpty: the changes of one operation
///  - SignalStateStore: loadAll, loadPeer, loadKeys, apply, generation, raiseGeneration
///  - DriftSignalStateStore: the store over SnowDatabase
///  - SignalStoreUnavailable / SignalNotReady: the device could not do its part — nothing about any message
///
/// Notes:
///  - A record's value holds private keys and plaintext: never logged, and no exception here carries more than the
///    kind of its cause (a SqliteException's text names the bound values).
///  - [SignalStateStore.apply] refuses to run inside a caller's transaction: its commit would be a savepoint, and the
///    caller's rollback would take back a ratchet step whose ciphertext is already out.
///  - After apply threw it is not known whether the batch was committed: the caller reads every record it touched
///    again before it uses them (§2.1-5).
library;

import 'package:drift/drift.dart';

import '../storage/database.dart';

/// The kinds of [SignalState] records.
abstract final class StateKind {
  /// snowId:deviceId → the active session.
  static const session = 'session';

  /// snowId:deviceId → the archived sessions (apart from the active one, so that a message does not write them again).
  static const archive = 'archive';

  /// snowId:hash of the base key → a first message's base key: when it came, the messages seen under it, the state kept.
  static const base = 'base';

  /// snowId → the account's X25519 identity key.
  static const remote = 'remote';

  /// key id → signed prekey / one-time prekey with its private key.
  static const spk = 'spk';
  static const opk = 'opk';

  /// envelope key → plaintext opened and not handled yet ([StateRecord.peer]: its sender).
  static const opened = 'opened';

  /// name → format version, this device's identity public key, hash of the store file that was moved.
  static const meta = 'meta';
}

/// One record as read. [peer]: the account it is about; null for this device's own.
typedef StateRecord = ({String kind, String key, String? peer, String value});

/// The changes one operation makes: all of them are written, or none.
class StateBatch {
  final Map<(String, String), ({String? peer, String value})> puts = {};
  final Set<(String, String)> deletes = {};

  /// Every record of these kinds goes, before [puts].
  final Set<String> deletedKinds = {};

  bool get isEmpty => puts.isEmpty && deletes.isEmpty && deletedKinds.isEmpty;

  void put(String kind, String key, String value, {String? peer}) {
    deletes.remove((kind, key));
    puts[(kind, key)] = (peer: peer, value: value);
  }

  void delete(String kind, String key) {
    puts.remove((kind, key));
    deletes.add((kind, key));
  }
}

/// This device could not read or write the Signal state. Says nothing about any message (§3.2).
class SignalStoreUnavailable implements Exception {
  /// The cause, for [isDeviceFailure]'s callers that look inside. Never print it: its text can hold what was written.
  final Object cause;
  const SignalStoreUnavailable(this.cause);

  @override
  String toString() => 'SignalStoreUnavailable(${cause.runtimeType})';
}

/// The Signal state is not loaded yet, or loading it failed and is tried again (§3.1).
class SignalNotReady implements Exception {
  /// Why loading it failed; null: not loaded yet. Never print it (see [SignalStoreUnavailable.cause]).
  final Object? cause;
  const SignalNotReady([this.cause]);

  @override
  String toString() => 'SignalNotReady';
}

/// The store was cleared or replaced while the operation ran: its records belong to an account that is gone (§2.2).
class StaleSignalGeneration implements Exception {
  const StaleSignalGeneration();

  @override
  String toString() => 'StaleSignalGeneration';
}

abstract interface class SignalStateStore {
  /// Raised at the end of every operation on the whole store (clear, move, account wipe).
  int get generation;
  void raiseGeneration();

  Future<List<StateRecord>> loadAll();

  /// Every record about the account [peer].
  Future<List<StateRecord>> loadPeer(String peer);

  /// The records of [keys] that exist.
  Future<List<StateRecord>> loadKeys(String kind, Iterable<String> keys);

  /// All of [batch], or none of it. [generation]: the one the caller computed under — nothing is written when it was
  /// raised meanwhile. Throws [SignalStoreUnavailable].
  Future<void> apply(StateBatch batch, {required int generation});
}

class DriftSignalStateStore implements SignalStateStore {
  final SnowDatabase _db;
  DriftSignalStateStore(this._db);

  @override
  int get generation => _generation;
  int _generation = 0;

  @override
  void raiseGeneration() => _generation++;

  static StateRecord _record(SignalStateData r) => (kind: r.kind, key: r.key, peer: r.peer, value: r.value);

  Future<List<StateRecord>> _read(Selectable<SignalStateData> query) async {
    try {
      return [for (final r in await query.get()) _record(r)];
    } catch (e) {
      throw SignalStoreUnavailable(e);
    }
  }

  @override
  Future<List<StateRecord>> loadAll() => _read(_db.select(_db.signalState));

  @override
  Future<List<StateRecord>> loadPeer(String peer) =>
      _read(_db.select(_db.signalState)..where((t) => t.peer.equals(peer)));

  @override
  Future<List<StateRecord>> loadKeys(String kind, Iterable<String> keys) =>
      _read(_db.select(_db.signalState)..where((t) => t.kind.equals(kind) & t.key.isIn(keys)));

  @override
  Future<void> apply(StateBatch batch, {required int generation}) async {
    if (batch.isEmpty) return;
    // A programming error, not a device failure.
    if (_db.insideTransaction) throw StateError('Signal state written inside a transaction of the caller');
    final now = DateTime.now().millisecondsSinceEpoch;
    try {
      await _db.transaction(() async {
        if (batch.deletedKinds.isNotEmpty) {
          await (_db.delete(_db.signalState)..where((t) => t.kind.isIn(batch.deletedKinds))).go();
        }
        for (final (kind, key) in batch.deletes) {
          await (_db.delete(_db.signalState)..where((t) => t.kind.equals(kind) & t.key.equals(key))).go();
        }
        for (final MapEntry(key: (kind, key), value: (:peer, :value)) in batch.puts.entries) {
          await _db.into(_db.signalState).insertOnConflictUpdate(SignalStateCompanion.insert(
              kind: kind, key: key, peer: Value(peer), value: value, updatedAtMs: now));
        }
        // Last: a clear that ran while this waited for the database is seen, and the throw rolls it all back.
        if (generation != _generation) throw const StaleSignalGeneration();
      });
    } catch (e) {
      throw SignalStoreUnavailable(e);
    }
  }
}
