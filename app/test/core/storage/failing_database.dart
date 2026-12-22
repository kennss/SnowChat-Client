/// @file        failing_database.dart
/// @description A database that fails, or dies, on demand: for tests of what the app does when this device cannot store, and
///              of what a killed process leaves.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-22
/// @lastUpdated 2026-12-22 (arm(): a fault at a chosen write, commit, read or begin, once or as a kill)
///
/// @functions
///  - FailingDatabase: a drift interceptor. [FailingDatabase.fail] returns the error a statement throws, or null;
///    [FailingDatabase.arm] fails the n-th call of a kind, or kills the process there
///  - FaultAt / Killed: where a fault comes; what every call of a killed process ends with
///  - failingMemoryDatabase(): an in-memory SnowDatabase behind it
///  - diskFull / diskError / databaseBusy: the errors SQLite gives
library;

import 'dart:async';

import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:snowchat/core/storage/database.dart';

SqliteException diskFull([String text = 'database or disk is full']) =>
    SqliteException(extendedResultCode: 13, message: text);
SqliteException diskError() => SqliteException(extendedResultCode: 10, message: 'disk I/O error');
SqliteException databaseBusy() => SqliteException(extendedResultCode: 5, message: 'database is locked');

/// The process is gone: nothing it still does reaches the database.
class Killed implements Exception {
  @override
  String toString() => 'Killed';
}

enum FaultAt {
  /// The begin of a transaction.
  begin,

  /// A statement that writes.
  write,

  /// The commit fails: nothing was written.
  beforeCommit,

  /// The commit happened and is reported as failed.
  afterCommit,

  /// A read of the Signal state.
  read,
}

class FailingDatabase extends QueryInterceptor {
  Object? Function(String sql, List<Object?> args)? fail;

  FaultAt? _at;
  int _after = 0, _times = 0;
  bool _kill = false;
  SqliteException Function() _error = diskFull;

  /// Commits that happened, and faults that came, so far.
  int commits = 0, fired = 0;

  /// Completes when the process is killed.
  Future<void> get killed => _killed.future;
  final Completer<void> _killed = Completer<void>();
  bool get dead => _killed.isCompleted;

  void die() {
    if (!dead) _killed.complete();
  }

  /// The fault comes after [after] calls at [at], and for [times] of them; [kill]: the process dies there.
  void arm(FaultAt at, {int after = 0, int times = 1, bool kill = false, SqliteException Function() error = diskFull}) {
    _at = at;
    _after = after;
    _times = times;
    _kill = kill;
    _error = error;
  }

  void disarm() => _at = null;

  void _alive() {
    if (dead) throw Killed();
  }

  void _hit(FaultAt here) {
    if (_at != here) return;
    if (_after > 0) {
      _after--;
      return;
    }
    if (_times <= 0) return;
    _times--;
    fired++;
    if (_kill) {
      die();
      throw Killed();
    }
    throw _error();
  }

  void _check(String sql, List<Object?> args) {
    _alive();
    final e = fail?.call(sql, args);
    if (e != null) throw e;
  }

  Future<T> _write<T>(String sql, List<Object?> args, Future<T> Function() run) async {
    _check(sql, args);
    _hit(FaultAt.write);
    return run();
  }

  @override
  TransactionExecutor beginTransaction(QueryExecutor parent) {
    _alive();
    _hit(FaultAt.begin);
    return super.beginTransaction(parent);
  }

  @override
  Future<void> commitTransaction(TransactionExecutor inner) async {
    _alive();
    _hit(FaultAt.beforeCommit);
    await inner.send();
    commits++;
    _hit(FaultAt.afterCommit);
  }

  @override
  Future<void> rollbackTransaction(TransactionExecutor inner) async {
    _alive();
    await inner.rollback();
  }

  @override
  Future<int> runInsert(QueryExecutor executor, String statement, List<Object?> args) =>
      _write(statement, args, () => executor.runInsert(statement, args));

  @override
  Future<int> runUpdate(QueryExecutor executor, String statement, List<Object?> args) =>
      _write(statement, args, () => executor.runUpdate(statement, args));

  @override
  Future<int> runDelete(QueryExecutor executor, String statement, List<Object?> args) =>
      _write(statement, args, () => executor.runDelete(statement, args));

  @override
  Future<void> runCustom(QueryExecutor executor, String statement, List<Object?> args) async {
    _check(statement, args);
    return executor.runCustom(statement, args);
  }

  @override
  Future<List<Map<String, Object?>>> runSelect(QueryExecutor executor, String statement, List<Object?> args) async {
    _alive();
    if (statement.contains('signal_state')) _hit(FaultAt.read);
    return executor.runSelect(statement, args);
  }
}

SnowDatabase failingMemoryDatabase(FailingDatabase faults) =>
    SnowDatabase(NativeDatabase.memory().interceptWith(faults));
