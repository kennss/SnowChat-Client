/// @file        call_ended_text_test.dart
/// @description QA-12: the words of an ended call (features/call/CLAUDE.md §3.5) — the same on both call screens, never
///              a duration.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-11
/// @lastUpdated 2026-12-11
///
/// @functions
///  - main(): the cases
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:snowchat/features/call/providers/call_provider.dart' show callEndedText;

void main() {
  test('each reason in words, the peer named where it matters', () {
    expect(callEndedText('busy', 'Bob'), 'Bob is on another call');
    expect(callEndedText('declined', 'Bob'), 'Bob declined the call');
    expect(callEndedText('timeout', 'Bob'), 'No answer');
    expect(callEndedText('no_answer', 'Bob'), 'No answer');
    expect(callEndedText('failed', 'Bob'), 'Call failed');
    expect(callEndedText('permission_denied', 'Bob'), 'Microphone permission denied');
    expect(callEndedText('offline', 'Bob'), 'Bob is offline');
    expect(callEndedText('ended', 'Bob'), 'Call ended');
    expect(callEndedText(null, 'Bob'), 'Call ended');
  });
}
