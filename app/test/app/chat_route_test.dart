/// @file        chat_route_test.dart
/// @description chatRoutePath (R-02 / F-05): only a snowId or a v2 group id becomes a chat path; a dot segment,
///              a separator, a query or any other value is refused.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-09
/// @lastUpdated 2026-12-09
///
/// @functions
///  - main(): the cases.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:snowchat/app/chat_route.dart';

void main() {
  const snowId = 'snow0123456789abcdef0123456789abcdef';
  final groupId = 'ab' * 32;

  test('a snowId and a group id become chat paths', () {
    expect(chatRoutePath(snowId), '/chat/$snowId');
    expect(chatRoutePath(groupId), '/chat/$groupId');
  });

  test('anything else is refused', () {
    for (final bad in <String?>[
      null,
      '',
      '../safety/$snowId?name=Alice',
      '$snowId/../../settings',
      '%2e%2e%2fsettings',
      '$snowId?name=Alice',
      'SNOW0123456789ABCDEF0123456789ABCDEF',
      groupId.toUpperCase(),
      '${groupId}0',
      'snow0123',
    ]) {
      expect(chatRoutePath(bad), isNull, reason: '$bad');
    }
  });
}
