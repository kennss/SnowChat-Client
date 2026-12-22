/// @file        attachment_dao.dart
/// @description Attachments data access object — Signal AttachmentTable pattern applied.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-04-01
/// @lastUpdated 2026-12-22 (takeForMessages / takeForConversation remove rows and hand back their files; usedFileNames, deleteOrphanRows, uncheckedReceived, setVerified; finalizeDownload says whether the row was still there (audit 2026-12-22 P-01, P-09)). Earlier 2026-11-21 (markUploaded(): the 1:1 outbox sets the server file id of an
///              attachment it uploaded after the message was shown). Earlier 2026-04-26 (header
///              English translation; previous: 2026-04-03)
///
/// @functions
///  - AttachmentDao: attachments DAO
///  - watchForMessage(): per-message reactive attachment stream
///  - insertAttachment(): insert a single attachment
///  - markUploaded(): an outgoing attachment's server file id, once uploaded
///  - insertAttachments(): batch insert multiple attachments
///  - finalizeDownload(): download completed -> DONE + localPath
///  - markStarted(): download started
///  - markFailed(): download failed
///  - getPendingDownloads(): query unfinished downloads (on app restart)
///  - getForMessage(): query attachments for a message

import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:path/path.dart' as p;
import '../database.dart';
import '../tables/attachments_table.dart';

part 'attachment_dao.g.dart';

@DriftAccessor(tables: [LocalAttachments])
class AttachmentDao extends DatabaseAccessor<SnowDatabase>
    with _$AttachmentDaoMixin {
  AttachmentDao(super.db);

  /// Watch attachments for a specific message (reactive stream).
  /// Fires when any attachment's transferState or localPath changes.
  Stream<List<LocalAttachment>> watchForMessage(String messageId) {
    return (select(localAttachments)
          ..where((a) => a.messageId.equals(messageId))
          ..orderBy([
            (a) => OrderingTerm(
                expression: a.displayOrder, mode: OrderingMode.asc),
          ]))
        .watch();
  }

  /// Get attachments for a message (one-shot).
  Future<List<LocalAttachment>> getForMessage(String messageId) {
    return (select(localAttachments)
          ..where((a) => a.messageId.equals(messageId))
          ..orderBy([
            (a) => OrderingTerm(
                expression: a.displayOrder, mode: OrderingMode.asc),
          ]))
        .get();
  }

  /// The outgoing attachment [attachmentId] is on the server now as
  /// [remoteFileId] (the 1:1 outbox uploaded it after the message was shown).
  Future<void> markUploaded(String attachmentId, String remoteFileId) =>
      (update(localAttachments)..where((a) => a.id.equals(attachmentId)))
          .write(LocalAttachmentsCompanion(remoteFileId: Value(remoteFileId)));

  /// Insert a single attachment.
  Future<void> insertAttachment(LocalAttachmentsCompanion attachment) {
    return into(localAttachments).insertOnConflictUpdate(attachment);
  }

  /// Insert multiple attachments (batch).
  Future<void> insertAttachments(
      List<LocalAttachmentsCompanion> attachments) async {
    await batch((b) {
      b.insertAllOnConflictUpdate(localAttachments, attachments);
    });
  }

  /// Mark download as started.
  Future<void> markStarted(String attachmentId) {
    return (update(localAttachments)
          ..where((a) => a.id.equals(attachmentId)))
        .write(const LocalAttachmentsCompanion(
      transferState: Value(TransferState.started),
    ));
  }

  /// Finalize download: set localPath and transferState = DONE; the file is
  /// what the sender sent (its key and hash were checked). False when the row
  /// is gone — the message was deleted or expired meanwhile.
  Future<bool> finalizeDownload(String attachmentId, String localPath) async {
    final updated = await (update(localAttachments)
          ..where((a) => a.id.equals(attachmentId)))
        .write(LocalAttachmentsCompanion(
      localPath: Value(localPath),
      transferState: const Value(TransferState.done),
      verified: const Value(AttachmentCheck.verified),
    ));
    return updated > 0;
  }

  Future<LocalAttachment?> byId(String attachmentId) =>
      (select(localAttachments)..where((a) => a.id.equals(attachmentId))).getSingleOrNull();

  /// Insert the rows of a received message that are not there yet.
  Future<void> insertMissing(List<LocalAttachmentsCompanion> attachments) => batch((b) {
        b.insertAll(localAttachments, attachments, mode: InsertMode.insertOrIgnore);
      });

  // ---------------------------------------------------------------------------
  // Removal and the names of the stored files
  // ---------------------------------------------------------------------------

  /// Delete the rows of [messageIds] and return the paths of their files, for
  /// AttachmentStorage.deleteStored once the transaction has committed.
  Future<List<String>> takeForMessages(Iterable<String> messageIds) async {
    final paths = <String>[];
    for (final id in messageIds) {
      final rows = await (delete(localAttachments)..where((a) => a.messageId.equals(id))).goAndReturn();
      paths.addAll(_pathsOf(rows));
    }
    return paths;
  }

  /// [takeForMessages] for every message of [conversationId].
  Future<List<String>> takeForConversation(String conversationId) async {
    final messages = attachedDatabase.localMessages;
    final ids = selectOnly(messages)
      ..addColumns([messages.id])
      ..where(messages.conversationId.equals(conversationId));
    return _pathsOf(await (delete(localAttachments)..where((a) => a.messageId.isInQuery(ids))).goAndReturn());
  }

  static List<String> _pathsOf(List<LocalAttachment> rows) => [
        for (final r in rows)
          for (final path in [r.localPath, r.thumbnailPath])
            if (path != null && path.isNotEmpty) path,
      ];

  /// The names of all files an attachment row or a waiting 1:1 send uses.
  /// Throws when one cannot be read: a name that is missing here gets its
  /// file deleted.
  Future<Set<String>> usedFileNames() async => {
        for (final path in _pathsOf(await select(localAttachments).get())) p.basename(path),
        for (final job in await select(attachedDatabase.directOutboxJobs).get())
          if ((jsonDecode(job.payload) as Map)['relativePath'] case final String path) p.basename(path),
      };

  /// Delete the rows whose message is gone. The row of a message that still
  /// waits to be sent stays, whatever its message row does meanwhile.
  Future<int> deleteOrphanRows() {
    final messages = attachedDatabase.localMessages;
    final jobs = attachedDatabase.directOutboxJobs;
    return (delete(localAttachments)
          ..where((a) =>
              notExistsQuery(select(messages)..where((m) => m.id.equalsExp(a.messageId))) &
              notExistsQuery(select(jobs)..where((j) => j.messageId.equalsExp(a.messageId)))))
        .go();
  }

  // ---------------------------------------------------------------------------
  // The check of files stored before v29
  // ---------------------------------------------------------------------------

  /// The stored files nobody has checked yet, with their message; only of
  /// messages others sent ([myId] is this account).
  Future<List<(LocalAttachment, LocalMessage)>> uncheckedReceived(String myId) async {
    final messages = attachedDatabase.localMessages;
    final rows = await (select(localAttachments).join([
      innerJoin(messages, messages.id.equalsExp(localAttachments.messageId)),
    ])
          ..where(localAttachments.verified.equals(AttachmentCheck.unchecked) &
              localAttachments.transferState.equals(TransferState.done) &
              messages.senderSnowchatId.equals(myId).not()))
        .get();
    return [for (final r in rows) (r.readTable(localAttachments), r.readTable(messages))];
  }

  /// Note what the check of a stored file came to ([AttachmentCheck]).
  Future<void> setVerified(String attachmentId, int value) =>
      (update(localAttachments)..where((a) => a.id.equals(attachmentId)))
          .write(LocalAttachmentsCompanion(verified: Value(value)));

  /// Mark download as failed.
  Future<void> markFailed(String attachmentId) {
    return (update(localAttachments)
          ..where((a) => a.id.equals(attachmentId)))
        .write(const LocalAttachmentsCompanion(
      transferState: Value(TransferState.failed),
    ));
  }

  /// Get all attachments with incomplete download (for restart resume).
  /// Includes failed state — transient errors (network, auth) should be retried.
  Future<List<LocalAttachment>> getPendingDownloads() {
    return (select(localAttachments)
          ..where((a) =>
              a.transferState.equals(TransferState.pending) |
              a.transferState.equals(TransferState.started) |
              a.transferState.equals(TransferState.failed)))
        .get();
  }

  /// Get all completed attachments (for missing-file detection on startup).
  Future<List<LocalAttachment>> getDoneAttachments() {
    return (select(localAttachments)
          ..where((a) => a.transferState.equals(TransferState.done)))
        .get();
  }
}
