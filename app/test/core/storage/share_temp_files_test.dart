/// @file        share_temp_files_test.dart
/// @description SC-22: ShareTempFiles — a share copy exists only while its
///              share runs (deleted when it returns and when it throws), each
///              share has its own folder, names are sanitized (and get a
///              required extension), and purge() removes what a dead process
///              left behind.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-11-29
/// @lastUpdated 2026-12-20 (code re-review R2-3: on iOS only image_picker_*, the document inbox's contents and
///              snowchat_picked/ are purged from tmp/ — an item of the system's that cannot be deleted is left alone and
///              fails nothing, one of ours still fails purgeChecked; adoptPickerOutput moves a picked document into
///              snowchat_picked/ and deleteIfTemporary removes it with its folder). Earlier the same day (purgeChecked
///              reports what it could not delete — the account wipe; purge still never throws).
///              Earlier 2026-12-01 (SC-22: picker / camera / recorder leftovers purged per platform; deleteIfTemporary touches only temporary folders). Earlier 2026-11-29
///
/// @functions
///  - main(): the cases above
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:snowchat/core/storage/local_file_protection.dart';

void main() {
  late Directory tmp;
  late Directory shareRoot;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('share_temp_files_test');
    ShareTempFiles.temporaryDirectory = () async => tmp;
    shareRoot = Directory(p.join(tmp.path, ShareTempFiles.directoryName));
  });

  tearDown(() {
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  List<FileSystemEntity> left() =>
      shareRoot.existsSync() ? shareRoot.listSync() : const [];

  test('names are sanitized; a required extension is added once', () {
    expect(ShareTempFiles.safeName('a/b/My photo (1).JPG'), 'My_photo__1_.JPG');
    expect(ShareTempFiles.safeName('../..'), 'file');
    expect(ShareTempFiles.safeName(''), 'file');
    expect(ShareTempFiles.safeName('report', requiredExtension: '.pdf'),
        'report.pdf');
    expect(ShareTempFiles.safeName('report.PDF', requiredExtension: '.pdf'),
        'report.PDF');
  });

  test('the copy exists while the share runs and is gone after', () async {
    final source = File(p.join(tmp.path, 'source.bin'))
      ..writeAsBytesSync([1, 2, 3]);
    String? seen;
    final result = await ShareTempFiles.share(
      name: 'photo.jpg',
      sourcePath: source.path,
      share: (path) async {
        seen = path;
        expect(File(path).readAsBytesSync(), [1, 2, 3]);
        expect(p.basename(path), 'photo.jpg');
        expect(p.dirname(p.dirname(path)), shareRoot.path);
        return 'done';
      },
    );
    expect(result, 'done');
    expect(File(seen!).existsSync(), isFalse);
    expect(left(), isEmpty);
    expect(source.existsSync(), isTrue); // the source is never touched
  });

  test('bytes are written the same way; a throwing share still deletes',
      () async {
    String? seen;
    await expectLater(
      ShareTempFiles.share<void>(
        name: 'note.txt',
        bytes: Uint8List.fromList([9, 9]),
        share: (path) async {
          seen = path;
          expect(File(path).readAsBytesSync(), [9, 9]);
          throw StateError('share sheet failed');
        },
      ),
      throwsStateError,
    );
    expect(File(seen!).existsSync(), isFalse);
    expect(left(), isEmpty);
  });

  test('two shares at once use two folders', () async {
    final paths = <String>[];
    Future<void> one(String name) => ShareTempFiles.share<void>(
          name: name,
          bytes: Uint8List.fromList([1]),
          share: (path) async {
            paths.add(path);
            await Future<void>.delayed(const Duration(milliseconds: 10));
          },
        );
    await Future.wait([one('same.txt'), one('same.txt')]);
    expect(paths.toSet(), hasLength(2));
    expect(p.dirname(paths[0]), isNot(p.dirname(paths[1])));
    expect(left(), isEmpty);
  });

  test('exactly one of sourcePath and bytes', () async {
    await expectLater(
      ShareTempFiles.share<void>(name: 'x', share: (_) async {}),
      throwsArgumentError,
    );
    await expectLater(
      ShareTempFiles.share<void>(
        name: 'x',
        sourcePath: '/nowhere',
        bytes: Uint8List(1),
        share: (_) async {},
      ),
      throwsArgumentError,
    );
  });

  test('purge removes what a dead process left behind', () async {
    final stale = Directory(p.join(shareRoot.path, 'abc'))
      ..createSync(recursive: true);
    File(p.join(stale.path, 'secret.jpg')).writeAsBytesSync([7]);
    expect(await ShareTempFiles.purge(), 1);
    expect(left(), isEmpty);
    expect(await ShareTempFiles.purge(), 0);
  });

  test('purgeChecked throws when a copy cannot be deleted; purge does not', () async {
    final stale = Directory(p.join(shareRoot.path, 'abc'))..createSync(recursive: true);
    File(p.join(stale.path, 'secret.jpg')).writeAsBytesSync([7]);
    // A folder whose entries cannot be removed (no write permission).
    Process.runSync('chmod', ['500', stale.path]);
    addTearDown(() => Process.runSync('chmod', ['700', stale.path]));
    expect(await ShareTempFiles.purge(), 0);
    await expectLater(ShareTempFiles.purgeChecked(), throwsA(isA<FileSystemException>()));
    Process.runSync('chmod', ['700', stale.path]);
    expect(await ShareTempFiles.purgeChecked(), 1);
    expect(left(), isEmpty);
  });

  test('purgeChecked throws when the temporary folder cannot be found', () async {
    ShareTempFiles.temporaryDirectory = () async => throw const FileSystemException('no temporary directory');
    expect(await ShareTempFiles.purge(), 0);
    await expectLater(ShareTempFiles.purgeChecked(), throwsA(isA<FileSystemException>()));
  });

  group('SC-22: picker, camera and recorder leftovers', () {
    late Directory pickerTmp;
    late bool ios;

    setUp(() {
      pickerTmp = Directory.systemTemp.createTempSync('picker_tmp_test');
      ios = false;
      ShareTempFiles.pickerTemporaryDirectory = () => pickerTmp;
      ShareTempFiles.isIOS = () => ios;
    });

    tearDown(() {
      if (pickerTmp.existsSync()) pickerTmp.deleteSync(recursive: true);
    });

    File put(Directory dir, String name) =>
        File(p.join(dir.path, name))..createSync(recursive: true)..writeAsBytesSync([1]);

    test('Android: file_picker/, scaled_*, image_picker leftovers, UUID folders and voice_*.wav go; the rest stays', () async {
      put(tmp, 'file_picker/doc.pdf');
      put(tmp, 'scaled_photo.jpg');
      put(tmp, 'image_picker123.jpg');
      put(tmp, '6f1c2b8e-1d2a-4c3b-9e8f-0a1b2c3d4e5f/IMG_1.jpg');
      put(tmp, 'voice_1764547200000.wav');
      final keep = put(tmp, 'other.db');
      await ShareTempFiles.purge();
      expect(tmp.listSync().map((e) => p.basename(e.path)), [p.basename(keep.path)]);
    });

    test('iOS: image_picker_*, the document inbox\'s contents, snowchat_picked/ and voice_*.wav go; the rest stays',
        () async {
      ios = true;
      put(pickerTmp, 'image_picker_6F1C2B8E-1D2A-4C3B-9E8F-0A1B2C3D4E5F-1234-0000ABCD.jpg');
      put(pickerTmp, 'com.calidalab.snowchat-Inbox/Report.pdf');
      put(pickerTmp, '${ShareTempFiles.pickedDirectoryName}/0123456789abcdef/Document.pdf');
      put(tmp, 'voice_1764547200000.wav');
      final keepCaches = put(tmp, 'scaled_kept_on_ios.jpg');
      // The system's own items in tmp/ — not SnowChat's to delete.
      put(pickerTmp, 'WebKit/NetworkCache/blob');
      put(pickerTmp, 'com.apple.dyld-cache');
      await ShareTempFiles.purgeChecked();
      expect(pickerTmp.listSync().map((e) => p.basename(e.path)).toSet(),
          {'com.calidalab.snowchat-Inbox', ShareTempFiles.pickedDirectoryName, 'WebKit', 'com.apple.dyld-cache'});
      expect(Directory(p.join(pickerTmp.path, 'com.calidalab.snowchat-Inbox')).listSync(), isEmpty);
      expect(Directory(p.join(pickerTmp.path, ShareTempFiles.pickedDirectoryName)).listSync(), isEmpty);
      expect(File(p.join(pickerTmp.path, 'WebKit/NetworkCache/blob')).existsSync(), isTrue);
      expect(tmp.listSync().map((e) => p.basename(e.path)), [p.basename(keepCaches.path)]);
    });

    test('iOS: a system item that cannot be deleted is left alone and fails nothing (R2-3)', () async {
      ios = true;
      final system = Directory(p.join(pickerTmp.path, 'com.apple.protected'))..createSync();
      put(system, 'held');
      Process.runSync('chmod', ['500', system.path]);
      addTearDown(() => Process.runSync('chmod', ['700', system.path]));
      put(pickerTmp, 'image_picker_ABC.jpg');
      expect(await ShareTempFiles.purgeChecked(), 1, reason: 'only the picker file was ours');
      expect(File(p.join(system.path, 'held')).existsSync(), isTrue);
      // Twice: the start-up and the wipe after it do not fail on it either.
      expect(await ShareTempFiles.purgeChecked(), 0);
    });

    test('iOS: one of ours that cannot be deleted still fails purgeChecked', () async {
      ios = true;
      final folder = Directory(p.join(pickerTmp.path, ShareTempFiles.pickedDirectoryName, 'feedfacefeedface'))
        ..createSync(recursive: true);
      put(folder, 'Document.pdf');
      Process.runSync('chmod', ['500', folder.path]);
      addTearDown(() => Process.runSync('chmod', ['700', folder.path]));
      await expectLater(ShareTempFiles.purgeChecked(), throwsA(isA<FileSystemException>()));
      Process.runSync('chmod', ['700', folder.path]);
      expect(await ShareTempFiles.purgeChecked(), 1);
    });

    test('adoptPickerOutput: iOS moves a picked document into snowchat_picked/; deleteIfTemporary takes its folder',
        () async {
      ios = true;
      final picked = put(pickerTmp, 'Quarterly Report.pdf');
      final adopted = await ShareTempFiles.adoptPickerOutput(picked.path);
      expect(picked.existsSync(), isFalse);
      expect(p.basename(adopted), 'Quarterly Report.pdf', reason: 'the name a share target reads is kept');
      expect(p.dirname(p.dirname(adopted)),
          p.join(pickerTmp.resolveSymbolicLinksSync(), ShareTempFiles.pickedDirectoryName));
      expect(File(adopted).readAsBytesSync(), [1]);
      expect(await ShareTempFiles.adoptPickerOutput(adopted), adopted, reason: 'already adopted');
      final folder = Directory(p.dirname(adopted));
      await ShareTempFiles.deleteIfTemporary(adopted);
      expect(folder.existsSync(), isFalse);

      final outsideDir = Directory.systemTemp.createTempSync('not_tmp');
      addTearDown(() => outsideDir.deleteSync(recursive: true));
      final outside = put(outsideDir, 'mine.pdf');
      expect(await ShareTempFiles.adoptPickerOutput(outside.path), outside.path);
      expect(outside.existsSync(), isTrue);

      ios = false;
      final android = put(tmp, 'file_picker/doc.pdf');
      expect(await ShareTempFiles.adoptPickerOutput(android.path), android.path);
    });

    test('deleteIfTemporary deletes only inside the temporary folders', () async {
      final inside = put(tmp, 'voice_1.wav');
      final outsideDir = Directory.systemTemp.createTempSync('not_ours');
      final outside = put(outsideDir, 'mine.pdf');
      await ShareTempFiles.deleteIfTemporary(inside.path);
      await ShareTempFiles.deleteIfTemporary(outside.path);
      expect(inside.existsSync(), isFalse);
      expect(outside.existsSync(), isTrue);
      outsideDir.deleteSync(recursive: true);
    });
  });
}
