/// @file        conversation_delete_if_empty_test.dart
/// @description QA-7: ConversationDao.deleteIfEmpty — a conversation with no message at all goes; one holding any
///              message (a system line too) stays.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-11
/// @lastUpdated 2026-12-11
///
/// @functions
///  - main(): the cases
library;

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:snowchat/core/storage/database.dart';

const _peer = 'snow0123456789abcdef0123456789abcdef';

void main() {
  late SnowDatabase db;
  setUp(() => db = SnowDatabase(NativeDatabase.memory()));
  tearDown(() => db.close());

  Future<void> open() => db.conversationDao.findOrCreate(
        id: _peer,
        type: 'direct',
        participantIds: const ['snowffffffffffffffffffffffffffffffff', _peer],
        title: 'Bob',
      );

  test('no message: the conversation goes', () async {
    await open();
    expect(await db.conversationDao.deleteIfEmpty(_peer), isTrue);
    expect(await db.conversationDao.getConversation(_peer), isNull);
  });

  test('any message, a system line too: it stays', () async {
    await open();
    await db.into(db.localMessages).insert(LocalMessagesCompanion.insert(
          id: 'm1',
          conversationId: _peer,
          senderSnowchatId: '',
          plaintext: 'a line',
          dateSent: 1,
          dateReceived: 1,
          type: const Value('system'),
        ));
    expect(await db.conversationDao.deleteIfEmpty(_peer), isFalse);
    expect(await db.conversationDao.getConversation(_peer), isNotNull);
  });
}
