/// @file        device_failure_test.dart
/// @description isDeviceFailure and errorLabel (design 2026-12-22-audit-fixes-design §3.2): the device's errors are
///              recognised also inside the errors that wrap them, everything else is not, and a label never carries an
///              error's text.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-22
/// @lastUpdated 2026-12-30 (F-07: a key store that does not answer). Earlier 2026-12-22
///
/// @functions
///  - main(): the cases
library;

import 'dart:io';

import 'package:dio/dio.dart' show DioException, RequestOptions, Response;
import 'package:drift/drift.dart' show CouldNotRollBackException, Value;
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:snowchat/core/crypto/encrypted_message_handler.dart';
import 'package:snowchat/core/crypto/signal_state_store.dart';
import 'package:snowchat/core/errors/device_failure.dart';
import 'package:snowchat/core/storage/database.dart';
import 'package:snowchat/core/storage/database_key_manager.dart';
import 'package:snowchat/core/storage/encrypted_database.dart';
import 'package:sqlite3/sqlite3.dart';

SqliteException _sqlite(int extended) => SqliteException(extendedResultCode: extended, message: 'secret text');

void main() {
  test('the device\'s own failures', () {
    for (final code in const [3, 5, 6, 7, 8, 9, 10, 13, 14, 15, 10 | (1 << 8), 5 | (2 << 8)]) {
      expect(isDeviceFailure(_sqlite(code)), isTrue, reason: 'SQLite $code');
    }
    expect(isDeviceFailure(const FileSystemException('x')), isTrue);
    expect(isDeviceFailure(PlatformException(code: 'x')), isTrue);
    expect(isDeviceFailure(MissingPluginException()), isTrue);
    expect(isDeviceFailure(const DatabaseKeyUnavailableException('x')), isTrue);
    expect(isDeviceFailure(const DatabaseDamagedException('x')), isTrue);
    expect(isDeviceFailure(const SignalNotReady()), isTrue);
    expect(isDeviceFailure(const SignalStoreUnavailable('x')), isTrue);
  });

  test('everything else is not: a constraint, a damaged file, a bad message', () {
    for (final code in const [1, 11, 19, 19 | (8 << 8), 26]) {
      expect(isDeviceFailure(_sqlite(code)), isFalse, reason: 'SQLite $code');
    }
    for (final e in [const FormatException('x'), StateError('x'), TypeError(), 'x', null]) {
      expect(isDeviceFailure(e), isFalse);
    }
  });

  test('inside the errors that wrap a cause', () {
    final full = _sqlite(13);
    final rollback = CouldNotRollBackException(full, StackTrace.empty, 'secret text');
    expect(isDeviceFailure(rollback), isTrue);
    expect(isDeviceFailure(SealedDecryptException(null, 'd', rollback)), isTrue);
    expect(isDeviceFailure(const SealedDecryptException(null, 'd', FormatException('x'))), isFalse);
  });

  test('a real failure out of the database isolate, and its label has no bound value', () async {
    final dir = Directory.systemTemp.createTempSync('device_failure');
    addTearDown(() => dir.deleteSync(recursive: true));
    final db = SnowDatabase(NativeDatabase.createInBackground(File('${dir.path}/a.db')));
    addTearDown(db.close);
    await db.customStatement('SELECT 1');
    await db.customStatement('PRAGMA query_only = ON');
    Object? thrown;
    try {
      await DriftSignalStateStore(db).apply(StateBatch()..put(StateKind.opened, 'k', 'the plaintext'), generation: 0);
    } catch (e) {
      thrown = e;
    }
    expect(thrown, isA<SignalStoreUnavailable>());
    expect(isDeviceFailure((thrown! as SignalStoreUnavailable).cause), isTrue);
    final label = errorLabel(thrown);
    expect(label, contains('SqliteException(8'));
    expect('$label$thrown', isNot(contains('plaintext')));
  });

  test('labels name kinds and codes only', () {
    expect(errorLabel(SealedDecryptException('snowaa', 'd', _sqlite(13))), 'SealedDecryptException < SqliteException(13)');
    expect(errorLabel(const FileSystemException('m', '/path', OSError('No space', 28))), 'FileSystemException(28)');
    expect(errorLabel(const FormatException('secret text')), 'FormatException');
    final request = RequestOptions(path: '/secret');
    expect(errorLabel(DioException.connectionError(requestOptions: request, reason: 'secret')),
        'DioException(connectionError)');
    expect(errorLabel(DioException(requestOptions: request, response: Response(requestOptions: request, statusCode: 409))),
        'DioException(409)');
  });

  group('DriftSignalStateStore', () {
    late SnowDatabase db;
    late DriftSignalStateStore store;
    setUp(() {
      db = SnowDatabase(NativeDatabase.memory());
      store = DriftSignalStateStore(db);
    });
    tearDown(() => db.close());

    test('writes a batch, reads it back by peer and by key', () async {
      await store.apply(
          StateBatch()
            ..put(StateKind.session, 'a:1', 's', peer: 'a')
            ..put(StateKind.remote, 'b', 'r', peer: 'b')
            ..put(StateKind.opk, '7', 'o'),
          generation: 0);
      expect(await store.loadAll(), hasLength(3));
      expect(await store.loadPeer('a'), [(kind: 'session', key: 'a:1', peer: 'a', value: 's')]);
      expect(await store.loadKeys(StateKind.opk, ['7', '8']), [(kind: 'opk', key: '7', peer: null, value: 'o')]);
      await store.apply(StateBatch()..delete(StateKind.session, 'a:1')..put(StateKind.opk, '7', 'o2'), generation: 0);
      expect(await store.loadPeer('a'), isEmpty);
      expect((await store.loadKeys(StateKind.opk, ['7'])).single.value, 'o2');
    });

    test('all of a batch or none of it', () async {
      await db.customStatement("CREATE TRIGGER stop BEFORE INSERT ON signal_state WHEN NEW.kind = 'opk' "
          "BEGIN SELECT RAISE(ABORT, 'stopped'); END");
      await expectLater(
          store.apply(StateBatch()..put(StateKind.session, 'a:1', 's')..put(StateKind.opk, '7', 'o'), generation: 0),
          throwsA(isA<SignalStoreUnavailable>()));
      expect(await store.loadAll(), isEmpty);
    });

    test('writes nothing under a generation that is over', () async {
      store.raiseGeneration();
      await expectLater(store.apply(StateBatch()..put(StateKind.session, 'a:1', 's'), generation: 0),
          throwsA(isA<SignalStoreUnavailable>().having((e) => e.cause, 'cause', isA<StaleSignalGeneration>())));
      expect(await store.loadAll(), isEmpty);
    });

    test('refuses to run inside a transaction of the caller', () async {
      await expectLater(
          db.transaction(() => store.apply(StateBatch()..put(StateKind.session, 'a:1', 's'), generation: 0)),
          throwsStateError);
      await db.into(db.signalState).insert(SignalStateCompanion.insert(
          kind: 'meta', key: 'v', peer: const Value(null), value: '1', updatedAtMs: 0));
      expect(await store.loadAll(), hasLength(1));
    });
  });
}
