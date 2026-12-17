/// @file        call_cue.dart
/// @description The reconnect cue: a short double beep while a call is reconnecting (design
///              Documentation/TO-DO/2026-12-17-call-reconnect-design.md §6.5, owner decision O-2). Played by
///              native code that leaves the call's audio session alone — audioplayers would not: on iOS it
///              sets its own category and deactivates the shared session when it stops, on Android it changes
///              the audio mode and the speakerphone (WrappedPlayer), either of which can break the call's audio.
///                - iOS: snowchat/voip_native playReconnectCue — VoipNativeBridge.swift, AVAudioPlayer on a tone
///                  made in memory, the session's category and activation untouched (CallKit's)
///                - Android: snowchat/call_cue playReconnectCue — MainActivity.kt, ToneGenerator on the voice
///                  call stream, no audio focus, mode or speakerphone change
///              CallService decides when (CallService.reconnectCueDelay / reconnectCueInterval).
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-17
/// @lastUpdated 2026-12-17
///
/// @functions
///  - playCallReconnectCue(): play the cue once (no-op on other platforms)
library;

import 'dart:io' show Platform;

import 'package:flutter/services.dart';

const MethodChannel _iosChannel = MethodChannel('snowchat/voip_native');
const MethodChannel _androidChannel = MethodChannel('snowchat/call_cue');

/// Play the reconnect cue once. Throws what the platform channel throws;
/// CallService logs it and goes on (the cue is never needed for the call).
Future<void> playCallReconnectCue() async {
  if (Platform.isIOS) {
    await _iosChannel.invokeMethod<void>('playReconnectCue');
  } else if (Platform.isAndroid) {
    await _androidChannel.invokeMethod<void>('playReconnectCue');
  }
}
