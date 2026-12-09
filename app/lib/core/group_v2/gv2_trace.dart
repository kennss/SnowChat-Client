/// @file        gv2_trace.dart
/// @description Group protocol v2 — step timing for debug builds (I-6: where the time between a new member's
///              ACCEPT and its head confirmation goes). A line is "[GV2T] <ms> <step>": the step's name and the
///              time, never a group, an account, a key or any content. Release and profile builds print nothing.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-09
/// @lastUpdated 2026-12-09
///
/// @functions
///  - gv2Trace(): print one step with the time, in debug builds only
library;

import 'package:flutter/foundation.dart';

/// Print [step] with the time (ms) — debug builds only. [step] must name no group, account, key or content.
void gv2Trace(String step) {
  if (kDebugMode) debugPrint('[GV2T] ${DateTime.now().millisecondsSinceEpoch} $step');
}
