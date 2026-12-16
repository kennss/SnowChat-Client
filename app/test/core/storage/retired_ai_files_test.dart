/// @file        retired_ai_files_test.dart
/// @description removeRetiredAiFilesIn: the in-app AI's model files, their
///              .part pieces and the downloader folders go; other files stay;
///              a second run finds nothing.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-15
/// @lastUpdated 2026-12-15
///
/// @functions
///  - main(): the test cases.
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:snowchat/core/storage/retired_ai_files.dart';

void main() {
  late Directory root;
  late Directory documents;
  late Directory support;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('retired_ai_');
    documents = await Directory('${root.path}/documents').create();
    support = await Directory('${root.path}/support').create();
  });

  tearDown(() async {
    if (await root.exists()) await root.delete(recursive: true);
  });

  test('the model files, their .part pieces and the downloader folders go', () async {
    await File('${documents.path}/gemma-4-E2B-it-Q4_K_M.gguf').writeAsString('m');
    await File('${documents.path}/gemma-4-E2B-it.litertlm.part').writeAsString('p');
    final records = await Directory('${support.path}/backgroundDownloaderTaskRecords').create();
    await File('${records.path}/task.json').writeAsString('{}');
    // What the app keeps in the same directories.
    final attachments = await Directory('${documents.path}/snowchat_attachments').create();
    final kept = await File('${attachments.path}/a.jpg').writeAsString('x');
    final keptSupport = await File('${support.path}/snowchat.db').writeAsString('db');

    expect(await removeRetiredAiFilesIn(documents: documents, support: support), 3);

    expect(await File('${documents.path}/gemma-4-E2B-it-Q4_K_M.gguf').exists(), isFalse);
    expect(await File('${documents.path}/gemma-4-E2B-it.litertlm.part').exists(), isFalse);
    expect(await records.exists(), isFalse);
    expect(await kept.exists(), isTrue);
    expect(await keptSupport.exists(), isTrue);

    expect(await removeRetiredAiFilesIn(documents: documents, support: support), 0);
  });

  test('a device that never had the AI: nothing to remove', () async {
    expect(await removeRetiredAiFilesIn(documents: documents, support: support), 0);
  });
}
