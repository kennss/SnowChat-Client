/// @file        keyguard_overlay.dart
/// @description Dart side of the Android "call over the keyguard" state
///              (SC-37, decisions D7 / D15). MainActivity holds two values —
///              "a call may show over the keyguard" (the call plugin's grant —
///              flutter_native_callkit, design 2026-12-18 §7.3: it follows the
///              call natively) and KeyguardManager.isKeyguardLocked — and sends
///              keyguardOverlay = both true on the snowchat/keyguard channel.
///              Dart asks the current value once at startup (a value sent
///              before the isolate ran is dropped by the engine) and receives
///              every change after that. iOS has no such state (CallKit
///              hosts the call): the value is always false there.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-01
/// @lastUpdated 2026-12-19 (setCallOverKeyguard is gone — the call plugin grants the call window over the
///              keyguard itself; moveTaskToBack added for the cold decline, design
///              Documentation/TO-DO/2026-12-18-native-callkit-design.md §7.4)
///
/// @functions
///  - KeyguardOverlayChannel.attach(onChange): receive keyguardOverlay changes, then ask the current value
///  - KeyguardOverlayChannel.detach(onChange): stop receiving (only the handler that is attached)
///  - KeyguardOverlayChannel.isKeyguardLocked(): the plain keyguard state (post-call finish, cold decline)
///  - KeyguardOverlayChannel.moveTaskToBack(): send the app behind what the user was doing (cold decline, §7.4)
///
/// Notes:
///  - Native → Dart: method "keyguardOverlay" with a bool argument.
///  - Dart → native: "getKeyguardOverlay" (query), "isLocked" (query),
///    "moveTaskToBack" (no arguments → bool: moved).
///  - A failed query reads as "not over the keyguard": the app lock already
///    covers a cold start, and a later change arrives as an event.
library;

import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

abstract final class KeyguardOverlayChannel {
  static const MethodChannel _channel = MethodChannel('snowchat/keyguard');

  static void Function(bool)? _onChange;

  /// Receive the keyguardOverlay value from now on, and once with the
  /// current value. The last caller wins (a new ProviderScope after an
  /// in-app restart attaches its own controller).
  static Future<void> attach(void Function(bool overKeyguard) onChange) async {
    if (!Platform.isAndroid) return;
    _onChange = onChange;
    _channel.setMethodCallHandler(_handle);
    bool value;
    try {
      value = await _channel.invokeMethod<bool>('getKeyguardOverlay') ?? false;
    } on PlatformException catch (e) {
      debugPrint('[Keyguard] getKeyguardOverlay failed: ${e.code}');
      value = false;
    } on MissingPluginException {
      value = false;
    }
    if (identical(_onChange, onChange)) onChange(value);
  }

  /// Stop receiving, when [onChange] is still the attached handler.
  static void detach(void Function(bool overKeyguard) onChange) {
    if (!identical(_onChange, onChange)) return;
    _onChange = null;
    if (Platform.isAndroid) _channel.setMethodCallHandler(null);
  }

  static Future<dynamic> _handle(MethodCall call) async {
    if (call.method != 'keyguardOverlay') {
      throw MissingPluginException(call.method);
    }
    // Synchronous on purpose: the app lock comes down before the first
    // frame after the native change (MainActivity sends it before resume).
    _onChange?.call(call.arguments == true);
    return null;
  }

  /// Whether the device keyguard is locked now (Android; false elsewhere or
  /// when it cannot be read).
  static Future<bool> isKeyguardLocked() async {
    if (!Platform.isAndroid) return false;
    try {
      return await _channel.invokeMethod<bool>('isLocked') ?? false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  /// Design 2026-12-18 §7.4 (Android): a decline made on the plugin's
  /// incoming screen while no engine ran started the app to send its
  /// call_end; once sent, the app goes back behind what the user was doing.
  /// True when MainActivity moved its task back (false elsewhere, or when it
  /// could not).
  static Future<bool> moveTaskToBack() async {
    if (!Platform.isAndroid) return false;
    try {
      return await _channel.invokeMethod<bool>('moveTaskToBack') ?? false;
    } on PlatformException catch (e) {
      debugPrint('[Keyguard] moveTaskToBack failed: ${e.code}');
      return false;
    } on MissingPluginException {
      return false;
    }
  }
}
