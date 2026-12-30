/// @file        sqlcipher410_fixture_test.dart
/// @description The database library must open what builds up to 1023 wrote:
///              a real SQLCipher 4.10.0 file (raw key, WAL, secure_delete,
///              overflow blob, deleted rows, user_version 27 — see
///              test/fixtures/sqlcipher410/README.md), opened through the
///              app's own preflight and drift connection setup. Also pins the
///              format of new files (SQLCipher 4, not the sqlite3mc default)
///              and that a wrong key moves the file aside byte-for-byte.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-12
/// @lastUpdated 2026-12-30 (F-07: a wrong key moves nothing by itself). Earlier 2026-12-12
///
/// @functions
///  - _TestDb: minimal drift database over a NativeDatabase
///  - _stage(): copy the fixture into a fresh documents directory
///  - main(): test cases
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:snowchat/core/storage/encrypted_database.dart';
import 'package:sqlite3/sqlite3.dart' as sql;

/// Test-only key the fixture was written with. Not a secret: it protects
/// nothing but the fixture.
const _fixtureKey =
    '42d862fe8f696f7f94ebd90c201cb5dfbccbbabb55996080ec1153aa6b664860';
const _fixturePath = 'test/fixtures/sqlcipher410/sqlcipher410_raw_key.db';

class _TestDb extends GeneratedDatabase {
  _TestDb(super.executor);

  @override
  Iterable<TableInfo<Table, dynamic>> get allTables => const [];

  @override
  int get schemaVersion => 27;
}

/// Copies the fixture to `<tmp>/snowchat_db/snowchat.db`; returns the layout.
EncryptedDatabasePaths _stage() {
  final docs = Directory.systemTemp.createTempSync('sqlcipher410_fixture');
  addTearDown(() => docs.deleteSync(recursive: true));
  final paths = EncryptedDatabasePaths(docs.path);
  Directory(paths.directory).createSync(recursive: true);
  File(_fixturePath).copySync(paths.database);
  return paths;
}

String _sha256(String path) =>
    sha256.convert(File(path).readAsBytesSync()).toString();

void main() {
  test('preflight opens the SQLCipher 4.10 file in place, bytes unchanged', () {
    final paths = _stage();
    final before = _sha256(paths.database);

    expect(preflightExistingDatabase(paths, _fixtureKey), isTrue);

    expect(File(paths.database).existsSync(), isTrue);
    expect(_sha256(paths.database), before);
    expect(paths.setAsideFiles(), isEmpty);
  });

  test('the drift connection setup reads every row of the 4.10 file', () async {
    final paths = _stage();
    final db = _TestDb(
      NativeDatabase(
        File(paths.database),
        setup: encryptedConnectionSetup(_fixtureKey),
      ),
    );
    addTearDown(db.close);

    final count = await db
        .customSelect('SELECT count(*) AS n FROM messages')
        .getSingle();
    expect(count.read<int>('n'), 250);

    final row = await db
        .customSelect('SELECT conv, body, sent_at FROM messages WHERE id = 42')
        .getSingle();
    expect(row.read<String>('conv'), 'conv-0');
    expect(row.read<String>('body'), 'message 42 — 한글 ✓');
    expect(row.read<int>('sent_at'), 1765000042000);

    final blob = await db
        .customSelect('SELECT data FROM attachments')
        .getSingle();
    expect(
      sha256.convert(blob.read<Uint8List>('data')).toString(),
      'f8aed270a592b255d90b04785c0b130a968ae204948fc2755db1861c810c6c83',
    );

    final version = await db.customSelect('PRAGMA user_version').getSingle();
    expect(version.data.values.single, 27);
    final check = await db.customSelect('PRAGMA integrity_check').getSingle();
    expect(check.data.values.single, 'ok');
  });

  test('a wrong key leaves the file as it is; set aside, it is unchanged', () {
    final paths = _stage();
    final before = _sha256(paths.database);
    final wrongKey = 'f' * 64;

    expect(preflightExistingDatabase(paths, wrongKey), isFalse);
    expect(_sha256(paths.database), before);

    setAsideDatabase(paths);
    expect(File(paths.database).existsSync(), isFalse);
    expect(_sha256(paths.setAsideFiles().single), before);
  });

  test('without the SQLCipher 4 settings the file does not open', () {
    final paths = _stage();
    final db = sql.sqlite3.open(paths.database, mode: sql.OpenMode.readOnly);
    addTearDown(db.dispose);
    db.execute("PRAGMA key = \"x'$_fixtureKey'\";");
    expect(
      () => db.select('SELECT count(*) FROM sqlite_master'),
      throwsA(
        isA<sql.SqliteException>().having(
          (e) => e.resultCode,
          'resultCode',
          sql.SqlError.SQLITE_NOTADB,
        ),
      ),
    );
  });

  test('a new database is written in the SQLCipher 4 format', () async {
    final docs = Directory.systemTemp.createTempSync('sqlcipher_new_db');
    addTearDown(() => docs.deleteSync(recursive: true));
    final file = File('${docs.path}/new.db');

    final db = _TestDb(
      NativeDatabase(file, setup: encryptedConnectionSetup(_fixtureKey)),
    );
    await db.customStatement('CREATE TABLE t (x TEXT)');
    await db.customStatement("INSERT INTO t VALUES ('kept')");
    await db.close();

    final header = file.openSync().readSync(16);
    expect(isPlaintextSqliteHeader(header), isFalse);

    // sqlite3mc's default format (no cipher settings) cannot read it ...
    final plain = sql.sqlite3.open(file.path, mode: sql.OpenMode.readOnly);
    plain.execute("PRAGMA key = \"x'$_fixtureKey'\";");
    expect(
      () => plain.select('SELECT x FROM t'),
      throwsA(isA<sql.SqliteException>()),
    );
    plain.dispose();

    // ... the SQLCipher 4 settings can.
    final reopened = _TestDb(
      NativeDatabase(file, setup: encryptedConnectionSetup(_fixtureKey)),
    );
    addTearDown(reopened.close);
    final row = await reopened.customSelect('SELECT x FROM t').getSingle();
    expect(row.read<String>('x'), 'kept');
  });
}
