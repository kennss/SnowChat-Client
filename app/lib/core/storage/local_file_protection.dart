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
/// @lastUpdated 2026-12-30 (purgeContents() is gone — opening a database deletes nothing; files without a row go in the sweep; the files of a database that was given up are set aside with it). Earlier 2026-12-22 (local file names are made here, never taken from a sender or the server; store() and deleteStored() are the only writer and deleter of received files (audit 2026-12-22 P-01, P-09)). Earlier 2026-12-20 (code re-review R2-3: on iOS the purge no longer empties the whole tmp/ — it deletes only what
///              SnowChat and its pickers put there: image_picker_* (every image_picker output, gallery and camera), the
///              contents of the document picker's `<bundle id>-Inbox` (file_picker imports through it) and snowchat_picked/
///              (adoptPickerOutput: a file_picker document is moved there the moment the picker returns it, out of tmp/
///              where it kept its original name). Anything else in tmp/ is the system's and is left alone, so an item
///              that cannot be deleted no longer fails every wipe and start; deleteIfTemporary also removes an adopted
///              file's folder). Earlier the same day (purgeChecked(): the same purge, but a file it could not delete (or a folder it could not
///              list) is reported — the account wipe must not pass with a plaintext copy left (account-switch isolation
///              code review F4); purge() is unchanged for start-up). Earlier 2026-12-01 (SC-22 remainder: purge() also empties what the pickers, the camera and the recorder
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
///  - AttachmentStorage.newRelativePath(fileName): a path under a name made here, for an attachment to keep
///  - AttachmentStorage.store(bytes, fileName): write a new file whole (beside it, then renamed)
///  - AttachmentStorage.fileOf(path) / fileNames(): the file of a stored path; every name in the directory
///  - AttachmentStorage.deleteStored(paths, usedNames): the one place a stored file is deleted
///  - AttachmentStorage.setAside(documentsPath, time): keep the files of a database that was given up, out of the sweep's way
///  - AttachmentStorage.directories(documentsPath): the directory in use and those set aside (the account wipe empties all)
///  - AttachmentStorage.ensureDirectory(): create + protect the attachments dir
///  - AttachmentStorage.protectFile(path): enforce the class on a copied file
///  - ShareTempFiles.share(): a protected temporary copy for one share, deleted when it returns
///  - ShareTempFiles.purge(): delete every share copy and picker / camera / recorder leftover (start-up); never throws
///  - ShareTempFiles.purgeChecked(): the same, throwing when anything could not be deleted or listed (the account wipe)
///  - ShareTempFiles.deleteIfTemporary(path): delete a picker / camera / recorder output once kept or given up
///  - ShareTempFiles.adoptPickerOutput(path): iOS — move a picked document out of tmp/ into snowchat_picked/ (a name
///    the purge knows); elsewhere the path as it is
library;

import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:uuid/uuid.dart';

import '../errors/device_failure.dart' show errorLabel;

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
  /// Relative root stored in drift (`snowchat_attachments/{uuid}.{ext}`).
  static const String directoryName = 'snowchat_attachments';

  /// Start of the name of an attachments directory set aside with a database
  /// that does not open; the time follows.
  static const String _setAsidePrefix = '$directoryName.aside-';

  static final RegExp _extension = RegExp(r'^[a-z0-9]{1,8}$');

  /// A new path, relative to the app documents directory, for the plaintext
  /// of an attachment: `snowchat_attachments/{uuid}.{ext}`. The UUID is made
  /// here — never an id from a sender or a server, which could name (and so
  /// overwrite, or have deleted) the file of another message. [ext] is taken
  /// from [fileName] when it is 1–8 letters or digits, else [fallbackExtension].
  static String newRelativePath(String fileName, {String fallbackExtension = 'bin'}) {
    final dot = fileName.lastIndexOf('.');
    final candidate = dot < 0 ? '' : fileName.substring(dot + 1).toLowerCase();
    final ext = _extension.hasMatch(candidate) ? candidate : fallbackExtension;
    return '$directoryName/${const Uuid().v4()}.$ext';
  }

  /// The file a stored path names: every stored file is in this directory, so
  /// only the name counts (rows of old builds hold absolute paths of a
  /// container that has moved since).
  static Future<File> fileOf(String storedPath) async {
    final docs = await getApplicationDocumentsDirectory();
    return File(p.join(docs.path, directoryName, p.basename(storedPath)));
  }

  /// Write [bytes] as a new file ([newRelativePath] of [fileName]) and return
  /// its relative path. Written beside it first and renamed, so a file under
  /// its final name is always whole.
  static Future<String> store(Uint8List bytes, String fileName) async {
    final dir = await ensureDirectory();
    final path = newRelativePath(fileName);
    final part = File(p.join(dir.path, '${p.basename(path)}.part'));
    try {
      await part.writeAsBytes(bytes, flush: true);
      await part.rename(p.join(dir.path, p.basename(path)));
    } catch (_) {
      try {
        if (part.existsSync()) part.deleteSync();
      } catch (_) {
        // The sweep of the next start removes it.
      }
      rethrow;
    }
    return path;
  }

  /// Delete the stored files [paths] name — call it once the rows that named
  /// them are gone and committed. A file [usedNames] still names (another
  /// attachment, a send that waits) stays; when it cannot be read, all stay.
  /// Never throws: what is left behind goes with the sweep of a later start.
  static Future<void> deleteStored(
    Iterable<String> paths, {
    required Future<Set<String>> Function() usedNames,
  }) async {
    if (paths.isEmpty) return;
    final Set<String> used;
    try {
      used = await usedNames();
    } catch (e) {
      debugPrint('[FileProtection] attachment files kept, their use is unknown: ${errorLabel(e)}');
      return;
    }
    for (final path in paths) {
      if (path.isEmpty || used.contains(p.basename(path))) continue;
      try {
        final file = await fileOf(path);
        if (file.existsSync()) file.deleteSync();
      } catch (e) {
        debugPrint('[FileProtection] ❌ attachment file not deleted: ${errorLabel(e)}');
      }
    }
  }

  /// Set the whole directory aside: the attachments of a database that was
  /// given up. The database that follows names none of them, so the sweep
  /// would delete them. One rename — the directory keeps its backup exclusion
  /// and its protection class, and the next [ensureDirectory] makes a new one.
  static void setAside(String documentsPath, {required String time}) {
    final dir = Directory(p.join(documentsPath, directoryName));
    if (!dir.existsSync() || dir.listSync(followLinks: false).isEmpty) return;
    var target = p.join(documentsPath, '$_setAsidePrefix$time');
    for (var n = 2; Directory(target).existsSync(); n++) {
      target = p.join(documentsPath, '$_setAsidePrefix$time-$n');
    }
    dir.renameSync(target);
    _protected = null;
  }

  /// Every directory with attachments: the one in use and those set aside.
  static List<Directory> directories(String documentsPath) {
    final docs = Directory(documentsPath);
    if (!docs.existsSync()) return const [];
    return [
      for (final e in docs.listSync(followLinks: false))
        if (e is Directory &&
            (p.basename(e.path) == directoryName || p.basename(e.path).startsWith(_setAsidePrefix)))
          e,
    ];
  }

  /// The names of the files in the directory now (empty when there is none).
  static Future<List<String>> fileNames() async {
    final docs = await getApplicationDocumentsDirectory();
    final dir = Directory(p.join(docs.path, directoryName));
    if (!dir.existsSync()) return const [];
    return [
      for (final e in dir.listSync(followLinks: false))
        if (e is File) p.basename(e.path),
    ];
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
  /// The system keeps items of its own there too: the purge deletes only the
  /// names below.
  @visibleForTesting
  static Directory Function() pickerTemporaryDirectory = () => Directory.systemTemp;

  /// Which platform's leftovers to look for (tests switch it).
  @visibleForTesting
  static bool Function() isIOS = () => Platform.isIOS;

  /// iOS tmp/: SnowChat's folder for picked documents ([adoptPickerOutput]).
  static const String pickedDirectoryName = 'snowchat_picked';

  /// iOS tmp/: every file image_picker returns (FLTImagePickerPhotoAssetUtil
  /// temporaryFilePath: `image_picker_<GUID><suffix>` — gallery, camera, video).
  static const String _imagePickerPrefix = 'image_picker_';

  /// iOS tmp/: the document picker's import folder (`<bundle id>-Inbox`), where
  /// a picked document is copied before file_picker moves it into tmp/.
  static const String _documentInboxSuffix = '-Inbox';

  static final RegExp _uuidName = RegExp(
      r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$', caseSensitive: false);
  static final RegExp _voiceName = RegExp(r'^voice_\d+\.wav$');

  /// Delete every share copy left behind and share_plus's Android cache, and
  /// (SC-22) every plaintext the pickers, the camera and the recorder left in
  /// the app's temporary folders: iOS — in tmp/, image_picker_* files, the
  /// contents of the document picker's *-Inbox folder and of snowchat_picked/
  /// (file_picker documents, [adoptPickerOutput]), and voice_*.wav in
  /// Library/Caches; Android — file_picker/, scaled_*, image_picker's UUID
  /// folders and image_picker* files, and voice_*.wav in the cache directory.
  /// Nothing else is touched: the system's own items in tmp/ are left alone
  /// (code re-review R2-3). Returns the number of entries removed. Never
  /// throws.
  static Future<int> purge() async => (await _purge()).removed;

  /// [purge] for the account wipe: throws a [FileSystemException] (naming
  /// counts only) when one of the entries above could not be deleted or a
  /// folder could not be listed — a plaintext copy left behind must fail the
  /// wipe. An item of the system's in iOS tmp/ is not one of them.
  static Future<int> purgeChecked() async {
    final result = await _purge();
    if (result.failures > 0) {
      throw FileSystemException('${result.failures} temporary entr${result.failures == 1 ? 'y' : 'ies'} not purged');
    }
    return result.removed;
  }

  static Future<({int removed, int failures})> _purge() async {
    var removed = 0;
    var failures = 0;
    void delete(FileSystemEntity entity) {
      try {
        entity.deleteSync(recursive: true);
        removed++;
      } catch (e) {
        // Gone meanwhile (another purge, the share's own cleanup): not a failure.
        if (!entity.existsSync()) return;
        failures++;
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
        if (pickerTmp.existsSync()) {
          for (final entity in pickerTmp.listSync(followLinks: false)) {
            final name = p.basename(entity.path);
            if (entity is File && name.startsWith(_imagePickerPrefix)) {
              delete(entity);
            } else if (entity is Directory &&
                (name == pickedDirectoryName || name.endsWith(_documentInboxSuffix))) {
              // The folder stays (the system recreates the inbox anyway);
              // what the pickers put in it goes.
              entity.listSync(followLinks: false).forEach(delete);
            }
          }
        }
      }
    } catch (e) {
      failures++;
      debugPrint('[FileProtection] ❌ temporary files purge failed: ${e.runtimeType}');
    }
    return (removed: removed, failures: failures);
  }

  /// SC-22: delete [path] — a picker, camera or recorder output — once it has
  /// been copied to its kept place or its send was given up. Only a file
  /// inside the app's temporary folders is touched (a path anywhere else is
  /// someone else's file); an adopted document's own folder in
  /// snowchat_picked/ goes with it. Never throws.
  static Future<void> deleteIfTemporary(String path) async {
    try {
      final target = _canonical(path);
      final roots = [
        _canonical((await temporaryDirectory()).path),
        if (isIOS()) _canonical(pickerTemporaryDirectory().path),
      ];
      if (!roots.any((r) => p.isWithin(r, target))) return;
      final file = File(target);
      if (file.existsSync()) file.deleteSync();
      if (isIOS()) {
        final picked = p.join(_canonical(pickerTemporaryDirectory().path), pickedDirectoryName);
        final folder = Directory(p.dirname(target));
        if (p.dirname(folder.path) == picked && folder.existsSync()) folder.deleteSync(recursive: true);
      }
    } catch (e) {
      debugPrint('[FileProtection] ❌ temporary file not deleted: ${e.runtimeType}');
    }
  }

  /// iOS: file_picker moves a picked document into tmp/ under its original
  /// name, which no purge can tell from the system's items. The moment the
  /// picker returns it, it is moved into a folder of its own in
  /// snowchat_picked/ (same volume: a rename) and that path is used from then
  /// on — the purge and [deleteIfTemporary] know it. A path outside tmp/,
  /// already adopted, or on another platform (Android's file_picker copies
  /// into its own cache folder, which the purge knows) is returned as it is;
  /// so is one that cannot be moved (logged; [deleteIfTemporary] still deletes
  /// it after its send).
  static Future<String> adoptPickerOutput(String path) async {
    if (!isIOS()) return path;
    try {
      final root = _canonical(pickerTemporaryDirectory().path);
      final target = _canonical(path);
      final picked = p.join(root, pickedDirectoryName);
      if (!p.isWithin(root, target) || p.isWithin(picked, target)) return path;
      final folder = Directory(p.join(picked, _randomFolderName()));
      folder.createSync(recursive: true);
      return File(target).renameSync(p.join(folder.path, p.basename(target))).path;
    } catch (e) {
      debugPrint('[FileProtection] ❌ picked file not moved: ${e.runtimeType}');
      return path;
    }
  }

  /// [path] absolute and normalised, its symbolic links resolved when it
  /// exists: iOS names the same container as /var/… and /private/var/…, and a
  /// plugin and Dart need not agree on which.
  static String _canonical(String path) {
    final normal = p.normalize(File(path).absolute.path);
    try {
      return File(normal).resolveSymbolicLinksSync();
    } catch (_) {
      return normal;
    }
  }

  static Future<Directory> _root() async =>
      Directory(p.join((await temporaryDirectory()).path, directoryName));

  static String _randomFolderName() {
    final random = Random.secure();
    return List.generate(16, (_) => random.nextInt(16).toRadixString(16)).join();
  }
}
