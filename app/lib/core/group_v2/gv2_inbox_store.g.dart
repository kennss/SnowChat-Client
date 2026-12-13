// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'gv2_inbox_store.dart';

// ignore_for_file: type=lint
mixin _$Gv2InboxStoreMixin on DatabaseAccessor<SnowDatabase> {
  $Gv2InboxRowsTable get gv2InboxRows => attachedDatabase.gv2InboxRows;
  $Gv2SeenTable get gv2Seen => attachedDatabase.gv2Seen;
  $Gv2MessageIdsTable get gv2MessageIds => attachedDatabase.gv2MessageIds;
  Gv2InboxStoreManager get managers => Gv2InboxStoreManager(this);
}

class Gv2InboxStoreManager {
  final _$Gv2InboxStoreMixin _db;
  Gv2InboxStoreManager(this._db);
  $$Gv2InboxRowsTableTableManager get gv2InboxRows =>
      $$Gv2InboxRowsTableTableManager(_db.attachedDatabase, _db.gv2InboxRows);
  $$Gv2SeenTableTableManager get gv2Seen =>
      $$Gv2SeenTableTableManager(_db.attachedDatabase, _db.gv2Seen);
  $$Gv2MessageIdsTableTableManager get gv2MessageIds =>
      $$Gv2MessageIdsTableTableManager(_db.attachedDatabase, _db.gv2MessageIds);
}
