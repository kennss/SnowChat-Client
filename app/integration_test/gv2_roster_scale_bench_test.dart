/// @file        gv2_roster_scale_bench_test.dart
/// @description P5.5 roster benchmark on a DEVICE (design 2026-12-08-enterprise-admin-hidden-communities §3.1):
///              the same measurements as the host run (test/benchmark/gv2_roster_scale_bench.dart) with the app's
///              code and native zkgroup on a phone's cores. No server, no account, no app data used.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-08
/// @lastUpdated 2026-12-08
///
/// @functions
///  - main(): binds the integration test runner and registers the benchmark.
///
/// Notes:
///  - flutter test integration_test REMOVES the app from the device when it finishes. Run it ONLY on an empty
///    measurement device (e.g. the snowchat_bench emulator), never on a device that holds an account:
///      cd app && flutter test integration_test/gv2_roster_scale_bench_test.dart -d EMPTY_DEVICE_ID
library;

import 'package:integration_test/integration_test.dart';

import '../test/benchmark/gv2_roster_scale_bench.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  defineGv2RosterScaleBench(enabled: true, where: 'device, integration_test');
}
