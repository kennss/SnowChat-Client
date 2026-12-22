/// @file        call_peer_binding_test.dart
/// @description SC-36 / SC-51 / SC-43 in CallService (design 2026-11-30-audit-1130-fixes §1.1,
///              §2.5): a bound call takes signals only from its peer — a third account's offer,
///              answer, restart offer and call_end with the right call id change nothing; the
///              offerer applies no offer; before an invite binds the call, offers wait per sender
///              (only the inviter's slot survives the invite, slots expire after 60 s, unvouched
///              senders are evicted first); an unbound call_end closes only the windows of its call
///              id (narrowed Fix B) and leaves everything else alone; busy and recently-ended
///              replies go only to a known peer; the fingerprint key is the bound peer's, looked up
///              at the first check (after a pre-warm may have updated it) and pinned; retry
///              receipts are handled after the call ended; remote events run one at a time.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-01
/// @lastUpdated 2026-12-22 (the invite of an ended call opened later does not ring). Earlier 2026-12-15 (the signaling fake takes the wait arguments of a send (cancel, waitUntil, connectWait)). Earlier 2026-12-11 (R-03, F-27: an invite the organisation policy refused closes the windows of its call,
///              silently). Earlier 2026-12-06 (an unbound call_end that waited in the 1:1 queue carries its server time
///              to UnboundCallEnd.queuedAt — the time the missed-call row shows; §3.5-1)
///
/// @functions
///  - _Signaling: records sealed signaling, retry receipts and envelope-cache clears; pushes events
///  - _Turn: TurnCredentialManager stand-in
///  - _Pc: fake RTCPeerConnection — records remote descriptions, gathers in 100 ms
///  - main(): the cases
library;

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:pinenacl/ed25519.dart' as ed;
import 'package:snowchat/core/call/call_service.dart';
import 'package:snowchat/core/call/call_signaling.dart';
import 'package:snowchat/core/call/call_verification.dart';
import 'package:snowchat/core/call/callkit_manager.dart';
import 'package:snowchat/core/call/turn_credential_manager.dart';

class _Signaling extends Fake implements CallSignaling {
  final sent = <(String, String, Map<String, dynamic>)>[];
  final retryReceipts = <(String, String)>[];
  final _events = StreamController<CallSignalingEvent>.broadcast(sync: true);

  @override
  Stream<CallSignalingEvent> get onSignalingEvent => _events.stream;

  void push(CallSignalingEvent e) => _events.add(e);

  Iterable<(String, Map<String, dynamic>)> ofType(String type) =>
      sent.where((s) => s.$2 == type).map((s) => (s.$1, s.$3));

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
  Future<void> handleRetryReceipt(String envelopeHash, String fromSnowId) async =>
      retryReceipts.add((envelopeHash, fromSnowId));

  @override
  void clearProcessedEnvelopes() {}
}

class _Turn extends Fake implements TurnCredentialManager {
  @override
  void invalidate() {}

  @override
  Future<List<Map<String, dynamic>>> getIceServers() async => const [];
}

const _fp = 'AB:CD:EF:01:23:45:67:89:AB:CD:EF:01:23:45:67:89:'
    'AB:CD:EF:01:23:45:67:89:AB:CD:EF:01:23:45:67:89';

String _sdp(String tag) => 'v=0\r\no=- 1 2 IN IP4 127.0.0.1\r\n'
    'a=fingerprint:sha-256 $_fp\r\na=setup:actpass\r\na=x-tag:$tag\r\n';

class _Pc extends Fake implements RTCPeerConnection {
  final remote = <RTCSessionDescription>[];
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
  Future<RTCSessionDescription> createAnswer([Map<String, dynamic>? constraints]) async =>
      RTCSessionDescription(_sdp('answer'), 'answer');

  @override
  Future<RTCSessionDescription> createOffer([Map<String, dynamic>? constraints]) async =>
      RTCSessionDescription(_sdp('offer'), 'offer');

  @override
  Future<void> setLocalDescription(RTCSessionDescription description) async {
    _local = description;
    Timer(const Duration(milliseconds: 100), () {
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

const _peer = 'snow0123456789abcdef0123456789abcdef'; // A, the call's peer
const _stranger = 'snowfedcba9876543210fedcba9876543210'; // M, not vouched
const _friend = 'snow1111111111111111111111111111aaaa'; // V, vouched
const _callId = '6f1c2b8e-1d2a-4c3b-9e8f-0a1b2c3d4e5f';
const _otherCall = '7a2d3c9f-2e3b-4d4c-8f90-1b2c3d4e5f60';
const _window = '0c9d8e7f-6a5b-4c3d-8e2f-1a0b9c8d7e6f';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final mySeed = Uint8List.fromList(List.filled(32, 7));
  final peerSeed = Uint8List.fromList(List.filled(32, 5));
  final strangerSeed = Uint8List.fromList(List.filled(32, 9));
  Uint8List keyOf(Uint8List seed) =>
      Uint8List.fromList(ed.SigningKey(seed: seed).verifyKey.asTypedList);

  late _Signaling signaling;
  late List<CallServiceEvent> events;
  late List<UnboundCallEnd> unbound;
  late List<SystemCallWindow> windows;
  late Map<String, Uint8List> keys;
  late Map<String, int> keyLookups;
  Completer<void>? windowsGate;
  _Pc? pc;

  CallService service() {
    signaling = _Signaling();
    events = [];
    unbound = [];
    windows = [];
    keys = {_peer: keyOf(peerSeed), _stranger: keyOf(strangerSeed)};
    keyLookups = {};
    windowsGate = null;
    pc = null;
    final s = CallService(
      signaling: signaling,
      turnManager: _Turn(),
      fingerprintSigningSeed: () => mySeed,
      peerFingerprintKey: (id) async {
        keyLookups[id] = (keyLookups[id] ?? 0) + 1;
        return keys[id];
      },
      peerConnectionFactory: (config, _) async => pc = _Pc(),
      isVouched: (id) async => id == _friend,
      systemCallWindows: () async {
        final gate = windowsGate;
        if (gate != null) await gate.future;
        return List.of(windows);
      },
    );
    s.events.listen(events.add);
    s.unboundEnds.listen(unbound.add);
    return s;
  }

  CallSignalingEvent signal(
    String type,
    String from, {
    String callId = _callId,
    Uint8List? signWith,
    bool restart = false,
    String? reason,
    String tag = 'remote',
    DateTime? queuedAt,
  }) {
    final sdp = _sdp(tag);
    return CallSignalingEvent(
      type: type,
      senderSnowchatId: from,
      data: {
        'callId': callId,
        if (type == 'rtc_offer' || type == 'rtc_answer') 'sdp': sdp,
        if (signWith != null)
          ...CallVerification.signatureField(
              callId: callId, sdp: sdp, signingKeySeed: signWith),
        if (restart) 'restart': true,
        'reason': ?reason,
      },
      timestamp: DateTime.now().toIso8601String(),
      queuedAt: queuedAt,
    );
  }

  void attach(FakeAsync async, CallService s, {required bool offerer}) {
    unawaited(s.attachCallForTest(
        callId: _callId, remoteSnowchatId: _peer, offerer: offerer));
    async.flushMicrotasks();
  }

  group('a bound call takes signals only from its peer (SC-36)', () {
    test("a third account's offer, restart offer and call_end with the right call id "
        'change nothing', () {
      fakeAsync((async) {
        final s = service();
        attach(async, s, offerer: false);
        signaling.push(signal('rtc_offer', _stranger, signWith: strangerSeed));
        signaling.push(signal('rtc_offer', _stranger,
            signWith: strangerSeed, restart: true));
        signaling.push(signal('call_end', _stranger, reason: 'ended'));
        async.elapse(const Duration(seconds: 2));
        expect(pc!.remote, isEmpty);
        expect(signaling.sent, isEmpty, reason: 'no answer, no end, no reply');
        expect(s.status, CallServiceStatus.connecting);
        expect(keyLookups, isEmpty, reason: 'no key looked up for them');
      });
    });

    test("a third account's answer is ignored; the peer's is applied", () {
      fakeAsync((async) {
        final s = service();
        attach(async, s, offerer: true);
        signaling.push(signal('rtc_answer', _stranger, signWith: strangerSeed));
        async.elapse(const Duration(seconds: 1));
        expect(pc!.remote, isEmpty);
        signaling.push(signal('rtc_answer', _peer, signWith: peerSeed));
        async.elapse(const Duration(seconds: 1));
        expect(pc!.remote.single.type, 'answer');
        expect(s.status, CallServiceStatus.connecting);
      });
    });

    test('the offerer applies no offer from its peer (restart or not)', () {
      fakeAsync((async) {
        final s = service();
        attach(async, s, offerer: true);
        signaling.push(signal('rtc_offer', _peer, signWith: peerSeed));
        signaling.push(signal('rtc_offer', _peer, signWith: peerSeed, restart: true));
        async.elapse(const Duration(seconds: 2));
        expect(pc!.remote, isEmpty);
        expect(signaling.ofType('rtc_answer'), isEmpty);
      });
    });

    test("the answerer answers its peer's offer — to the peer", () {
      fakeAsync((async) {
        final s = service();
        attach(async, s, offerer: false);
        signaling.push(signal('rtc_offer', _peer, signWith: peerSeed));
        async.elapse(const Duration(seconds: 2));
        expect(pc!.remote.single.type, 'offer');
        expect(signaling.ofType('rtc_answer').single.$1, _peer);
      });
    });

    test("the peer's call_end ends the call", () {
      fakeAsync((async) {
        final s = service();
        attach(async, s, offerer: false);
        signaling.push(signal('call_end', _peer, reason: 'ended'));
        async.elapse(const Duration(seconds: 1));
        expect(events.last.status, CallServiceStatus.ended);
        expect(s.status, CallServiceStatus.idle);
      });
    });
  });

  group('fingerprint key (SC-36 / SC-51)', () {
    test("the bound peer's key, looked up at the first check and pinned", () {
      fakeAsync((async) {
        final s = service();
        // The record holds an old key when the call is bound; a pre-warm
        // updates it before the first SDP (the peer reinstalled).
        keys[_peer] = keyOf(strangerSeed);
        attach(async, s, offerer: true);
        keys[_peer] = keyOf(peerSeed);
        signaling.push(signal('rtc_answer', _peer, signWith: peerSeed));
        async.elapse(const Duration(seconds: 1));
        expect(pc!.remote.single.type, 'answer', reason: 'the first call succeeds');
        expect(keyLookups[_peer], 1);
      });
    });

    test('a non-canonical signature (S >= L) is refused and the call ends', () {
      fakeAsync((async) {
        final s = service();
        attach(async, s, offerer: true);
        final e = signal('rtc_answer', _peer, signWith: peerSeed);
        // S + L: the same signature to TweetNaCl, refused by the strict check.
        final sig = Uint8List.fromList(
            base64Decode(e.data['fpSig'] as String));
        _addL(sig);
        e.data['fpSig'] = base64Encode(sig);
        signaling.push(e);
        async.elapse(const Duration(seconds: 1));
        expect(pc!.remote, isEmpty);
        expect(signaling.ofType('call_end').single.$2['reason'], 'failed');
        expect(s.status, CallServiceStatus.idle);
      });
    });
  });

  group('offers before the invite (SC-36)', () {
    test('M offer → A offer → A invite: only A\'s offer is kept for the accept', () {
      fakeAsync((async) {
        final s = service();
        signaling.push(signal('rtc_offer', _stranger, tag: 'm'));
        signaling.push(signal('rtc_offer', _peer, tag: 'a'));
        async.flushMicrotasks();
        expect(s.bufferedOfferOf(_stranger), isNotNull);
        signaling.push(signal('call_invite', _peer));
        async.flushMicrotasks();
        expect(s.status, CallServiceStatus.incoming);
        expect(s.bufferedOfferOf(_stranger), isNull);
        expect(s.bufferedOfferOf(_peer)!.data['sdp'], contains('x-tag:a'));
      });
    });

    test("A offer → M call_end → A invite: A's offer is still there", () {
      fakeAsync((async) {
        final s = service();
        signaling.push(signal('rtc_offer', _peer, tag: 'a'));
        signaling.push(signal('call_end', _stranger, callId: _otherCall));
        signaling.push(signal('call_invite', _peer));
        async.flushMicrotasks();
        expect(s.status, CallServiceStatus.incoming);
        expect(s.bufferedOfferOf(_peer), isNotNull);
        expect(unbound, isEmpty);
      });
    });

    test('a slot expires after 60 s', () {
      fakeAsync((async) {
        final s = service();
        signaling.push(signal('rtc_offer', _peer));
        async.elapse(CallService.offerBufferTtl - const Duration(seconds: 1));
        expect(s.bufferedOfferOf(_peer), isNotNull);
        async.elapse(const Duration(seconds: 2));
        expect(s.bufferedOfferOf(_peer), isNull);
      });
    });

    test("five unknown senders cannot push out a vouched sender's slot", () {
      fakeAsync((async) {
        final s = service();
        signaling.push(signal('rtc_offer', _friend));
        for (var i = 0; i < 5; i++) {
          signaling.push(signal('rtc_offer', 'snow${'0' * 31}$i'));
        }
        async.flushMicrotasks();
        expect(s.bufferedOfferOf(_friend), isNotNull);
        expect(s.bufferedOfferOf('snow${'0' * 31}0'), isNull,
            reason: 'the oldest unknown one went');
        expect(s.bufferedOfferOf('snow${'0' * 31}4'), isNotNull);
      });
    });
  });

  group('unbound call_end — narrowed Fix B (SC-36)', () {
    test('R-03 (F-27): an invite the organisation policy refused closes the windows of its call — no missed '
        'call, nothing sent, no state', () {
      fakeAsync((async) {
        final s = service();
        windows.addAll(const [
          SystemCallWindow(windowId: _window, callId: _callId, accepted: false),
          SystemCallWindow(
              windowId: '11111111-2222-4333-8444-555555555555',
              callId: _otherCall,
              accepted: false),
        ]);
        signaling.push(CallSignalingEvent(
          type: 'call_invite',
          senderSnowchatId: _friend,
          data: const {'callId': _callId},
          timestamp: DateTime.now().toIso8601String(),
          orgRefused: true,
        ));
        async.flushMicrotasks();
        expect(unbound.single.windowIds, [_window]);
        expect(unbound.single.missedCall, isFalse, reason: 'even for a vouched caller');
        expect(events, isEmpty);
        expect(s.status, CallServiceStatus.idle);
        expect(signaling.sent, isEmpty);
      });
    });

    test('an unknown account, any call id: no window touched, buffer and state kept', () {
      fakeAsync((async) {
        final s = service();
        windows.add(const SystemCallWindow(
            windowId: _window, callId: _callId, accepted: false));
        signaling.push(signal('rtc_offer', _peer));
        signaling.push(signal('call_end', _stranger, callId: _otherCall));
        async.flushMicrotasks();
        expect(unbound, isEmpty);
        expect(events, isEmpty);
        expect(s.bufferedOfferOf(_peer), isNotNull);
      });
    });

    test("the ringing window's call id: that window only; a late invite of that call "
        'does not ring', () {
      fakeAsync((async) {
        final s = service();
        windows.addAll(const [
          SystemCallWindow(windowId: _window, callId: _callId, accepted: false),
          SystemCallWindow(
              windowId: '11111111-2222-4333-8444-555555555555',
              callId: _otherCall,
              accepted: false),
        ]);
        signaling.push(signal('call_end', _stranger, reason: 'ended'));
        async.flushMicrotasks();
        expect(unbound.single.windowIds, [_window]);
        expect(unbound.single.missedCall, isTrue);
        expect(events, isEmpty, reason: 'no _cleanup, no state change');
        // A resumed accept injects the invite of that call afterwards.
        signaling.push(signal('call_invite', _stranger));
        async.flushMicrotasks();
        expect(s.status, CallServiceStatus.idle);
        expect(signaling.sent, isEmpty, reason: 'no reply to an unknown account');
      });
    });

    test('no window and no vouched sender: the invite of that call, opened later, does not ring for five minutes', () {
      fakeAsync((async) {
        final s = service();
        signaling.push(signal('call_end', _stranger, reason: 'ended'));
        async.flushMicrotasks();
        expect(unbound, isEmpty);
        async.elapse(const Duration(minutes: 4, seconds: 55));
        signaling.push(signal('call_invite', _stranger));
        async.flushMicrotasks();
        expect(s.status, CallServiceStatus.idle);
      });
    });

    test('a vouched sender whose window is already gone: only the missed-call row', () {
      fakeAsync((async) {
        service();
        signaling.push(signal('call_end', _friend, reason: 'ended'));
        async.flushMicrotasks();
        expect(unbound.single.windowIds, isEmpty);
        expect(unbound.single.missedCall, isTrue);
        expect(unbound.single.queuedAt, isNull, reason: 'a live call_end');
      });
    });

    test('a queued call_end (e.g. after a wait before the first unlock) carries the '
        "server's time to the missed-call row", () {
      fakeAsync((async) {
        service();
        final queued = DateTime.utc(2026, 12, 6, 13, 40, 5);
        signaling.push(signal('call_end', _friend, reason: 'timeout', queuedAt: queued));
        async.flushMicrotasks();
        expect(unbound.single.windowIds, isEmpty);
        expect(unbound.single.missedCall, isTrue);
        expect(unbound.single.queuedAt, queued);
      });
    });

    test('a call bound while the window list was read takes the bound rules', () {
      fakeAsync((async) {
        final s = service();
        windowsGate = Completer<void>();
        signaling.push(signal('call_end', _peer, reason: 'ended'));
        async.flushMicrotasks();
        // The invite of the same call arrives meanwhile — queued behind it.
        s.handleIncomingInvite(
            callId: _callId, callerSnowchatId: _peer, remoteWantsRelay: false);
        windowsGate!.complete();
        async.flushMicrotasks();
        expect(unbound, isEmpty);
        expect(events.last.status, CallServiceStatus.ended,
            reason: "the peer's end of the bound call");
      });
    });

    test('remote events run one at a time, in order', () {
      fakeAsync((async) {
        final s = service();
        windowsGate = Completer<void>();
        signaling.push(signal('call_end', _stranger, callId: _otherCall));
        signaling.push(signal('call_invite', _peer));
        async.flushMicrotasks();
        expect(s.status, CallServiceStatus.idle,
            reason: 'the invite waits behind the end being handled');
        var settled = false;
        unawaited(s.remoteEventsSettled().then((_) => settled = true));
        windowsGate!.complete();
        async.flushMicrotasks();
        expect(s.status, CallServiceStatus.incoming);
        expect(settled, isTrue);
      });
    });
  });

  group('automatic replies only to a known peer (SC-43 §2.5-6)', () {
    test('busy: not to an unknown account; to a vouched one; to the call\'s own peer', () {
      fakeAsync((async) {
        final s = service();
        attach(async, s, offerer: false);
        signaling.push(signal('call_invite', _stranger, callId: _otherCall));
        async.flushMicrotasks();
        expect(signaling.ofType('call_end'), isEmpty);
        signaling.push(signal('call_invite', _friend, callId: _otherCall));
        async.flushMicrotasks();
        expect(signaling.ofType('call_end').single.$1, _friend);
        expect(signaling.ofType('call_end').single.$2['reason'], 'busy');
        signaling.push(signal('call_invite', _peer, callId: _otherCall));
        async.flushMicrotasks();
        expect(signaling.ofType('call_end').last.$1, _peer);
        expect(s.status, CallServiceStatus.connecting, reason: 'the call goes on');
      });
    });

    test('an invite for a call that just ended: call_end only to a vouched account', () {
      fakeAsync((async) {
        final s = service();
        s.handleIncomingInvite(
            callId: _callId, callerSnowchatId: _friend, remoteWantsRelay: false);
        signaling.push(signal('call_end', _friend, reason: 'ended'));
        async.flushMicrotasks();
        signaling.sent.clear();
        signaling.push(signal('call_invite', _friend));
        async.flushMicrotasks();
        expect(signaling.ofType('call_end').single.$2['reason'], 'ended');

        final t = service();
        t.handleIncomingInvite(
            callId: _callId, callerSnowchatId: _stranger, remoteWantsRelay: false);
        signaling.push(signal('call_end', _stranger, reason: 'ended'));
        async.flushMicrotasks();
        signaling.sent.clear();
        signaling.push(signal('call_invite', _stranger));
        async.flushMicrotasks();
        expect(signaling.sent, isEmpty);
      });
    });
  });

  test('a retry receipt after the call ended is still handled (call_end resend)', () {
    fakeAsync((async) {
      final s = service();
      attach(async, s, offerer: true);
      unawaited(s.endCall());
      async.elapse(const Duration(seconds: 1));
      expect(s.status, CallServiceStatus.idle);
      signaling.push(CallSignalingEvent(
        type: 'retry_receipt',
        senderSnowchatId: _peer,
        data: const {'envelopeHash': 'ab12'},
        timestamp: '',
      ));
      async.flushMicrotasks();
      expect(signaling.retryReceipts, [('ab12', _peer)]);
    });
  });

  test('isCallPeer: the peer of an outgoing / connecting / active call only', () {
    fakeAsync((async) {
      final s = service();
      s.handleIncomingInvite(
          callId: _callId, callerSnowchatId: _peer, remoteWantsRelay: false);
      expect(s.isCallPeer(_peer), isFalse, reason: 'ringing does not count');
      final t = service();
      attach(async, t, offerer: true);
      expect(t.isCallPeer(_peer), isTrue);
      expect(t.isCallPeer(_stranger), isFalse);
    });
  });
}

/// Adds the Ed25519 group order L to the scalar half (bytes 32..63, little
/// endian) of [sig] in place.
void _addL(Uint8List sig) {
  const l = [
    0xed, 0xd3, 0xf5, 0x5c, 0x1a, 0x63, 0x12, 0x58, 0xd6, 0x9c, 0xf7, 0xa2,
    0xde, 0xf9, 0xde, 0x14, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
    0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x10,
  ];
  var carry = 0;
  for (var i = 0; i < 32; i++) {
    final v = sig[32 + i] + l[i] + carry;
    sig[32 + i] = v & 0xff;
    carry = v >> 8;
  }
}
