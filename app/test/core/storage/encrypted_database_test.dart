/// @file        encrypted_database_test.dart
/// @description At-rest protection level 1 — host-testable parts of the
///              encrypted database opener: legacy / undecryptable file
///              classification, the "never run without SQLite3 Multiple
///              Ciphers" guard and the cipher format check,
///              the on-disk layout and the retry-after-locked-keychain
///              lazy executor. DR-11: a failed key statement is rethrown without the statement.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-11-11
/// @lastUpdated 2026-12-30 (F-07: a database that does not open). Earlier 2026-12-14 (DR-11: keyStatementFailure)
///
/// @functions
///  - _TestDb: minimal drift database for the executor tests
///  - main(): test cases
library;

import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:snowchat/core/crypto/identity_manager.dart';
import 'package:snowchat/core/storage/database_key_manager.dart';
import 'package:snowchat/core/storage/encrypted_database.dart';
import 'package:snowchat/core/storage/local_file_protection.dart';
import 'package:sqlite3/sqlite3.dart' as sql;

import '../crypto/identity_test_support.dart';

class _TestDb extends GeneratedDatabase {
  _TestDb(super.executor);

  @override
  Iterable<TableInfo<Table, dynamic>> get allTables => const [];

  @override
  int get schemaVersion => 1;
}

void main() {
  group('legacy detection', () {
    final plainHeader = [...ascii.encode('SQLite format 3'), 0];

    test('plaintext SQLite header is recognised', () {
      expect(isPlaintextSqliteHeader(plainHeader), isTrue);
      expect(isPlaintextSqliteHeader([...plainHeader, 1, 2, 3]), isTrue);
    });

    test('random salt / short / empty header is not plaintext', () {
      expect(isPlaintextSqliteHeader(List<int>.generate(16, (i) => i * 7)),
          isFalse);
      expect(isPlaintextSqliteHeader(plainHeader.sublist(0, 10)), isFalse);
      expect(isPlaintextSqliteHeader(const []), isFalse);
    });

    test('NOTADB on a plaintext file → delete as legacy', () {
      expect(classifyOpenFailure(plainHeader),
          DbOpenFailureAction.deleteLegacyPlaintext);
    });

    test('NOTADB on ciphertext → keep (never delete)', () {
      expect(classifyOpenFailure(List<int>.generate(16, (i) => 255 - i)),
          DbOpenFailureAction.keep);
      expect(classifyOpenFailure(const []), DbOpenFailureAction.keep);
    });

    test('a real plaintext sqlite3 file is classified as legacy', () {
      final dir = Directory.systemTemp.createTempSync('enc_db_test');
      addTearDown(() => dir.deleteSync(recursive: true));
      final path = '${dir.path}/legacy.db';
      final db = sql.sqlite3.open(path);
      db.execute('CREATE TABLE t (x TEXT); INSERT INTO t VALUES (\'hello\');');
      db.dispose();
      final header = File(path).readAsBytesSync().sublist(0, 16);
      expect(classifyOpenFailure(header),
          DbOpenFailureAction.deleteLegacyPlaintext);
    });
  });

  group('cipher library guard', () {
    test('the bundled library is SQLite3 Multiple Ciphers', () {
      expect(requireCipherLibrary(), startsWith('SQLite3 Multiple Ciphers'));
    });

    test('an empty version (stock sqlite3) is refused loudly', () {
      expect(() => checkCipherLibraryVersion(null), throwsStateError);
      expect(() => checkCipherLibraryVersion('  '), throwsStateError);
      expect(checkCipherLibraryVersion(' SQLite3 Multiple Ciphers 2.7.1 '),
          'SQLite3 Multiple Ciphers 2.7.1');
    });

    test('only the SQLCipher 4 format passes the read-back', () {
      checkCipherFormat(cipher: 'sqlcipher', legacy: 4);
      checkCipherFormat(cipher: 'sqlcipher', legacy: '4');
      expect(() => checkCipherFormat(cipher: 'chacha20', legacy: 0),
          throwsStateError);
      expect(() => checkCipherFormat(cipher: 'sqlcipher', legacy: 0),
          throwsStateError);
      expect(() => checkCipherFormat(cipher: null, legacy: null),
          throwsStateError);
    });
  });

  test('DR-11: a failed key statement keeps its codes, not the key', () {
    final key = 'ab' * 32;
    final failed = sql.SqliteException(
      extendedResultCode: sql.SqlError.SQLITE_NOTADB,
      message: 'file is not a database',
      causingStatement: "PRAGMA key = \"x'$key'\";",
      parametersToStatement: const [],
      operation: 'executing',
    );
    expect(failed.toString(), contains(key), reason: 'what package:sqlite3 prints');
    final clean = keyStatementFailure(failed);
    expect(clean.toString(), isNot(contains(key)));
    expect(clean.resultCode, sql.SqlError.SQLITE_NOTADB);
    expect(clean.extendedResultCode, failed.extendedResultCode);
    expect(clean.message, failed.message);
  });

  test('layout: database lives in its own backup-excluded directory', () {
    const paths = EncryptedDatabasePaths('/docs');
    expect(paths.directory, '/docs/snowchat_db');
    expect(paths.database, '/docs/snowchat_db/snowchat.db');
    expect(paths.databaseFiles, contains('/docs/snowchat_db/snowchat.db-wal'));
    expect(paths.databaseFiles, contains('/docs/snowchat_db/snowchat.db-shm'));
    expect(paths.legacyPlaintextFiles, contains('/docs/snowchat.db'));
    expect(paths.legacyPlaintextFiles, isNot(contains(paths.database)));
    expect(paths.setAsideFiles(), isEmpty);
  });

  group('a database that does not open (F-07)', () {
    late EncryptedDatabasePaths paths;
    late InMemorySecureStorage storage;
    final key = 'ab' * 32;

    setUp(() {
      final docs = Directory.systemTemp.createTempSync('damaged_db');
      addTearDown(() => docs.deleteSync(recursive: true));
      paths = EncryptedDatabasePaths(docs.path);
      Directory(paths.directory).createSync();
      storage = InMemorySecureStorage();
    });

    void make(String text) {
      final db = sql.sqlite3.open(paths.database);
      encryptedConnectionSetup(key)(db);
      db.execute('CREATE TABLE t (x TEXT)');
      db.execute('INSERT INTO t VALUES (?)', [text]);
      db.dispose();
    }

    void damage() {
      final f = File(paths.database).openSync(mode: FileMode.append)..setPositionSync(100);
      f.writeByteSync(0x55);
      f.closeSync();
    }

    test('one damaged byte: reported, nothing moved, nothing deleted', () {
      make('a');
      expect(preflightExistingDatabase(paths, key), isTrue);
      damage();
      final before = File(paths.database).readAsBytesSync();
      expect(preflightExistingDatabase(paths, key), isFalse);
      expect(() => settleUnopenableDatabase(paths, hasAccount: true, reason: 'x'),
          throwsA(isA<DatabaseDamagedException>()));
      expect(File(paths.database).readAsBytesSync(), before);
      expect(paths.setAsideFiles(), isEmpty);
    });

    test('a copy set aside never replaces an earlier one, not even in the same moment', () {
      // The one copy of builds up to 1032 has no time in its name.
      File('${paths.database}.undecryptable').writeAsStringSync('old');
      final now = DateTime.utc(2026, 12, 30, 12);
      final kept = <String>[];
      for (final text in ['a', 'b', 'c']) {
        make(text);
        damage();
        kept.add(String.fromCharCodes(File(paths.database).readAsBytesSync()));
        setAsideDatabase(paths, now: now);
        expect(File(paths.database).existsSync(), isFalse);
      }
      final copies = paths.setAsideFiles();
      expect(copies, hasLength(4));
      final contents = [for (final f in copies) String.fromCharCodes(File(f).readAsBytesSync())];
      expect(contents, containsAll(<String>['old', ...kept]));
    });

    test('the sidecars go with their database under names SQLite finds', () {
      File(paths.database).writeAsStringSync('db');
      File('${paths.database}-wal').writeAsStringSync('wal');
      setAsideDatabase(paths, now: DateTime.utc(2026, 12, 30));
      final copy = paths.setAsideFiles().singleWhere((f) => !f.endsWith('-wal'));
      expect(File('$copy-wal').readAsStringSync(), 'wal');
    });

    test('starting empty keeps the attachments of the messages too', () {
      make('a');
      damage();
      final photos = Directory('${paths.documentsPath}/${AttachmentStorage.directoryName}')..createSync();
      File('${photos.path}/p.jpg').writeAsStringSync('photo');
      startWithEmptyDatabase(paths);
      expect(File(paths.database).existsSync(), isFalse);
      expect(paths.setAsideFiles(), hasLength(1));
      expect(photos.existsSync(), isFalse);
      final kept = AttachmentStorage.directories(paths.documentsPath).single;
      expect(File('${kept.path}/p.jpg').readAsStringSync(), 'photo');
    });

    test('no key on readable storage: with an account the database stays and is reported', () async {
      make('a');
      final before = File(paths.database).readAsBytesSync();
      storage.data[IdentityManager.snowIdStorageKey] = 'snow1';
      await expectLater(settleKeylessDatabase(paths, storage), throwsA(isA<DatabaseDamagedException>()));
      expect(File(paths.database).readAsBytesSync(), before);
    });

    test('a store that lies about being empty costs no database (F-01)', () async {
      make('a');
      final before = File(paths.database).readAsBytesSync();
      await settleKeylessDatabase(paths, storage); // no key, no account: what a wipe left behind
      expect(File(paths.setAsideFiles().single).readAsBytesSync(), before);
    });

    test('an account that cannot be read decides nothing', () async {
      make('a');
      storage.failReadsFor.add(IdentityManager.snowIdStorageKey);
      await expectLater(settleKeylessDatabase(paths, storage), throwsA(isA<DatabaseKeyUnavailableException>()));
      expect(File(paths.database).existsSync(), isTrue);
    });

    test('a plaintext database of an old build is still deleted', () async {
      final db = sql.sqlite3.open(paths.database);
      db.execute('CREATE TABLE t (x TEXT)');
      db.dispose();
      storage.data[IdentityManager.snowIdStorageKey] = 'snow1';
      await settleKeylessDatabase(paths, storage);
      expect(File(paths.database).existsSync(), isFalse);
    });

    test('the open can be tried again after the user decided', () async {
      var damaged = true;
      final db = _TestDb(RetryableLazyDatabase(() async {
        if (damaged) throw const DatabaseDamagedException('x');
        return NativeDatabase.memory();
      }));
      addTearDown(db.close);
      await expectLater(db.customSelect('SELECT 1').get(), throwsA(isA<DatabaseDamagedException>()));
      damaged = false;
      await db.customSelect('SELECT 1').get();
    });
  });

  group('RetryableLazyDatabase', () {
    test('locked keychain: first query fails, a later one opens', () async {
      var attempts = 0;
      final db = _TestDb(RetryableLazyDatabase(() async {
        attempts++;
        if (attempts == 1) {
          throw const DatabaseKeyUnavailableException('locked');
        }
        return NativeDatabase.memory();
      }));
      addTearDown(db.close);

      await expectLater(db.customSelect('SELECT 1 AS v').get(),
          throwsA(isA<DatabaseKeyUnavailableException>()));
      final rows = await db.customSelect('SELECT 1 AS v').get();
      expect(rows.single.read<int>('v'), 1);
      expect(attempts, 2);
    });

    test('non-retryable failure stays sticky (no silent re-open)', () async {
      var attempts = 0;
      final db = _TestDb(RetryableLazyDatabase(() async {
        attempts++;
        throw StateError('SQLCipher missing');
      }));
      addTearDown(db.close);

      await expectLater(
          db.customSelect('SELECT 1').get(), throwsA(isA<StateError>()));
      await expectLater(
          db.customSelect('SELECT 1').get(), throwsA(isA<StateError>()));
      expect(attempts, 1);
    });

    test('concurrent first queries share one open', () async {
      var attempts = 0;
      final db = _TestDb(RetryableLazyDatabase(() async {
        attempts++;
        await Future<void>.delayed(const Duration(milliseconds: 10));
        return NativeDatabase.memory();
      }));
      addTearDown(db.close);
      await Future.wait([
        for (var i = 0; i < 4; i++) db.customSelect('SELECT 1').get(),
      ]);
      expect(attempts, 1);
    });
  });
}
