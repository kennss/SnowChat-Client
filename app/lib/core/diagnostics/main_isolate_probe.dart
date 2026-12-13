/// @file        main_isolate_probe.dart
/// @description QA-19 (design 2026-12-11-qa-high-fixes): which step holds the main isolate. On
///              Android the Dart UI isolate runs on the platform main thread, so a step that
///              keeps it busy for 5 s makes the system kill the app (ANR). Steps of the receive
///              path are marked as phases; a watchdog timer that fires late says how long the
///              isolate was held and which phases were open. Phases are also Timeline events
///              (DevTools, profile builds). Debug and profile builds only — in a release build
///              every call is the bare body (kReleaseMode is a compile-time constant).
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-11
/// @lastUpdated 2026-12-11
///
/// @functions
///  - MainIsolateProbe.start(): the watchdog (once; not in release builds)
///  - MainIsolateProbe.phase(): an asynchronous step — open while it runs
///  - MainIsolateProbe.phaseSync(): a synchronous step — timed on its own
///
/// Notes:
///  - Lines carry step names and milliseconds only — never an id, a key or content.
///  - watchdogTick: the timer period; a tick later than tick + heldReportMs is reported.
library;

import 'dart:async';
import 'dart:developer';

import 'package:flutter/foundation.dart';

class MainIsolateProbe {
  MainIsolateProbe._();

  static const bool enabled = !kReleaseMode;

  /// The watchdog's period.
  static const Duration watchdogTick = Duration(milliseconds: 100);

  /// A tick this much later than due is reported (the isolate was held).
  static const int heldReportMs = 200;

  /// A synchronous step at least this long is reported.
  static const int syncReportMs = 50;

  /// An asynchronous step at least this long is reported.
  static const int asyncReportMs = 300;

  static Timer? _timer;
  static final Map<String, int> _open = {};

  /// Start the watchdog. Idempotent; nothing in a release build.
  static void start() {
    if (!enabled || _timer != null) return;
    final clock = Stopwatch()..start();
    var last = 0;
    _timer = Timer.periodic(watchdogTick, (_) {
      final now = clock.elapsedMilliseconds;
      final late = now - last - watchdogTick.inMilliseconds;
      last = now;
      if (late >= heldReportMs) {
        debugPrint('[Perf] main isolate held ${late}ms — open: '
            '${_open.isEmpty ? '-' : _open.keys.join(', ')}');
      }
    });
  }

  /// Run the asynchronous step [name]: open while it runs, a Timeline task,
  /// reported when it took [asyncReportMs] or more.
  static Future<T> phase<T>(String name, Future<T> Function() body) async {
    if (!enabled) return body();
    final task = TimelineTask()..start(name);
    _open.update(name, (n) => n + 1, ifAbsent: () => 1);
    final watch = Stopwatch()..start();
    try {
      return await body();
    } finally {
      _close(name);
      task.finish();
      if (watch.elapsedMilliseconds >= asyncReportMs) {
        debugPrint('[Perf] $name ${watch.elapsedMilliseconds}ms');
      }
    }
  }

  /// Run the synchronous step [name]: a Timeline event, reported when it
  /// held the isolate for [syncReportMs] or more.
  static T phaseSync<T>(String name, T Function() body) {
    if (!enabled) return body();
    _open.update(name, (n) => n + 1, ifAbsent: () => 1);
    final watch = Stopwatch()..start();
    try {
      return Timeline.timeSync(name, body);
    } finally {
      _close(name);
      if (watch.elapsedMilliseconds >= syncReportMs) {
        debugPrint('[Perf] $name ${watch.elapsedMilliseconds}ms (sync)');
      }
    }
  }

  static void _close(String name) {
    final n = (_open[name] ?? 1) - 1;
    if (n <= 0) {
      _open.remove(name);
    } else {
      _open[name] = n;
    }
  }
}
