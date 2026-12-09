/// @file        secure_clipboard_test.dart
/// @description SecureClipboard sends the text, the sensitive mark and the lifetime to the native
///              channel snowchat/secure_clipboard, reports a failed copy as false, and falls back to
///              Clipboard.setData where there is no native side (W-18, 2026-12-08).
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-08
/// @lastUpdated 2026-12-08
///
/// @functions
///  - main(): channel arguments, failure, fallback
library;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:snowchat/core/privacy/secure_clipboard.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('snowchat/secure_clipboard');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  tearDown(() {
    SecureClipboard.useNativeOverride = null;
    messenger.setMockMethodCallHandler(channel, null);
    messenger.setMockMethodCallHandler(SystemChannels.platform, null);
  });

  test('a recovery phrase goes to the channel marked, with its lifetime', () async {
    SecureClipboard.useNativeOverride = true;
    MethodCall? seen;
    messenger.setMockMethodCallHandler(channel, (call) async {
      seen = call;
      return true;
    });
    final ok = await SecureClipboard.copy(
      'abandon ability able',
      sensitive: true,
      lifetime: SecureClipboard.recoveryPhraseLifetime,
    );
    expect(ok, isTrue);
    expect(seen!.method, 'copy');
    expect(seen!.arguments, <String, Object?>{
      'text': 'abandon ability able',
      'sensitive': true,
      'lifetimeMs': 120000,
    });
  });

  test('a message goes marked, without a lifetime', () async {
    SecureClipboard.useNativeOverride = true;
    MethodCall? seen;
    messenger.setMockMethodCallHandler(channel, (call) async {
      seen = call;
      return true;
    });
    expect(await SecureClipboard.copy('hello', sensitive: true), isTrue);
    expect((seen!.arguments as Map)['lifetimeMs'], isNull);
  });

  test('a native failure is false, not an unmarked copy', () async {
    SecureClipboard.useNativeOverride = true;
    var platformClipboardWritten = false;
    messenger.setMockMethodCallHandler(channel, (call) async {
      throw PlatformException(code: 'X');
    });
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') platformClipboardWritten = true;
      return null;
    });
    expect(await SecureClipboard.copy('secret', sensitive: true), isFalse);
    expect(platformClipboardWritten, isFalse);
  });

  test('without a native side it falls back to Clipboard.setData', () async {
    SecureClipboard.useNativeOverride = false;
    Object? written;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') written = call.arguments;
      return null;
    });
    expect(await SecureClipboard.copy('text', sensitive: false), isTrue);
    expect((written as Map)['text'], 'text');
  });
}
