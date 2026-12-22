/// @file        memory_state_store.dart
/// @description SignalStateStore over a map, for tests: what a commit leaves is what the next process reads. It can fail a commit
///              before or after it happened, as a real database does.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-22
/// @lastUpdated 2026-12-22
///
/// @functions
///  - MemorySignalStateStore: records, failNext, failReads, commits
///
/// Notes:
///  - failNext: applied to the next apply() that writes something, then gone. FailedCommit.unclear — written, and reported as failed.
library;

import 'package:snowchat/core/crypto/signal_state_store.dart';

enum FailedCommit { notWritten, unclear }

class MemorySignalStateStore implements SignalStateStore {
  final Map<(String, String), StateRecord> records;
  MemorySignalStateStore([Map<(String, String), StateRecord>? records]) : records = {...?records};

  FailedCommit? failNext;

  /// Every apply() fails while set.
  bool failWrites = false;
  bool failReads = false;
  int commits = 0;

  /// Runs once, while the next commit is on its way.
  void Function()? duringApply;

  /// What a process started now would read.
  MemorySignalStateStore copy() => MemorySignalStateStore(records);

  Iterable<StateRecord> of(String kind) => records.values.where((r) => r.kind == kind);

  @override
  int generation = 0;

  @override
  void raiseGeneration() => generation++;

  Future<List<StateRecord>> _read(bool Function(StateRecord r) where) async {
    await null;
    if (failReads) throw const SignalStoreUnavailable('read');
    return records.values.where(where).toList();
  }

  @override
  Future<List<StateRecord>> loadAll() => _read((_) => true);

  @override
  Future<List<StateRecord>> loadPeer(String peer) => _read((r) => r.peer == peer);

  @override
  Future<List<StateRecord>> loadKeys(String kind, Iterable<String> keys) =>
      _read((r) => r.kind == kind && keys.contains(r.key));

  @override
  Future<void> apply(StateBatch batch, {required int generation}) async {
    if (batch.isEmpty) return;
    await null;
    final during = duringApply;
    duringApply = null;
    during?.call();
    final fail = failNext;
    failNext = null;
    if (fail == FailedCommit.notWritten || failWrites) throw const SignalStoreUnavailable('write');
    if (generation != this.generation) throw const SignalStoreUnavailable(StaleSignalGeneration());
    records.removeWhere((k, _) => batch.deletedKinds.contains(k.$1) || batch.deletes.contains(k));
    batch.puts.forEach((k, v) => records[k] = (kind: k.$1, key: k.$2, peer: v.peer, value: v.value));
    commits++;
    if (fail == FailedCommit.unclear) throw const SignalStoreUnavailable('unclear');
  }
}
