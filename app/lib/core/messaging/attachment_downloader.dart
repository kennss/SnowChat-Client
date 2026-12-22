/// @file        attachment_downloader.dart
/// @description The one place that downloads the attachments of received messages and stores them opened (design
///              Documentation/TO-DO/2026-12-22-audit-fixes-design.md §6, audit P-01 and P-09). The key and the hash always come from the stored message, which came end-to-end encrypted: a file that does not match them is never stored, whichever way the download started.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-22
/// @lastUpdated 2026-12-22
///
/// @functions
///  - take(messageId, metadata): the attachment rows of a message that just came, and their downloads
///  - ensureFor(conversationId): the same for stored messages whose rows are missing
///  - download(attachmentId): one download at a time per attachment; a second call joins the first
///  - resume(): downloads that did not finish, and stored files that are gone
///  - maintain(filesAtStart): once per run, the check of files stored before v29, then the sweep of files nothing uses
///  - attachmentKeepOnServer: how long a file may still be on the server
///
/// Notes:
///  - Up to build 1031 a resumed download was stored without its key: the ciphertext, or whatever the server answered,
///    stood as the sender's file. checkOld() finds those (local_attachments.verified = 0) and repairs them.
///  - The sweep deletes only files that were there before this run could send or download (filesAtStart), so a file being
///    written now is never one of them. File times are not used: a copied file has its source's.
library;



import 'dart:async';
import 'dart:convert';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:drift/drift.dart' show Value;
import 'package:flutter/foundation.dart';

import '../crypto/file_encryptor.dart';
import '../crypto/hkdf.dart' show sha256;
import '../errors/device_failure.dart';
import '../network/file_service.dart' show FileNotOnServerException;
import '../storage/daos/attachment_dao.dart';
import '../storage/daos/message_dao.dart';
import '../storage/database.dart';
import '../storage/local_file_protection.dart';
import '../storage/tables/attachments_table.dart';

/// The server keeps a file 30 days; one more for the clocks.
const Duration attachmentKeepOnServer = Duration(days: 31);

/// What opens a file: its key, and the SHA-256 (hex) of its ciphertext when the sender gave one.
typedef _Secrets = ({Uint8List key, String? hash});

class AttachmentDownloader {
  AttachmentDownloader({
    required AttachmentDao attachments,
    required MessageDao messages,
    required Future<Uint8List> Function(String fileId) fetch,
    required String Function() myId,
    required Future<bool> Function() unmetered,
    int Function()? nowMs,
  })  : _attachments = attachments,
        _messages = messages,
        _fetch = fetch,
        _myId = myId,
        _unmetered = unmetered,
        _nowMs = nowMs ?? (() => DateTime.now().millisecondsSinceEpoch);

  final AttachmentDao _attachments;
  final MessageDao _messages;

  /// The ciphertext of a file from the server; [FileNotOnServerException] when it does not have it.
  final Future<Uint8List> Function(String fileId) _fetch;
  final String Function() _myId;

  /// Whether the connection costs the user nothing by volume (Wi-Fi, cable): old files are checked only then.
  final Future<bool> Function() _unmetered;
  final int Function() _nowMs;

  final Map<String, Future<void>> _running = {};

  // ---------------------------------------------------------------------------
  // Rows
  // ---------------------------------------------------------------------------

  /// Never throws: a row that could not be written is made again from the stored message ([ensureFor]).
  Future<void> take(String messageId, Map<String, dynamic> metadata) async {
    final rows = _rowsOf(messageId, metadata);
    if (rows.isEmpty) return;
    try {
      await _attachments.insertMissing(rows);
    } catch (e) {
      debugPrint('[Attachments] rows not written: ${errorLabel(e)}');
      return;
    }
    for (final row in rows) {
      unawaited(download(row.id.value));
    }
  }

  Future<void> ensureFor(String conversationId) async {
    try {
      for (final m in await _messages.getMessagesForConversation(conversationId)) {
        if (m.type != 'file' && m.type != 'voice') continue;
        final metadata = _decode(m.metadata);
        if (metadata == null || (await _attachments.getForMessage(m.id)).isNotEmpty) continue;
        await take(m.id, metadata);
      }
    } catch (e) {
      debugPrint('[Attachments] missing rows not made: ${errorLabel(e)}');
    }
  }

  static List<LocalAttachmentsCompanion> _rowsOf(String messageId, Map<String, dynamic> metadata) {
    final list = metadata['attachments'];
    final items = list is List && list.isNotEmpty ? list.whereType<Map>().toList() : [metadata];
    return [
      for (final (i, a) in items.indexed)
        if (a['fileId'] case final String fileId)
          LocalAttachmentsCompanion(
            id: Value('att_${messageId}_$i'),
            messageId: Value(messageId),
            displayOrder: Value(i),
            contentType: Value(_string(a['mimeType']) ?? 'application/octet-stream'),
            fileName: Value(_string(a['fileName'])),
            fileSize: Value(_int(a['size'])),
            width: Value(_int(a['width'])),
            height: Value(_int(a['height'])),
            remoteFileId: Value(fileId),
            transferState: const Value(TransferState.pending),
          ),
    ];
  }

  static String? _string(Object? v) => v is String ? v : null;
  static int _int(Object? v) => v is int ? v : 0;

  static Map<String, dynamic>? _decode(String? json) {
    if (json == null || json.isEmpty) return null;
    try {
      final v = jsonDecode(json);
      return v is Map<String, dynamic> ? v : null;
    } on FormatException {
      return null;
    }
  }

  /// Null when the message names no usable key.
  static _Secrets? _secretsOf(LocalMessage message) {
    final metadata = _decode(message.metadata);
    final key = _string(metadata?['fileKey']);
    if (key == null) return null;
    try {
      final bytes = base64Decode(key);
      return bytes.length == 32 ? (key: bytes, hash: _string(metadata?['contentHash'])) : null;
    } on FormatException {
      return null;
    }
  }

  // ---------------------------------------------------------------------------
  // Download
  // ---------------------------------------------------------------------------

  Future<void> download(String attachmentId) =>
      _running[attachmentId] ??= _download(attachmentId).whenComplete(() {
        _running.remove(attachmentId);
      });

  Future<void> _download(String id) async {
    try {
      final row = await _attachments.byId(id);
      if (row == null || await _isStored(row)) return;
      final message = await _messages.getMessageById(row.messageId);
      final secrets = message == null ? null : _secretsOf(message);
      final fileId = row.remoteFileId;
      if (secrets == null || fileId == null) throw StateError('no key or no file id');
      await _attachments.markStarted(id);
      final plain = await _open(await _fetch(fileId), secrets);
      await _keep(row, plain);
    } catch (e) {
      debugPrint('[Attachments] download failed: ${errorLabel(e)}');
      try {
        await _attachments.markFailed(id);
      } catch (e) {
        debugPrint('[Attachments] failure not noted: ${errorLabel(e)}');
      }
    }
  }

  static Future<bool> _isStored(LocalAttachment row) async {
    final path = row.localPath;
    if (row.transferState != TransferState.done || path == null) return false;
    return (await AttachmentStorage.fileOf(path)).existsSync();
  }

  static Future<Uint8List> _open(Uint8List encrypted, _Secrets s) =>
      FileEncryptor.decryptFile(encrypted, s.key, expectedHash: s.hash);

  /// Store [plain] as the file of [row], in place of the one it had. When the row went meanwhile (deleted, expired),
  /// so does the file.
  Future<void> _keep(LocalAttachment row, Uint8List plain) async {
    final path = await AttachmentStorage.store(plain, row.fileName ?? '');
    var kept = false;
    try {
      kept = await _attachments.finalizeDownload(row.id, path);
    } finally {
      final before = row.localPath;
      await AttachmentStorage.deleteStored([if (!kept) path, if (kept && before != null) before],
          usedNames: _attachments.usedFileNames);
    }
  }

  Future<void> resume() async {
    try {
      for (final row in await _attachments.getPendingDownloads()) {
        if (row.remoteFileId != null) unawaited(download(row.id));
      }
      for (final row in await _attachments.getDoneAttachments()) {
        if (row.remoteFileId != null && !await _isStored(row)) unawaited(download(row.id));
      }
    } catch (e) {
      debugPrint('[Attachments] resume failed: ${errorLabel(e)}');
    }
  }

  // ---------------------------------------------------------------------------
  // Once per run: old files, then the sweep
  // ---------------------------------------------------------------------------

  bool _maintaining = false;
  bool _maintained = false;

  /// Call it when connected. Goes on at the next call when something was in the way (no Wi-Fi, a server error).
  Future<void> maintain(List<String> filesAtStart) async {
    if (_maintaining || _maintained) return;
    _maintaining = true;
    try {
      if (!await checkOld()) return;
      await _sweep(filesAtStart);
      _maintained = true;
    } catch (e) {
      debugPrint('[Attachments] maintenance stopped: ${errorLabel(e)}');
    } finally {
      _maintaining = false;
    }
  }

  /// Check the received files stored before v29. True when none is left to check.
  @visibleForTesting
  Future<bool> checkOld() async {
    final me = _myId();
    if (me.isEmpty) return false;
    final again = <(LocalAttachment, _Secrets)>[];
    for (final (row, message) in await _attachments.uncheckedReceived(me)) {
      final secrets = _secretsOf(message);
      if (secrets == null) {
        await _attachments.setVerified(row.id, AttachmentCheck.unverifiable);
        continue;
      }
      final stored = await _read(row);
      if (stored != null && secrets.hash != null) {
        // Hashing a photo takes long enough to be seen on screen: not in this isolate.
        final (isCiphertext, plain) = await Isolate.run(() => _openStored(stored, secrets));
        if (isCiphertext) {
          if (plain != null) {
            await _keep(row, plain);
          } else {
            await _attachments.setVerified(row.id, AttachmentCheck.unverifiable);
          }
          continue;
        }
      }
      if (_nowMs() - message.dateReceived > attachmentKeepOnServer.inMilliseconds || row.remoteFileId == null) {
        await _attachments.setVerified(row.id, AttachmentCheck.unverifiable);
      } else {
        again.add((row, secrets));
      }
    }

    var left = false;
    for (final (row, secrets) in again) {
      if (!await _unmetered()) return false;
      final Uint8List encrypted;
      try {
        encrypted = await _fetch(row.remoteFileId!);
      } on FileNotOnServerException {
        await _attachments.setVerified(row.id, AttachmentCheck.unverifiable);
        continue;
      } catch (e) {
        debugPrint('[Attachments] old file not fetched: ${errorLabel(e)}');
        return false;
      }
      final Uint8List plain;
      try {
        plain = await Isolate.run(() => _open(encrypted, secrets));
      } catch (e) {
        // Not the sender's file: it says nothing about the stored one.
        debugPrint('[Attachments] old file not checked: ${errorLabel(e)}');
        left = true;
        continue;
      }
      if (listEquals(plain, await _read(row))) {
        await _attachments.setVerified(row.id, AttachmentCheck.verified);
      } else {
        await _keep(row, plain);
      }
    }
    return !left;
  }

  static Future<Uint8List?> _read(LocalAttachment row) async {
    final path = row.localPath;
    if (path == null) return null;
    final file = await AttachmentStorage.fileOf(path);
    return file.existsSync() ? file.readAsBytes() : null;
  }

  /// Whether [stored] is the ciphertext itself, and what it opens to (null when it does not open).
  static Future<(bool, Uint8List?)> _openStored(Uint8List stored, _Secrets s) async {
    final hash = sha256(stored).map((b) => b.toRadixString(16).padLeft(2, '0')).join();
    if (hash != s.hash) return (false, null);
    try {
      return (true, await _open(stored, s));
    } catch (_) {
      return (true, null);
    }
  }

  Future<void> _sweep(List<String> filesAtStart) async {
    final rows = await _attachments.deleteOrphanRows();
    await AttachmentStorage.deleteStored(filesAtStart, usedNames: _attachments.usedFileNames);
    if (rows > 0) debugPrint('[Attachments] $rows rows without a message removed');
  }
}
