// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'ai_message_dao.dart';

// ignore_for_file: type=lint
mixin _$AiMessageDaoMixin on DatabaseAccessor<SnowDatabase> {
  $AiMessagesTable get aiMessages => attachedDatabase.aiMessages;
  AiMessageDaoManager get managers => AiMessageDaoManager(this);
}

class AiMessageDaoManager {
  final _$AiMessageDaoMixin _db;
  AiMessageDaoManager(this._db);
  $$AiMessagesTableTableManager get aiMessages =>
      $$AiMessagesTableTableManager(_db.attachedDatabase, _db.aiMessages);
}
