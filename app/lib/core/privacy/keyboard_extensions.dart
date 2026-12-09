/// @file        keyboard_extensions.dart
/// @description "Block third-party keyboards" (iOS only, off by default; 2026-12-08). A keyboard
///              from the App Store sees everything typed before it is encrypted, and one with Full
///              Access can send it anywhere. When the switch is on, the app delegate refuses the
///              keyboard extension point (application(_:shouldAllowExtensionPointIdentifier:)), so
///              inside SnowChat only the iPhone's own keyboard shows. The decision is made natively
///              and synchronously, so the value lives in the app's UserDefaults (a plain boolean,
///              nothing secret) behind the channel snowchat/keyboard_extensions — not in the
///              Dart-side secure store. Android has no app-level way to refuse an input method
///              (that is an MDM policy); there the switch is not shown.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-08
/// @lastUpdated 2026-12-08
///
/// @functions
///  - KeyboardExtensions.supported: whether this platform has the switch (iOS)
///  - KeyboardExtensions.blocked(): the stored value (false when it cannot be read)
///  - KeyboardExtensions.setBlocked(value): store it; answers the value now stored
///  - thirdPartyKeyboardsBlockedProvider: the value for the settings screen
library;

import 'dart:io' show Platform;

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

class KeyboardExtensions {
  KeyboardExtensions._();

  static const MethodChannel _channel = MethodChannel('snowchat/keyboard_extensions');

  /// Tests set it to run the iOS path anywhere.
  @visibleForTesting
  static bool? supportedOverride;

  static bool get supported => supportedOverride ?? Platform.isIOS;

  static Future<bool> blocked() async {
    if (!supported) return false;
    try {
      return await _channel.invokeMethod<bool>('isBlocked') == true;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  /// Stores [value]; answers what is stored afterwards (the old value when it failed).
  static Future<bool> setBlocked(bool value) async {
    if (!supported) return false;
    try {
      return await _channel.invokeMethod<bool>('setBlocked', <String, Object?>{
            'blocked': value,
          }) ==
          true;
    } on PlatformException {
      return blocked();
    } on MissingPluginException {
      return false;
    }
  }
}

/// The switch's value for the settings screen.
class ThirdPartyKeyboardsBlockedNotifier extends AsyncNotifier<bool> {
  @override
  Future<bool> build() => KeyboardExtensions.blocked();

  Future<void> set(bool value) async {
    state = AsyncData(await KeyboardExtensions.setBlocked(value));
  }
}

final thirdPartyKeyboardsBlockedProvider =
    AsyncNotifierProvider<ThirdPartyKeyboardsBlockedNotifier, bool>(
  ThirdPartyKeyboardsBlockedNotifier.new,
);
