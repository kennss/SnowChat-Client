/// @file        message_removal.dart
/// @description Removes messages of this device with everything that belongs to them: the message and attachment rows in one transaction, then the attachments' files (audit 2026-12-22 P-09).
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-22
/// @lastUpdated 2026-12-22
///
/// @functions
///  - removeMessages(): these messages
///  - clearConversation(): every message of a conversation; the conversation stays
///  - removeConversation(): the conversation with its messages
library;

import 'daos/attachment_dao.dart';
import 'database.dart';
import 'local_file_protection.dart';

Future<void> _deleteFiles(AttachmentDao attachments, List<String> files) =>
    AttachmentStorage.deleteStored(files, usedNames: attachments.usedFileNames);

Future<void> removeMessages(SnowDatabase db, List<String> messageIds) async {
  final files = await db.transaction(() async {
    final files = await db.attachmentDao.takeForMessages(messageIds);
    for (final id in messageIds) {
      await db.messageDao.deleteMessage(id);
    }
    return files;
  });
  await _deleteFiles(db.attachmentDao, files);
}

Future<void> clearConversation(SnowDatabase db, String conversationId) async {
  final files = await db.transaction(() async {
    final files = await db.attachmentDao.takeForConversation(conversationId);
    await db.messageDao.deleteConversationMessages(conversationId);
    return files;
  });
  await _deleteFiles(db.attachmentDao, files);
}

Future<void> removeConversation(SnowDatabase db, String conversationId) async =>
    _deleteFiles(db.attachmentDao, await db.conversationDao.deleteConversation(conversationId));
