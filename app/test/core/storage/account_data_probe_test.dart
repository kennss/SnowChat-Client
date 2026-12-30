/// @file        account_data_probe_test.dart
/// @description Account-switch isolation §4.2: AccountDataProbe judges by content — every drift table of
///              SnowDatabase is sorted into evidence / support (one set each); a fresh install's database made by the
///              real open path (SQLCipher, onCreate) and an empty storage hold no account data; a row in an evidence
///              table, a peer's verification record or a removed-chat list in secure storage, a file in the
///              attachments folder each count; a database that cannot be opened and a storage that cannot be read
///              count as data (unknown = there is some).
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-20
/// @lastUpdated 2026-12-30 (attachments set aside are account data). Earlier 2026-12-22 (signal_state is judged by the kind of its records). Earlier 2026-12-20
///
/// @functions
///  - _Storage: InMemorySecureStorage that can refuse readAll
///  - main(): the cases
library;

import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:snowchat/core/storage/account_data_probe.dart';
import 'package:snowchat/core/storage/database.dart';
import 'package:snowchat/core/storage/encrypted_database.dart';
import 'package:snowchat/core/storage/local_file_protection.dart';

import '../crypto/identity_test_support.dart';

const _peer = 'snowaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const paths = MethodChannel('plugins.flutter.io/path_provider');
  late Directory docs;
  late InMemorySecureStorage storage;
  setUp(() {
    docs = Directory.systemTemp.createTempSync('probe_docs');
    storage = InMemorySecureStorage();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(paths, (_) async => docs.path);
  });
  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(paths, null);
    docs.deleteSync(recursive: true);
  });

  AccountDataProbe probe(Future<SnowDatabase> Function() database) => AccountDataProbe(
        storage: storage,
        database: database,
        documentsDirectory: () async => docs,
      );

  test('every table of SnowDatabase is sorted, once', () {
    final db = SnowDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final names = {for (final t in db.allTables) t.actualTableName};
    expect(AccountDataTables.evidence.intersection(AccountDataTables.support), isEmpty);
    expect({...AccountDataTables.evidence, ...AccountDataTables.support}, names,
        reason: 'a new table must be put in AccountDataTables.evidence or .support');
  });

  test('a fresh install (the real open path) holds no account data', () async {
    final db = SnowDatabase(openEncryptedDatabase(storage: storage, allowKeyCreation: true));
    addTearDown(db.close);
    await db.customStatement('SELECT 1'); // the start-up pre-warm: the file and its key are made
    expect(File('${docs.path}/snowchat_db/snowchat.db').existsSync(), isTrue);
    expect(await probe(() async => db).hasAccountData(), isFalse,
        reason: 'a database file and its key are on every install — they are not data');
  });

  test('a row in an evidence table is data; a support table row is not', () async {
    final db = SnowDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    await db.customStatement(
        'INSERT INTO sealed_consumed (ek_hash, sender_tag, expires_at_ms) VALUES (?, ?, ?)', [
      Uint8List.fromList([1]),
      Uint8List.fromList([2]),
      1,
    ]);
    expect(await probe(() async => db).hasAccountData(), isFalse);
    await db.into(db.blockedAccounts).insert(
        BlockedAccountsCompanion.insert(snowId: _peer, blocked: true, updatedAtMs: 0));
    expect(await probe(() async => db).hasAccountData(), isTrue);
  });

  test('a session record of the Signal state is data; prekeys and meta records are not', () async {
    final db = SnowDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    Future<void> put(String kind, String key) => db.into(db.signalState).insert(
        SignalStateCompanion.insert(kind: kind, key: key, value: '{}', updatedAtMs: 0));
    for (final kind in const ['spk', 'opk', 'meta']) {
      await put(kind, '1');
    }
    expect(await probe(() async => db).hasAccountData(), isFalse);
    for (final kind in const ['session', 'archive', 'base', 'remote', 'opened']) {
      await put(kind, _peer);
      expect(await probe(() async => db).hasAccountData(), isTrue, reason: kind);
      await (db.delete(db.signalState)..where((t) => t.kind.equals(kind))).go();
    }
  });

  test('a peer\'s verification record or the removed-chat list in secure storage is data', () async {
    final db = SnowDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    await storage.write('display_name', 'a'); // a setting alone is not
    expect(await probe(() async => db).hasAccountData(), isFalse);
    await storage.write('identity_vouched:$_peer', '1');
    expect(await probe(() async => db).hasAccountData(), isTrue);
    await storage.delete('identity_vouched:$_peer');
    await storage.write('locally_deleted_conversation_ids', '[]');
    expect(await probe(() async => db).hasAccountData(), isTrue);
  });

  test('a file in the attachments folder is data — looked at before the database', () async {
    Directory('${docs.path}/snowchat_attachments').createSync();
    File('${docs.path}/snowchat_attachments/x.jpg').writeAsStringSync('x');
    var opened = false;
    expect(await probe(() async {
      opened = true;
      return SnowDatabase(NativeDatabase.memory());
    }).hasAccountData(), isTrue);
    expect(opened, isFalse, reason: 'the folder is the cheapest answer');
  });

  test('so is a file of a message store that was set aside', () async {
    Directory('${docs.path}/snowchat_attachments').createSync();
    File('${docs.path}/snowchat_attachments/x.jpg').writeAsStringSync('x');
    AttachmentStorage.setAside(docs.path, time: '1');
    final db = SnowDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    expect(await probe(() async => db).hasAccountData(), isTrue);
  });

  test('unknown is data: a database that cannot be opened, a storage that cannot be read', () async {
    expect(await probe(() async => throw StateError('locked')).hasAccountData(), isTrue);
    storage.failReadAll = true;
    final db = SnowDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    expect(await probe(() async => db).hasAccountData(), isTrue);
  });
}
