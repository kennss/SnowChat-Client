/// @file        call_ice_restart_test.dart
/// @description ICE recovery of CallService on a fake peer connection: only the offerer sends
///              ICE-restart offers (the answerer waits for them); every restart SDP — the
///              offerer's offer and the answerer's answer — is made with freshly issued TURN
///              credentials put into the live connection (same relay policy) and is sent once its
///              candidates are gathered, signed (fpSig); a failed or slow TURN fetch does not stop
///              the restart; running out of attempts (offerer) or of the deadline (answerer) ends
///              the call with call_end reason failed to the peer. And TurnCredentialManager:
///              invalidate() forces a new fetch, the previous list stays the fallback.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-11-30
/// @lastUpdated 2026-12-15 (the signaling fake takes the wait arguments of a send (cancel, waitUntil, connectWait)). Earlier 2026-11-30
///
/// @functions
///  - _Signaling: records the sealed signaling CallService sends; pushes events in
///  - _Turn: TurnCredentialManager stand-in — counts invalidate / fetches, can fail or hang
///  - _Pc: fake RTCPeerConnection — records configurations and descriptions, gathers in 100 ms
///  - main(): the cases
library;

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:pinenacl/ed25519.dart' as ed;
import 'package:snowchat/core/call/call_service.dart';
import 'package:snowchat/core/call/call_signaling.dart';
import 'package:snowchat/core/call/call_verification.dart';
import 'package:snowchat/core/call/turn_credential_manager.dart';
import 'package:snowchat/core/network/api_client.dart';

class _Signaling extends Fake implements CallSignaling {
  final sent = <(String, String, Map<String, dynamic>)>[];
  final _events = StreamController<CallSignalingEvent>.broadcast();

  @override
  Stream<CallSignalingEvent> get onSignalingEvent => _events.stream;

  void push(CallSignalingEvent e) => _events.add(e);

  Iterable<Map<String, dynamic>> ofType(String type) =>
      sent.where((s) => s.$2 == type).map((s) => s.$3);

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
}

class _Turn extends Fake implements TurnCredentialManager {
  _Turn(this.servers);
  List<Map<String, dynamic>> servers;
  int invalidated = 0;
  int fetched = 0;
  bool fail = false;
  bool hang = false;

  @override
  void invalidate() => invalidated++;

  @override
  Future<List<Map<String, dynamic>>> getIceServers() {
    fetched++;
    if (hang) return Completer<List<Map<String, dynamic>>>().future;
    if (fail) return Future.error(StateError('turn down'));
    return Future.value(servers);
  }
}

const _fp = 'AB:CD:EF:01:23:45:67:89:AB:CD:EF:01:23:45:67:89:'
    'AB:CD:EF:01:23:45:67:89:AB:CD:EF:01:23:45:67:89';

String _sdp(String tag) => 'v=0\r\no=- 1 2 IN IP4 127.0.0.1\r\n'
    'a=fingerprint:sha-256 $_fp\r\na=setup:actpass\r\na=x-tag:$tag\r\n';

class _Pc extends Fake implements RTCPeerConnection {
  _Pc(Map<String, dynamic> config) {
    configs.add(config);
  }

  final configs = <Map<String, dynamic>>[];
  final offerConstraints = <Map<String, dynamic>>[];
  final remote = <RTCSessionDescription>[];
  RTCSessionDescription? _local;
  int _round = 0;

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

  // The cached state still says Complete from the round before (as
  // flutter_webrtc's does until the native "gathering" event arrives).
  @override
  RTCIceGatheringState? get iceGatheringState =>
      RTCIceGatheringState.RTCIceGatheringStateComplete;

  void ice(RTCIceConnectionState s) {
    _ice = s;
    onIceConnectionState?.call(s);
  }

  @override
  Future<void> setConfiguration(Map<String, dynamic> configuration) async =>
      configs.add(configuration);

  @override
  Future<RTCSessionDescription> createOffer([Map<String, dynamic>? constraints]) async {
    offerConstraints.add(constraints ?? const {});
    return RTCSessionDescription(_sdp('offer'), 'offer');
  }

  @override
  Future<RTCSessionDescription> createAnswer([Map<String, dynamic>? constraints]) async =>
      RTCSessionDescription(_sdp('answer'), 'answer');

  @override
  Future<void> setLocalDescription(RTCSessionDescription description) async {
    _local = description;
    final round = ++_round;
    // Candidates arrive 100 ms later, then gathering completes.
    Timer(const Duration(milliseconds: 100), () {
      _local = RTCSessionDescription(
          '${description.sdp ?? ''}a=candidate:gathered-$round\r\n', description.type);
      onIceGatheringState?.call(RTCIceGatheringState.RTCIceGatheringStateComplete);
    });
  }

  @override
  Future<RTCSessionDescription?> getLocalDescription() async => _local;

  @override
  Future<void> setRemoteDescription(RTCSessionDescription description) async =>
      remote.add(description);

  @override
  Future<void> close() async {}
}

const _peer = 'snow0123456789abcdef0123456789abcdef';
const _callId = '6f1c2b8e-1d2a-4c3b-9e8f-0a1b2c3d4e5f';
const _old = [
  {'urls': 'turn:old.example:3478', 'username': 'u1', 'credential': 'c1'}
];
const _fresh = [
  {'urls': 'turn:new.example:3478', 'username': 'u2', 'credential': 'c2'}
];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final mySeed = Uint8List.fromList(List.filled(32, 7));
  final peerSeed = Uint8List.fromList(List.filled(32, 5));
  final peerKey =
      Uint8List.fromList(ed.SigningKey(seed: peerSeed).verifyKey.asTypedList);

  late _Signaling signaling;
  late _Turn turn;
  late List<CallServiceEvent> events;
  _Pc? pc;

  CallService service() {
    signaling = _Signaling();
    turn = _Turn(List.of(_old));
    events = [];
    pc = null;
    final s = CallService(
      signaling: signaling,
      turnManager: turn,
      fingerprintSigningSeed: () => mySeed,
      peerFingerprintKey: (_) async => peerKey,
      peerConnectionFactory: (config, _) async => pc = _Pc(config),
    );
    s.events.listen(events.add);
    return s;
  }

  void attach(FakeAsync async, CallService s, {required bool offerer, bool relay = false}) {
    unawaited(s.attachCallForTest(
        callId: _callId, remoteSnowchatId: _peer, offerer: offerer, relay: relay));
    async.flushMicrotasks();
    turn.servers = List.of(_fresh);
  }

  CallSignalingEvent restartOffer() {
    final sdp = _sdp('peer-restart');
    return CallSignalingEvent(
      type: 'rtc_offer',
      senderSnowchatId: _peer,
      data: {
        'callId': _callId,
        'sdp': sdp,
        'restart': true,
        ...CallVerification.signatureField(
            callId: _callId, sdp: sdp, signingKeySeed: peerSeed),
      },
      timestamp: DateTime.now().toIso8601String(),
    );
  }

  group('offerer', () {
    test('a broken connection restarts with fresh TURN credentials and a gathered, signed offer', () {
      fakeAsync((async) {
        final s = service();
        attach(async, s, offerer: true, relay: true);
        pc!.ice(RTCIceConnectionState.RTCIceConnectionStateFailed);
        async.elapse(const Duration(seconds: 1));

        expect(turn.invalidated, 1);
        expect(pc!.configs, hasLength(2), reason: 'setConfiguration once');
        expect(pc!.configs.last['iceServers'], _fresh);
        expect(pc!.configs.last['iceTransportPolicy'], 'relay', reason: 'relay kept');
        expect(pc!.configs.last['bundlePolicy'], pc!.configs.first['bundlePolicy']);
        expect(pc!.offerConstraints.single['iceRestart'], isTrue);

        final offer = signaling.ofType('rtc_offer').single;
        expect(offer['restart'], isTrue);
        expect(offer['callId'], _callId);
        expect(offer['sdp'], contains('a=candidate:gathered-1'),
            reason: 'sent after gathering, with its candidates');
        expect(offer['fpSig'], isA<String>());
      });
    });

    test('one recovery at a time; the next attempt only after its wait; reconnecting stops it', () {
      fakeAsync((async) {
        final s = service();
        attach(async, s, offerer: true);
        pc!.ice(RTCIceConnectionState.RTCIceConnectionStateFailed);
        async.elapse(const Duration(seconds: 1));
        // The restart passes through Disconnected / Failed again.
        pc!.ice(RTCIceConnectionState.RTCIceConnectionStateFailed);
        async.elapse(const Duration(seconds: 1));
        expect(signaling.ofType('rtc_offer'), hasLength(1));

        async.elapse(CallService.iceRestartWaits.first);
        expect(signaling.ofType('rtc_offer'), hasLength(2));

        pc!.ice(RTCIceConnectionState.RTCIceConnectionStateConnected);
        async.elapse(const Duration(minutes: 2));
        expect(signaling.ofType('rtc_offer'), hasLength(2));
        expect(signaling.ofType('call_end'), isEmpty);
        expect(events.last.status, CallServiceStatus.active);
      });
    });

    test('out of attempts: call_end failed to the peer, the call ends', () {
      fakeAsync((async) {
        final s = service();
        attach(async, s, offerer: true);
        pc!.ice(RTCIceConnectionState.RTCIceConnectionStateFailed);
        async.elapse(const Duration(minutes: 2));
        expect(signaling.ofType('rtc_offer'), hasLength(CallService.iceRestartWaits.length));
        expect(signaling.ofType('call_end').single, {'callId': _callId, 'reason': 'failed'});
        expect(events.last.status, CallServiceStatus.ended);
        expect(events.last.endedReason, 'failed');
      });
    });

    test('TURN fetch fails: the restart goes on with the current servers', () {
      fakeAsync((async) {
        final s = service();
        attach(async, s, offerer: true);
        turn.fail = true;
        pc!.ice(RTCIceConnectionState.RTCIceConnectionStateFailed);
        async.elapse(const Duration(seconds: 1));
        expect(pc!.configs, hasLength(1), reason: 'no setConfiguration');
        expect(signaling.ofType('rtc_offer'), hasLength(1));
      });
    });

    test('TURN fetch hangs: the restart goes on after turnRefreshTimeout', () {
      fakeAsync((async) {
        final s = service();
        attach(async, s, offerer: true);
        turn.hang = true;
        pc!.ice(RTCIceConnectionState.RTCIceConnectionStateFailed);
        async.elapse(CallService.turnRefreshTimeout - const Duration(milliseconds: 500));
        expect(signaling.ofType('rtc_offer'), isEmpty);
        async.elapse(const Duration(seconds: 1));
        expect(signaling.ofType('rtc_offer'), hasLength(1));
      });
    });
  });

  group('answerer', () {
    test('a broken connection sends no offer; the offerer\'s restart is answered with fresh TURN credentials, gathered', () {
      fakeAsync((async) {
        final s = service();
        attach(async, s, offerer: false);
        pc!.ice(RTCIceConnectionState.RTCIceConnectionStateFailed);
        async.elapse(const Duration(seconds: 30));
        expect(signaling.ofType('rtc_offer'), isEmpty);
        expect(turn.invalidated, 0);

        signaling.push(restartOffer());
        async.elapse(const Duration(seconds: 1));
        expect(turn.invalidated, 1);
        expect(pc!.configs.last['iceServers'], _fresh);
        expect(pc!.remote.single.type, 'offer');
        final answer = signaling.ofType('rtc_answer').single;
        expect(answer['sdp'], contains('a=candidate:gathered-'));
        expect(answer['fpSig'], isA<String>());

        pc!.ice(RTCIceConnectionState.RTCIceConnectionStateConnected);
        async.elapse(const Duration(minutes: 3));
        expect(signaling.ofType('call_end'), isEmpty);
      });
    });

    test('no restart comes back: the call ends at the deadline, call_end failed', () {
      fakeAsync((async) {
        final s = service();
        attach(async, s, offerer: false);
        pc!.ice(RTCIceConnectionState.RTCIceConnectionStateFailed);
        async.elapse(CallService.iceRecoveryAnswererDeadline - const Duration(seconds: 1));
        expect(signaling.ofType('call_end'), isEmpty);
        async.elapse(const Duration(seconds: 2));
        expect(signaling.ofType('call_end').single, {'callId': _callId, 'reason': 'failed'});
        expect(events.last.status, CallServiceStatus.ended);
      });
    });

    test('the deadline outlasts the offerer\'s whole sequence', () {
      final total = CallService.iceRestartWaits.fold<Duration>(
              Duration.zero, (a, b) => a + b) +
          (CallService.turnRefreshTimeout + CallService.iceGatherTimeout) *
              CallService.iceRestartWaits.length;
      expect(CallService.iceRecoveryAnswererDeadline > total, isTrue);
    });
  });

  group('TurnCredentialManager', () {
    late int calls;
    late bool down;

    TurnCredentialManager manager() {
      calls = 0;
      down = false;
      final client = ApiClient(baseUrl: 'http://localhost');
      client.dioForTest.interceptors.clear();
      client.dioForTest.interceptors.add(InterceptorsWrapper(onRequest: (o, h) {
        calls++;
        if (down) {
          return h.reject(DioException(requestOptions: o, type: DioExceptionType.connectionError));
        }
        h.resolve(Response(requestOptions: o, statusCode: 200, data: {
          'iceServers': [
            {'urls': 'turn:t$calls.example:3478', 'username': 'u$calls', 'credential': 'c'}
          ],
          'ttl': 86400,
        }));
      }));
      return TurnCredentialManager(apiClient: client);
    }

    test('within the TTL the cached list is reused', () async {
      final m = manager();
      final a = await m.getIceServers();
      final b = await m.getIceServers();
      expect(calls, 1);
      expect(identical(a, b), isTrue);
    });

    test('invalidate: the next call fetches anew', () async {
      final m = manager();
      await m.getIceServers();
      m.invalidate();
      final b = await m.getIceServers();
      expect(calls, 2);
      expect(jsonEncode(b), contains('turn:t2.example'));
    });

    test('invalidate, then the fetch fails: the previous list is the fallback', () async {
      final m = manager();
      await m.getIceServers();
      m.invalidate();
      down = true;
      final b = await m.getIceServers();
      expect(calls, 2);
      expect(jsonEncode(b), contains('turn:t1.example'));
    });

    test('no list yet and the fetch fails: it throws', () async {
      final m = manager();
      down = true;
      await expectLater(m.getIceServers(), throwsA(isA<DioException>()));
    });
  });
}
