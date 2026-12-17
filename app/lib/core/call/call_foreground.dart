/// @file        call_foreground.dart
/// @description The call's foreground service on Android (OngoingCallService.kt, types phoneCall +
///              microphone) — Android lets a backgrounded app keep the microphone only through a
///              foreground service of type microphone. Without one, audioserver silenced the call's capture
///              about 5 s after the user left the app and the peer heard nothing while the call stayed up
///              (Galaxy 2026-12-17: "App op 27 missing, silencing record"). Design
///              Documentation/TO-DO/2026-12-17-android-call-mic-background-design.md.
///              CallService starts it once the call has opened the microphone and stops it when the call is
///              cleaned up; MainActivity (snowchat/call_service) holds the rest — a start while the app is
///              not visible waits for the app to be visible. No-op on other platforms.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-17
/// @lastUpdated 2026-12-17
///
/// @functions
///  - startCallForeground(): ask for the service (true: it runs; false: it waits for the app to be visible)
///  - stopCallForeground(): the call is over — stop the service (idempotent)
library;

import 'dart:io' show Platform;

import 'package:flutter/services.dart';

const MethodChannel _channel = MethodChannel('snowchat/call_service');

/// Ask for the call's foreground service. True when it runs, false when it
/// waits for the app to be visible. Throws what the platform channel throws;
/// CallService logs it and goes on.
Future<bool> startCallForeground() async {
  if (!Platform.isAndroid) return true;
  return await _channel.invokeMethod<bool>('start') ?? false;
}

/// The call is over: stop the service. Throws what the platform channel throws.
Future<void> stopCallForeground() async {
  if (!Platform.isAndroid) return;
  await _channel.invokeMethod<void>('stop');
}
