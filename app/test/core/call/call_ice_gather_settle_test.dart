/// @file        call_ice_gather_settle_test.dart
/// @description When CallService sends an SDP (trickle ICE is off, so it waits for the
///              gathering round): at the round's "complete", or — once a relay candidate is in —
///              CallService.iceGatherSettle after the last candidate, or at the latest at
///              CallService.iceGatherTimeout. A round with no relay candidate does not settle.
///              Run on the offerer's ICE-restart offer, the path that arms and awaits one round.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-14
/// @lastUpdated 2026-12-17 (the fake connection takes restartIce(), called before every restart offer). Earlier 2026-12-15 (the signaling fake takes the wait arguments of a send (cancel, waitUntil, connectWait)). Earlier 2026-12-14
///
/// @functions
///  - _Signaling: records the sealed signaling CallService sends
///  - _Turn: TurnCredentialManager stand-in — answers at once
///  - _Pc: fake RTCPeerConnection — plays a scripted list of candidates (and maybe "complete")
///    after each setLocalDescription
///  - main(): the cases
library;

import 'dart:async';
import 'dart:typed_data';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:pinenacl/ed25519.dart' as ed;
import 'package:snowchat/core/call/call_service.dart';
import 'package:snowchat/core/call/call_signaling.dart';
import 'package:snowchat/core/call/turn_credential_manager.dart';

class _Signaling extends Fake implements CallSignaling {
  final sent = <(String, Map<String, dynamic>)>[];
  final _events = StreamController<CallSignalingEvent>.broadcast();

  @override
  Stream<CallSignalingEvent> get onSignalingEvent => _events.stream;

  Iterable<Map<String, dynamic>> ofType(String type) =>
      sent.where((s) => s.$1 == type).map((s) => s.$2);

  @override
  Future<SendResult> sendSealedSignaling({
    required String recipientSnowchatId,
    required String eventType,
    required Map<String, dynamic> innerPayload,
    Future<void>? cancel,
    Future<void>? waitUntil,
    Duration connectWait = CallSignaling.defaultConnectWait,
  }) async {
    sent.add((eventType, innerPayload));
    return const SendResult.accepted();
  }
}

class _Turn extends Fake implements TurnCredentialManager {
  @override
  void invalidate() {}

  @override
  Future<List<Map<String, dynamic>>> getIceServers() => Future.value(const [
        {'urls': 'turn:turn.example:3478', 'username': 'u', 'credential': 'c'}
      ]);
}

const _fp = 'AB:CD:EF:01:23:45:67:89:AB:CD:EF:01:23:45:67:89:'
    'AB:CD:EF:01:23:45:67:89:AB:CD:EF:01:23:45:67:89';

String _sdp(String tag) => 'v=0\r\no=- 1 2 IN IP4 127.0.0.1\r\n'
    'a=fingerprint:sha-256 $_fp\r\na=setup:actpass\r\na=x-tag:$tag\r\n';

/// One scripted step of a gathering round: after [at], a candidate of [type]
/// (host, srflx, relay) — or, with [type] null, the round's "complete".
typedef _Step = ({Duration at, String? type});

class _Pc extends Fake implements RTCPeerConnection {
  _Pc(this.script);

  final List<_Step> script;
  RTCSessionDescription? _local;
  int _candidates = 0;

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

  RTCIceConnectionState _ice = RTCIceConnectionState.RTCIceConnectionStateConnected;
  @override
  RTCIceConnectionState? get iceConnectionState => _ice;

  @override
  RTCIceGatheringState? get iceGatheringState =>
      RTCIceGatheringState.RTCIceGatheringStateComplete;

  void ice(RTCIceConnectionState s) {
    _ice = s;
    onIceConnectionState?.call(s);
  }

  @override
  Future<void> setConfiguration(Map<String, dynamic> configuration) async {}

  @override
  Future<void> restartIce() async {}

  @override
  Future<RTCSessionDescription> createOffer([Map<String, dynamic>? constraints]) async =>
      RTCSessionDescription(_sdp('offer'), 'offer');

  @override
  Future<void> setLocalDescription(RTCSessionDescription description) async {
    _local = description;
    onIceGatheringState?.call(RTCIceGatheringState.RTCIceGatheringStateGathering);
    for (final step in script) {
      Timer(step.at, () {
        final type = step.type;
        if (type == null) {
          onIceGatheringState?.call(RTCIceGatheringState.RTCIceGatheringStateComplete);
          return;
        }
        final n = ++_candidates;
        final line = 'candidate:$n 1 udp 100 192.0.2.$n 5000 typ $type';
        _local = RTCSessionDescription(
            '${_local!.sdp ?? ''}a=$line\r\n', description.type);
        onIceCandidate?.call(RTCIceCandidate(line, '0', 0));
      });
    }
  }

  @override
  Future<RTCSessionDescription?> getLocalDescription() async => _local;

  @override
  Future<void> close() async {}
}

const _peer = 'snow0123456789abcdef0123456789abcdef';
const _callId = '6f1c2b8e-1d2a-4c3b-9e8f-0a1b2c3d4e5f';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final mySeed = Uint8List.fromList(List.filled(32, 7));
  final peerKey = Uint8List.fromList(
      ed.SigningKey(seed: Uint8List.fromList(List.filled(32, 5))).verifyKey.asTypedList);

  /// Starts an offerer's call on [script], breaks the connection so it sends an
  /// ICE-restart offer, and returns the signaling plus the connection.
  (_Signaling, _Pc) restartOn(FakeAsync async, List<_Step> script) {
    final signaling = _Signaling();
    late _Pc pc;
    final s = CallService(
      signaling: signaling,
      turnManager: _Turn(),
      fingerprintSigningSeed: () => mySeed,
      peerFingerprintKey: (_) async => peerKey,
      peerConnectionFactory: (config, _) async => pc = _Pc(script),
    );
    unawaited(s.attachCallForTest(
        callId: _callId, remoteSnowchatId: _peer, offerer: true, relay: false));
    async.flushMicrotasks();
    pc.ice(RTCIceConnectionState.RTCIceConnectionStateFailed);
    async.flushMicrotasks();
    return (signaling, pc);
  }

  Duration ms(int v) => Duration(milliseconds: v);

  test('a relay candidate in and no new one for iceGatherSettle: sent without "complete"', () {
    fakeAsync((async) {
      final (signaling, _) = restartOn(async, [
        (at: ms(50), type: 'host'),
        (at: ms(150), type: 'relay'),
        (at: ms(300), type: 'relay'),
      ]);
      async.elapse(ms(300) + CallService.iceGatherSettle - ms(10));
      expect(signaling.ofType('rtc_offer'), isEmpty,
          reason: 'the settle time restarts on every candidate');
      async.elapse(ms(20));
      final offer = signaling.ofType('rtc_offer').single;
      expect(offer['sdp'], contains('typ relay'));
      expect(RegExp('a=candidate:').allMatches(offer['sdp'] as String), hasLength(3),
          reason: 'every candidate gathered so far is in the SDP');
    });
  });

  test('no relay candidate: no settling — sent at iceGatherTimeout', () {
    fakeAsync((async) {
      final (signaling, _) = restartOn(async, [
        (at: ms(50), type: 'host'),
        (at: ms(100), type: 'srflx'),
      ]);
      async.elapse(CallService.iceGatherTimeout - ms(10));
      expect(signaling.ofType('rtc_offer'), isEmpty);
      async.elapse(ms(20));
      expect(signaling.ofType('rtc_offer'), hasLength(1));
    });
  });

  test('"complete" before the settle time: sent at once', () {
    fakeAsync((async) {
      final (signaling, _) = restartOn(async, [
        (at: ms(50), type: 'relay'),
        (at: ms(120), type: null),
      ]);
      async.elapse(ms(130));
      expect(signaling.ofType('rtc_offer'), hasLength(1));
    });
  });

  test('candidates keep coming: never later than iceGatherTimeout', () {
    fakeAsync((async) {
      final steps = <_Step>[(at: ms(50), type: 'relay')];
      for (var t = 400; t < 8000; t += 400) {
        steps.add((at: ms(t), type: 'host'));
      }
      final (signaling, _) = restartOn(async, steps);
      async.elapse(CallService.iceGatherTimeout + ms(10));
      expect(signaling.ofType('rtc_offer'), hasLength(1));
    });
  });
}
