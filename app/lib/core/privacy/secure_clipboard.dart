/// @file        secure_clipboard.dart
/// @description Copies text the user chose to copy, marked for what it is. Flutter's own
///              Clipboard.setData puts plain text with no flags (Android ClipData.newPlainText,
///              iOS UIPasteboard.string), so a recovery phrase or a message showed in the Android
///              13+ clipboard preview, went to the user's other Apple devices through Universal
///              Clipboard and stayed until something else was copied (W-18, 2026-12-08). This goes
///              through the native channel snowchat/secure_clipboard instead:
///                - sensitive: Android ClipDescription.EXTRA_IS_SENSITIVE (the preview hides it);
///                  iOS localOnly (not handed to other devices).
///                - lifetime: iOS expirationDate (the system drops it); Android has no expiry, so
///                  the app clears the clip itself once the time is up — only while it is still
///                  the clip this app made, checked when the app has focus (Android lets only the
///                  focused app read the clipboard). A process that dies first clears nothing.
///              Other platforms (tests, desktop) fall back to Clipboard.setData.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-08
/// @lastUpdated 2026-12-08
///
/// @functions
///  - SecureClipboard.copy(text, sensitive:, lifetime:): copy through the native channel
///
/// Notes:
///  - recoveryPhraseLifetime: how long a copied recovery phrase stays on the clipboard (2 min).
///  - The text never goes into a log, here or natively.
library;

import 'dart:io' show Platform;

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter/services.dart';

class SecureClipboard {
  SecureClipboard._();

  /// How long a copied recovery phrase stays on the clipboard.
  static const Duration recoveryPhraseLifetime = Duration(minutes: 2);

  static const MethodChannel _channel = MethodChannel('snowchat/secure_clipboard');

  /// Whether the native channel is used. Tests set it to force either path.
  @visibleForTesting
  static bool? useNativeOverride;

  static bool get _useNative =>
      useNativeOverride ?? (Platform.isAndroid || Platform.isIOS);

  /// Copies [text]. [sensitive] marks it for the system (see the file header); [lifetime]
  /// takes it off the clipboard after that long. Returns false when the copy failed — the
  /// caller tells the user; it does not fall back to an unmarked copy on a phone.
  static Future<bool> copy(
    String text, {
    required bool sensitive,
    Duration? lifetime,
  }) async {
    if (!_useNative) {
      await Clipboard.setData(ClipboardData(text: text));
      return true;
    }
    try {
      final ok = await _channel.invokeMethod<bool>('copy', <String, Object?>{
        'text': text,
        'sensitive': sensitive,
        'lifetimeMs': lifetime?.inMilliseconds,
      });
      return ok == true;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }
}
