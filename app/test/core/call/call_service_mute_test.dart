/// @file        call_service_mute_test.dart
/// @description CallService.setMuted (design Documentation/TO-DO/2026-12-18-ios-callkit-mute-sync-design.md §4.4):
///              a mute set before the call has its microphone — an iOS CallKit mute right after the answer — holds
///              for the microphone when it opens; with the microphone open it goes on the track at once; the next
///              call starts unmuted, also after a mute set once the call before had ended (audit F5-01).
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-18
/// @lastUpdated 2026-12-30 (a failed accept ends the call now: the accept waits for its relay credentials instead). Earlier 2026-12-19 (the next call has its own id — a call id ended here does not ring again, P4 review round 2)
///
/// @functions
///  - _Track / _Stream: a microphone track and its stream
///  - main(): the cases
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
  Future<List<Map<String, dynamic>>> getIceServers({bool forceRefresh = false}) =>
      Completer<List<Map<String, dynamic>>>().future; // never come
}

class _Track extends Fake implements MediaStreamTrack {
  @override
  bool enabled = true;

  @override
  Future<void> stop() async {}
}

class _Stream extends Fake implements MediaStream {
  _Stream(this.track);
  final _Track track;

  @override
  List<MediaStreamTrack> getTracks() => [track];

  @override
  List<MediaStreamTrack> getAudioTracks() => [track];
}

const _peer = 'snow0123456789abcdef0123456789abcdef';
const _callId = '0f1e2d3c-4b5a-4968-8776-655443322110';
/// The next call: a new call has a new id (a call id ended here does not ring
/// again — P4 review round 2, R2-4).
const _nextCallId = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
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

  CallService make(List<_Track> opened) => CallService(
        signaling: _Signaling(),
        turnManager: _Turn(),
        getUserMedia: (_) async {
          final track = _Track();
          opened.add(track);
          return _Stream(track);
        },
      );

  test('a mute set before the microphone opens holds for it', () async {
    final opened = <_Track>[];
    final service = make(opened);
    service.handleIncomingInvite(callId: _callId, callerSnowchatId: _peer, remoteWantsRelay: false);
    service.setMuted(true);
    expect(service.isMuted, isTrue);
    // The relay credentials do not come: the accept waits after the microphone.
    unawaited(service.acceptCall(localAlwaysRelay: false));
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(opened, hasLength(1));
    expect(opened.single.enabled, isFalse);

    service.setMuted(false);
    expect(opened.single.enabled, isTrue);
    service.setMuted(true);
    expect(opened.single.enabled, isFalse);
    await service.endCall();
  });

  test('an unmuted call opens its microphone live, and the next call starts unmuted', () async {
    final opened = <_Track>[];
    final service = make(opened);
    service.handleIncomingInvite(callId: _callId, callerSnowchatId: _peer, remoteWantsRelay: false);
    service.setMuted(true);
    await service.endCall();
    await Future<void>.delayed(Duration.zero);
    expect(service.isMuted, isFalse);

    service.handleIncomingInvite(callId: _nextCallId, callerSnowchatId: _peer, remoteWantsRelay: false);
    unawaited(service.acceptCall(localAlwaysRelay: false));
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(opened.single.enabled, isTrue);
    await service.endCall();
  });

  test('F5-01: a mute set after the call ended does not reach the next call', () async {
    final opened = <_Track>[];
    final service = make(opened);
    service.handleIncomingInvite(callId: _callId, callerSnowchatId: _peer, remoteWantsRelay: false);
    await service.endCall();
    await Future<void>.delayed(Duration.zero);
    // The call screen stays on `ended` for a moment; a Mute tapped there.
    service.setMuted(true);
    expect(service.isMuted, isTrue);

    service.handleIncomingInvite(callId: _nextCallId, callerSnowchatId: _peer, remoteWantsRelay: false);
    expect(service.isMuted, isFalse);
    unawaited(service.acceptCall(localAlwaysRelay: false));
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(opened.single.enabled, isTrue);
    await service.endCall();
  });
}
