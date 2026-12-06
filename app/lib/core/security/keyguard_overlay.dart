/// @file        keyguard_overlay.dart
/// @description Dart side of the Android "call over the keyguard" state
///              (SC-37, decisions D7 / D15). MainActivity holds two values —
///              "a call may show over the keyguard" (set from a proven user
///              accept or from Dart when a call starts, cleared when the call
///              ends) and KeyguardManager.isKeyguardLocked — and sends
///              keyguardOverlay = both true on the snowchat/keyguard channel.
///              Dart asks the current value once at startup (a value sent
///              before the isolate ran is dropped by the engine) and receives
///              every change after that. iOS has no such state (CallKit
///              hosts the call): the value is always false there.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-01
/// @lastUpdated 2026-12-01
///
/// @functions
///  - KeyguardOverlayChannel.attach(onChange): receive keyguardOverlay changes, then ask the current value
///  - KeyguardOverlayChannel.detach(onChange): stop receiving (only the handler that is attached)
///  - KeyguardOverlayChannel.setCallOverKeyguard(allowed): a call started (true) / ended or an accept
///    came to nothing (false) — D15
///  - KeyguardOverlayChannel.isKeyguardLocked(): the plain keyguard state (post-call finish)
///
/// Notes:
///  - Native → Dart: method "keyguardOverlay" with a bool argument.
///  - Dart → native: "getKeyguardOverlay" (query), "setCallOverKeyguard"
///    ({allowed: bool}), "isLocked" (query).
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

  /// D15: a call is under way ([allowed] true — outgoing, connecting,
  /// active) or over / never started (false). Native code keeps the call
  /// window over the keyguard only while this, or a proven user accept,
  /// says so.
  static Future<void> setCallOverKeyguard(bool allowed) async {
    if (!Platform.isAndroid) return;
    try {
      await _channel.invokeMethod<void>(
          'setCallOverKeyguard', {'allowed': allowed});
    } on PlatformException catch (e) {
      debugPrint('[Keyguard] setCallOverKeyguard failed: ${e.code}');
    } on MissingPluginException {
      // No Activity (a background isolate): nothing to show over anyway.
    }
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
}
