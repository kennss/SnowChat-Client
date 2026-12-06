/// @file        text_limits_test.dart
/// @description Code-unit limits cut at grapheme boundaries (text_limits.dart — SC-40 §2.2, D6): no half surrogate,
///              no half emoji sequence, nothing cut while an input method is composing.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-01
/// @lastUpdated 2026-12-01
library;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:snowchat/core/text/text_limits.dart';

void main() {
  final family = String.fromCharCodes([0xD83D, 0xDC68, 0x200D, 0xD83D, 0xDC69]); // man ZWJ woman

  test('short text is untouched', () {
    expect(truncateAtGrapheme('hello', 10), 'hello');
  });

  test('never half a surrogate pair or half an emoji sequence', () {
    final smile = String.fromCharCodes([0xD83D, 0xDE00]);
    expect(truncateAtGrapheme('ab$smile', 3), 'ab');
    expect(truncateAtGrapheme('a$family', 5), 'a');
    expect(truncateAtGrapheme('a$family', 6), 'a$family');
  });

  test('the formatter cuts pasted text at the limit, at a grapheme boundary', () {
    final f = CodeUnitLengthFormatter(4);
    final out = f.formatEditUpdate(TextEditingValue.empty, TextEditingValue(text: 'abc$family'));
    expect(out.text, 'abc');
  });

  test('nothing is cut while an input method is composing', () {
    final f = CodeUnitLengthFormatter(2);
    const composing = TextEditingValue(text: 'abc', composing: TextRange(start: 2, end: 3));
    expect(f.formatEditUpdate(TextEditingValue.empty, composing).text, 'abc');
  });

  test('the limits', () {
    expect(messageMaxCodeUnits, 8192);
    expect(replyPreviewMaxCodeUnits, 200);
  });
}
