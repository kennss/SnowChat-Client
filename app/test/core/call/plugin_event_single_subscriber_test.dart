/// @file        plugin_event_single_subscriber_test.dart
/// @description The plugin's events reach the app through CallKitManager only. flutter_native_callkit's
///              NativeCallKit.events is a broadcast stream, so a second listener would not take events away
///              (the fork's single native sink did — 1010/1011 lost every iOS accept that way); but an event
///              handled in two places is handled twice (an end acknowledged before the call is closed, a
///              decline sent twice). This test keeps CallKitManager the only place in lib/ that listens to
///              the plugin's event stream, and the fork's stream gone.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-06
/// @lastUpdated 2026-12-19 (flutter_native_callkit: NativeCallKit.events; the fork's names may not come back)
///
/// @functions
///  - main(): scans lib/ for the plugin's event stream
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('only CallKitManager listens to the plugin event stream', () {
    final hits = <String>[];
    final fork = <String>[];
    for (final entity in Directory('lib').listSync(recursive: true)) {
      if (entity is! File || !entity.path.endsWith('.dart')) continue;
      final lines = entity.readAsLinesSync();
      for (var i = 0; i < lines.length; i++) {
        final code = lines[i].split('//').first;
        if (code.contains('NativeCallKit.events') ||
            code.contains("'flutter_native_callkit/events'")) {
          hits.add('${entity.path}:${i + 1}');
        }
        if (code.contains('FlutterCallkitIncoming') || code.contains('flutter_callkit_incoming')) {
          fork.add('${entity.path}:${i + 1}');
        }
      }
    }
    expect(hits, hasLength(1), reason: 'listeners found: $hits');
    expect(hits.single, startsWith('lib/core/call/callkit_manager.dart:'));
    expect(fork, isEmpty, reason: 'the fork is gone: $fork');
  });
}
