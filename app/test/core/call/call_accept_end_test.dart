/// @file        call_accept_end_test.dart
/// @description An accepted call always ends: a set-up that fails releases the microphone, ends the call and tells
///              the caller (F-36); an answered call that never connects ends after CallService.connectDeadline, on
///              both sides (F-37); a set-up that outlives its call does not touch the next one.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-30
/// @lastUpdated 2026-12-30
///
/// @functions
///  - _hold(at) / _pass(at): stop a set-up at one of its awaits until the test lets it go on
///  - main(): the cases (CallService with signalling, relay credentials and WebRTC faked)
library;

import 'dart:async';
import 'dart:typed_data';

import 'package:fake_async/fake_async.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:pinenacl/ed25519.dart' as ed;
import 'package:snowchat/core/call/call_service.dart';
import 'package:snowchat/core/call/call_signaling.dart';
import 'package:snowchat/core/call/call_verification.dart';
import 'package:snowchat/core/call/turn_credential_manager.dart';
import 'package:snowchat/core/crypto/signal_session_manager.dart';

/// The await of a set-up the next one to reach it stops at, and what lets it go on.
(String, Completer<void>)? _held;

Completer<void> _hold(String at) {
  final gate = Completer<void>();
  _held = (at, gate);
  return gate;
}

Future<void> _pass(String at) async {
  final held = _held;
  if (held == null || held.$1 != at) return;
  _held = null;
  await held.$2.future;
}

/// The peer was not written to for more than an hour: a call makes its session anew first.
bool _peerIdle = false;

class _Sessions extends Fake implements SignalSessionManager {
  @override
  DateTime? lastEncryptTimestamp(String peer) => _peerIdle ? null : DateTime.now();
  @override
  Future<bool> archiveAndResetSession(String peer, {bool force = false, bool notifyPeer = true}) async {
    await _pass('pre-warm');
    return true;
  }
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
    await _pass(eventType);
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
    await _pass('relay credentials');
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
  final locals = <RTCSessionDescription>[];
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
    await _pass('addTrack');
    return _Sender();
  }
  @override
  Future<RTCSessionDescription> createAnswer([Map<String, dynamic>? constraints]) async {
    await _pass('createAnswer');
    return RTCSessionDescription(_sdp('answer'), 'answer');
  }
  @override
  Future<RTCSessionDescription> createOffer([Map<String, dynamic>? constraints]) async {
    await _pass('createOffer');
    return RTCSessionDescription(_sdp('offer'), 'offer');
  }
  @override
  Future<void> setLocalDescription(RTCSessionDescription description) async {
    locals.add(description);
    await _pass('setLocalDescription');
    _local = description;
    Timer(const Duration(milliseconds: 5), () {
      onIceGatheringState?.call(RTCIceGatheringState.RTCIceGatheringStateComplete);
    });
  }
  @override
  Future<RTCSessionDescription?> getLocalDescription() async {
    await _pass('getLocalDescription');
    return _local;
  }
  @override
  Future<void> setRemoteDescription(RTCSessionDescription description) async {
    remote.add(description);
    await _pass('setRemoteDescription');
  }
  @override
  Future<void> close() async => closed = true;
}

const _alice = 'snow0123456789abcdef0123456789abcdef'; // the call the user made or accepted
const _bob = 'snowfedcba9876543210fedcba9876543210'; // the next caller, never accepted
const _callA = '6f1c2b8e-1d2a-4c3b-9e8f-0a1b2c3d4e5f';
const _callB = '7a2d3c9f-2e3b-4d4c-8f90-1b2c3d4e5f60';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  final mySeed = Uint8List.fromList(List.filled(32, 7));
  final peerSeed = Uint8List.fromList(List.filled(32, 5));
  late _Signaling signaling;
  late _Turn turn;
  late List<_Pc> pcs;
  late List<_Stream> streams;
  Completer<void>? micGate;

  setUp(() {
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('com.llfbandit.record/messages'),
      (call) async => call.method == 'hasPermission' ? true : null,
    );
    signaling = _Signaling();
    turn = _Turn();
    pcs = [];
    streams = [];
    micGate = null;
    _held = null;
    _peerIdle = false;
  });

  CallService service() => CallService(
        signaling: signaling,
        turnManager: turn,
        fingerprintSigningSeed: () => mySeed,
        peerFingerprintKey: (id) async =>
            Uint8List.fromList(ed.SigningKey(seed: peerSeed).verifyKey.asTypedList),
        configureCallAudio: () async {},
        getUserMedia: (_) async {
          final s = _Stream();
          streams.add(s);
          if (micGate != null) await micGate!.future;
          await _pass('microphone');
          return s;
        },
        peerConnectionFactory: (config, _) async {
          final pc = _Pc();
          pcs.add(pc);
          await _pass('connection');
          return pc;
        },
      );

  CallSignalingEvent signal(String type, String from, String callId, {String? reason}) {
    final sdp = _sdp('remote');
    return CallSignalingEvent(
      type: type,
      senderSnowchatId: from,
      data: {
        'callId': callId,
        if (type.startsWith('rtc_')) 'sdp': sdp,
        if (type.startsWith('rtc_'))
          ...CallVerification.signatureField(callId: callId, sdp: sdp, signingKeySeed: peerSeed),
        'reason': ?reason,
      },
      timestamp: DateTime.now().toIso8601String(),
    );
  }

  Future<void> settle() => Future<void>.delayed(const Duration(milliseconds: 60));
  List<String> to(String who) => [for (final s in signaling.sent) if (s.$1 == who) s.$2];

  test('F-37: an accepted call whose offer never comes ends after the deadline', () {
    fakeAsync((async) {
      final s = service();
      signaling.push(signal('call_invite', _alice, _callA));
      async.elapse(const Duration(milliseconds: 100));
      unawaited(s.acceptCall(localAlwaysRelay: false));
      async.elapse(const Duration(milliseconds: 100));
      expect(s.status, CallServiceStatus.connecting);
      async.elapse(CallService.connectDeadline - const Duration(seconds: 1));
      expect(s.status, CallServiceStatus.connecting);
      async.elapse(const Duration(seconds: 2));
      expect(s.status, CallServiceStatus.idle);
      expect(to(_alice).last, 'call_end');
      expect(streams.single.track.stopped, isTrue);
    });
  });

  test('F-36: an accept that fails (no relay credentials: 503) ends the call, closes the microphone and tells the caller',
      () async {
    final s = service();
    turn.fail = true;
    signaling.push(signal('call_invite', _alice, _callA));
    await settle();
    await s.acceptCall(localAlwaysRelay: false);
    await settle();
    expect(streams.single.track.stopped, isTrue, reason: 'the microphone is closed');
    expect(s.status, CallServiceStatus.idle);
    expect(to(_alice), contains('call_end'));
  });

  test('F-37: connected in time, the deadline is gone', () {
    fakeAsync((async) {
      final s = service();
      signaling.push(signal('call_invite', _alice, _callA));
      async.elapse(const Duration(milliseconds: 100));
      unawaited(s.acceptCall(localAlwaysRelay: false));
      async.elapse(const Duration(seconds: 1));
      pcs.single.onIceConnectionState!(RTCIceConnectionState.RTCIceConnectionStateConnected);
      async.elapse(const Duration(minutes: 10));
      expect(s.status, CallServiceStatus.active);
      unawaited(s.endCall());
      async.elapse(const Duration(minutes: 1));
    });
  });

  // Each await of a set-up, stopped there while its call ends and the next one starts: nothing of the first call may
  // reach the second.
  const accepting = ['microphone', 'relay credentials', 'connection', 'addTrack', 'call_answer', 'setRemoteDescription',
    'createAnswer', 'setLocalDescription', 'getLocalDescription', 'rtc_answer'];
  const starting = ['pre-warm', 'microphone', 'relay credentials', 'connection', 'addTrack', 'call_invite', 'createOffer',
    'setLocalDescription', 'getLocalDescription', 'rtc_offer'];
  for (final (caller, steps) in [(false, accepting), (true, starting)]) {
    for (final at in steps) {
      for (final nextIsMine in [false, true]) {
        test('${caller ? 'started' : 'accepted'}, ended during "$at", then ${nextIsMine ? 'calling' : 'called'}', () async {
          final s = service();
          final gate = _hold(at);
          if (caller) {
            _peerIdle = at == 'pre-warm';
            unawaited(s.startCall(recipientSnowchatId: _alice, alwaysRelay: false));
          } else {
            signaling
              ..push(signal('call_invite', _alice, _callA))
              ..push(signal('rtc_offer', _alice, _callA));
            await settle();
            unawaited(s.acceptCall(localAlwaysRelay: false));
          }
          await settle();
          expect(_held, isNull, reason: 'the set-up came to this step');
          _peerIdle = false;
          await (s.status == CallServiceStatus.incoming ? s.declineCall() : s.endCall());
          expect(s.callId, isNull);

          if (nextIsMine) {
            await s.startCall(recipientSnowchatId: _bob, alwaysRelay: false);
            await settle();
            signaling.push(signal('rtc_answer', _bob, s.callId!));
          } else {
            signaling
              ..push(signal('call_invite', _bob, _callB))
              ..push(signal('rtc_offer', _bob, _callB));
            await settle();
            await s.acceptCall(localAlwaysRelay: false);
          }
          await settle();
          final pc = pcs.last;
          pc.onIceConnectionState!(RTCIceConnectionState.RTCIceConnectionStateConnected);
          expect(s.status, CallServiceStatus.active);
          final before = (signaling.sent.length, pc.locals.length, pc.remote.length);

          gate.complete();
          await settle();
          expect((signaling.sent.length, pc.locals.length, pc.remote.length), before);
          expect(s.status, CallServiceStatus.active);
          expect(pcs.where((p) => !p.closed), [pc]);
          expect(streams.where((x) => !x.track.stopped), hasLength(1));
          await s.endCall();
          await settle();
          expect(streams.every((x) => x.track.stopped), isTrue);
        });
      }
    }
  }

  test('a call ended during the pre-warm does not start the no-answer timer for the next one', () {
    fakeAsync((async) {
      final s = service();
      final gate = _hold('pre-warm');
      _peerIdle = true;
      unawaited(s.startCall(recipientSnowchatId: _alice, alwaysRelay: false));
      async.elapse(const Duration(milliseconds: 500));
      _peerIdle = false;
      unawaited(s.endCall());
      async.elapse(const Duration(milliseconds: 500));
      signaling
        ..push(signal('call_invite', _bob, _callB))
        ..push(signal('rtc_offer', _bob, _callB));
      async.elapse(const Duration(milliseconds: 100));
      unawaited(s.acceptCall(localAlwaysRelay: false));
      async.elapse(const Duration(seconds: 1));
      pcs.last.onIceConnectionState!(RTCIceConnectionState.RTCIceConnectionStateConnected);
      gate.complete();
      async.elapse(const Duration(minutes: 5));
      expect(s.status, CallServiceStatus.active);
      unawaited(s.endCall());
      async.elapse(const Duration(minutes: 1));
    });
  });

  test('what the connection of an ended call still reports does not reach the next call', () {
    fakeAsync((async) {
      final s = service();
      signaling.push(signal('call_invite', _alice, _callA));
      async.elapse(const Duration(milliseconds: 100));
      unawaited(s.acceptCall(localAlwaysRelay: false));
      async.elapse(const Duration(seconds: 1));
      final first = pcs.single;
      first.onIceConnectionState!(RTCIceConnectionState.RTCIceConnectionStateConnected);
      unawaited(s.endCall());
      async.elapse(const Duration(seconds: 5));
      expect(s.status, CallServiceStatus.idle);

      signaling.push(signal('call_invite', _bob, _callB));
      async.elapse(const Duration(milliseconds: 100));
      expect(s.status, CallServiceStatus.incoming);
      first.onIceConnectionState!(RTCIceConnectionState.RTCIceConnectionStateConnected);
      first.onIceConnectionState!(RTCIceConnectionState.RTCIceConnectionStateDisconnected);
      first.onIceGatheringState!(RTCIceGatheringState.RTCIceGatheringStateComplete);
      async.elapse(const Duration(seconds: 1));
      expect(s.status, CallServiceStatus.incoming, reason: 'it still rings');

      // Its own deadline holds.
      unawaited(s.acceptCall(localAlwaysRelay: false));
      async.elapse(const Duration(seconds: 1));
      first.onIceConnectionState!(RTCIceConnectionState.RTCIceConnectionStateConnected);
      expect(s.status, CallServiceStatus.connecting);
      async.elapse(CallService.connectDeadline);
      expect(s.status, CallServiceStatus.idle);
      expect(to(_bob).last, 'call_end');
    });
  });

  test('F-37: the caller whose answered call never connects ends it too', () {
    fakeAsync((async) {
      final s = service();
      unawaited(s.startCall(recipientSnowchatId: _alice, alwaysRelay: false));
      async.elapse(const Duration(seconds: 2));
      final callId = s.callId!;
      signaling.push(signal('rtc_answer', _alice, callId));
      async.elapse(const Duration(seconds: 1));
      expect(s.status, CallServiceStatus.connecting);
      async.elapse(CallService.connectDeadline);
      expect(s.status, CallServiceStatus.idle);
      expect(streams.single.track.stopped, isTrue);
      expect(to(_alice).last, 'call_end');
    });
  });

  test('the call ended while its microphone or relay credentials were awaited: the next call is not touched',
      () async {
    for (final gateMic in [true, false]) {
      signaling = _Signaling();
      streams = [];
      pcs = [];
      micGate = gateMic ? Completer<void>() : null;
      turn = _Turn()..gate = gateMic ? null : Completer();
      final s = service();
      signaling.push(signal('call_invite', _alice, _callA));
      await settle();
      unawaited(s.acceptCall(localAlwaysRelay: false));
      await settle();
      signaling.push(signal('call_end', _alice, _callA, reason: 'ended'));
      await settle();
      signaling.push(signal('call_invite', _bob, _callB));
      await settle();
      expect(s.callId, _callB);

      if (gateMic) {
        micGate!.complete();
      } else {
        turn.gate!.completeError(StateError('503'));
      }
      await settle();
      expect(streams.single.track.stopped, isTrue);
      expect(pcs, isEmpty);
      expect(s.status, CallServiceStatus.incoming, reason: 'still ringing (gateMic: $gateMic)');
      expect(to(_bob), isEmpty);

      // The next call can be answered.
      micGate = null;
      turn.gate = null;
      await s.acceptCall(localAlwaysRelay: false);
      expect(s.status, CallServiceStatus.connecting);
      await s.endCall();
      await settle();
    }
  });
}
