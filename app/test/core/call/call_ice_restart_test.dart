/// @file        call_ice_restart_test.dart
/// @description ICE recovery of CallService on a fake peer connection (design
///              Documentation/TO-DO/2026-12-17-call-reconnect-design.md): only the offerer sends
///              ICE-restart offers — restartIce() then a constraint-free offer, with freshly issued TURN
///              credentials put into the live connection (same relay policy), sent once its candidates are
///              gathered, signed (fpSig) and marked iceTrickle; an offer that kept its ICE credentials is not
///              sent; attempts only with a signaling connection, a new one as soon as it comes back, unsent
///              ones not counted; the call ends iceRecoveryDeadline after the break on both sides (call_end
///              failed); a stale restart offer with a newer one queued is skipped; mid-call candidates go to
///              a peer that takes them (ice_candidate, batched, current credentials, held while they cannot
///              go out) and the bound peer's are applied with addCandidate; reconnectingEvents and the cue.
///              And TurnCredentialManager: invalidate() forces a new fetch, the previous list stays the
///              fallback.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-11-30
/// @lastUpdated 2026-12-17 (ICE connecting while a restart attempt runs: its offer stays open, or the recovery ends;
///              an unanswered restart offer is sent again until answered, also on a connected call; answers
///              with no offer waiting or to an earlier offer are not applied; the same restart offer gets the same
///              answer; the fake tracks the signaling state. Earlier the same day: call reconnect: restartIce, the 75 s deadline on both sides, the signaling
///              connection, unchanged credentials, stale restart offers, mid-call candidates both ways,
///              reconnecting and the cue). Earlier 2026-12-15 (the signaling fake takes the wait arguments of a
///              send (cancel, waitUntil, connectWait)). Earlier 2026-11-30
///
/// @functions
///  - _Signaling: records the sealed signaling CallService sends (a send can be made to fail); pushes events in
///  - _Turn: TurnCredentialManager stand-in — counts invalidate / fetches, can fail or hang
///  - _Pc: fake RTCPeerConnection — records configurations, descriptions and added candidates, gathers in
///    100 ms, new ICE credentials on restartIce() (unless told to keep them), plays mid-call candidates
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

  /// Event types whose next send fails (once each) with NOT_CONNECTED.
  final failNext = <String>{};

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
    if (failNext.remove(eventType)) {
      return const SendResult.error(code: 'NOT_CONNECTED', message: 'test');
    }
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

String _sdp(String tag, {String? ufrag}) => 'v=0\r\no=- 1 2 IN IP4 127.0.0.1\r\n'
    '${ufrag == null ? '' : 'a=ice-ufrag:$ufrag\r\n'}'
    'a=fingerprint:sha-256 $_fp\r\na=setup:actpass\r\na=x-tag:$tag\r\n';

String _cand(int n, String ufrag) => 'candidate:$n 1 udp 100 192.0.2.$n 5000 typ host ufrag $ufrag';

class _Pc extends Fake implements RTCPeerConnection {
  _Pc(Map<String, dynamic> config) {
    configs.add(config);
  }

  final configs = <Map<String, dynamic>>[];
  final offerConstraints = <Map<String, dynamic>>[];
  final remote = <RTCSessionDescription>[];
  final added = <RTCIceCandidate>[];
  RTCSessionDescription? _local;
  int _round = 0;
  int restarts = 0;
  int _offerGen = 0;
  int _answerGen = 0;

  /// restartIce() leaves the ICE credentials as they are (the case R1 guards).
  bool keepCredentials = false;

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

  RTCSignalingState _signaling = RTCSignalingState.RTCSignalingStateStable;
  @override
  Future<RTCSignalingState?> getSignalingState() async => _signaling;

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

  /// A candidate found after the round (continual gathering).
  void candidate(String line) => onIceCandidate?.call(RTCIceCandidate(line, '0', 0));

  @override
  Future<void> setConfiguration(Map<String, dynamic> configuration) async =>
      configs.add(configuration);

  @override
  Future<void> restartIce() async {
    restarts++;
    if (!keepCredentials) _offerGen++;
  }

  @override
  Future<RTCSessionDescription> createOffer([Map<String, dynamic>? constraints]) async {
    offerConstraints.add(constraints ?? const {});
    return RTCSessionDescription(_sdp('offer', ufrag: 'o$_offerGen'), 'offer');
  }

  @override
  Future<RTCSessionDescription> createAnswer([Map<String, dynamic>? constraints]) async =>
      RTCSessionDescription(_sdp('answer', ufrag: 'a${++_answerGen}'), 'answer');

  @override
  Future<void> setLocalDescription(RTCSessionDescription description) async {
    _local = description;
    _signaling = description.type == 'offer'
        ? RTCSignalingState.RTCSignalingStateHaveLocalOffer
        : RTCSignalingState.RTCSignalingStateStable;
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
  Future<void> setRemoteDescription(RTCSessionDescription description) async {
    remote.add(description);
    _signaling = description.type == 'offer'
        ? RTCSignalingState.RTCSignalingStateHaveRemoteOffer
        : RTCSignalingState.RTCSignalingStateStable;
  }

  @override
  Future<void> addCandidate(RTCIceCandidate candidate) async => added.add(candidate);

  @override
  Future<void> close() async {}
}

const _peer = 'snow0123456789abcdef0123456789abcdef';
const _other = 'snowfedcba9876543210fedcba9876543210';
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
  late List<bool> reconnecting;
  late StreamController<bool> connection;
  late bool connected;
  late int cues;
  _Pc? pc;

  CallService service() {
    signaling = _Signaling();
    turn = _Turn(List.of(_old));
    events = [];
    reconnecting = [];
    connection = StreamController<bool>.broadcast(sync: true);
    connected = true;
    cues = 0;
    pc = null;
    final s = CallService(
      signaling: signaling,
      turnManager: turn,
      fingerprintSigningSeed: () => mySeed,
      peerFingerprintKey: (_) async => peerKey,
      peerConnectionFactory: (config, _) async => pc = _Pc(config),
      signalingConnected: () => connected,
      signalingConnectionChanges: connection.stream,
      playReconnectCue: () async => cues++,
    );
    s.events.listen(events.add);
    s.reconnectingEvents.listen(reconnecting.add);
    return s;
  }

  void attach(FakeAsync async, CallService s, {required bool offerer, bool relay = false}) {
    unawaited(s.attachCallForTest(
        callId: _callId, remoteSnowchatId: _peer, offerer: offerer, relay: relay));
    async.flushMicrotasks();
    turn.servers = List.of(_fresh);
  }

  void reconnect() {
    connected = true;
    connection.add(true);
  }

  CallSignalingEvent signed(String type, String sdp,
      {bool restart = false, bool trickle = true, String sender = _peer}) {
    return CallSignalingEvent(
      type: type,
      senderSnowchatId: sender,
      data: {
        'callId': _callId,
        'sdp': sdp,
        if (restart) 'restart': true,
        if (trickle) 'iceTrickle': 1,
        ...CallVerification.signatureField(callId: _callId, sdp: sdp, signingKeySeed: peerSeed),
      },
      timestamp: DateTime.now().toIso8601String(),
    );
  }

  CallSignalingEvent restartOffer({String ufrag = 'p1', bool trickle = true}) =>
      signed('rtc_offer', _sdp('peer-restart-$ufrag', ufrag: ufrag), restart: true, trickle: trickle);

  CallSignalingEvent answer({String ufrag = 'q1', bool trickle = true}) =>
      signed('rtc_answer', _sdp('peer-answer-$ufrag', ufrag: ufrag), trickle: trickle);

  CallSignalingEvent candidates(List<Object?> list,
          {String sender = _peer, String callId = _callId}) =>
      CallSignalingEvent(
        type: 'ice_candidate',
        senderSnowchatId: sender,
        data: {'callId': callId, 'candidates': list},
        timestamp: DateTime.now().toIso8601String(),
      );

  Map<String, Object?> cand(int n, String ufrag) =>
      {'candidate': _cand(n, ufrag), 'sdpMid': '0', 'sdpMLineIndex': 0};

  group('offerer', () {
    test('a broken connection restarts: restartIce, a constraint-free offer with new credentials, '
        'fresh TURN credentials, gathered, signed, iceTrickle', () {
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
        expect(pc!.configs.first['continualGatheringPolicy'], 'gather_continually');
        expect(pc!.restarts, 1);
        expect(pc!.offerConstraints.single, isEmpty,
            reason: 'flutter_webrtc drops any other constraint');

        final offer = signaling.ofType('rtc_offer').single;
        expect(offer['restart'], isTrue);
        expect(offer['iceTrickle'], 1);
        expect(offer['callId'], _callId);
        expect(offer['sdp'], contains('a=candidate:gathered-1'),
            reason: 'sent after gathering, with its candidates');
        expect(offer['fpSig'], isA<String>());
      });
    });

    test('one recovery at a time; the next attempt only after its wait; its answer on a '
        'connected call stops it', () {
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
        signaling.push(answer());
        async.elapse(const Duration(minutes: 2));
        expect(signaling.ofType('rtc_offer'), hasLength(2));
        expect(signaling.ofType('call_end'), isEmpty);
        expect(events.last.status, CallServiceStatus.active);
      });
    });

    test('ICE back on the old credentials with the restart offer unanswered (its copy lost '
        'on a dead socket): the same offer goes again until answered, no deadline', () {
      fakeAsync((async) {
        final s = service();
        attach(async, s, offerer: true);
        pc!.ice(RTCIceConnectionState.RTCIceConnectionStateConnected);
        pc!.ice(RTCIceConnectionState.RTCIceConnectionStateDisconnected);
        async.elapse(const Duration(seconds: 11));
        expect(signaling.ofType('rtc_offer'), hasLength(1));
        final first = signaling.ofType('rtc_offer').single['sdp'] as String;
        expect(first, contains('a=ice-ufrag:o1'));

        pc!.ice(RTCIceConnectionState.RTCIceConnectionStateConnected);
        expect(reconnecting.last, isFalse);
        async.elapse(const Duration(minutes: 2));
        final offers = signaling.ofType('rtc_offer').toList();
        expect(offers.length, greaterThan(5), reason: 'sent again on the 10, 12, 15 s schedule');
        expect(offers.every((o) => (o['sdp'] as String).contains('a=ice-ufrag:o1')), isTrue,
            reason: 'never a new offer — the same credentials');
        expect(offers.every((o) => o['restart'] == true && o['fpSig'] is String), isTrue);
        expect(pc!.restarts, 1);
        expect(signaling.ofType('call_end'), isEmpty, reason: 'connected: no deadline');

        signaling.push(answer());
        async.elapse(const Duration(milliseconds: 100));
        expect(pc!.remote.single.type, 'answer');
        final count = signaling.ofType('rtc_offer').length;
        async.elapse(const Duration(minutes: 2));
        expect(signaling.ofType('rtc_offer'), hasLength(count), reason: 'answered: no more');
        expect(signaling.ofType('call_end'), isEmpty);
      });
    });

    test('ICE connects while a restart attempt runs: the offer it sends stays open until answered', () {
      fakeAsync((async) {
        final s = service();
        attach(async, s, offerer: true);
        turn.hang = true; // the attempt waits turnRefreshTimeout in its TURN refresh
        pc!.ice(RTCIceConnectionState.RTCIceConnectionStateFailed);
        async.elapse(const Duration(seconds: 1));
        pc!.ice(RTCIceConnectionState.RTCIceConnectionStateConnected);
        async.elapse(CallService.turnRefreshTimeout);
        expect(signaling.ofType('rtc_offer'), hasLength(1));

        async.elapse(const Duration(minutes: 1));
        final offers = signaling.ofType('rtc_offer').toList();
        expect(offers.length, greaterThan(2), reason: 'sent again until answered');
        expect(offers.every((o) => (o['sdp'] as String).contains('a=ice-ufrag:o1')), isTrue);

        signaling.push(answer());
        async.elapse(const Duration(milliseconds: 100));
        final count = signaling.ofType('rtc_offer').length;
        async.elapse(const Duration(minutes: 1));
        expect(signaling.ofType('rtc_offer'), hasLength(count));
        expect(signaling.ofType('call_end'), isEmpty);
      });
    });

    test('ICE connects while a restart attempt runs that sends nothing: the recovery ends', () {
      fakeAsync((async) {
        final s = service();
        attach(async, s, offerer: true);
        pc!.ice(RTCIceConnectionState.RTCIceConnectionStateFailed);
        async.elapse(const Duration(seconds: 1));
        signaling.push(answer());
        async.elapse(const Duration(milliseconds: 100));
        expect(signaling.ofType('rtc_offer'), hasLength(1));

        // Still broken; the next attempt keeps its credentials (nothing set,
        // nothing sent) and ICE connects while it waits for TURN.
        turn.hang = true;
        pc!.keepCredentials = true;
        async.elapse(CallService.iceRestartWaits.first);
        expect(pc!.restarts, 1);
        async.elapse(const Duration(seconds: 1));
        pc!.ice(RTCIceConnectionState.RTCIceConnectionStateConnected);
        async.elapse(const Duration(minutes: 2));
        expect(pc!.restarts, 2, reason: 'no new attempt on a connected call');
        expect(signaling.ofType('rtc_offer'), hasLength(1));
        expect(signaling.ofType('call_end'), isEmpty);
      });
    });

    test('an answer with no offer waiting for one, or to an earlier offer, is not applied', () {
      fakeAsync((async) {
        final s = service();
        attach(async, s, offerer: true);
        pc!.ice(RTCIceConnectionState.RTCIceConnectionStateFailed);
        async.elapse(const Duration(seconds: 1));
        signaling.push(answer(ufrag: 'q1'));
        async.elapse(const Duration(milliseconds: 100));
        expect(pc!.remote, hasLength(1));

        // The answerer answered the offer's second copy too: nothing waits.
        signaling.push(answer(ufrag: 'q1'));
        async.elapse(const Duration(milliseconds: 100));
        expect(pc!.remote, hasLength(1));

        // Still broken: a new restart offer after the full wait.
        async.elapse(CallService.iceRestartWaits.first);
        expect(pc!.restarts, 2);
        expect(signaling.ofType('rtc_offer').last['sdp'], contains('a=ice-ufrag:o2'));
        // A late answer with the credentials already applied answers o1.
        signaling.push(answer(ufrag: 'q1'));
        async.elapse(const Duration(milliseconds: 100));
        expect(pc!.remote, hasLength(1));
        signaling.push(answer(ufrag: 'q2'));
        async.elapse(const Duration(milliseconds: 100));
        expect(pc!.remote, hasLength(2));
      });
    });

    test('attempts go on (10, 12, 15, 15 … s) until iceRecoveryDeadline after the break, '
        'then call_end failed', () {
      fakeAsync((async) {
        final s = service();
        attach(async, s, offerer: true);
        pc!.ice(RTCIceConnectionState.RTCIceConnectionStateDisconnected);
        async.elapse(CallService.iceRecoveryDeadline - const Duration(seconds: 1));
        // Restarts from 10 s (the Disconnected timer): 10.1, 20.2, 32.3, 47.4, 62.5 s —
        // the first a restart, the others the same unanswered offer again.
        expect(signaling.ofType('rtc_offer'), hasLength(5));
        expect(pc!.restarts, 1);
        expect(signaling.ofType('rtc_offer').every((o) => (o['sdp'] as String).contains('a=ice-ufrag:o1')),
            isTrue);
        expect(signaling.ofType('call_end'), isEmpty);
        async.elapse(const Duration(seconds: 2));
        expect(signaling.ofType('call_end').single, {'callId': _callId, 'reason': 'failed'});
        expect(events.last.status, CallServiceStatus.ended);
        expect(events.last.endedReason, 'failed');
      });
    });

    test('no signaling connection: no attempt; its return starts one at once', () {
      fakeAsync((async) {
        final s = service();
        attach(async, s, offerer: true);
        connected = false;
        pc!.ice(RTCIceConnectionState.RTCIceConnectionStateFailed);
        async.elapse(const Duration(seconds: 30));
        expect(signaling.ofType('rtc_offer'), isEmpty);
        expect(turn.invalidated, 0, reason: 'nothing tried');

        reconnect();
        async.elapse(const Duration(milliseconds: 500));
        expect(signaling.ofType('rtc_offer'), hasLength(1));
      });
    });

    test('an attempt that could not send does not count; the reconnect tries again at once', () {
      fakeAsync((async) {
        final s = service();
        attach(async, s, offerer: true);
        signaling.failNext.add('rtc_offer');
        pc!.ice(RTCIceConnectionState.RTCIceConnectionStateFailed);
        async.elapse(const Duration(seconds: 2));
        expect(signaling.ofType('rtc_offer'), isEmpty);

        reconnect();
        async.elapse(const Duration(milliseconds: 500));
        expect(signaling.ofType('rtc_offer'), hasLength(1));
        // It counted as the first: the next comes iceRestartWaits.first later.
        async.elapse(CallService.iceRestartWaits.first);
        expect(signaling.ofType('rtc_offer'), hasLength(2));
      });
    });

    test('a reconnect while a sent restart offer waits for its answer does not replace it', () {
      fakeAsync((async) {
        final s = service();
        attach(async, s, offerer: true);
        pc!.ice(RTCIceConnectionState.RTCIceConnectionStateFailed);
        async.elapse(const Duration(seconds: 1));
        expect(signaling.ofType('rtc_offer'), hasLength(1));
        reconnect();
        async.elapse(const Duration(seconds: 1));
        expect(signaling.ofType('rtc_offer'), hasLength(1));
      });
    });

    test('a restart offer that kept its ICE credentials is not sent', () {
      fakeAsync((async) {
        final s = service();
        attach(async, s, offerer: true);
        pc!.ice(RTCIceConnectionState.RTCIceConnectionStateFailed);
        async.elapse(const Duration(seconds: 1));
        expect(signaling.ofType('rtc_offer'), hasLength(1));
        // Answered, still broken: the next attempt is a new restart.
        signaling.push(answer());
        async.elapse(const Duration(milliseconds: 100));

        pc!.keepCredentials = true;
        async.elapse(CallService.iceRestartWaits.first + const Duration(seconds: 1));
        expect(pc!.restarts, 2);
        expect(signaling.ofType('rtc_offer'), hasLength(1), reason: 'same credentials, not sent');

        pc!.keepCredentials = false;
        async.elapse(CallService.iceRestartWaits.first + const Duration(seconds: 1));
        expect(signaling.ofType('rtc_offer'), hasLength(2));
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
        expect(answer['iceTrickle'], 1);

        pc!.ice(RTCIceConnectionState.RTCIceConnectionStateConnected);
        async.elapse(const Duration(minutes: 3));
        expect(signaling.ofType('call_end'), isEmpty);
      });
    });

    test('the same restart offer again gets the same answer again — nothing negotiated', () {
      fakeAsync((async) {
        final s = service();
        attach(async, s, offerer: false);
        signaling.push(restartOffer(ufrag: 'p1'));
        async.elapse(const Duration(seconds: 1));
        expect(pc!.remote, hasLength(1));
        final first = signaling.ofType('rtc_answer').single;

        signaling.push(restartOffer(ufrag: 'p1'));
        async.elapse(const Duration(seconds: 1));
        expect(pc!.remote, hasLength(1), reason: 'not applied again');
        expect(turn.invalidated, 1, reason: 'no TURN refresh');
        final answers = signaling.ofType('rtc_answer').toList();
        expect(answers, hasLength(2));
        expect(answers.last['sdp'], first['sdp']);
        expect(answers.last['fpSig'], isA<String>());

        signaling.push(restartOffer(ufrag: 'p2'));
        async.elapse(const Duration(seconds: 1));
        expect(pc!.remote, hasLength(2), reason: 'a new restart is negotiated');
      });
    });

    test('no restart comes back: the call ends at the deadline, call_end failed', () {
      fakeAsync((async) {
        final s = service();
        attach(async, s, offerer: false);
        pc!.ice(RTCIceConnectionState.RTCIceConnectionStateFailed);
        async.elapse(CallService.iceRecoveryDeadline - const Duration(seconds: 1));
        expect(signaling.ofType('call_end'), isEmpty);
        async.elapse(const Duration(seconds: 2));
        expect(signaling.ofType('call_end').single, {'callId': _callId, 'reason': 'failed'});
        expect(events.last.status, CallServiceStatus.ended);
      });
    });

    test('a restart offer with a newer one queued behind it is skipped', () {
      fakeAsync((async) {
        final s = service();
        attach(async, s, offerer: false);
        // p1 is held in its TURN refresh; p2 and p3 queue up behind it.
        turn.hang = true;
        signaling.push(restartOffer(ufrag: 'p1'));
        async.elapse(const Duration(milliseconds: 100));
        signaling.push(restartOffer(ufrag: 'p2'));
        signaling.push(restartOffer(ufrag: 'p3'));
        async.elapse(const Duration(seconds: 10));
        expect(pc!.remote.map((d) => RegExp(r'a=ice-ufrag:(\w+)').firstMatch(d.sdp!)!.group(1)),
            ['p1', 'p3'], reason: 'p2 had p3 behind it');
        expect(signaling.ofType('rtc_answer'), hasLength(2));
      });
    });
  });

  group('mid-call candidates', () {
    test('offerer: candidates after the round go to a peer that takes them, batched, '
        'only of the current credentials', () {
      fakeAsync((async) {
        final s = service();
        attach(async, s, offerer: true);
        pc!.ice(RTCIceConnectionState.RTCIceConnectionStateFailed);
        async.elapse(const Duration(seconds: 1));
        signaling.push(answer());
        async.elapse(const Duration(milliseconds: 100));

        pc!.candidate(_cand(7, 'o1'));
        pc!.candidate(_cand(8, 'o1'));
        pc!.candidate(_cand(9, 'o0')); // the credentials before the restart
        async.elapse(CallService.trickleBatchDelay + const Duration(milliseconds: 50));
        final sent = signaling.ofType('ice_candidate').single;
        expect(sent['callId'], _callId);
        final list = sent['candidates'] as List;
        expect(list.map((c) => (c as Map)['candidate']), [_cand(7, 'o1'), _cand(8, 'o1')]);
        expect((list.first as Map)['sdpMid'], '0');
        expect((list.first as Map)['sdpMLineIndex'], 0);
      });
    });

    test('a peer that did not say iceTrickle gets none', () {
      fakeAsync((async) {
        final s = service();
        attach(async, s, offerer: true);
        pc!.ice(RTCIceConnectionState.RTCIceConnectionStateFailed);
        async.elapse(const Duration(seconds: 1));
        signaling.push(answer(trickle: false));
        async.elapse(const Duration(milliseconds: 100));
        pc!.candidate(_cand(7, 'o1'));
        async.elapse(const Duration(seconds: 5));
        expect(signaling.ofType('ice_candidate'), isEmpty);
      });
    });

    test('answerer: candidates of the round stay in the answer, later ones follow it', () {
      fakeAsync((async) {
        final s = service();
        attach(async, s, offerer: false);
        signaling.push(restartOffer());
        async.elapse(const Duration(milliseconds: 50));
        pc!.candidate(_cand(5, 'a1')); // during the round (it ends at 100 ms)
        async.elapse(const Duration(seconds: 1));
        expect(signaling.ofType('ice_candidate'), isEmpty);
        pc!.candidate(_cand(6, 'a1'));
        async.elapse(const Duration(seconds: 1));
        final list = signaling.ofType('ice_candidate').single['candidates'] as List;
        expect(list.map((c) => (c as Map)['candidate']), [_cand(6, 'a1')]);
      });
    });

    test('a batch that cannot go out is held and goes when the signaling connection is back', () {
      fakeAsync((async) {
        final s = service();
        attach(async, s, offerer: true);
        pc!.ice(RTCIceConnectionState.RTCIceConnectionStateFailed);
        async.elapse(const Duration(seconds: 1));
        signaling.push(answer());
        async.elapse(const Duration(milliseconds: 100));
        signaling.failNext.add('ice_candidate');
        pc!.candidate(_cand(7, 'o1'));
        async.elapse(const Duration(seconds: 1));
        expect(signaling.ofType('ice_candidate'), isEmpty);
        reconnect();
        async.elapse(const Duration(milliseconds: 100));
        expect(signaling.ofType('ice_candidate'), hasLength(1));
      });
    });

    test('received: the bound peer\'s candidates of the current credentials are added; '
        'others are dropped', () {
      fakeAsync((async) {
        final s = service();
        attach(async, s, offerer: false);
        signaling.push(candidates([cand(1, 'p1')]));
        async.elapse(const Duration(milliseconds: 100));
        expect(pc!.added, isEmpty, reason: 'no remote description yet');

        signaling.push(restartOffer(ufrag: 'p1'));
        async.elapse(const Duration(seconds: 1));
        signaling.push(candidates([cand(2, 'p1'), cand(3, 'p0')]));
        signaling.push(candidates([cand(4, 'p1')], sender: _other));
        signaling.push(candidates([cand(5, 'p1')], callId: 'aaaaaaaa-1d2a-4c3b-9e8f-0a1b2c3d4e5f'));
        signaling.push(candidates([cand(6, 'p1'), {'candidate': 'a=bad', 'sdpMid': '0'}]));
        signaling.push(candidates(List.generate(CallService.trickleBatchMax + 1, (i) => cand(10 + i, 'p1'))));
        async.elapse(const Duration(milliseconds: 100));
        expect(pc!.added.map((c) => c.candidate), [_cand(2, 'p1')]);
      });
    });
  });

  group('reconnecting', () {
    test('a connected call that loses its path: at once; the cue after reconnectCueDelay, '
        'then every reconnectCueInterval; both stop when ICE connects', () {
      fakeAsync((async) {
        final s = service();
        attach(async, s, offerer: false);
        pc!.ice(RTCIceConnectionState.RTCIceConnectionStateConnected);
        pc!.ice(RTCIceConnectionState.RTCIceConnectionStateDisconnected);
        expect(reconnecting, [true]);
        expect(cues, 0);
        async.elapse(CallService.reconnectCueDelay);
        expect(cues, 1);
        async.elapse(CallService.reconnectCueInterval);
        expect(cues, 2);
        pc!.ice(RTCIceConnectionState.RTCIceConnectionStateConnected);
        expect(reconnecting, [true, false]);
        async.elapse(const Duration(seconds: 30));
        expect(cues, 2);
      });
    });

    test('before the first connection: no reconnecting; the end of the call clears it', () {
      fakeAsync((async) {
        final s = service();
        attach(async, s, offerer: false);
        pc!.ice(RTCIceConnectionState.RTCIceConnectionStateDisconnected);
        async.elapse(const Duration(seconds: 2));
        expect(reconnecting, isEmpty);
        expect(cues, 0);

        pc!.ice(RTCIceConnectionState.RTCIceConnectionStateConnected);
        pc!.ice(RTCIceConnectionState.RTCIceConnectionStateFailed);
        unawaited(s.endCall());
        async.elapse(const Duration(seconds: 10));
        expect(reconnecting, [true, false]);
        expect(cues, 0, reason: 'ended before the cue');
      });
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
