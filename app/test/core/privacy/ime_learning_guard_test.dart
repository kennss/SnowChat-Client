/// @file        ime_learning_guard_test.dart
/// @description Every text field in lib/ asks the keyboard not to learn what is typed
///              (enableIMEPersonalizedLearning: false → Android IME_FLAG_NO_PERSONALIZED_LEARNING).
///              Flutter's default is true, so a new field without it would let Gboard and other
///              keyboards keep message words in their own dictionary, outside the encrypted
///              database (W-16, 2026-12-08). The flag is a request; keyboards that ignore it are
///              out of the app's reach.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-08
/// @lastUpdated 2026-12-08
///
/// @functions
///  - main(): scans lib/ for text field constructors without the flag
///  - _argumentsOf(source, open): the text between a constructor's parentheses
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

final _constructor = RegExp(r'\b(TextField|TextFormField|CupertinoTextField)\(');

String _argumentsOf(String source, int open) {
  var depth = 0;
  for (var i = open; i < source.length; i++) {
    final c = source[i];
    if (c == '(') depth++;
    if (c == ')') {
      depth--;
      if (depth == 0) return source.substring(open + 1, i);
    }
  }
  return source.substring(open + 1);
}

void main() {
  test('every text field turns personalized keyboard learning off', () {
    final missing = <String>[];
    var fields = 0;
    for (final entity in Directory('lib').listSync(recursive: true)) {
      if (entity is! File || !entity.path.endsWith('.dart')) continue;
      final source = entity.readAsStringSync();
      for (final match in _constructor.allMatches(source)) {
        final lineStart = source.lastIndexOf('\n', match.start) + 1;
        final linePrefix = source.substring(lineStart, match.start);
        if (linePrefix.contains('//')) continue; // in a comment
        fields++;
        final args = _argumentsOf(source, match.end - 1);
        if (!args.contains('enableIMEPersonalizedLearning: false')) {
          final line = '\n'.allMatches(source.substring(0, match.start)).length + 1;
          missing.add('${entity.path}:$line');
        }
      }
    }
    expect(fields, greaterThan(0));
    expect(missing, isEmpty, reason: 'text fields without the flag: $missing');
  });
}
