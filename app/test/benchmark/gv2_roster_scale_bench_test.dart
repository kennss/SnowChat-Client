/// @file        gv2_roster_scale_bench_test.dart
/// @description P5.5 roster benchmark on the HOST (flutter test, JIT) — the measurements live in
///              gv2_roster_scale_bench.dart. Skipped unless SNOWCHAT_BENCH=1.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-08
/// @lastUpdated 2026-12-08
///
/// @functions
///  - main(): registers the benchmark when SNOWCHAT_BENCH=1.
///
/// Notes:
///  - Run: cd app && SNOWCHAT_BENCH=1 flutter test test/benchmark/gv2_roster_scale_bench_test.dart
library;

import 'dart:io';

import 'gv2_roster_scale_bench.dart';

void main() => defineGv2RosterScaleBench(
      enabled: Platform.environment['SNOWCHAT_BENCH'] == '1',
      where: 'host, flutter test, JIT',
    );
