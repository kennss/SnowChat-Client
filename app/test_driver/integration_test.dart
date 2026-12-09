/// @file        integration_test.dart
/// @description Host-side driver for running an integration test with `flutter drive` — needed to run a test in
///              profile (AOT) mode, which `flutter test` cannot. Used by the P5.5 device benchmark
///              (integration_test/gv2_roster_scale_bench_test.dart) on an EMPTY measurement device only.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-08
/// @lastUpdated 2026-12-08
///
/// @functions
///  - main(): hands control to the integration_test driver.
library;

import 'package:integration_test/integration_test_driver.dart';

Future<void> main() => integrationDriver();
