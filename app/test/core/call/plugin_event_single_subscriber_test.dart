/// @file        plugin_event_single_subscriber_test.dart
/// @description flutter_callkit_incoming keeps ONE native event sink: every listen on
///              FlutterCallkitIncoming.onEvent replaces it, every cancel clears it. A second
///              listener in the app takes every CallKit event away from CallKitManager — 1010/1011
///              lost every iOS accept that way (VoipPushService listened for its token). This test
///              keeps CallKitManager the only place in lib/ that touches the plugin's event stream.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-06
/// @lastUpdated 2026-12-06
///
/// @functions
///  - main(): scans lib/ for the plugin's event stream
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('only CallKitManager listens to the plugin event stream', () {
    final hits = <String>[];
    for (final entity in Directory('lib').listSync(recursive: true)) {
      if (entity is! File || !entity.path.endsWith('.dart')) continue;
      final lines = entity.readAsLinesSync();
      for (var i = 0; i < lines.length; i++) {
        final code = lines[i].split('//').first;
        if (code.contains('FlutterCallkitIncoming.onEvent') ||
            code.contains("'flutter_callkit_incoming_events'")) {
          hits.add('${entity.path}:${i + 1}');
        }
      }
    }
    expect(hits, hasLength(1), reason: 'listeners found: $hits');
    expect(hits.single, startsWith('lib/core/call/callkit_manager.dart:'));
  });
}
