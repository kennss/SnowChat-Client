// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'direct_outbox_dao.dart';

// ignore_for_file: type=lint
mixin _$DirectOutboxDaoMixin on DatabaseAccessor<SnowDatabase> {
  $DirectOutboxJobsTable get directOutboxJobs =>
      attachedDatabase.directOutboxJobs;
  DirectOutboxDaoManager get managers => DirectOutboxDaoManager(this);
}

class DirectOutboxDaoManager {
  final _$DirectOutboxDaoMixin _db;
  DirectOutboxDaoManager(this._db);
  $$DirectOutboxJobsTableTableManager get directOutboxJobs =>
      $$DirectOutboxJobsTableTableManager(
        _db.attachedDatabase,
        _db.directOutboxJobs,
      );
}
