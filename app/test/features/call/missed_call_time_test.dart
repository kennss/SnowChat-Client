/// @file        missed_call_time_test.dart
/// @description The time a missed-call row shows (missedCallTime): the server's time of a call_end
///              that waited in the 1:1 queue, else now; never a time ahead of this device's clock
///              (§3.5-1 of the 1130 fixes design — after a BFU wait the row showed when the app
///              got to the signal, not when the call came).
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-06
/// @lastUpdated 2026-12-09 (F-25: missedCallLabel). Earlier 2026-12-06
///
/// @functions
///  - main(): missedCallTime cases
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:snowchat/features/call/providers/call_provider.dart';

void main() {
  final now = DateTime.utc(2026, 12, 6, 13, 45, 30).toLocal();

  test('a live call_end (no queue time) shows now', () {
    expect(missedCallTime(now: now), now);
  });

  test('a queued call_end shows the server time, in local time', () {
    final queued = DateTime.utc(2026, 12, 6, 13, 40, 5);
    final shown = missedCallTime(queuedAt: queued, now: now);
    expect(shown, queued.toLocal());
    expect(shown.isUtc, isFalse);
  });

  test('a server time ahead of this clock shows now', () {
    final ahead = now.toUtc().add(const Duration(minutes: 3));
    expect(missedCallTime(queuedAt: ahead, now: now), now);
  });

  test('the parsed form MessageQueue hands on (ISO 8601 with Z) is local once shown', () {
    final parsed = DateTime.tryParse('2026-12-06T13:40:05.123Z');
    expect(parsed, isNotNull);
    final shown = missedCallTime(queuedAt: parsed, now: now);
    expect(shown, parsed!.toLocal());
    expect(shown.isBefore(now), isTrue);
  });

  test('F-25: the label is the time today, with the date otherwise', () {
    final today = DateTime(2026, 12, 9, 15, 0);
    expect(missedCallLabel(DateTime(2026, 12, 9, 9, 5), today), '09:05');
    expect(missedCallLabel(DateTime(2026, 12, 8, 23, 59), today), 'Dec 8, 23:59');
    expect(missedCallLabel(DateTime(2025, 12, 9, 9, 5), today), 'Dec 9 2025, 09:05');
  });
}
