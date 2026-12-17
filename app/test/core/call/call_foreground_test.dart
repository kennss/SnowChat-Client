/// @file        call_foreground_test.dart
/// @description The call's foreground service (Android, phoneCall + microphone — core/call/call_foreground.dart):
///              CallService asks for it once the call has opened the microphone and lets it go when the call is
///              cleaned up — for an outgoing call and for an accepted one; a call that never opened the microphone
///              asks for nothing. Design Documentation/TO-DO/2026-12-17-android-call-mic-background-design.md.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-17
/// @lastUpdated 2026-12-17
///
/// @functions
///  - main(): the cases.
library;

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:snowchat/core/call/call_service.dart';
import 'package:snowchat/core/crypto/signal_session_manager.dart';
import 'package:snowchat/core/call/call_signaling.dart';
import 'package:snowchat/core/call/turn_credential_manager.dart';

/// A session used a moment ago: no pre-warm before the call.
class _Sessions extends Fake implements SignalSessionManager {
  @override
  DateTime? lastEncryptTimestamp(String snowId) => DateTime.now();
}

class _Signaling extends Fake implements CallSignaling {
  final _events = StreamController<CallSignalingEvent>.broadcast();

  @override
  SignalSessionManager get sessionManager => _Sessions();

  @override
  void clearProcessedEnvelopes() {}

  @override
  Stream<CallSignalingEvent> get onSignalingEvent => _events.stream;

  @override
  Future<SendResult> sendSealedSignaling({
    required String recipientSnowchatId,
    required String eventType,
    required Map<String, dynamic> innerPayload,
    Future<void>? cancel,
    Future<void>? waitUntil,
    Duration connectWait = CallSignaling.defaultConnectWait,
  }) async =>
      const SendResult.accepted();
}

/// No relay credentials: the setup stops right after the microphone, and the
/// call is cleaned up.
class _Turn extends Fake implements TurnCredentialManager {
  @override
  Future<List<Map<String, dynamic>>> getIceServers({bool forceRefresh = false}) async =>
      throw StateError('no credentials');
}

class _Stream extends Fake implements MediaStream {
  @override
  List<MediaStreamTrack> getTracks() => const [];
}

const _peer = 'snow0123456789abcdef0123456789abcdef';
const _callId = '0f1e2d3c-4b5a-4968-8776-655443322110';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    // audio_session and the microphone check answer nothing / granted.
    for (final name in const [
      'com.ryanheise.audio_session',
      'com.ryanheise.av_audio_session',
      'com.ryanheise.android_audio_manager',
    ]) {
      binding.defaultBinaryMessenger.setMockMethodCallHandler(MethodChannel(name), (call) async => null);
    }
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('com.llfbandit.record/messages'),
      (call) async => call.method == 'hasPermission' ? true : null,
    );
  });

  CallService make(List<String> log, {bool micFails = false}) => CallService(
        signaling: _Signaling(),
        turnManager: _Turn(),
        getUserMedia: (_) async {
          log.add('mic');
          if (micFails) throw StateError('no microphone');
          return _Stream();
        },
        startCallForeground: () async {
          log.add('start');
          return true;
        },
        stopCallForeground: () async => log.add('stop'),
      );

  test('an outgoing call asks for the service once it holds the microphone, and lets it go at the end', () async {
    final log = <String>[];
    final service = make(log);
    await service.startCall(recipientSnowchatId: _peer, alwaysRelay: false);
    await Future<void>.delayed(Duration.zero);
    expect(log, ['mic', 'start', 'stop']);
    expect(service.status, CallServiceStatus.idle);
  });

  test('an accepted call asks for the service once it holds the microphone, and lets it go at the end', () async {
    final log = <String>[];
    final service = make(log);
    service.handleIncomingInvite(callId: _callId, callerSnowchatId: _peer, remoteWantsRelay: false);
    // No relay credentials: the accept fails after the microphone, and its
    // caller (CallNotifier) ends the call.
    await expectLater(service.acceptCall(localAlwaysRelay: false), throwsStateError);
    expect(log, ['mic', 'start']);
    await service.endCall();
    await Future<void>.delayed(Duration.zero);
    expect(log, ['mic', 'start', 'stop']);
    expect(service.status, CallServiceStatus.idle);
  });

  test('a call that could not open the microphone asks for nothing', () async {
    final log = <String>[];
    final service = make(log, micFails: true);
    await service.startCall(recipientSnowchatId: _peer, alwaysRelay: false);
    await Future<void>.delayed(Duration.zero);
    expect(log, ['mic']);
    expect(service.status, CallServiceStatus.idle);
  });

  test('a call that only rang and was declined asks for nothing', () async {
    final log = <String>[];
    final service = make(log);
    service.handleIncomingInvite(callId: _callId, callerSnowchatId: _peer, remoteWantsRelay: false);
    await service.declineCall();
    await Future<void>.delayed(Duration.zero);
    expect(log, isEmpty);
  });
}
