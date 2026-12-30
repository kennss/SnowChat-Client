/// @file        call_prefetch_test.dart
/// @description I-1 (design 2026-12-13-i1-ringing-caller-name): a system call window that rings while
///              its invite is unread gets the invite fetched and read before the answer — only with the
///              socket up and nothing else ringing — so the window is named while it rings; the fetch is
///              one per window, shared by the prefetch, the accept and the decline; a failed fetch is
///              asked again, a gone invite is not; SC-37 "Require PIN for calls" holds for every accept of
///              a system call window, a call read over the socket included; a call bound by a take never
///              gets the V3 in-app screen only when CallKit refused its record. DR-1: an accept waiting for the passcode is bound to its window —
///              it expires, it goes with a window that is gone, and the lock opening answers nothing then.
///              DR-8: an ENDED ringing window (the background isolate's cancel push) is not a decline — the call
///              ends under the ring-timeout rule (P4 review round 2, N-2); one the user answered and then ended is the
///              user's end.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-13
/// @lastUpdated 2026-12-30 (acceptInAppCall() takes no relay setting). Earlier 2026-12-19 (review round 5: the signaling fake's injectEnvelope hands the read event to onRead. P4 review round 2: an ENDED ringing window ends the call under the ring-timeout rule, N-2.
///              P4 review: a window's id is its call id on both platforms — the windows are raised under
///              the call ids; an end event carries the record's answered flag (DR-8); a record CallKit refused gets the
///              in-app screen whichever path reported first, M-2; the expired accept ends its call, L-2). Earlier 2026-12-19 (flutter_native_callkit: the CallKit fake is a FakeCallKitManager — the facade's members
///              have recorded defaults; the V3 case reads the report's refusal, no grace timer). Earlier 2026-12-18 (the CallKit fake has no mute events: CallKitManager.muteEvents, systemMuted). Earlier 2026-12-15 (the signaling fake takes the wait arguments of a send (cancel, waitUntil, connectWait)). Earlier 2026-12-14
///
/// @functions
///  - _Signaling: reads an "envelope" (the test's own name for an event) onto the signaling stream
///  - _Service: a CallService whose accept is recorded instead of run
///  - _CallKit: a CallKitManager whose windows and events the test drives
///  - _Pending: the server's pending lists — one-shot, 410 once taken, an answer the test may hold back
///  - _Gate: a CallAcceptGate the test opens; a cancelled wait leaves it
///  - main(): the cases
library;

import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:snowchat/core/call/call_service.dart';
import 'package:snowchat/core/call/call_signaling.dart';
import 'package:snowchat/core/call/callkit_manager.dart';
import 'package:snowchat/core/call/turn_credential_manager.dart';
import 'package:snowchat/features/call/providers/call_provider.dart';

import 'fake_call_kit.dart';

const _alice = 'snow0123456789abcdef0123456789abcdef';
const _bob = 'snowfedcba9876543210fedcba9876543210';
const _callA = '6f1c2b8e-1d2a-4c3b-9e8f-0a1b2c3d4e5f';
const _callB = '7a2d3c9f-2e3b-4d4c-8f90-1b2c3d4e5f60';
// The window ids: a record's id is its call id on both platforms (design §8).
const _nonceA = _callA;
const _nonceB = _callB;

CallSignalingEvent _invite(String from, String callId) => CallSignalingEvent(
      type: 'call_invite',
      senderSnowchatId: from,
      data: {'callId': callId},
      timestamp: '',
    );

class _Signaling extends Fake implements CallSignaling {
  final sent = <(String, String, Map<String, dynamic>)>[];
  final _events = StreamController<CallSignalingEvent>.broadcast(sync: true);

  /// What each "envelope" reads as.
  final envelopes = <String, CallSignalingEvent>{};

  @override
  Stream<CallSignalingEvent> get onSignalingEvent => _events.stream;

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
  _Service(_Signaling signaling, Future<List<SystemCallWindow>> Function() windows,
      {required bool vouched})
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

class _CallKit extends FakeCallKitManager {
  /// The plugin raised [windowId] for [callId] (the same id, design §8).
  @override
  void show(String windowId, String callId, {bool accepted = false, bool announce = true}) {
    windows.add(SystemCallWindow(windowId: windowId, callId: callId, accepted: accepted, ringing: !accepted));
    if (announce) shownController.add(windowId);
  }

  @override
  void emit(CallKitAction action, String id, {bool answered = false, CallKitEndCause? cause}) {
    if (action == CallKitAction.accept) {
      final i = windows.indexWhere((w) => w.windowId == id);
      if (i >= 0) {
        windows[i] = SystemCallWindow(windowId: id, callId: windows[i].callId, accepted: true);
      }
    }
    super.emit(action, id, answered: answered, cause: cause);
  }
}

class _Pending {
  final lists = <String, List<String>>{};
  final fetches = <String>[];

  /// When set, the next fetch waits for it (the answer is on its way).
  Completer<void>? hold;

  /// When set, the next fetch fails before an answer (network).
  bool failNext = false;

  Future<List<String>?> take(String id) async {
    fetches.add(id);
    final h = hold;
    if (h != null) {
      hold = null;
      await h.future;
    }
    if (failNext) {
      failNext = false;
      throw StateError('network');
    }
    return lists.remove(id); // one-shot: null (410) once taken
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

  /// Accepts still waiting for the passcode.
  int get waiting => _waiting.length;

  void open() {
    wait = false;
    final run = List.of(_waiting);
    _waiting.clear();
    for (final f in run) {
      f();
    }
  }
}

class _Rig {
  _Rig(this.notifier, this.service, this.signaling, this.callKit, this.pending,
      this.socket, this.gate);

  final CallNotifier notifier;
  final _Service service;
  final _Signaling signaling;
  final _CallKit callKit;
  final _Pending pending;
  final StreamController<bool> socket;
  final _Gate? gate;
  bool socketUp = true;
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
  });
  tearDown(() => debugDefaultTargetPlatformOverride = null);

  /// A notifier in the background; Alice's invite to [_callA] waits on the
  /// server under [_nonceA] (iOS PushKit window id).
  _Rig rig({bool socketUp = true, bool vouched = true, _Gate? gate}) {
    final signaling = _Signaling();
    final callKit = _CallKit();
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
    );
    r = _Rig(notifier, service, signaling, callKit, pending, socket, gate);
    r.socketUp = socketUp;
    signaling.envelopes['inviteA'] = _invite(_alice, _callA);
    signaling.envelopes['inviteB'] = _invite(_bob, _callB);
    pending.lists[_nonceA] = ['inviteA'];
    return r;
  }

  test('a window that rings unread gets its invite read and is named while it rings', () {
    fakeAsync((async) {
      final r = rig();
      r.callKit.show(_nonceA, _callA);
      async.flushMicrotasks();
      expect(r.pending.fetches, [_nonceA]);
      expect(r.notifier.state.status, CallStatus.incoming);
      expect(r.notifier.state.callId, _callA);
      expect(r.callKit.named.map((e) => e.$1), contains(_nonceA),
          reason: 'the ringing window is named');
      expect(r.service.accepts, 0, reason: 'nothing is answered for the user');

      r.callKit.emit(CallKitAction.accept, _nonceA);
      async.flushMicrotasks();
      expect(r.service.accepts, 1, reason: 'the accept answers the call already read');
      expect(r.pending.fetches, [_nonceA], reason: 'no second fetch');
    });
  });

  test('no socket, no prefetch; the socket coming up reads the ringing window', () {
    fakeAsync((async) {
      final r = rig(socketUp: false);
      r.callKit.show(_nonceA, _callA);
      async.flushMicrotasks();
      expect(r.pending.fetches, isEmpty);
      expect(r.notifier.state.status, CallStatus.idle);

      r.socketUp = true;
      r.socket.add(true);
      async.flushMicrotasks();
      expect(r.pending.fetches, [_nonceA]);
      expect(r.notifier.state.status, CallStatus.incoming);
    });
  });

  test('an accept while the prefetch runs waits for it: one fetch, one accept', () {
    fakeAsync((async) {
      final r = rig();
      final answer = Completer<void>();
      r.pending.hold = answer;
      r.callKit.show(_nonceA, _callA);
      async.flushMicrotasks();
      expect(r.pending.fetches, [_nonceA]);

      r.callKit.emit(CallKitAction.accept, _nonceA);
      async.flushMicrotasks();
      expect(r.service.accepts, 0, reason: 'the invite is not read yet');

      answer.complete();
      async.flushMicrotasks();
      expect(r.pending.fetches, [_nonceA], reason: 'the accept reused the prefetch');
      expect(r.service.accepts, 1);
    });
  });

  test('a decline while the prefetch runs declines the call it reads', () {
    fakeAsync((async) {
      final r = rig();
      final answer = Completer<void>();
      r.pending.hold = answer;
      r.callKit.show(_nonceA, _callA);
      async.flushMicrotasks();

      r.callKit.emit(CallKitAction.decline, _nonceA);
      async.flushMicrotasks();
      answer.complete();
      async.flushMicrotasks();
      expect(r.pending.fetches, [_nonceA]);
      expect(r.signaling.sent.map((e) => (e.$1, e.$2, e.$3['reason'])),
          [(_alice, 'call_end', 'declined')]);
      expect(r.service.status, isNot(CallServiceStatus.incoming));
    });
  });

  test('a ring timeout of a call read early answers only a vouched caller (D-3)', () {
    fakeAsync((async) {
      final r = rig(vouched: false);
      r.callKit.show(_nonceA, _callA);
      async.flushMicrotasks();
      expect(r.notifier.state.status, CallStatus.incoming);
      r.callKit.emit(CallKitAction.timeout, _nonceA);
      async.flushMicrotasks();
      expect(r.signaling.sent, isEmpty);
      expect(r.notifier.state.status, CallStatus.ended);
      async.elapse(const Duration(seconds: 4));
    });
  });

  test('an invite gone at the prefetch (410) is not fetched again; the accept closes the window', () {
    fakeAsync((async) {
      final r = rig();
      r.pending.lists.clear();
      r.callKit.show(_nonceA, _callA);
      async.flushMicrotasks();
      expect(r.notifier.state.status, CallStatus.idle);

      r.callKit.emit(CallKitAction.accept, _nonceA);
      async.flushMicrotasks();
      expect(r.pending.fetches, [_nonceA]);
      expect(r.callKit.ended, [_nonceA]);
      expect(r.service.accepts, 0);
    });
  });

  test('a fetch that failed before an answer is asked again by the accept', () {
    fakeAsync((async) {
      final r = rig();
      r.pending.failNext = true;
      r.callKit.show(_nonceA, _callA);
      async.flushMicrotasks();
      expect(r.notifier.state.status, CallStatus.idle);

      r.callKit.emit(CallKitAction.accept, _nonceA);
      async.flushMicrotasks();
      expect(r.pending.fetches, [_nonceA, _nonceA]);
      expect(r.service.accepts, 1);
    });
  });

  test("a second caller's window is not read while a call rings", () {
    fakeAsync((async) {
      final r = rig();
      r.pending.lists[_nonceB] = ['inviteB'];
      r.callKit.show(_nonceA, _callA);
      async.flushMicrotasks();
      r.callKit.show(_nonceB, _callB);
      async.flushMicrotasks();
      expect(r.pending.fetches, [_nonceA]);
      expect(r.signaling.sent, isEmpty, reason: 'no busy answer to the second caller');
      expect(r.notifier.state.callId, _callA);
    });
  });

  test('a window the plugin lists but never announced is read once the notifier looks (resume)', () {
    fakeAsync((async) {
      final r = rig(socketUp: false);
      r.callKit.show(_nonceA, _callA, announce: false);
      async.flushMicrotasks();
      expect(r.pending.fetches, isEmpty);
      r.socketUp = true;
      r.socket.add(true);
      async.flushMicrotasks();
      expect(r.notifier.state.status, CallStatus.incoming);
    });
  });

  group('SC-37 "Require PIN for calls" on every accept', () {
    test('a call read early waits for the passcode before it is answered', () {
      fakeAsync((async) {
        final gate = _Gate(wait: true);
        final r = rig(gate: gate);
        r.callKit.show(_nonceA, _callA);
        async.flushMicrotasks();
        r.callKit.emit(CallKitAction.accept, _nonceA);
        async.flushMicrotasks();
        expect(r.service.accepts, 0);
        gate.open();
        async.flushMicrotasks();
        expect(r.service.accepts, 1);
      });
    });

    test('a call read over the socket waits too (it went straight through before)', () {
      fakeAsync((async) {
        final gate = _Gate(wait: true);
        final r = rig(gate: gate, socketUp: false);
        r.signaling.push(_invite(_alice, _callA));
        async.flushMicrotasks();
        expect(r.notifier.state.status, CallStatus.incoming);
        // The window the app raised for it (Android: id = call id).
        r.callKit.show(_callA, _callA, announce: false);
        r.callKit.emit(CallKitAction.accept, _callA);
        async.flushMicrotasks();
        expect(r.service.accepts, 0);
        gate.open();
        async.flushMicrotasks();
        expect(r.service.accepts, 1);
      });
    });

    test('an accept of a window whose invite is unread waits before it fetches', () {
      fakeAsync((async) {
        final gate = _Gate(wait: true);
        final r = rig(gate: gate, socketUp: false);
        r.callKit.show(_nonceA, _callA);
        async.flushMicrotasks();
        r.callKit.emit(CallKitAction.accept, _nonceA);
        async.flushMicrotasks();
        expect(r.pending.fetches, isEmpty);
        gate.open();
        async.flushMicrotasks();
        expect(r.pending.fetches, [_nonceA]);
        expect(r.service.accepts, 1);
      });
    });

    test('a window closed while the accept waits is not answered', () {
      fakeAsync((async) {
        final gate = _Gate(wait: true);
        final r = rig(gate: gate);
        r.callKit.show(_nonceA, _callA);
        async.flushMicrotasks();
        r.callKit.emit(CallKitAction.accept, _nonceA);
        async.flushMicrotasks();
        // The caller gives up: its end arrives over the socket.
        r.signaling.push(CallSignalingEvent(
          type: 'call_end',
          senderSnowchatId: _alice,
          data: const {'callId': _callA, 'reason': 'ended'},
          timestamp: '',
        ));
        async.flushMicrotasks();
        gate.open();
        async.flushMicrotasks();
        expect(r.service.accepts, 0);
        async.elapse(const Duration(seconds: 4));
      });
    });
  });

  group('DR-8: an ENDED window', () {
    // P4 review round 2 (N-2): not a decline — but the call cannot ring with
    // its record gone, so it ends here under the ring-timeout rule (never left
    // "incoming" with nothing showing it); the caller's own end that comes
    // later adds nothing.
    test('a ringing window ended by something else is no decline: the call ends under the ring-timeout rule', () {
      fakeAsync((async) {
        final r = rig();
        r.callKit.show(_nonceA, _callA);
        async.flushMicrotasks();
        expect(r.notifier.state.status, CallStatus.incoming);
        r.callKit.windows.clear();
        r.callKit.emit(CallKitAction.ended, _nonceA);
        async.flushMicrotasks();
        expect(r.signaling.sent.map((e) => (e.$1, e.$2, e.$3['reason'])), [(_alice, 'call_end', 'timeout')],
            reason: 'no call_end (declined) to a caller who cancelled');
        expect(r.service.status, isNot(CallServiceStatus.incoming));
        r.signaling.push(CallSignalingEvent(
          type: 'call_end',
          senderSnowchatId: _alice,
          data: const {'callId': _callA, 'reason': 'ended'},
          timestamp: '',
        ));
        async.flushMicrotasks();
        expect(r.signaling.sent, hasLength(1));
        async.elapse(const Duration(seconds: 4));
      });
    });

    test('a window the user answered (waiting for the passcode) and then ended is the user\'s end', () {
      fakeAsync((async) {
        final gate = _Gate(wait: true);
        final r = rig(gate: gate);
        r.callKit.show(_nonceA, _callA);
        async.flushMicrotasks();
        r.callKit.emit(CallKitAction.accept, _nonceA);
        async.flushMicrotasks();
        r.callKit.windows.clear();
        // The plugin's word: the record had been answered (CallEnded.answered).
        r.callKit.emit(CallKitAction.ended, _nonceA, answered: true);
        async.flushMicrotasks();
        expect(gate.waiting, 0);
        expect(r.signaling.sent.map((e) => (e.$1, e.$2, e.$3['reason'])), [(_alice, 'call_end', 'declined')]);
        async.elapse(const Duration(seconds: 4));
      });
    });
  });

  group('DR-3: Accept on the app\'s own incoming screen', () {
    test('the passcode is required and the lock is up: nothing is answered, nothing waits', () {
      fakeAsync((async) {
        final gate = _Gate(wait: true);
        final r = rig(gate: gate, socketUp: false);
        r.signaling.push(_invite(_alice, _callA));
        async.flushMicrotasks();
        expect(r.notifier.state.status, CallStatus.incoming);
        unawaited(r.notifier.acceptInAppCall());
        async.flushMicrotasks();
        expect(r.service.accepts, 0);
        expect(gate.waiting, 0, reason: 'no wait is kept');
        gate.open();
        async.flushMicrotasks();
        expect(r.service.accepts, 0);
        unawaited(r.notifier.acceptInAppCall());
        async.flushMicrotasks();
        expect(r.service.accepts, 1, reason: 'after the passcode the same Accept answers');
      });
    });
  });

  group('DR-1: an accept waiting for the passcode is bound to its window', () {
    test('it expires: the lock opening later answers nothing', () {
      fakeAsync((async) {
        final gate = _Gate(wait: true);
        final r = rig(gate: gate);
        r.callKit.show(_nonceA, _callA);
        async.flushMicrotasks();
        r.callKit.emit(CallKitAction.accept, _nonceA);
        async.flushMicrotasks();
        expect(gate.waiting, 1);
        async.elapse(CallNotifier.deferredAcceptLimit + const Duration(seconds: 1));
        expect(gate.waiting, 0, reason: 'the wait is cancelled');
        gate.open();
        async.flushMicrotasks();
        expect(r.service.accepts, 0);
      });
    });

    test('a window gone without an event (the plugin no longer lists it) is not answered', () {
      fakeAsync((async) {
        final gate = _Gate(wait: true);
        final r = rig(gate: gate);
        r.callKit.show(_nonceA, _callA);
        async.flushMicrotasks();
        r.callKit.emit(CallKitAction.accept, _nonceA);
        async.flushMicrotasks();
        r.callKit.windows.clear();
        gate.open();
        async.flushMicrotasks();
        expect(r.service.accepts, 0);
      });
    });

    test('a new ring under the same id, not accepted by the user, is not answered', () {
      fakeAsync((async) {
        final gate = _Gate(wait: true);
        final r = rig(gate: gate, socketUp: false);
        r.signaling.push(_invite(_alice, _callA));
        async.flushMicrotasks();
        r.callKit.show(_callA, _callA, announce: false);
        r.callKit.emit(CallKitAction.accept, _callA);
        async.flushMicrotasks();
        expect(r.service.accepts, 0);
        // The window is replaced by a new one under the same id that rings,
        // not accepted (Android: the window id is the call id).
        r.callKit.windows
          ..clear()
          ..add(const SystemCallWindow(windowId: _callA, callId: _callA, accepted: false));
        gate.open();
        async.flushMicrotasks();
        expect(r.service.accepts, 0);
      });
    });

    test('a decline of the window takes its waiting accept with it', () {
      fakeAsync((async) {
        final gate = _Gate(wait: true);
        final r = rig(gate: gate);
        r.callKit.show(_nonceA, _callA);
        async.flushMicrotasks();
        r.callKit.emit(CallKitAction.accept, _nonceA);
        async.flushMicrotasks();
        expect(gate.waiting, 1);
        r.callKit.emit(CallKitAction.decline, _nonceA);
        async.flushMicrotasks();
        expect(gate.waiting, 0);
        async.elapse(const Duration(seconds: 4));
      });
    });

    test('a newer accept replaces the one waiting', () {
      fakeAsync((async) {
        final gate = _Gate(wait: true);
        final r = rig(gate: gate);
        r.callKit.show(_nonceA, _callA);
        async.flushMicrotasks();
        r.callKit.emit(CallKitAction.accept, _nonceA);
        async.flushMicrotasks();
        r.callKit.emit(CallKitAction.accept, _nonceA);
        async.flushMicrotasks();
        expect(gate.waiting, 1);
        gate.open();
        async.flushMicrotasks();
        expect(r.service.accepts, 1);
      });
    });
  });

  test('V3: a call read from a window the system shows never gets the in-app screen', () {
    fakeAsync((async) {
      final r = rig();
      r.callKit.show(_nonceA, _callA);
      async.flushMicrotasks();
      binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      async.elapse(const Duration(seconds: 4));
      expect(r.notifier.state.status, CallStatus.incoming);
      expect(r.notifier.state.inAppIncoming, isFalse);
    });
  });

  test('V3 / M-2: a call read from a record CallKit refused (the push reported first) gets the in-app screen', () {
    fakeAsync((async) {
      final r = rig();
      // The record is live with no system UI: the report of it succeeds, the
      // facade reads systemUi false.
      r.callKit.incomingResult = SystemIncomingResult.noSystemUi;
      r.callKit.show(_nonceA, _callA);
      async.flushMicrotasks();
      expect(r.notifier.state.status, CallStatus.incoming);
      expect(r.notifier.state.inAppIncoming, isTrue);
    });
  });
}
