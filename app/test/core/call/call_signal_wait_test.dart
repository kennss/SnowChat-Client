/// @file        call_signal_wait_test.dart
/// @description A call signal that waits for the connection (2026-12-15, design
///              Documentation/TO-DO/2026-12-15-call-signal-offline-send-design.md §5) on a fake peer connection: the
///              rtc_answer and a retry receipt's resend do not hold the remote event queue (the peer's call_end
///              while they wait ends the call at once); a signal of a call that ends stops (its cancel completes);
///              the first rtc_answer that cannot be sent ends the call as failed and tells the peer, a restart
///              answer that cannot be sent does not; the first answer waits within the call's signal window, a
///              restart answer and a call_end within the shorter wait.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-15
/// @lastUpdated 2026-12-15
///
/// @functions
///  - _Signaling: records each send with its wait arguments; a send of [holdType] waits on [hold]
///  - _Turn / _Pc: as in call_ice_restart_test.dart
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
import 'package:snowchat/core/call/call_verification.dart';
import 'package:snowchat/core/call/turn_credential_manager.dart';

/// One send CallService asked for.
class _Sent {
  _Sent(this.type, this.payload, Future<void>? cancel, this.waitUntil, this.connectWait) {
    cancel?.then((_) => cancelled = true);
  }

  final String type;
  final Map<String, dynamic> payload;
  final Future<void>? waitUntil;
  final Duration connectWait;
  bool cancelled = false;
}

class _Signaling extends Fake implements CallSignaling {
  final sent = <_Sent>[];
  final _events = StreamController<CallSignalingEvent>.broadcast();

  /// Sends of this type answer [hold]'s result (a send waiting for the connection).
  String? holdType;
  Completer<SendResult>? hold;

  /// What the other sends answer.
  SendResult result = const SendResult.accepted();

  /// A retry receipt's resend waits on this.
  final retryHold = Completer<void>();
  int retries = 0;

  @override
  Stream<CallSignalingEvent> get onSignalingEvent => _events.stream;

  void push(CallSignalingEvent e) => _events.add(e);

  Iterable<_Sent> ofType(String type) => sent.where((s) => s.type == type);

  @override
  Future<SendResult> sendSealedSignaling({
    required String recipientSnowchatId,
    required String eventType,
    required Map<String, dynamic> innerPayload,
    Future<void>? cancel,
    Future<void>? waitUntil,
    Duration connectWait = CallSignaling.defaultConnectWait,
  }) {
    sent.add(_Sent(eventType, innerPayload, cancel, waitUntil, connectWait));
    if (eventType == holdType && hold != null) return hold!.future;
    return Future.value(result);
  }

  @override
  Future<void> handleRetryReceipt(String envelopeHash, String fromSnowId) {
    retries++;
    return retryHold.future;
  }

  @override
  void clearProcessedEnvelopes() {}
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
  final peerKey = Uint8List.fromList(ed.SigningKey(seed: peerSeed).verifyKey.asTypedList);

  late _Signaling signaling;
  late List<CallServiceEvent> events;

  CallService service() {
    signaling = _Signaling();
    events = [];
    final s = CallService(
      signaling: signaling,
      turnManager: _Turn(List.of(_old)),
      fingerprintSigningSeed: () => mySeed,
      peerFingerprintKey: (_) async => peerKey,
      peerConnectionFactory: (config, _) async => _Pc(config),
    );
    s.events.listen(events.add);
    return s;
  }

  /// This device answers a call (not the offerer).
  CallService answering(FakeAsync async) {
    final s = service();
    unawaited(s.attachCallForTest(callId: _callId, remoteSnowchatId: _peer, offerer: false));
    async.flushMicrotasks();
    return s;
  }

  CallSignalingEvent offer({bool restart = false}) {
    final sdp = _sdp(restart ? 'peer-restart' : 'peer-offer');
    return CallSignalingEvent(
      type: 'rtc_offer',
      senderSnowchatId: _peer,
      data: {
        'callId': _callId,
        'sdp': sdp,
        if (restart) 'restart': true,
        ...CallVerification.signatureField(callId: _callId, sdp: sdp, signingKeySeed: peerSeed),
      },
      timestamp: DateTime.now().toIso8601String(),
    );
  }

  CallSignalingEvent end() => CallSignalingEvent(
        type: 'call_end',
        senderSnowchatId: _peer,
        data: const {'callId': _callId, 'reason': 'ended'},
        timestamp: DateTime.now().toIso8601String(),
      );

  test("a waiting rtc_answer does not hold the queue: the peer's call_end ends the call at once, the answer stops", () {
    fakeAsync((async) {
      answering(async);
      signaling.holdType = 'rtc_answer';
      signaling.hold = Completer<SendResult>();
      signaling.push(offer());
      async.elapse(const Duration(seconds: 1));
      final answer = signaling.ofType('rtc_answer').single;
      expect(answer.cancelled, isFalse);

      signaling.push(end());
      async.flushMicrotasks();
      expect(events.last.status, CallServiceStatus.ended, reason: 'handled while the answer waits');
      expect(answer.cancelled, isTrue, reason: 'the gone call stops its waiting signal');
      signaling.hold!.complete(const SendResult.gone());
      async.flushMicrotasks();
      expect(signaling.ofType('call_end'), isEmpty, reason: 'a gone signal is no failure');
    });
  });

  test('the first rtc_answer that cannot be sent ends the call as failed and tells the peer', () {
    fakeAsync((async) {
      answering(async);
      signaling.holdType = 'rtc_answer';
      signaling.hold = Completer<SendResult>();
      signaling.push(offer());
      async.elapse(const Duration(seconds: 1));
      final answer = signaling.ofType('rtc_answer').single;
      expect(answer.connectWait, CallService.callSignalWindow, reason: 'a setup signal');

      signaling.hold!.complete(
          const SendResult.error(code: CallSignaling.notConnectedCode, message: 'no connection'));
      async.flushMicrotasks();
      expect(events.last.status, CallServiceStatus.ended);
      expect(events.last.endedReason, 'failed');
      final callEnd = signaling.ofType('call_end').single;
      expect(callEnd.payload, {'callId': _callId, 'reason': 'failed'});
      expect(callEnd.connectWait, CallService.lateSignalWait);
      expect(callEnd.cancelled, isFalse, reason: "the call's own end is not cancelled by its cleanup");
    });
  });

  test('a restart answer that cannot be sent leaves the call to the ICE recovery', () {
    fakeAsync((async) {
      answering(async);
      signaling.result =
          const SendResult.error(code: CallSignaling.ackTimeoutCode, message: 'no ack');
      signaling.push(offer(restart: true));
      async.elapse(const Duration(seconds: 1));
      final answer = signaling.ofType('rtc_answer').single;
      expect(answer.connectWait, CallService.lateSignalWait, reason: 'a later signal');
      expect(answer.waitUntil, isNull);
      expect(signaling.ofType('call_end'), isEmpty);
      expect(events.last.status, isNot(CallServiceStatus.ended));
    });
  });

  test("a retry receipt's resend does not hold the queue", () {
    fakeAsync((async) {
      answering(async);
      signaling.push(CallSignalingEvent(
        type: 'retry_receipt',
        senderSnowchatId: _peer,
        data: const {'envelopeHash': 'abc'},
        timestamp: DateTime.now().toIso8601String(),
      ));
      async.flushMicrotasks();
      expect(signaling.retries, 1);
      signaling.push(end());
      async.flushMicrotasks();
      expect(events.last.status, CallServiceStatus.ended);
    });
  });

  test('a decline does not wait for its call_end', () {
    fakeAsync((async) {
      final s = answering(async);
      signaling.holdType = 'call_end';
      signaling.hold = Completer<SendResult>();
      var done = false;
      s.declineCall().then((_) => done = true);
      async.flushMicrotasks();
      expect(done, isTrue, reason: 'cleaned up while the call_end may still wait');
      expect(events.last.status, CallServiceStatus.ended);
      expect(signaling.ofType('call_end').single.payload['reason'], 'declined');
    });
  });
}
