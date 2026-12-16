/// @file        retired_ai_files.dart
/// @description Removes what the in-app AI (taken out 2026-12-15) left on a
///              device upgraded from a build that had it: the downloaded
///              Gemma 4 E2B model files (2.6-2.9 GB) in Documents, the iOS
///              foreground downloader's resume pieces (`<model>.part`) and
///              the background_downloader package's task records in
///              Application Support. Runs at every start, unawaited; on a
///              device that never had them it only checks that a few paths
///              do not exist.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-15
/// @lastUpdated 2026-12-15
///
/// @functions
///  - removeRetiredAiFiles(): resolve the app directories and remove the leftovers
///  - removeRetiredAiFilesIn(documents, support): remove the leftovers from the given directories
///
/// Notes:
///  - The names are fixed: they are the files builds up to 1.0.0+1026 wrote
///    (ai_models_config.dart and IOSForegroundDownloader.swift in tag
///    archive/ai-final-2026-12-15). Keep this while devices can still come
///    from those builds. Design: Documentation/TO-DO/2026-12-15-in-app-ai-removal-design.md §D3.
///  - Download temporaries the downloader put in the cache directory are left
///    to the OS.
library;

import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

/// Model files the in-app AI downloaded into the Documents directory.
const retiredAiModelFiles = <String>[
  'gemma-4-E2B-it-Q4_K_M.gguf', // iOS (llama.cpp)
  'gemma-4-E2B-it-Q3_K_S.gguf', // iOS, the model before Q4_K_M
  'gemma-4-E2B-it.litertlm', // Android (LiteRT-LM)
];

/// Folders background_downloader kept its task records in, under
/// Application Support.
const retiredDownloaderFolders = <String>[
  'backgroundDownloaderTaskRecords',
  'backgroundDownloaderResumeData',
  'backgroundDownloaderPausedTasks',
  'backgroundDownloaderDatabase',
];

/// Resolves the app directories and removes the leftovers. Never throws.
Future<void> removeRetiredAiFiles() async {
  try {
    await removeRetiredAiFilesIn(
      documents: await getApplicationDocumentsDirectory(),
      support: await getApplicationSupportDirectory(),
    );
  } catch (e) {
    debugPrint('[RetiredAiFiles] skipped: ${e.runtimeType}');
  }
}

/// Removes the model files (and their `.part` pieces) from [documents] and
/// the downloader's folders from [support]. Returns how many entries went.
/// A failure on one entry does not stop the others.
@visibleForTesting
Future<int> removeRetiredAiFilesIn({
  required Directory documents,
  required Directory support,
}) async {
  var removed = 0;
  for (final name in retiredAiModelFiles) {
    for (final path in ['${documents.path}/$name', '${documents.path}/$name.part']) {
      final file = File(path);
      try {
        if (await file.exists()) {
          await file.delete();
          removed++;
        }
      } catch (e) {
        debugPrint('[RetiredAiFiles] could not remove a model file: ${e.runtimeType}');
      }
    }
  }
  for (final name in retiredDownloaderFolders) {
    final dir = Directory('${support.path}/$name');
    try {
      if (await dir.exists()) {
        await dir.delete(recursive: true);
        removed++;
      }
    } catch (e) {
      debugPrint('[RetiredAiFiles] could not remove a downloader folder: ${e.runtimeType}');
    }
  }
  if (removed > 0) debugPrint('[RetiredAiFiles] removed $removed');
  return removed;
}
