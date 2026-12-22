/// @file        documents_directory.dart
/// @description A scratch folder as the app documents directory, for tests that store attachment files.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-22
/// @lastUpdated 2026-12-22
///
/// @functions
///  - useScratchDocuments(): the folder path_provider answers with, deleted after the test (call it in setUp)
library;



import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

Directory useScratchDocuments() {
  final docs = Directory.systemTemp.createTempSync('snowchat_docs');
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const paths = MethodChannel('plugins.flutter.io/path_provider');
  messenger.setMockMethodCallHandler(paths, (_) async => docs.path);
  addTearDown(() {
    messenger.setMockMethodCallHandler(paths, null);
    docs.deleteSync(recursive: true);
  });
  return docs;
}
