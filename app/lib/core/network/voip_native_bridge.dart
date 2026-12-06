/// @file        voip_native_bridge.dart
/// @description MethodChannel `snowchat/voip_native` — Dart-side counterpart
///              to VoipNativeBridge.swift (iOS only).
///
///                Native → Dart (incoming MethodCall):
///                  - audioSessionActivated: { sampleRate:Double }
///                    AppDelegate.providerDidActivateAudioSession backup path —
///                    fires alongside the plugin's ACTION_CALL_TOGGLE_AUDIO_SESSION
///                    EventChannel broadcast. CallService awaits whichever
///                    arrives first.
///                  - audioSessionDeactivated: {}
///                    Telemetry only — cleanup is end-call-driven, not session-driven.
///                  - systemReset: {}
///                    CallKit provider:didReset → trigger CallService cleanup.
///
///                Dart → Native (CallKitManager): replayLastAcceptIfRecent,
///                replayLastActivationIfRecent, pushCallIds (the PushKit
///                nonce → call id map, SC-36).
///
///              iOS-only. On Android the channel is unused (accept is
///              in-process, audio session is managed by ConnectionService).
///
///              v2.5 (2026-05-03): channel is single-owner. Earlier
///              CallService.dart registered its OWN setMethodCallHandler on
///              the same channel for audio session events; whichever provider
///              initialized last won, silently dropping the other side's
///              method calls. Bridge owns the channel exclusively and exposes
///              audio session / system reset events as broadcast streams.
///              CallService subscribes via `wireNativeBridge` from the
///              callServiceProvider in providers.dart.
///
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-04-30
/// @lastUpdated 2026-12-01 (SC-48: the native accept fetch is gone — no voipAcceptedEnvelopes
///              stream, no setBaseUrl / drainPending / ack; the bridge carries the audio session
///              and system reset events only). Earlier 2026-05-03 (v2.5: channel single-owner
///              refactor — added audioSessionActivated/Deactivated/systemReset streams. Replaces
///              the conflicting setMethodCallHandler in CallService.)
///
/// @functions
///  - VoipNativeBridge: bridge class
///  - VoipNativeBridge.start(): attach handler (idempotent)
///  - VoipNativeBridge.audioSessionActivated: stream of CallKit didActivate
///  - VoipNativeBridge.audioSessionDeactivated: stream of CallKit didDeactivate
///  - VoipNativeBridge.systemReset: stream of CallKit provider:didReset

library;

import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

class VoipNativeBridge {
  static const _channelName = 'snowchat/voip_native';

  final MethodChannel _channel = const MethodChannel(_channelName);
  bool _started = false;

  final _audioSessionActivatedController = StreamController<void>.broadcast();
  final _audioSessionDeactivatedController = StreamController<void>.broadcast();
  final _systemResetController = StreamController<void>.broadcast();

  Stream<void> get audioSessionActivated =>
      _audioSessionActivatedController.stream;
  Stream<void> get audioSessionDeactivated =>
      _audioSessionDeactivatedController.stream;
  Stream<void> get systemReset => _systemResetController.stream;

  /// Idempotent — calling twice is a no-op (matches Provider lifetime).
  void start() {
    if (!Platform.isIOS) return;
    if (_started) return;
    _started = true;
    _channel.setMethodCallHandler(_onMethodCall);
    debugPrint('[VoipNativeBridge] handler attached');
  }

  Future<dynamic> _onMethodCall(MethodCall call) async {
    switch (call.method) {
      case 'audioSessionActivated':
        if (!_audioSessionActivatedController.isClosed) {
          _audioSessionActivatedController.add(null);
        }
        return null;
      case 'audioSessionDeactivated':
        if (!_audioSessionDeactivatedController.isClosed) {
          _audioSessionDeactivatedController.add(null);
        }
        return null;
      case 'systemReset':
        if (!_systemResetController.isClosed) {
          _systemResetController.add(null);
        }
        return null;
      default:
        return null;
    }
  }

  void dispose() {
    _audioSessionActivatedController.close();
    _audioSessionDeactivatedController.close();
    _systemResetController.close();
  }
}
