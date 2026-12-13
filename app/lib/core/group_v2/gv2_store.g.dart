// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'gv2_store.dart';

// ignore_for_file: type=lint
mixin _$Gv2StoreMixin on DatabaseAccessor<SnowDatabase> {
  $Gv2GroupsTable get gv2Groups => attachedDatabase.gv2Groups;
  $Gv2MembersTable get gv2Members => attachedDatabase.gv2Members;
  $Gv2PendingTable get gv2Pending => attachedDatabase.gv2Pending;
  $Gv2HeadsTable get gv2Heads => attachedDatabase.gv2Heads;
  $Gv2ServerKeysTable get gv2ServerKeys => attachedDatabase.gv2ServerKeys;
  $Gv2AuthCredentialsTable get gv2AuthCredentials =>
      attachedDatabase.gv2AuthCredentials;
  $Gv2EndorsementsTable get gv2Endorsements => attachedDatabase.gv2Endorsements;
  $Gv2SenderKeysTable get gv2SenderKeys => attachedDatabase.gv2SenderKeys;
  $Gv2KeyDeliveriesTable get gv2KeyDeliveries =>
      attachedDatabase.gv2KeyDeliveries;
  $Gv2OutboxRowsTable get gv2OutboxRows => attachedDatabase.gv2OutboxRows;
  $Gv2BackupStatesTable get gv2BackupStates => attachedDatabase.gv2BackupStates;
  $Gv2RemovedAccountsTable get gv2RemovedAccounts =>
      attachedDatabase.gv2RemovedAccounts;
  Gv2StoreManager get managers => Gv2StoreManager(this);
}

class Gv2StoreManager {
  final _$Gv2StoreMixin _db;
  Gv2StoreManager(this._db);
  $$Gv2GroupsTableTableManager get gv2Groups =>
      $$Gv2GroupsTableTableManager(_db.attachedDatabase, _db.gv2Groups);
  $$Gv2MembersTableTableManager get gv2Members =>
      $$Gv2MembersTableTableManager(_db.attachedDatabase, _db.gv2Members);
  $$Gv2PendingTableTableManager get gv2Pending =>
      $$Gv2PendingTableTableManager(_db.attachedDatabase, _db.gv2Pending);
  $$Gv2HeadsTableTableManager get gv2Heads =>
      $$Gv2HeadsTableTableManager(_db.attachedDatabase, _db.gv2Heads);
  $$Gv2ServerKeysTableTableManager get gv2ServerKeys =>
      $$Gv2ServerKeysTableTableManager(_db.attachedDatabase, _db.gv2ServerKeys);
  $$Gv2AuthCredentialsTableTableManager get gv2AuthCredentials =>
      $$Gv2AuthCredentialsTableTableManager(
        _db.attachedDatabase,
        _db.gv2AuthCredentials,
      );
  $$Gv2EndorsementsTableTableManager get gv2Endorsements =>
      $$Gv2EndorsementsTableTableManager(
        _db.attachedDatabase,
        _db.gv2Endorsements,
      );
  $$Gv2SenderKeysTableTableManager get gv2SenderKeys =>
      $$Gv2SenderKeysTableTableManager(_db.attachedDatabase, _db.gv2SenderKeys);
  $$Gv2KeyDeliveriesTableTableManager get gv2KeyDeliveries =>
      $$Gv2KeyDeliveriesTableTableManager(
        _db.attachedDatabase,
        _db.gv2KeyDeliveries,
      );
  $$Gv2OutboxRowsTableTableManager get gv2OutboxRows =>
      $$Gv2OutboxRowsTableTableManager(_db.attachedDatabase, _db.gv2OutboxRows);
  $$Gv2BackupStatesTableTableManager get gv2BackupStates =>
      $$Gv2BackupStatesTableTableManager(
        _db.attachedDatabase,
        _db.gv2BackupStates,
      );
  $$Gv2RemovedAccountsTableTableManager get gv2RemovedAccounts =>
      $$Gv2RemovedAccountsTableTableManager(
        _db.attachedDatabase,
        _db.gv2RemovedAccounts,
      );
}
