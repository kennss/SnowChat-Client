/// @file        keyboard_extensions_test.dart
/// @description The "Block third-party keyboards" switch talks to snowchat/keyboard_extensions:
///              reads the stored value, stores a new one and answers what is stored; an
///              unreadable value is off; platforms without the switch never call the channel.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-08
/// @lastUpdated 2026-12-08
///
/// @functions
///  - main(): read, write, failure, unsupported platform
library;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:snowchat/core/privacy/keyboard_extensions.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('snowchat/keyboard_extensions');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  tearDown(() {
    KeyboardExtensions.supportedOverride = null;
    messenger.setMockMethodCallHandler(channel, null);
  });

  test('reads and stores the value through the channel', () async {
    KeyboardExtensions.supportedOverride = true;
    var stored = false;
    messenger.setMockMethodCallHandler(channel, (call) async {
      switch (call.method) {
        case 'isBlocked':
          return stored;
        case 'setBlocked':
          stored = (call.arguments as Map)['blocked'] as bool;
          return stored;
      }
      return null;
    });
    expect(await KeyboardExtensions.blocked(), isFalse);
    expect(await KeyboardExtensions.setBlocked(true), isTrue);
    expect(await KeyboardExtensions.blocked(), isTrue);
    expect(await KeyboardExtensions.setBlocked(false), isFalse);
  });

  test('an unreadable value is off', () async {
    KeyboardExtensions.supportedOverride = true;
    messenger.setMockMethodCallHandler(channel, (call) async {
      throw PlatformException(code: 'X');
    });
    expect(await KeyboardExtensions.blocked(), isFalse);
  });

  test('without the switch the channel is never called', () async {
    KeyboardExtensions.supportedOverride = false;
    var called = false;
    messenger.setMockMethodCallHandler(channel, (call) async {
      called = true;
      return true;
    });
    expect(await KeyboardExtensions.blocked(), isFalse);
    expect(await KeyboardExtensions.setBlocked(true), isFalse);
    expect(called, isFalse);
  });
}
