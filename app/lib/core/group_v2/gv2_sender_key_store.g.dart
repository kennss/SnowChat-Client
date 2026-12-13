// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'gv2_sender_key_store.dart';

// ignore_for_file: type=lint
mixin _$Gv2SenderKeyStoreMixin on DatabaseAccessor<SnowDatabase> {
  $Gv2SenderKeysTable get gv2SenderKeys => attachedDatabase.gv2SenderKeys;
  $Gv2KeyDeliveriesTable get gv2KeyDeliveries =>
      attachedDatabase.gv2KeyDeliveries;
  Gv2SenderKeyStoreManager get managers => Gv2SenderKeyStoreManager(this);
}

class Gv2SenderKeyStoreManager {
  final _$Gv2SenderKeyStoreMixin _db;
  Gv2SenderKeyStoreManager(this._db);
  $$Gv2SenderKeysTableTableManager get gv2SenderKeys =>
      $$Gv2SenderKeysTableTableManager(_db.attachedDatabase, _db.gv2SenderKeys);
  $$Gv2KeyDeliveriesTableTableManager get gv2KeyDeliveries =>
      $$Gv2KeyDeliveriesTableTableManager(
        _db.attachedDatabase,
        _db.gv2KeyDeliveries,
      );
}
