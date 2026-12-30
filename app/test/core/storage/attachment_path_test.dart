/// @file        attachment_path_test.dart
/// @description Where the plaintext of an attachment is stored: only under a name made on this device, in the attachments directory.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-22
/// @lastUpdated 2026-12-30 (the attachments of a database that was given up). Earlier 2026-12-22
///
/// @functions
///  - main(): names, extensions, whole files, what may be deleted
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:snowchat/core/storage/local_file_protection.dart';

import 'documents_directory.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('a new UUID each time and the extension of the file name', () {
    final a = AttachmentStorage.newRelativePath('photo.JPG');
    final b = AttachmentStorage.newRelativePath('photo.JPG');
    expect(a, matches(RegExp(r'^snowchat_attachments/[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}\.jpg$')));
    expect(a, isNot(b));
    expect(AttachmentStorage.newRelativePath('a.tar.gz'), endsWith('.gz'));
  });

  test('an extension that is not 1–8 letters or digits becomes the fallback', () {
    for (final name in ['x', 'x.', 'x.p/ng', 'x./../y', 'x.toolongext', 'x.p ng', 'x.ü']) {
      final path = AttachmentStorage.newRelativePath(name);
      expect(path, endsWith('.bin'), reason: name);
      expect(path.split('/'), hasLength(2), reason: name);
    }
    expect(AttachmentStorage.newRelativePath('x', fallbackExtension: 'jpg'), endsWith('.jpg'));
  });

  group('files', () {
    late Directory docs;
    setUp(() => docs = useScratchDocuments());

    test('store() leaves the whole file and nothing beside it', () async {
      final path = await AttachmentStorage.store(Uint8List.fromList([1, 2, 3]), 'a.png');
      expect(File('${docs.path}/$path').readAsBytesSync(), [1, 2, 3]);
      expect(await AttachmentStorage.fileNames(), [path.split('/').last]);
    });

    test('deleteStored(): the name counts, not the path; one in use stays; when the use is unknown all stay', () async {
      final a = await AttachmentStorage.store(Uint8List(1), 'a.png');
      final b = await AttachmentStorage.store(Uint8List(1), 'b.png');
      final outside = File('${docs.path}/keep.txt')..writeAsStringSync('x');
      await AttachmentStorage.deleteStored([a, b], usedNames: () async => throw StateError('no database'));
      expect(await AttachmentStorage.fileNames(), hasLength(2));
      await AttachmentStorage.deleteStored(['/old/container/$a', b, '../keep.txt', ''],
          usedNames: () async => {b.split('/').last});
      expect(await AttachmentStorage.fileNames(), [b.split('/').last]);
      expect(outside.existsSync(), isTrue);
    });

    test('setAside(): the files leave the sweep\'s way whole; earlier ones stay; new files go to a new directory', () async {
      AttachmentStorage.setAside(docs.path, time: '1'); // nothing to keep
      expect(AttachmentStorage.directories(docs.path), isEmpty);
      for (final text in ['a', 'b']) {
        await AttachmentStorage.store(Uint8List.fromList(text.codeUnits), 'x.txt');
        AttachmentStorage.setAside(docs.path, time: '1');
        expect(await AttachmentStorage.fileNames(), isEmpty);
      }
      await AttachmentStorage.store(Uint8List(1), 'new.txt');
      expect(await AttachmentStorage.fileNames(), hasLength(1));
      final kept = AttachmentStorage.directories(docs.path);
      expect(kept, hasLength(3));
      expect([for (final d in kept) ...d.listSync().map((f) => File(f.path).readAsStringSync())],
          containsAll(<String>['a', 'b']));
    });
  });
}
