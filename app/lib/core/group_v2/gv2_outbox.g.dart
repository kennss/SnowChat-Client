// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'gv2_outbox.dart';

// ignore_for_file: type=lint
mixin _$Gv2OutboxStoreMixin on DatabaseAccessor<SnowDatabase> {
  $Gv2OutboxRowsTable get gv2OutboxRows => attachedDatabase.gv2OutboxRows;
  Gv2OutboxStoreManager get managers => Gv2OutboxStoreManager(this);
}

class Gv2OutboxStoreManager {
  final _$Gv2OutboxStoreMixin _db;
  Gv2OutboxStoreManager(this._db);
  $$Gv2OutboxRowsTableTableManager get gv2OutboxRows =>
      $$Gv2OutboxRowsTableTableManager(_db.attachedDatabase, _db.gv2OutboxRows);
}
