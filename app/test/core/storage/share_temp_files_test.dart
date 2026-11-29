/// @file        share_temp_files_test.dart
/// @description SC-22: ShareTempFiles — a share copy exists only while its
///              share runs (deleted when it returns and when it throws), each
///              share has its own folder, names are sanitized (and get a
///              required extension), and purge() removes what a dead process
///              left behind.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-11-29
/// @lastUpdated 2026-11-29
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
}
