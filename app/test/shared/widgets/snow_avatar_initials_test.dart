/// @file        snow_avatar_initials_test.dart
/// @description SnowAvatar.initialsFor (design 2026-12-07-nickname-rename-notice-alias §2.1): never
///              throws — runs of spaces (a release build drew the RangeError of "al  ice" as a grey
///              box), whitespace only, an emoji first (a whole character, not half a surrogate), a
///              ZWJ emoji, Hangul; no name falls back to the snowId.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-07
/// @lastUpdated 2026-12-07
///
/// @functions
///  - main(): the cases above
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:snowchat/shared/widgets/snow_avatar.dart';

const _id = 'snowab23456789abcdef0123456789abcdef';

void main() {
  String initials(String? name) => SnowAvatar.initialsFor(name, _id);

  test('two words: the first character of each', () {
    expect(initials('alice cooper'), 'AC');
    expect(initials('android     te'), 'AT');
    expect(initials('  al  ice  '), 'AI');
    expect(initials('a\tb'), 'AB');
  });

  test('one word: its first character', () {
    expect(initials('alice'), 'A');
    expect(initials('\u{AE40}\u{CCA0}\u{C218}'), '\u{AE40}'); // Hangul name
  });

  test('an emoji is one character', () {
    expect(initials('\u{1F600} bob'), '\u{1F600}B');
    final family = '\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}';
    expect(initials('$family x'), '${family}X');
  });

  test('no name, or whitespace only: the snowId', () {
    expect(initials(null), 'AB');
    expect(initials(''), 'AB');
    expect(initials('     '), 'AB');
    expect(SnowAvatar.initialsFor(null, 'x'), '??');
  });
}
