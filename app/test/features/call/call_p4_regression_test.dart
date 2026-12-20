/// @file        call_p4_regression_test.dart
/// @description Regression tests of the P4 integration review (design 2026-12-18-native-callkit-design.md §8.1 "P4
///              통합 리뷰 반영", D-20, D-22, D-25): adversarial sequences on CallNotifier / CallService with the plugin
///              records modelled as flutter_native_callkit keeps them — a record the user declined or that a reset
///              ended is a tombstone (no longer a window), the record id is the call id on both platforms. Covers
///              R-1 (a decline during the ring-time read), F-3 / L-1 (D-22 as one rule: a reset of a call that only
///              rang is its ring timeout, read or not; of an answered call 'failed'), F-2 (DR-8 by the record's
///              answered flag), F-4 (D-20 forced mute), R-4 (a replayed Android cold decline), M-1 (each result of
///              the incoming report), L-2 (an accept that waited too long for the passcode ends its call), L-4 (the
///              busy tone's record ends before a new outgoing call) and L-5 (timers cancelled in dispose).
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-19
/// @lastUpdated 2026-12-19 (review round 5: the signaling fake's injectEnvelope hands the read event to onRead. Renamed from call_p4_review_test.dart — the review's failing cases are fixed and kept as
///              regression tests; M-1, L-2, L-4, L-5 and the rest of F-4 added. Review round 2 merged from
///              call_p4_review2_test.dart: a report with no record (failed) is never the in-app screen and an in-app
///              Accept the plugin refuses fails the call (N-1 / R2-1); every plugin end of a ringing record ends the
///              call once, also with a pending end running (N-2 / R2-2); the I-1 read of a record with no system UI
///              (N-3 / R2-3); the V3 ring (N-4); the busy tail before an incoming report (N-5); 'failed' for an
///              answered record ended as failed (N-6); no missed-call row at the caller for its own ended call (R2-4);
///              the passcode wait keeps its first deadline and an accept during the ended screen (dynamic N-1, N-2))
///
/// @functions
///  - _Signaling: reads an "envelope" (the test's own name for an event) onto the signaling stream; parseEnvelope too;
///    push(event) — a signal on the socket
///  - _Service: a CallService whose accept is recorded instead of run
///  - _Pending: the server's pending lists — one-shot, 410 once taken, an answer the test may hold back
///  - _Gate: a CallAcceptGate the test opens
///  - _Transport: a NativeCallKitTransport for the real CallKitManager (records, wire events, refusals)
///  - _MuteService: a CallService fake that keeps the track mute
///  - _Pc / _Sessions / _StartSignaling / _BusyCallKit: the CallService rig of L-4
///  - _Ringer: an InAppRinger that records start / stop and the order against the plugin's answer
///  - main(): the cases
library;

import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_native_callkit/flutter_native_callkit.dart' hide CallState;
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:snowchat/core/audio/in_app_ringer.dart';
import 'package:snowchat/core/call/call_service.dart';
import 'package:snowchat/core/call/call_signaling.dart';
import 'package:snowchat/core/call/callkit_manager.dart';
import 'package:snowchat/core/call/turn_credential_manager.dart';
import 'package:snowchat/core/crypto/signal_session_manager.dart';
import 'package:snowchat/features/call/providers/call_provider.dart';

import 'fake_call_kit.dart';

const _alice = 'snow0123456789abcdef0123456789abcdef';
const _callA = '6f1c2b8e-1d2a-4c3b-9e8f-0a1b2c3d4e5f';
const _callB = '8b3e4d0a-3f4c-4e5d-9a01-2c3d4e5f6071';

CallSignalingEvent _invite(String from, String callId) => CallSignalingEvent(
      type: 'call_invite',
      senderSnowchatId: from,
      data: {'callId': callId},
      timestamp: '',
    );

class _Signaling extends Fake implements CallSignaling {
  final sent = <(String, String, Map<String, dynamic>)>[];
  final _events = StreamController<CallSignalingEvent>.broadcast(sync: true);
  final envelopes = <String, CallSignalingEvent>{};

  @override
  Stream<CallSignalingEvent> get onSignalingEvent => _events.stream;

  /// A signal that arrives on the socket.
  void push(CallSignalingEvent e) => _events.add(e);

  @override
  Future<void> injectEnvelope(
    String envelopeBase64, {
    DateTime? queuedAt,
    void Function(CallSignalingEvent event)? onRead,
  }) async {
    final event = envelopes[envelopeBase64];
    if (event == null) throw StateError('unreadable');
    onRead?.call(event);
    _events.add(event);
  }

  @override
  Future<CallSignalingEvent?> parseEnvelope(String envelopeBase64) async => envelopes[envelopeBase64];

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

class _Turn extends Fake implements TurnCredentialManager {}

class _Service extends CallService {
  _Service(_Signaling signaling, Future<List<SystemCallWindow>> Function() windows, {bool vouched = true})
      : super(
          signaling: signaling,
          turnManager: _Turn(),
          systemCallWindows: windows,
          isVouched: (_) async => vouched,
        );

  int accepts = 0;

  @override
  Future<void> acceptCall({required bool localAlwaysRelay}) async => accepts++;
}

class _Pending {
  final lists = <String, List<String>>{};
  final fetches = <String>[];
  Completer<void>? hold;

  Future<List<String>?> take(String id) async {
    fetches.add(id);
    final h = hold;
    if (h != null) {
      hold = null;
      await h.future;
    }
    return lists.remove(id);
  }
}

class _Gate implements CallAcceptGate {
  _Gate({required this.wait});

  bool wait;
  final _waiting = <void Function()>[];

  @override
  Future<bool> mustWaitForUnlock() async => wait;

  @override
  void Function() whenUnlocked(void Function() onOpen) {
    _waiting.add(onOpen);
    return () => _waiting.remove(onOpen);
  }

  int get waiting => _waiting.length;
}

class _Rig {
  _Rig(this.notifier, this.service, this.signaling, this.callKit, this.pending, this.socket);
  final CallNotifier notifier;
  final _Service service;
  final _Signaling signaling;
  final FakeCallKitManager callKit;
  final _Pending pending;
  final StreamController<bool> socket;
  bool socketUp = true;
}

/// N-4: the V3 ring, recorded in [log] — shared with the plugin's calls when
/// the test passes them.
class _Ringer implements InAppRinger {
  _Ringer(this.log);
  final List<String> log;
  bool on = false;

  /// Runs when the ring stops (the test reads what the plugin was asked by then).
  void Function()? onStop;

  @override
  Future<void> start() async {
    on = true;
    log.add('ring');
  }

  @override
  Future<void> stop() async {
    on = false;
    log.add('silence');
    onStop?.call();
  }
}

/// A transport for the real CallKitManager.
class _Transport implements NativeCallKitTransport {
  final wire = StreamController<Object?>.broadcast();
  final calls = <(String, Map<String, Object?>?)>[];
  List<Map<String, Object?>> records = [];

  /// Runs instead of the default answer for a method (may throw).
  final handlers = <String, FutureOr<Object?> Function(Map<String, Object?>?)>{};

  @override
  Stream<Object?> get wireEvents => wire.stream;

  @override
  Future<Object?> invoke(String method, [Map<String, Object?>? arguments]) async {
    calls.add((method, arguments));
    final h = handlers[method];
    if (h != null) return await h(arguments);
    return method == 'calls' ? records : null;
  }

  List<Map<String, Object?>?> argsOf(String method) => [for (final c in calls) if (c.$1 == method) c.$2];
}

Map<String, Object?> _record({
  required String state,
  String direction = 'incoming',
  bool systemUi = true,
  bool answered = false,
  bool muted = false,
  int seq = 1,
  String? cause,
  List<String> pendingAcks = const [],
}) =>
    {
      'id': _callA,
      'direction': direction,
      'state': state,
      'systemUi': systemUi,
      'answered': answered,
      'muted': muted,
      'audioActive': true,
      'route': 'receiver',
      'seq': seq,
      'cause': cause,
      'extra': <String, String>{},
      'pendingAcks': pendingAcks,
    };

class _MuteService extends Fake implements CallService {
  final _events = StreamController<CallServiceEvent>.broadcast();
  bool _muted = false;
  CallServiceStatus _status = CallServiceStatus.idle;
  String? _current;

  @override
  Stream<CallServiceEvent> get events => _events.stream;
  @override
  Stream<CallSasEvent> get sasEvents => const Stream.empty();
  @override
  Stream<bool> get reconnectingEvents => const Stream.empty();
  @override
  Stream<UnboundCallEnd> get unboundEnds => const Stream.empty();
  @override
  CallServiceStatus get status => _status;
  @override
  String? get callId => _current;
  @override
  bool get isMuted => _muted;
  @override
  void setMuted(bool muted) => _muted = muted;

  void emit(CallServiceStatus status, String callId) {
    _status = status;
    _current = callId;
    _events.add(CallServiceEvent(status: status, callId: callId, remoteSnowchatId: _alice));
  }
}

/// L-4 rig: a peer connection that does nothing.
class _Pc extends Fake implements RTCPeerConnection {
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
  Future<void> close() async {}
}

class _IceTurn extends Fake implements TurnCredentialManager {
  @override
  Future<List<Map<String, dynamic>>> getIceServers() async => const [];
}

/// L-4 rig: a session that sent to the peer a moment ago (no pre-warm).
class _Sessions extends Fake implements SignalSessionManager {
  @override
  DateTime? lastEncryptTimestamp(String snowId) => DateTime.now();
}

/// L-4 rig: signaling whose events the test pushes.
class _StartSignaling extends Fake implements CallSignaling {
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

/// L-4 rig: the plugin holds one call at a time (I-2) — a start while another
/// record is live is refused busy (startOutgoing answers false).
class _BusyCallKit extends FakeCallKitManager {
  final live = <String>{};

  @override
  Future<bool> startOutgoing({required String callId, required String calleeName}) async {
    final ok = await super.startOutgoing(callId: callId, calleeName: calleeName);
    if (live.any((id) => id != callId)) return false;
    live.add(callId);
    return ok;
  }

  @override
  Future<void> endCall(String callId, {CallEndCause cause = CallEndCause.endedByApp}) async {
    live.remove(callId);
    await super.endCall(callId, cause: cause);
  }
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
  });
  tearDown(() => debugDefaultTargetPlatformOverride = null);

  _Rig rig({bool socketUp = true, bool vouched = true, _Gate? gate, InAppRinger? ringer}) {
    final signaling = _Signaling();
    final callKit = FakeCallKitManager();
    final pending = _Pending();
    final socket = StreamController<bool>.broadcast(sync: true);
    final service = _Service(signaling, callKit.systemCallWindows, vouched: vouched);
    late final _Rig r;
    final notifier = CallNotifier(
      callService: service,
      callKitManager: callKit,
      showCallerNameOnSystemUi: () async => true,
      acceptGate: gate,
      socketConnection: socket.stream,
      socketConnected: () => r.socketUp,
      takePendingEnvelopes: pending.take,
      pendingSignaling: () => signaling,
      inAppRinger: ringer,
    );
    r = _Rig(notifier, service, signaling, callKit, pending, socket);
    r.socketUp = socketUp;
    signaling.envelopes['inviteA'] = _invite(_alice, _callA);
    // The record id is the call id on both platforms (design §8).
    pending.lists[_callA] = ['inviteA'];
    return r;
  }

  /// The user declines on the system UI: the plugin's record becomes a
  /// tombstone — systemCallWindows() no longer lists it — and its CallEnded
  /// (declinedByUser) reaches the app as a decline.
  void userDeclines(FakeCallKitManager ck, String id) {
    ck.windows.removeWhere((w) => w.windowId == id);
    ck.emit(CallKitAction.decline, id);
  }

  for (final platform in [TargetPlatform.iOS, TargetPlatform.android]) {
    test('R-1 (${platform.name}): a decline while the ring-time read runs tells the caller', () {
      fakeAsync((async) {
        debugDefaultTargetPlatformOverride = platform;
        final r = rig();
        // A report of an id the user already declined is refused by the plugin.
        r.callKit.incomingResult = SystemIncomingResult.alreadyEnded;
        final answer = Completer<void>();
        r.pending.hold = answer;
        r.callKit.show(_callA, _callA); // the push's record, id = call id
        async.flushMicrotasks();
        expect(r.pending.fetches, [_callA], reason: 'the ring-time read started');

        userDeclines(r.callKit, _callA);
        async.flushMicrotasks();
        answer.complete();
        async.flushMicrotasks();
        final statusAfterDecline = r.service.status;
        // Past the app's own ring backstop (CallService.incomingRingTimeout).
        async.elapse(const Duration(seconds: 45));

        expect(r.signaling.sent.map((e) => (e.$1, e.$2, e.$3['reason'])),
            [(_alice, 'call_end', 'declined')],
            reason: 'the caller is told the user declined');
        expect(statusAfterDecline, isNot(CallServiceStatus.incoming),
            reason: 'the declined call does not stay ringing in the app');
      });
    });
  }

  for (final vouched in [true, false]) {
    test('R-2 / F-3 (iOS, D-22, vouched $vouched): a reset of a ringing window whose invite is unread is its ring timeout', () {
      fakeAsync((async) {
        final r = rig(socketUp: false, vouched: vouched); // no ring-time read
        r.callKit.show(_callA, _callA);
        async.flushMicrotasks();
        expect(r.notifier.state.status, CallStatus.idle);

        // providerDidReset: every record a tombstone with cause reset.
        r.callKit.emit(CallKitAction.reset, _callA, cause: CallKitEndCause.reset);
        async.flushMicrotasks();

        expect(r.pending.fetches, [_callA], reason: 'the pending envelope is fetched, as the timeout path does');
        expect(r.signaling.sent.map((e) => (e.$1, e.$2, e.$3['reason'])),
            vouched ? [(_alice, 'call_end', 'timeout')] : isEmpty,
            reason: 'SC-43: the ring-timeout rule — only a vouched caller is told');
        expect(r.callKit.endings, contains((_callA, CallEndCause.unanswered)));
      });
    });

    test('R-2b / F-3 (iOS, D-22, vouched $vouched): the same reset after the ring-time read — the same rule', () {
      fakeAsync((async) {
        final r = rig(vouched: vouched);
        r.callKit.show(_callA, _callA);
        async.flushMicrotasks();
        expect(r.notifier.state.status, CallStatus.incoming);
        r.callKit.emit(CallKitAction.reset, _callA, cause: CallKitEndCause.reset);
        async.flushMicrotasks();
        expect(r.signaling.sent.map((e) => (e.$1, e.$2, e.$3['reason'])),
            vouched ? [(_alice, 'call_end', 'timeout')] : isEmpty);
        expect(r.notifier.state.endedReason, 'timeout');
        async.elapse(const Duration(seconds: 4));
      });
    });
  }

  test('F-3 (iOS, D-22): a reset of an answered window whose invite is unread tells the caller failed', () {
    fakeAsync((async) {
      final r = rig(socketUp: false, vouched: false);
      r.callKit.show(_callA, _callA);
      async.flushMicrotasks();
      r.callKit.emit(CallKitAction.reset, _callA, answered: true, cause: CallKitEndCause.reset);
      async.flushMicrotasks();
      expect(r.signaling.sent.map((e) => (e.$1, e.$2, e.$3['reason'])), [(_alice, 'call_end', 'failed')],
          reason: 'not an automatic end: told whether vouched or not');
    });
  });

  test('R-5 / F-2 (iOS): the user ends a call answered on the system UI whose answer event this notifier never heard', () {
    fakeAsync((async) {
      final r = rig();
      r.callKit.show(_callA, _callA);
      async.flushMicrotasks();
      expect(r.notifier.state.status, CallStatus.incoming, reason: 'read while it rang (I-1)');
      // Answered while another CallNotifier instance listened: the accept
      // went to the notifier before a callProvider rebuild (sealed sender not
      // ready → rememberPendingNonce → rebuild), so this instance never heard
      // it; the plugin's record says answered.
      r.callKit.windows[0] = const SystemCallWindow(windowId: _callA, callId: _callA, accepted: true);
      // The user hangs up on the system UI: CallEnded(endedByUser, answered: true).
      r.callKit.emit(CallKitAction.ended, _callA, answered: true, cause: CallKitEndCause.endedByUser);
      async.flushMicrotasks();
      final statusAfterEnd = r.service.status;
      async.elapse(const Duration(seconds: 45));
      expect(r.signaling.sent.map((e) => (e.$1, e.$2, e.$3['reason'])),
          [(_alice, 'call_end', 'declined')],
          reason: 'the plugin says the user ended an answered call (endedByUser) — the caller is told now');
      expect(statusAfterEnd, isNot(CallServiceStatus.incoming));
    });
  });

  test('R-3 (iOS, D-20): a mute CallKit refuses still mutes the track (through the real facade)', () async {
    final transport = _Transport();
    NativeCallKit.transport = transport;
    var seq = 3;
    transport.records = [_record(state: 'active', answered: true, seq: seq)];
    // ProviderController.setMuted refused path: the reply fails first, then
    // the plugin posts MuteChanged with the value the call really has (X-06).
    transport.handlers['setMuted'] = (args) {
      seq++;
      scheduleMicrotask(() => transport.wire.add(
          {'kind': 'muteChanged', 'id': _callA, 'seq': seq, 'muted': false}));
      throw const CallKitException(CallKitErrorCode.platformRefused);
    };
    final manager = CallKitManager();
    final service = _MuteService();
    final notifier = CallNotifier(callService: service, callKitManager: manager);
    service.emit(CallServiceStatus.connecting, _callA);
    service.emit(CallServiceStatus.active, _callA);
    await pumpEventQueue();
    expect(notifier.state.callId, _callA);

    await notifier.toggleMute();
    await pumpEventQueue();
    expect(transport.argsOf('setMuted').single, {'id': _callA, 'muted': true});
    expect(service.isMuted, isTrue,
        reason: 'D-20: a refused mute leaves the track muted (the safe side) — the plugin echo of the '
            'unchanged record value must not undo it');
    expect(notifier.state.isMuted, isTrue);
    notifier.dispose();
    await manager.dispose();
    await transport.wire.close();
  });

  test('R-4 (Android, real facade): a cold decline replayed and read from the records sends one call_end', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    final transport = _Transport();
    NativeCallKit.transport = transport;
    transport.records = [
      _record(state: 'ended', cause: 'declinedByUser', pendingAcks: ['ended']),
    ];
    final manager = CallKitManager();
    final signaling = _Signaling();
    final pending = _Pending();
    signaling.envelopes['inviteA'] = _invite(_alice, _callA);
    pending.lists[_callA] = ['inviteA'];
    final service = _Service(signaling, manager.systemCallWindows);
    final notifier = CallNotifier(
      callService: service,
      callKitManager: manager,
      socketConnection: const Stream.empty(),
      socketConnected: () => true,
      takePendingEnvelopes: pending.take,
      pendingSignaling: () => signaling,
    );
    // The hub replays the end to the engine as it attaches.
    transport.wire.add({
      'kind': 'ended', 'id': _callA, 'seq': 2, 'cause': 'declinedByUser', 'answered': false,
      'extra': {'pushNonce': '0c9d8e7f-6a5b-4c3d-8e2f-1a0b9c8d7e6f'},
    });
    await pumpEventQueue();
    await pumpEventQueue();
    expect(pending.fetches, [_callA]);
    expect(signaling.sent.map((e) => (e.$1, e.$2, e.$3['reason'])), [(_alice, 'call_end', 'declined')]);
    expect(transport.argsOf('acknowledge').where((a) => a!['kind'] == 'ended').length, greaterThanOrEqualTo(1));
    notifier.dispose();
    await manager.dispose();
    await transport.wire.close();
  });
  group('M-1: every result of the incoming report ends or shows the call', () {
    (CallNotifier, _Service, _Signaling, FakeCallKitManager) ringing(FakeAsync async, SystemIncomingResult report,
        {bool vouched = true}) {
      final r = rig(socketUp: false, vouched: vouched);
      r.callKit.incomingResult = report;
      r.service.handleIncomingInvite(callId: _callA, callerSnowchatId: _alice, remoteWantsRelay: false);
      async.flushMicrotasks();
      return (r.notifier, r.service, r.signaling, r.callKit);
    }

    test('busy: the caller hears busy (vouched only), nothing is kept, no in-app screen', () {
      fakeAsync((async) {
        final (notifier, service, signaling, _) = ringing(async, SystemIncomingResult.busy);
        expect(signaling.sent.map((e) => (e.$1, e.$2, e.$3['reason'])), [(_alice, 'call_end', 'busy')]);
        expect(notifier.state.inAppIncoming, isFalse);
        expect(notifier.state.endedReason, 'busy', reason: 'not a missed call (no row for busy)');
        expect(service.status, isNot(CallServiceStatus.incoming));
        async.elapse(const Duration(seconds: 4));
        expect(notifier.state.status, CallStatus.idle);
      });
      fakeAsync((async) {
        final (_, _, signaling, _) = ringing(async, SystemIncomingResult.busy, vouched: false);
        expect(signaling.sent, isEmpty, reason: 'SC-43: busy goes only to a vouched caller');
        async.elapse(const Duration(seconds: 4));
      });
    });

    test('alreadyEnded: ends quietly under the unanswered rule, no in-app screen', () {
      fakeAsync((async) {
        binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        final (notifier, _, signaling, _) = ringing(async, SystemIncomingResult.alreadyEnded);
        expect(notifier.state.inAppIncoming, isFalse);
        expect(notifier.state.endedReason, 'timeout');
        expect(signaling.sent.map((e) => (e.$1, e.$2, e.$3['reason'])), [(_alice, 'call_end', 'timeout')]);
        async.elapse(const Duration(seconds: 4));
      });
      fakeAsync((async) {
        final (_, _, signaling, _) = ringing(async, SystemIncomingResult.alreadyEnded, vouched: false);
        expect(signaling.sent, isEmpty);
        async.elapse(const Duration(seconds: 4));
      });
    });

    test('failed while the app is visible: the unanswered rule too — never the in-app screen (round 2, N-1)', () {
      fakeAsync((async) {
        binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        final (notifier, _, signaling, _) = ringing(async, SystemIncomingResult.failed);
        expect(notifier.state.inAppIncoming, isFalse);
        expect(notifier.state.endedReason, 'timeout');
        expect(signaling.sent.map((e) => (e.$1, e.$2, e.$3['reason'])), [(_alice, 'call_end', 'timeout')]);
        async.elapse(const Duration(seconds: 4));
      });
    });

    test('failed while the app is not visible: the unanswered rule', () {
      fakeAsync((async) {
        final (notifier, _, signaling, _) = ringing(async, SystemIncomingResult.failed);
        expect(notifier.state.inAppIncoming, isFalse);
        expect(notifier.state.endedReason, 'timeout');
        expect(signaling.sent.map((e) => (e.$1, e.$2, e.$3['reason'])), [(_alice, 'call_end', 'timeout')]);
        async.elapse(const Duration(seconds: 4));
      });
    });

    test('noSystemUi: the in-app incoming screen, visible or not', () {
      fakeAsync((async) {
        final (notifier, _, _, _) = ringing(async, SystemIncomingResult.noSystemUi);
        expect(notifier.state.inAppIncoming, isTrue);
      });
    });
  });

  group('L-2: an accept that waited too long for the passcode ends its call', () {
    test('a window whose invite is unread: the pending invite is read, the vouched caller told, the record ends unanswered',
        () {
      fakeAsync((async) {
        final gate = _Gate(wait: true);
        final r = rig(socketUp: false, gate: gate);
        r.callKit.show(_callA, _callA);
        async.flushMicrotasks();
        r.callKit.emit(CallKitAction.accept, _callA);
        async.flushMicrotasks();
        expect(gate.waiting, 1);
        async.elapse(CallNotifier.deferredAcceptLimit + const Duration(seconds: 1));
        expect(gate.waiting, 0);
        expect(r.pending.fetches, [_callA]);
        expect(r.signaling.sent.map((e) => (e.$1, e.$2, e.$3['reason'])), [(_alice, 'call_end', 'timeout')]);
        expect(r.callKit.endings, contains((_callA, CallEndCause.unanswered)),
            reason: 'the answered system call does not stay up with nothing behind it');
      });
    });

    test('an unvouched caller is not told; the record still ends unanswered', () {
      fakeAsync((async) {
        final gate = _Gate(wait: true);
        final r = rig(socketUp: false, gate: gate, vouched: false);
        r.callKit.show(_callA, _callA);
        async.flushMicrotasks();
        r.callKit.emit(CallKitAction.accept, _callA);
        async.flushMicrotasks();
        async.elapse(CallNotifier.deferredAcceptLimit + const Duration(seconds: 1));
        expect(r.signaling.sent, isEmpty);
        expect(r.callKit.endings, contains((_callA, CallEndCause.unanswered)));
      });
    });

    test('a call read while it rang ends as a ring timeout', () {
      fakeAsync((async) {
        final gate = _Gate(wait: true);
        final r = rig(gate: gate);
        r.callKit.show(_callA, _callA);
        async.flushMicrotasks();
        expect(r.notifier.state.status, CallStatus.incoming);
        r.callKit.emit(CallKitAction.accept, _callA);
        async.flushMicrotasks();
        async.elapse(CallNotifier.deferredAcceptLimit + const Duration(seconds: 1));
        expect(r.signaling.sent.map((e) => (e.$1, e.$2, e.$3['reason'])), [(_alice, 'call_end', 'timeout')]);
        expect(r.callKit.endings, contains((_callA, CallEndCause.unanswered)));
        expect(r.service.accepts, 0);
        async.elapse(const Duration(seconds: 4));
      });
    });
  });

  group('F-4 (D-20): a forced mute holds until the user unmutes', () {
    late _Transport transport;
    late CallKitManager manager;
    late _MuteService service;
    late CallNotifier notifier;
    late int seq;
    late bool unmuteTakes;

    Future<void> start() async {
      transport = _Transport();
      NativeCallKit.transport = transport;
      seq = 3;
      unmuteTakes = false;
      transport.records = [_record(state: 'active', answered: true, seq: seq)];
      transport.handlers['setMuted'] = (args) {
        final muted = args!['muted'] == true;
        seq++;
        if (!muted && unmuteTakes) {
          scheduleMicrotask(() => transport.wire.add({'kind': 'muteChanged', 'id': _callA, 'seq': seq, 'muted': false}));
          return null;
        }
        // Refused: the reply fails, the plugin posts the unchanged value (X-06).
        scheduleMicrotask(() => transport.wire.add({'kind': 'muteChanged', 'id': _callA, 'seq': seq, 'muted': false}));
        throw const CallKitException(CallKitErrorCode.platformRefused);
      };
      manager = CallKitManager();
      service = _MuteService();
      notifier = CallNotifier(callService: service, callKitManager: manager);
      service.emit(CallServiceStatus.connecting, _callA);
      service.emit(CallServiceStatus.active, _callA);
      await pumpEventQueue();
      await notifier.toggleMute();
      await pumpEventQueue();
      expect(service.isMuted, isTrue);
      expect(notifier.state.isMuted, isTrue);
    }

    Future<void> stop() async {
      notifier.dispose();
      await manager.dispose();
      await transport.wire.close();
    }

    test("the user's unmute asks the record, and its event clears the forced mute", () async {
      await start();
      unmuteTakes = true;
      await notifier.toggleMute();
      await pumpEventQueue();
      expect(transport.argsOf('setMuted').last, {'id': _callA, 'muted': false});
      expect(service.isMuted, isFalse);
      expect(notifier.state.isMuted, isFalse);
      await stop();
    });

    test("the user's unmute the record refuses too: the app's own mute is lifted", () async {
      await start();
      await notifier.toggleMute();
      await pumpEventQueue();
      expect(service.isMuted, isFalse);
      expect(notifier.state.isMuted, isFalse);
      await stop();
    });

    test('a MuteChanged(true) clears it: the next MuteChanged(false) unmutes', () async {
      await start();
      transport.wire.add({'kind': 'muteChanged', 'id': _callA, 'seq': ++seq, 'muted': true});
      await pumpEventQueue();
      expect(service.isMuted, isTrue);
      transport.wire.add({'kind': 'muteChanged', 'id': _callA, 'seq': ++seq, 'muted': false});
      await pumpEventQueue();
      expect(service.isMuted, isFalse, reason: 'the system holds the mute now; its unmute is the call\'s');
      expect(notifier.state.isMuted, isFalse);
      await stop();
    });
  });

  group('CallService timers and the busy tone record', () {
    const peer = _alice;
    const callB = '7a2d3c9f-2e3b-4d4c-8f90-1b2c3d4e5f60';

    setUp(() {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('com.llfbandit.record/messages'),
        (call) async => call.method == 'hasPermission' ? true : null,
      );
    });
    tearDown(() {
      binding.defaultBinaryMessenger.setMockMethodCallHandler(const MethodChannel('com.llfbandit.record/messages'), null);
    });

    CallSignalingEvent busyEnd() => CallSignalingEvent(
          type: 'call_end',
          senderSnowchatId: peer,
          data: const {'callId': _callA, 'reason': 'busy'},
          timestamp: '',
        );

    test('L-4: a call started during the busy tone ends that record first, then starts — no "Call failed"', () async {
      final signaling = _StartSignaling();
      final callKit = _BusyCallKit();
      final microphone = Completer<MediaStream>();
      final service = CallService(
        signaling: signaling,
        turnManager: _IceTurn(),
        callKit: callKit,
        peerConnectionFactory: (config, _) async => _Pc(),
        getUserMedia: (_) => microphone.future,
        configureCallAudio: () async {},
      );
      final events = <CallServiceEvent>[];
      service.events.listen(events.add);
      await service.attachCallForTest(callId: _callA, remoteSnowchatId: peer, offerer: true);
      callKit.live.add(_callA);
      signaling.push(busyEnd());
      await service.remoteEventsSettled();
      await pumpEventQueue();
      expect(callKit.tones, [(_callA, CallKitTone.busy)]);
      expect(service.status, CallServiceStatus.idle);

      callKit.calls.clear();
      events.clear();
      unawaited(service.startCall(recipientSnowchatId: peer, alwaysRelay: false));
      await pumpEventQueue();
      expect(callKit.calls.take(2), ['stopTone $_callA', 'end $_callA']);
      expect(callKit.endings, contains((_callA, CallEndCause.endedByApp)));
      expect(callKit.outgoing, hasLength(1));
      expect(callKit.live, {callKit.outgoing.single}, reason: 'the new call holds the plugin');
      expect(events.where((e) => e.status == CallServiceStatus.ended), isEmpty, reason: 'no "Call failed"');
      expect(service.status, CallServiceStatus.outgoing);
      await service.dispose();
    });

    test('L-5: dispose cancels the audio activation timers and the busy tone timer', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      // Every timer the service makes, by duration.
      final timers = <(Duration, Timer)>[];
      final zone = Zone.current.fork(
        specification: ZoneSpecification(createTimer: (self, parent, zone, duration, callback) {
          final t = parent.createTimer(zone, duration, callback);
          timers.add((duration, t));
          return t;
        }),
      );
      final callKit = FakeCallKitManager();
      final signaling = _StartSignaling();
      late CallService service;
      await zone.run(() async {
        service = CallService(
          signaling: signaling,
          turnManager: _IceTurn(),
          callKit: callKit,
          peerConnectionFactory: (config, _) async => _Pc(),
          configureCallAudio: () async {},
        );
        await service.attachCallForTest(callId: _callA, remoteSnowchatId: peer, offerer: true);
        signaling.push(busyEnd());
        await service.remoteEventsSettled();
        callKit.audioController.add(callB);
        await pumpEventQueue();
      });
      Iterable<Timer> live(Duration d) => [for (final (dd, t) in timers) if (dd == d && t.isActive) t];
      expect(live(CallService.incomingRingTimeout), isNotEmpty, reason: 'the activation of callB is kept for the ring time');
      expect(live(CallService.busyToneDuration), isNotEmpty, reason: 'the busy tone record is tracked');
      await service.dispose();
      expect(live(CallService.incomingRingTimeout), isEmpty);
      expect(live(CallService.busyToneDuration), isEmpty);
    });
  });
  group('P4 review round 2', () {
    Iterable<(String, String, Object?)> ends(_Signaling s) => s.sent.map((e) => (e.$1, e.$2, e.$3['reason']));

    // N-1 / R2-1: no record, no call (D-17, §7.5): on Android the plugin's
    // call is the foreground service, the audio mode and the route — the
    // in-app screen would run a call outside Telecom.
    test('N-1 / R2-1 (Android): a report Telecom refused with no record ends under the ring-timeout rule, no in-app screen',
        () {
      fakeAsync((async) {
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        final r = rig(socketUp: false);
        r.callKit
          ..incomingResult = SystemIncomingResult.failed
          ..answerTakes = false;
        r.service.handleIncomingInvite(callId: _callA, callerSnowchatId: _alice, remoteWantsRelay: false);
        async.flushMicrotasks();
        expect(r.notifier.state.inAppIncoming, isFalse);
        unawaited(r.notifier.acceptInAppCall(localAlwaysRelay: false));
        async.flushMicrotasks();
        expect(r.callKit.answered, isEmpty, reason: 'nothing to answer: the call ended');
        expect(r.service.accepts, 0, reason: 'no call outside the system call');
        expect(ends(r.signaling), [(_alice, 'call_end', 'timeout')]);
        async.elapse(const Duration(seconds: 45));
        expect(r.signaling.sent, hasLength(1));
      });
    });

    test('N-1 (iOS V3): an in-app Accept the plugin refuses ends the call as failed — the app does not answer alone', () {
      fakeAsync((async) {
        binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        final r = rig(socketUp: false);
        r.callKit
          ..incomingResult = SystemIncomingResult.noSystemUi
          ..answerTakes = false;
        r.service.handleIncomingInvite(callId: _callA, callerSnowchatId: _alice, remoteWantsRelay: false);
        async.flushMicrotasks();
        expect(r.notifier.state.inAppIncoming, isTrue);
        unawaited(r.notifier.acceptInAppCall(localAlwaysRelay: false));
        async.flushMicrotasks();
        expect(r.callKit.answered, [_callA]);
        expect(r.service.accepts, 0);
        expect(ends(r.signaling), [(_alice, 'call_end', 'failed')]);
        expect(r.notifier.state.endedReason, 'failed');
        expect(r.callKit.endings, contains((_callA, CallEndCause.failed)));
        async.elapse(const Duration(seconds: 45));
        expect(r.signaling.sent, hasLength(1));
      });
    });

    // R2-2: CallKit refuses the socket report as a known UUID — the plugin
    // replies platformRefused, then ends the record as failed (CallEnded,
    // answered false); the end reaches the notifier while the facade reads the
    // records back. Before round 2 the report saw the end "in hand" and
    // returned, and the bound path of an unanswered end did nothing: an
    // invisible "incoming" until the 40 s backstop.
    test('N-2 / R2-2 (iOS, real facade): a report CallKit ends as failed ends the call at once, once', () async {
      final transport = _Transport();
      NativeCallKit.transport = transport;
      var tombstone = false;
      transport.handlers['reportIncoming'] = (args) {
        tombstone = true;
        scheduleMicrotask(() => transport.wire.add({
              'kind': 'ended',
              'id': _callA,
              'seq': 2,
              'cause': 'failed',
              'answered': false,
              'extra': <String, String>{},
            }));
        throw const CallKitException(CallKitErrorCode.platformRefused);
      };
      transport.handlers['calls'] = (_) async {
        // A full round trip to the plugin queue: the event posted before it is
        // delivered first.
        await Future<void>.delayed(const Duration(milliseconds: 5));
        return tombstone
            ? [_record(state: 'ended', systemUi: false, cause: 'failed', pendingAcks: ['ended'])]
            : <Map<String, Object?>>[];
      };
      final manager = CallKitManager();
      final signaling = _Signaling();
      final service = _Service(signaling, manager.systemCallWindows);
      final notifier = CallNotifier(callService: service, callKitManager: manager);
      await pumpEventQueue();

      service.handleIncomingInvite(callId: _callA, callerSnowchatId: _alice, remoteWantsRelay: false);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      await pumpEventQueue();

      expect(transport.argsOf('reportIncoming'), hasLength(1));
      expect(service.status, isNot(CallServiceStatus.incoming), reason: 'M-1: nothing stays "incoming" unseen');
      expect(ends(signaling), [(_alice, 'call_end', 'timeout')], reason: 'the ring-timeout rule, once');
      expect(transport.argsOf('acknowledge').where((a) => a!['kind'] == 'ended'), isNotEmpty);
      notifier.dispose();
      await service.dispose();
      await manager.dispose();
      await transport.wire.close();
    });

    test('N-2: the plugin\'s end of a ringing record and the report that finds it ended end the call once', () {
      fakeAsync((async) {
        final r = rig(socketUp: false);
        r.callKit.incomingResult = SystemIncomingResult.alreadyEnded;
        r.service.handleIncomingInvite(callId: _callA, callerSnowchatId: _alice, remoteWantsRelay: false);
        r.callKit.emit(CallKitAction.ended, _callA, cause: CallKitEndCause.failed);
        async.flushMicrotasks();
        expect(r.service.status, isNot(CallServiceStatus.incoming));
        expect(ends(r.signaling), [(_alice, 'call_end', 'timeout')]);
        expect(r.callKit.ackedEnds, [_callA]);
        async.elapse(const Duration(seconds: 45));
        expect(r.signaling.sent, hasLength(1));
      });
    });

    // N-2(b): the user declines a window whose invite is unread; while the
    // pending end reads the server's list, the socket delivers the invite and
    // binds the call here.
    test('N-2(b): a pending end that runs owns the call its invite binds meanwhile — one call_end, the call ends', () {
      fakeAsync((async) {
        final r = rig(socketUp: false);
        r.callKit.show(_callA, _callA);
        async.flushMicrotasks();
        final answer = Completer<void>();
        r.pending.hold = answer;
        // The declined record is a tombstone: a report of its id finds it ended.
        r.callKit.incomingResult = SystemIncomingResult.alreadyEnded;
        userDeclines(r.callKit, _callA);
        async.flushMicrotasks();
        expect(r.pending.fetches, [_callA]);

        r.service.handleIncomingInvite(callId: _callA, callerSnowchatId: _alice, remoteWantsRelay: false);
        async.flushMicrotasks();
        expect(r.signaling.sent, isEmpty, reason: 'the report leaves the call to the pending end');

        answer.complete();
        async.flushMicrotasks();
        expect(ends(r.signaling), [(_alice, 'call_end', 'declined')]);
        expect(r.service.status, isNot(CallServiceStatus.incoming));
        async.elapse(const Duration(seconds: 45));
        expect(r.signaling.sent, hasLength(1));
      });
    });

    test('N-2(b): an invite read by the pending end and delivered again later does not ring or draw a second call_end',
        () {
      fakeAsync((async) {
        final r = rig(socketUp: false);
        r.callKit.show(_callA, _callA);
        async.flushMicrotasks();
        userDeclines(r.callKit, _callA);
        async.flushMicrotasks();
        expect(ends(r.signaling), [(_alice, 'call_end', 'declined')]);

        r.service.handleIncomingInvite(callId: _callA, callerSnowchatId: _alice, remoteWantsRelay: false);
        async.flushMicrotasks();
        expect(r.service.status, CallServiceStatus.idle);
        expect(r.signaling.sent, hasLength(1));
        async.elapse(const Duration(seconds: 45));
      });
    });

    // N-3 / R2-3: the push reported first and CallKit refused it; the plugin
    // keeps the record with systemUi false and posts no CallShown — no window.
    test('N-3 / R2-3 (iOS): a record with no system UI is read when the socket comes up and rings in the app', () {
      fakeAsync((async) {
        final r = rig();
        r.callKit
          ..keepWithoutUi(_callA)
          ..incomingResult = SystemIncomingResult.noSystemUi;
        async.flushMicrotasks();
        expect(r.pending.fetches, isEmpty);
        r.socket.add(true);
        async.flushMicrotasks();
        expect(r.pending.fetches, [_callA]);
        expect(r.notifier.state.status, CallStatus.incoming);
        expect(r.notifier.state.inAppIncoming, isTrue);
      });
    });

    test('N-3 / R2-3 (iOS, real facade): a push record CallKit refused is read when the socket comes up', () async {
      final transport = _Transport();
      NativeCallKit.transport = transport;
      transport.records = [_record(state: 'ringing', systemUi: false)];
      final manager = CallKitManager();
      final signaling = _Signaling()..envelopes['inviteA'] = _invite(_alice, _callA);
      final pending = _Pending()..lists[_callA] = ['inviteA'];
      final socket = StreamController<bool>.broadcast(sync: true);
      final service = _Service(signaling, manager.systemCallWindows);
      final notifier = CallNotifier(
        callService: service,
        callKitManager: manager,
        socketConnection: socket.stream,
        socketConnected: () => true,
        takePendingEnvelopes: pending.take,
        pendingSignaling: () => signaling,
      );
      await pumpEventQueue();
      // Built with the socket up: the construction read takes it already.
      socket.add(true);
      await pumpEventQueue();

      expect(pending.fetches, [_callA]);
      expect(notifier.state.inAppIncoming, isTrue);
      notifier.dispose();
      await service.dispose();
      await manager.dispose();
      await transport.wire.close();
      await socket.close();
    });

    test('control (iOS, real facade): a refused report whose record stays (V3) raises the in-app screen', () async {
      final transport = _Transport();
      NativeCallKit.transport = transport;
      var kept = false;
      transport.handlers['reportIncoming'] = (_) {
        kept = true;
        throw const CallKitException(CallKitErrorCode.platformRefused);
      };
      transport.handlers['calls'] =
          (_) async => kept ? [_record(state: 'ringing', systemUi: false)] : <Map<String, Object?>>[];
      final manager = CallKitManager();
      final signaling = _Signaling();
      final service = _Service(signaling, manager.systemCallWindows);
      final notifier = CallNotifier(callService: service, callKitManager: manager);
      await pumpEventQueue();
      service.handleIncomingInvite(callId: _callA, callerSnowchatId: _alice, remoteWantsRelay: false);
      await pumpEventQueue();
      expect(notifier.state.inAppIncoming, isTrue);
      notifier.dispose();
      await service.dispose();
      await manager.dispose();
      await transport.wire.close();
    });

    test('control (iOS, real facade): the user declines on CallKit while the socket report runs: one call_end(declined)',
        () async {
      final transport = _Transport();
      NativeCallKit.transport = transport;
      final report = Completer<void>();
      transport.handlers['reportIncoming'] = (_) => report.future;
      final manager = CallKitManager();
      final signaling = _Signaling();
      final service = _Service(signaling, manager.systemCallWindows);
      final notifier = CallNotifier(callService: service, callKitManager: manager);
      await pumpEventQueue();
      service.handleIncomingInvite(callId: _callA, callerSnowchatId: _alice, remoteWantsRelay: false);
      await pumpEventQueue();
      transport.records = [_record(state: 'ended', cause: 'declinedByUser', pendingAcks: ['ended'])];
      transport.wire.add({
        'kind': 'ended', 'id': _callA, 'seq': 3, 'cause': 'declinedByUser', 'answered': false,
        'extra': <String, String>{},
      });
      await pumpEventQueue();
      report.complete();
      await pumpEventQueue();
      expect(ends(signaling), [(_alice, 'call_end', 'declined')]);
      expect(transport.argsOf('acknowledge').where((a) => a!['kind'] == 'ended'), isNotEmpty);
      notifier.dispose();
      await service.dispose();
      await manager.dispose();
      await transport.wire.close();
    });

    // N-4: the V3 screen has no system call and no CallKit session — nothing
    // else rings it.
    test('N-4 (iOS V3): the in-app incoming screen rings in front; silent in the background and before the answer', () {
      fakeAsync((async) {
        binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        final log = <String>[];
        final ringer = _Ringer(log);
        final r = rig(socketUp: false, ringer: ringer);
        ringer.onStop = () => log.add('answered ${r.callKit.answered.length}');
        r.callKit.incomingResult = SystemIncomingResult.noSystemUi;
        r.service.handleIncomingInvite(callId: _callA, callerSnowchatId: _alice, remoteWantsRelay: false);
        async.flushMicrotasks();
        expect(log, ['ring']);

        binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        r.notifier.didChangeAppLifecycleState(AppLifecycleState.paused);
        async.flushMicrotasks();
        expect(ringer.on, isFalse);
        binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        r.notifier.didChangeAppLifecycleState(AppLifecycleState.resumed);
        async.flushMicrotasks();
        expect(ringer.on, isTrue);

        log.clear();
        unawaited(r.notifier.acceptInAppCall(localAlwaysRelay: false));
        async.flushMicrotasks();
        expect(log, ['silence', 'answered 0'], reason: 'silent before the plugin opens the call audio');
        expect(r.callKit.answered, [_callA]);
        expect(r.service.accepts, 1);
        expect(ringer.on, isFalse, reason: 'it does not ring again on its way to connecting');
      });
    });

    test('N-4 (iOS V3): a decline, or a call that ends, stops the ring', () {
      fakeAsync((async) {
        binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        final ringer = _Ringer(<String>[]);
        final r = rig(socketUp: false, ringer: ringer);
        r.callKit.incomingResult = SystemIncomingResult.noSystemUi;
        r.service.handleIncomingInvite(callId: _callA, callerSnowchatId: _alice, remoteWantsRelay: false);
        async.flushMicrotasks();
        expect(ringer.on, isTrue);
        unawaited(r.notifier.declineCall());
        async.flushMicrotasks();
        expect(ringer.on, isFalse);
        async.elapse(const Duration(seconds: 4));
      });
      fakeAsync((async) {
        binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        final ringer = _Ringer(<String>[]);
        final r = rig(socketUp: false, ringer: ringer);
        r.callKit.incomingResult = SystemIncomingResult.noSystemUi;
        r.service.handleIncomingInvite(callId: _callA, callerSnowchatId: _alice, remoteWantsRelay: false);
        async.flushMicrotasks();
        r.signaling.push(CallSignalingEvent(
          type: 'call_end',
          senderSnowchatId: _alice,
          data: const {'callId': _callA, 'reason': 'ended'},
          timestamp: '',
        ));
        async.flushMicrotasks();
        expect(r.service.status, isNot(CallServiceStatus.incoming));
        expect(ringer.on, isFalse);
        async.elapse(const Duration(seconds: 4));
      });
    });

    // N-6: an answered record that the system call failed is not the user's
    // decline.
    test('N-6: an answered record ended as failed tells the caller failed — bound or pending', () {
      fakeAsync((async) {
        final r = rig(socketUp: false);
        r.service.handleIncomingInvite(callId: _callA, callerSnowchatId: _alice, remoteWantsRelay: false);
        async.flushMicrotasks();
        r.callKit.emit(CallKitAction.ended, _callA, answered: true, cause: CallKitEndCause.failed);
        async.flushMicrotasks();
        expect(ends(r.signaling), [(_alice, 'call_end', 'failed')]);
        async.elapse(const Duration(seconds: 4));
      });
      fakeAsync((async) {
        final r = rig(socketUp: false);
        r.callKit.show(_callA, _callA);
        async.flushMicrotasks();
        r.callKit.emit(CallKitAction.ended, _callA, answered: true, cause: CallKitEndCause.failed);
        async.flushMicrotasks();
        expect(r.pending.fetches, [_callA]);
        expect(ends(r.signaling), [(_alice, 'call_end', 'failed')]);
      });
    });

    test('dynamic N-1: the passcode wait keeps its first deadline when the same window asks again', () {
      fakeAsync((async) {
        final gate = _Gate(wait: true);
        final r = rig(socketUp: false, gate: gate);
        r.callKit.show(_callA, _callA);
        async.flushMicrotasks();
        r.callKit.emit(CallKitAction.accept, _callA);
        async.flushMicrotasks();
        expect(gate.waiting, 1);
        async.elapse(const Duration(seconds: 30));
        // The app came to the front and read the answered record again.
        r.callKit.emit(CallKitAction.accept, _callA);
        async.flushMicrotasks();
        expect(gate.waiting, 1, reason: 'one wait');
        async.elapse(CallNotifier.deferredAcceptLimit - const Duration(seconds: 29));
        expect(gate.waiting, 0, reason: 'the limit counts from the first wait');
        expect(ends(r.signaling), [(_alice, 'call_end', 'timeout')]);
        expect(r.callKit.endings, contains((_callA, CallEndCause.unanswered)));
      });
    });

    test('dynamic N-2: another call\'s window answered while the call before shows its end is that call\'s accept', () {
      fakeAsync((async) {
        final r = rig(socketUp: false);
        r.service.handleIncomingInvite(callId: _callA, callerSnowchatId: _alice, remoteWantsRelay: false);
        async.flushMicrotasks();
        unawaited(r.notifier.declineCall());
        async.flushMicrotasks();
        expect(r.notifier.state.status, CallStatus.ended);

        r.signaling.envelopes['inviteB'] = _invite(_alice, _callB);
        r.pending.lists[_callB] = ['inviteB'];
        r.callKit.show(_callB, _callB);
        r.callKit.emit(CallKitAction.accept, _callB);
        async.flushMicrotasks();
        expect(r.pending.fetches, [_callB]);
        expect(r.service.accepts, 1, reason: 'not dropped as a stale event');
        async.elapse(const Duration(seconds: 4));
      });
    });

    // N-5 (dynamic N-3): the plugin holds one call at a time — the record kept
    // for the busy tone (D-25) would make the new call busy.
    test('N-5: an incoming call during the busy tone ends that record first, then reports', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      final signaling = _StartSignaling();
      final callKit = FakeCallKitManager();
      final service = CallService(
        signaling: signaling,
        turnManager: _IceTurn(),
        callKit: callKit,
        peerConnectionFactory: (config, _) async => _Pc(),
        configureCallAudio: () async {},
      );
      final notifier = CallNotifier(callService: service, callKitManager: callKit);
      await service.attachCallForTest(callId: _callA, remoteSnowchatId: _alice, offerer: true);
      signaling.push(CallSignalingEvent(
        type: 'call_end',
        senderSnowchatId: _alice,
        data: const {'callId': _callA, 'reason': 'busy'},
        timestamp: '',
      ));
      await service.remoteEventsSettled();
      await pumpEventQueue();
      expect(callKit.tones, [(_callA, CallKitTone.busy)]);
      expect(callKit.endings, isEmpty, reason: 'the record is kept up for its tone');

      callKit.calls.clear();
      service.handleIncomingInvite(callId: _callB, callerSnowchatId: _alice, remoteWantsRelay: false);
      await pumpEventQueue();
      expect(callKit.calls.take(3), ['stopTone $_callA', 'end $_callA', 'report $_callB']);
      expect(callKit.endings.first, (_callA, CallEndCause.endedByApp));
      expect(notifier.state.status, CallStatus.incoming);
      notifier.dispose();
      await service.dispose();
    });

    test('N-2: two declines of the same ringing call while the vouch read awaits send one call_end', () async {
      final signaling = _Signaling();
      final vouch = Completer<bool>();
      final service = CallService(signaling: signaling, turnManager: _Turn(), isVouched: (_) => vouch.future);
      service.handleIncomingInvite(callId: _callA, callerSnowchatId: _alice, remoteWantsRelay: false);
      final first = service.declineCall(reason: 'timeout');
      final second = service.declineCall(reason: 'timeout');
      vouch.complete(true);
      await Future.wait([first, second]);
      await pumpEventQueue();
      expect(ends(signaling), [(_alice, 'call_end', 'timeout')]);
      expect(service.status, CallServiceStatus.idle);
      await service.dispose();
    });

    // R2-4: the caller gave up; the callee's automatic end of the same call
    // (its ring time, a reset) comes later.
    test('R2-4: a late call_end for the caller\'s own ended call adds no missed-call row', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      final signaling = _StartSignaling();
      final service = CallService(
        signaling: signaling,
        turnManager: _IceTurn(),
        peerConnectionFactory: (config, _) async => _Pc(),
        configureCallAudio: () async {},
        isVouched: (_) async => true,
      );
      final unbound = <UnboundCallEnd>[];
      service.unboundEnds.listen(unbound.add);
      await service.attachCallForTest(callId: _callA, remoteSnowchatId: _alice, offerer: true);
      await service.endCall();
      CallSignalingEvent end(String callId) => CallSignalingEvent(
            type: 'call_end',
            senderSnowchatId: _alice,
            data: {'callId': callId, 'reason': 'timeout'},
            timestamp: '',
          );
      signaling.push(end(_callA));
      await service.remoteEventsSettled();
      await pumpEventQueue();
      expect(unbound.where((e) => e.missedCall), isEmpty, reason: 'its own call, not a missed one');

      // Control: another call of the same vouched sender is a missed call.
      signaling.push(end(_callB));
      await service.remoteEventsSettled();
      await pumpEventQueue();
      expect(unbound.where((e) => e.missedCall).map((e) => e.callId), [_callB]);
      await service.dispose();
    });
  });
}
