// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'block_list_dao.dart';

// ignore_for_file: type=lint
mixin _$BlockListDaoMixin on DatabaseAccessor<SnowDatabase> {
  $BlockedAccountsTable get blockedAccounts => attachedDatabase.blockedAccounts;
  BlockListDaoManager get managers => BlockListDaoManager(this);
}

class BlockListDaoManager {
  final _$BlockListDaoMixin _db;
  BlockListDaoManager(this._db);
  $$BlockedAccountsTableTableManager get blockedAccounts =>
      $$BlockedAccountsTableTableManager(
        _db.attachedDatabase,
        _db.blockedAccounts,
      );
}
