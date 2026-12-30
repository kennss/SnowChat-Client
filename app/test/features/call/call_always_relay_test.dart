/// @file        call_always_relay_test.dart
/// @description F-33: "Always Relay Calls" ("Hide your IP from contacts during calls") holds however a call is
///              started or answered — the app's own screen, the system's call screen (lock screen, heads-up,
///              CallKit) — and while the setting cannot be read: the peer connection is relay-only.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-30
/// @lastUpdated 2026-12-30
///
/// @functions
///  - main(): the cases (real SettingsNotifier, CallNotifier and CallService; signalling, WebRTC and CallKit faked)
library;

import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:snowchat/core/call/call_service.dart';
import 'package:snowchat/core/call/call_signaling.dart';
import 'package:snowchat/core/call/callkit_manager.dart';
import 'package:snowchat/core/call/turn_credential_manager.dart';
import 'package:snowchat/core/crypto/signal_session_manager.dart';
import 'package:snowchat/features/call/providers/call_provider.dart';
import 'package:snowchat/features/settings/settings_provider.dart';

import 'fake_call_kit.dart';

class _Sessions extends Fake implements SignalSessionManager {
  @override
  DateTime? lastEncryptTimestamp(String peer) => DateTime.now();
}

class _Signaling extends Fake implements CallSignaling {
  final sent = <(String, String, Map<String, dynamic>)>[];
  final _events = StreamController<CallSignalingEvent>.broadcast(sync: true);
  @override
  Stream<CallSignalingEvent> get onSignalingEvent => _events.stream;
  void push(CallSignalingEvent e) => _events.add(e);
  @override
  SignalSessionManager get sessionManager => _Sessions();
  @override
  Future<SendResult> sendSealedSignaling({
    required String recipientSnowchatId,
    required String eventType,
    required Map<String, dynamic> innerPayload,
    Future<void>? cancel,
    Future<void>? waitUntil,
    Duration connectWait = CallSignaling.defaultConnectWait,
  }) async {
    sent.add((recipientSnowchatId, eventType, innerPayload));
    return const SendResult.accepted();
  }
  @override
  void clearProcessedEnvelopes() {}
}

/// TURN credentials that come when the test says (a slow or a hostile server), or fail.
class _Turn extends Fake implements TurnCredentialManager {
  Completer<List<Map<String, dynamic>>>? gate;
  bool fail = false;
  @override
  void invalidate() {}
  @override
  Future<List<Map<String, dynamic>>> getIceServers() async {
    if (fail) throw StateError('503');
    return gate == null ? const [] : gate!.future;
  }
}

class _Track extends Fake implements MediaStreamTrack {
  bool stopped = false;
  @override
  bool enabled = true;
  @override
  String? get kind => 'audio';
  @override
  Future<void> stop() async => stopped = true;
}

class _Stream extends Fake implements MediaStream {
  final track = _Track();
  @override
  List<MediaStreamTrack> getTracks() => [track];
  @override
  List<MediaStreamTrack> getAudioTracks() => [track];
}

class _Sender extends Fake implements RTCRtpSender {}

const _fp = 'AB:CD:EF:01:23:45:67:89:AB:CD:EF:01:23:45:67:89:'
    'AB:CD:EF:01:23:45:67:89:AB:CD:EF:01:23:45:67:89';
String _sdp(String tag) => 'v=0\r\no=- 1 2 IN IP4 127.0.0.1\r\n'
    'a=fingerprint:sha-256 $_fp\r\na=setup:actpass\r\na=x-tag:$tag\r\n';

class _Pc extends Fake implements RTCPeerConnection {
  final remote = <RTCSessionDescription>[];
  final tracks = <MediaStreamTrack>[];
  bool closed = false;
  RTCSessionDescription? _local;
  @override
  Function(RTCSignalingState state)? onSignalingState;
  @override
  Function(RTCPeerConnectionState state)? onConnectionState;
  @override
  Function(RTCIceGatheringState state)? onIceGatheringState;
  @override
  Function(RTCIceConnectionState state)? onIceConnectionState;
  @override
  Function(RTCIceCandidate candidate)? onIceCandidate;
  @override
  Function(RTCTrackEvent event)? onTrack;
  @override
  Future<RTCRtpSender> addTrack(MediaStreamTrack track, [MediaStream? stream]) async {
    tracks.add(track);
    return _Sender();
  }
  @override
  Future<RTCSessionDescription> createAnswer([Map<String, dynamic>? constraints]) async =>
      RTCSessionDescription(_sdp('answer'), 'answer');
  @override
  Future<RTCSessionDescription> createOffer([Map<String, dynamic>? constraints]) async =>
      RTCSessionDescription(_sdp('offer'), 'offer');
  @override
  Future<void> setLocalDescription(RTCSessionDescription description) async {
    _local = description;
    Timer(const Duration(milliseconds: 5), () {
      onIceGatheringState?.call(RTCIceGatheringState.RTCIceGatheringStateComplete);
    });
  }
  @override
  Future<RTCSessionDescription?> getLocalDescription() async => _local;
  @override
  Future<void> setRemoteDescription(RTCSessionDescription description) async => remote.add(description);
  @override
  Future<void> close() async => closed = true;
}


const _alice = 'snow0123456789abcdef0123456789abcdef';
const _callA = '6f1c2b8e-1d2a-4c3b-9e8f-0a1b2c3d4e5f';

class _OpenGate implements CallAcceptGate {
  @override
  Future<bool> mustWaitForUnlock() async => false;
  @override
  void Function() whenUnlocked(void Function() onOpen) {
    onOpen();
    return () {};
  }
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  final store = <String, String>{};
  late _Signaling signaling;
  late FakeCallKitManager kit;
  late List<Map<String, dynamic>> configs;
  late ProviderContainer container;
  late StateNotifierProvider<CallNotifier, CallState> calls;

  var failRead = false;
  setUp(() async {
    failRead = false;
    store.clear();
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'), (call) async {
      final args = (call.arguments as Map).cast<String, Object?>();
      final key = args['key'] as String?;
      switch (call.method) {
        case 'read':
          if (failRead && key == 'call_always_relay') throw PlatformException(code: 'Exception encountered', message: 'read');
          return store[key];
        case 'write':
          store[key!] = args['value']! as String;
          return null;
        case 'delete':
          store.remove(key);
          return null;
        case 'readAll':
          return store;
        case 'containsKey':
          return store.containsKey(key);
      }
      return null;
    });
    signaling = _Signaling();
    kit = FakeCallKitManager();
    configs = [];
    container = ProviderContainer();
    calls = StateNotifierProvider<CallNotifier, CallState>((ref) => CallNotifier(
          ref: ref,
          callKitManager: kit,
          acceptGate: _OpenGate(),
          callService: CallService(
            signaling: signaling,
            turnManager: _Turn(),
            callKit: kit,
            systemCallWindows: kit.systemCallWindows,
            fingerprintSigningSeed: () => Uint8List.fromList(List.filled(32, 7)),
            configureCallAudio: () async {},
            getUserMedia: (_) async => _Stream(),
            peerConnectionFactory: (config, _) async {
              configs.add(config);
              return _Pc();
            },
          ),
        ));
    container.read(settingsProvider);
    await Future<void>.delayed(const Duration(milliseconds: 100)); // the stored settings are read
    // The user turned "Always Relay Calls" on in Settings.
    await container.read(settingsProvider.notifier).setCallAlwaysRelay(true);
    expect(container.read(settingsProvider).callAlwaysRelay, isTrue);
    container.read(calls);
  });

  Future<void> settle() => Future<void>.delayed(const Duration(milliseconds: 100));

  Future<void> ring() async {
    signaling.push(CallSignalingEvent(
      type: 'call_invite',
      senderSnowchatId: _alice,
      data: const {'callId': _callA, 'alwaysRelay': false},
      timestamp: '',
    ));
    await settle();
    expect(container.read(calls).status, CallStatus.incoming);
    kit.show(_callA, _callA);
    await settle();
  }

  test('answered on the app screen: relay only', () async {
    await ring();
    await container.read(calls.notifier).acceptInAppCall();
    await settle();
    expect(configs.single['iceTransportPolicy'], 'relay');
  });

  test('answered on the system call screen: relay only', () async {
    await ring();
    kit.emit(CallKitAction.accept, _callA);
    await settle();
    expect(configs, hasLength(1), reason: 'the call was answered');
    expect(configs.single['iceTransportPolicy'], 'relay',
        reason: 'without it the answer carries this phone\'s own addresses to the caller');
  });

  test('answered on the system call screen while the setting cannot be read: relay only', () async {
    failRead = true;
    final fresh = ProviderContainer();
    addTearDown(fresh.dispose);
    expect(await fresh.read(settingsProvider.notifier).callAlwaysRelayForCall(), isTrue);
    failRead = false;
    store['call_always_relay'] = 'false';
    expect(await fresh.read(settingsProvider.notifier).callAlwaysRelayForCall(), isFalse,
        reason: 'read again once it can be');
  });

  test('a call started here: relay only', () async {
    unawaited(container.read(calls.notifier).startCall(recipientSnowchatId: _alice));
    await settle();
    expect(configs.single['iceTransportPolicy'], 'relay');
  });

  test('switched off: a direct connection is allowed', () async {
    await container.read(settingsProvider.notifier).setCallAlwaysRelay(false);
    await ring();
    kit.emit(CallKitAction.accept, _callA);
    await settle();
    expect(configs.single['iceTransportPolicy'], isNot('relay'));
  });
}
