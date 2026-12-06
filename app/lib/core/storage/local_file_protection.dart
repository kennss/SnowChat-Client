/// @file        local_file_protection.dart
/// @description At-rest protection level 1 — on-disk policy for local files
///              outside the encrypted database.
///
///              iOS (MethodChannel `snowchat/file_protection`, AppDelegate.swift):
///               - Directories holding the database and decrypted attachments
///                 are excluded from iCloud / Finder backups
///                 (NSURLIsExcludedFromBackupKey on the directory covers files
///                 created inside it later, incl. SQLite -wal / -shm).
///               - The attachments directory gets the default data-protection
///                 class NSFileProtectionCompleteUnlessOpen: files created while
///                 the device is locked (background receipt) stay writable while
///                 open, but once closed they cannot be read until the user
///                 unlocks. Existing files are converted once per process.
///                 NEVER applied to the database — it must open in the
///                 background while locked-after-first-unlock.
///              Android: backups / device transfers are excluded declaratively
///              (res/xml/data_extraction_rules.xml); file-based encryption
///              already covers at-rest, so every call here is a no-op.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-11-11
/// @lastUpdated 2026-12-01 (SC-22 remainder: purge() also empties what the pickers, the camera and the recorder
///              leave — iOS tmp/ and voice_*.wav, Android file_picker/, scaled_*, image_picker leftovers and voice_*.wav;
///              deleteIfTemporary() for the send paths). Earlier 2026-11-29 (SC-22: ShareTempFiles — the decrypted copy a share needs lives in its own
///              folder under the temporary directory, gets the attachment protection class and is deleted
///              when the share returns; the folder (and Android's share_plus cache) is emptied at start-up
///              and on reset). Earlier 2026-11-21 (P5.6: AttachmentStorage.relativePathFor — a file id and an extension that cannot leave the directory). Earlier 2026-11-11
///
/// @functions
///  - LocalFileProtection.excludeFromBackup(path): iOS backup exclusion
///  - LocalFileProtection.protectAttachmentDirectory(path): iOS dir policy + sweep
///  - LocalFileProtection.protectAttachmentFile(path): iOS per-file class
///  - AttachmentStorage.directoryName: 'snowchat_attachments' (relative root)
///  - AttachmentStorage.relativePathFor(fileId, fileName): the stored path of an
///    attachment, only for a file id and an extension that cannot leave the dir
///  - AttachmentStorage.ensureDirectory(): create + protect the attachments dir
///  - AttachmentStorage.protectFile(path): enforce the class on a copied file
///  - AttachmentStorage.purgeContents(): delete every file in the dir (fresh DB)
///  - ShareTempFiles.share(): a protected temporary copy for one share, deleted when it returns
///  - ShareTempFiles.purge(): delete every share copy and picker / camera / recorder leftover (start-up, reset)
///  - ShareTempFiles.deleteIfTemporary(path): delete a picker / camera / recorder output once kept or given up
library;

import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

class LocalFileProtection {
  static const MethodChannel _channel =
      MethodChannel('snowchat/file_protection');

  /// Exclude [path] (file or directory) from device backups. iOS only.
  /// Returns false when the attribute could not be set.
  static Future<bool> excludeFromBackup(String path) async {
    if (!Platform.isIOS) return true;
    try {
      final ok = await _channel
          .invokeMethod<bool>('excludeFromBackup', {'path': path});
      return ok ?? false;
    } catch (e) {
      debugPrint('[FileProtection] ❌ excludeFromBackup failed '
          '(${p.basename(path)}): $e');
      return false;
    }
  }

  /// iOS: exclude the attachments directory from backups, make
  /// CompleteUnlessOpen its default class for new files and convert the files
  /// already inside it. Returns the number of files that could NOT be
  /// converted (e.g. device locked right now), or -1 on channel failure.
  static Future<int> protectAttachmentDirectory(String path) async {
    if (!Platform.isIOS) return 0;
    try {
      final failed = await _channel
          .invokeMethod<int>('protectAttachmentDirectory', {'path': path});
      return failed ?? -1;
    } catch (e) {
      debugPrint('[FileProtection] ❌ protectAttachmentDirectory failed: $e');
      return -1;
    }
  }

  /// iOS: set CompleteUnlessOpen on one file. Used after File.copy, whose
  /// metadata copy must not leave a weaker class on the destination.
  static Future<bool> protectAttachmentFile(String path) async {
    if (!Platform.isIOS) return true;
    try {
      final ok = await _channel
          .invokeMethod<bool>('protectAttachmentFile', {'path': path});
      return ok ?? false;
    } catch (e) {
      debugPrint('[FileProtection] ❌ protectAttachmentFile failed '
          '(${p.basename(path)}): $e');
      return false;
    }
  }
}

/// Single owner of the decrypted-attachments directory
/// (`<ApplicationDocuments>/snowchat_attachments/`). Every writer obtains the
/// directory through [ensureDirectory] so it is never created without the
/// protection policy.
class AttachmentStorage {
  /// Relative root stored in drift (`snowchat_attachments/{fileId}.{ext}`).
  static const String directoryName = 'snowchat_attachments';

  static final RegExp _uuid = RegExp(
    r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$',
  );
  static final RegExp _extension = RegExp(r'^[a-z0-9]{1,8}$');

  /// The path, relative to the app documents directory, where the plaintext
  /// of the file [fileId] is kept: `snowchat_attachments/{fileId}.{ext}`,
  /// [ext] taken from [fileName] (or [fallbackExtension]). Both come from a
  /// sender or a server, so neither may name anything but a file in this
  /// directory: the id must be a UUID (the server's file ids are), the
  /// extension 1–8 lowercase letters or digits (anything else is
  /// [fallbackExtension]). Throws [FormatException] for any other id — a
  /// `../` in it would write the bytes anywhere in the app's container.
  static String relativePathFor(
    String fileId,
    String fileName, {
    String fallbackExtension = 'bin',
  }) {
    final id = fileId.toLowerCase();
    if (!_uuid.hasMatch(id)) throw const FormatException('not a file id');
    final dot = fileName.lastIndexOf('.');
    final candidate = dot < 0 ? '' : fileName.substring(dot + 1).toLowerCase();
    final ext = _extension.hasMatch(candidate) ? candidate : fallbackExtension;
    return '$directoryName/$id.$ext';
  }

  /// Once per process: the policy (incl. the sweep of existing files) has
  /// been applied successfully. Reset on failure so a later call retries.
  static Future<void>? _protected;

  /// Create the attachments directory if needed and make sure the protection
  /// policy was applied in this process. Never throws for policy failures —
  /// those are logged loudly and retried on the next call.
  static Future<Directory> ensureDirectory() async {
    final docs = await getApplicationDocumentsDirectory();
    final dir = Directory(p.join(docs.path, directoryName));
    if (!dir.existsSync()) dir.createSync(recursive: true);
    final pending = _protected ??= _applyPolicy(dir.path);
    await pending;
    return dir;
  }

  static Future<void> _applyPolicy(String path) async {
    final failed = await LocalFileProtection.protectAttachmentDirectory(path);
    if (failed == 0) {
      debugPrint('[FileProtection] 🔒 attachments dir protected '
          '(backup-excluded, CompleteUnlessOpen)');
      return;
    }
    debugPrint('[FileProtection] ⚠️ attachments protection incomplete '
        '(failed=$failed) — will retry');
    _protected = null;
  }

  /// Enforce the protection class on a file just written into the directory.
  static Future<void> protectFile(String absolutePath) async {
    await LocalFileProtection.protectAttachmentFile(absolutePath);
  }

  /// Delete every file in the attachments directory (keeps the directory and
  /// its policy). Used when a fresh database is created: attachments of the
  /// discarded database have no rows left and would linger as plaintext.
  static Future<int> purgeContents() async {
    final docs = await getApplicationDocumentsDirectory();
    final dir = Directory(p.join(docs.path, directoryName));
    if (!dir.existsSync()) return 0;
    var removed = 0;
    for (final entity in dir.listSync(followLinks: false)) {
      try {
        entity.deleteSync(recursive: true);
        removed++;
      } catch (e) {
        debugPrint('[FileProtection] ❌ failed to purge attachment '
            '${p.basename(entity.path)}: $e');
      }
    }
    return removed;
  }
}

/// SC-22: the decrypted copy a share (or "Save to Files") needs. Share
/// targets read the file's name and extension, so the copy keeps the
/// attachment's original (sanitized) name — which is why it cannot be the
/// stored file itself (`snowchat_attachments/{uuid}.{ext}`). Each share gets
/// its own folder `<temporary>/snowchat_share/<random>/`; the copy gets the
/// attachments' protection class and the folder is deleted as soon as the
/// share returns, whatever happened. Copies left by a process that died
/// mid-share are deleted at start-up and on reset ([purge]).
class ShareTempFiles {
  /// Folder under the temporary directory that holds every share copy.
  static const String directoryName = 'snowchat_share';

  /// share_plus (Android) copies the shared files into `<cache>/share_plus/`
  /// and serves them from there; it empties that folder only at the next
  /// share. Emptied with ours.
  static const String _sharePlusCacheName = 'share_plus';

  static final RegExp _unsafe = RegExp(r'[^A-Za-z0-9._-]');

  /// Where the temporary directory is (tests point it at a scratch folder).
  @visibleForTesting
  static Future<Directory> Function() temporaryDirectory = getTemporaryDirectory;

  /// The name a share copy is written under: the last path segment of
  /// [fileName] with anything but letters, digits, '.', '_' and '-' replaced,
  /// and [requiredExtension] (e.g. '.pdf') appended when it is missing.
  static String safeName(String fileName, {String? requiredExtension}) {
    var name = fileName.split('/').last.replaceAll(_unsafe, '_');
    if (name.isEmpty || name == '.' || name == '..') name = 'file';
    if (requiredExtension != null &&
        !name.toLowerCase().endsWith(requiredExtension.toLowerCase())) {
      name = '$name$requiredExtension';
    }
    return name;
  }

  /// Write the plaintext — copied from [sourcePath] or [bytes] (exactly
  /// one) — to a fresh share folder as [name] (already [safeName]d), run
  /// [share] with its path, and delete the folder when [share] completes or
  /// throws. Returns what [share] returns.
  static Future<T> share<T>({
    required String name,
    String? sourcePath,
    Uint8List? bytes,
    required Future<T> Function(String path) share,
  }) async {
    if ((sourcePath == null) == (bytes == null)) {
      throw ArgumentError('exactly one of sourcePath and bytes');
    }
    final root = await _root();
    final folder = Directory(p.join(root.path, _randomFolderName()));
    await folder.create(recursive: true);
    try {
      final path = p.join(folder.path, name);
      if (sourcePath != null) {
        await File(sourcePath).copy(path);
      } else {
        await File(path).writeAsBytes(bytes!, flush: true);
      }
      // iOS: the same class as the attachments (unreadable while locked
      // once closed). The tmp directory is not backed up.
      await LocalFileProtection.protectAttachmentFile(path);
      return await share(path);
    } finally {
      try {
        if (folder.existsSync()) folder.deleteSync(recursive: true);
      } catch (e) {
        debugPrint('[FileProtection] ❌ share copy not deleted: ${e.runtimeType}');
      }
    }
  }

  /// The iOS per-process tmp/ folder, where the pickers write their copies
  /// (getTemporaryDirectory is Library/Caches there). Tests point it elsewhere.
  @visibleForTesting
  static Directory Function() pickerTemporaryDirectory = () => Directory.systemTemp;

  /// Which platform's leftovers to look for (tests switch it).
  @visibleForTesting
  static bool Function() isIOS = () => Platform.isIOS;

  static final RegExp _uuidName = RegExp(
      r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$', caseSensitive: false);
  static final RegExp _voiceName = RegExp(r'^voice_\d+\.wav$');

  /// Delete every share copy left behind and share_plus's Android cache, and
  /// (SC-22) every plaintext the pickers, the camera and the recorder left in
  /// the app's temporary folders: iOS — everything in tmp/ (picker copies keep
  /// their original names, so no pattern can tell them) and voice_*.wav in
  /// Library/Caches; Android — file_picker/, scaled_*, image_picker's UUID
  /// folders and image_picker* files, and voice_*.wav in the cache directory.
  /// Returns the number of entries removed. Never throws.
  static Future<int> purge() async {
    var removed = 0;
    void delete(FileSystemEntity entity) {
      try {
        entity.deleteSync(recursive: true);
        removed++;
      } catch (e) {
        debugPrint('[FileProtection] ❌ temporary file not purged: ${e.runtimeType}');
      }
    }

    try {
      final tmp = await temporaryDirectory();
      for (final name in [
        directoryName,
        if (!isIOS()) _sharePlusCacheName,
      ]) {
        final dir = Directory(p.join(tmp.path, name));
        if (!dir.existsSync()) continue;
        dir.listSync(followLinks: false).forEach(delete);
      }
      if (tmp.existsSync()) {
        for (final entity in tmp.listSync(followLinks: false)) {
          final name = p.basename(entity.path);
          final leftover = _voiceName.hasMatch(name) ||
              (!isIOS() &&
                  (name == 'file_picker' ||
                      name.startsWith('scaled_') ||
                      name.startsWith('image_picker') ||
                      (entity is Directory && _uuidName.hasMatch(name))));
          if (leftover) delete(entity);
        }
      }
      if (isIOS()) {
        final pickerTmp = pickerTemporaryDirectory();
        if (pickerTmp.existsSync()) pickerTmp.listSync(followLinks: false).forEach(delete);
      }
    } catch (e) {
      debugPrint('[FileProtection] ❌ temporary files purge failed: ${e.runtimeType}');
    }
    return removed;
  }

  /// SC-22: delete [path] — a picker, camera or recorder output — once it has
  /// been copied to its kept place or its send was given up. Only a file
  /// inside the app's temporary folders is touched (a path anywhere else is
  /// someone else's file). Never throws.
  static Future<void> deleteIfTemporary(String path) async {
    try {
      final target = p.normalize(File(path).absolute.path);
      final roots = [
        p.normalize((await temporaryDirectory()).absolute.path),
        if (isIOS()) p.normalize(pickerTemporaryDirectory().absolute.path),
      ];
      if (!roots.any((r) => p.isWithin(r, target))) return;
      final file = File(target);
      if (file.existsSync()) file.deleteSync();
    } catch (e) {
      debugPrint('[FileProtection] ❌ temporary file not deleted: ${e.runtimeType}');
    }
  }

  static Future<Directory> _root() async =>
      Directory(p.join((await temporaryDirectory()).path, directoryName));

  static String _randomFolderName() {
    final random = Random.secure();
    return List.generate(16, (_) => random.nextInt(16).toRadixString(16)).join();
  }
}
