/// @file        contact_dao_names_test.dart
/// @description ContactDao.accountsNamed (F-24): a name this user gave an account (an alias) counts as that account's
///              name, case-insensitively, like a contact row's or a certificate's.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-09
/// @lastUpdated 2026-12-09
///
/// @functions
///  - main(): the cases.
library;

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:snowchat/core/storage/database.dart';

const _alice = 'snow0123456789abcdef0123456789abcdef';
const _bob = 'snow1123456789abcdef0123456789abcdef';

void main() {
  setUpAll(() => driftRuntimeOptions.dontWarnAboutMultipleDatabases = true);

  late SnowDatabase db;
  setUp(() => db = SnowDatabase(NativeDatabase.memory()));
  tearDown(() => db.close());

  test('an alias names its account', () async {
    await db.contactDao.putAlias(_alice, 'Mom', 1);
    expect(await db.contactDao.accountsNamed('mom'), {_alice});
    expect(await db.contactDao.accountsNamed(' MOM '), {_alice});
    expect(await db.contactDao.accountsNamed('Dad'), isEmpty);
  });

  test('two accounts under one alias are both found', () async {
    await db.contactDao.putAlias(_alice, 'Sam', 1);
    await db.contactDao.putAlias(_bob, 'sam', 2);
    expect(await db.contactDao.accountsNamed('Sam'), {_alice, _bob});
  });
}
