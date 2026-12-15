/// @file        call_window_routing_test.dart
/// @description SC-36 / SC-43 in CallNotifier and CallKitManager: the system call window list is
///              parsed with each window's call id (Android: the window id; iOS: the PushKit nonce →
///              call id map); the narrowed Fix B closes only the window of its call id and drops the
///              close's own decline event (an app-closed window never answers); the next call's
///              window is bound to that call; an accept on another call's window never accepts the
///              call that rings here; a window shown for another call is not taken as this call's.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-01
/// @lastUpdated 2026-12-15 (the signaling fake takes the wait arguments of a send (cancel, waitUntil, connectWait)). Earlier 2026-12-01
///
/// @functions
///  - _Signaling: records sealed signaling; pushes events
///  - _CallKit: a CallKitManager whose windows and events the test drives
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

class _Signaling extends Fake implements CallSignaling {
  final sent = <(String, String, Map<String, dynamic>)>[];
  final _events = StreamController<CallSignalingEvent>.broadcast(sync: true);

  @override
  Stream<CallSignalingEvent> get onSignalingEvent => _events.stream;

  void push(CallSignalingEvent e) => _events.add(e);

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

class _CallKit extends Fake implements CallKitManager {
  final _events = StreamController<CallKitEvent>.broadcast();
  final _shown = StreamController<String>.broadcast();
  final windows = <SystemCallWindow>[];
  final ended = <String>[];

  void show(String windowId, String callId) {
    windows.add(SystemCallWindow(windowId: windowId, callId: callId, accepted: false));
    _shown.add(windowId);
  }

  void emit(CallKitAction action, String id) =>
      _events.add(CallKitEvent(action: action, callId: id));

  @override
  Future<List<SystemCallWindow>> systemCallWindows() async => List.of(windows);
  @override
  Stream<CallKitEvent> get events => _events.stream;
  @override
  Stream<void> get audioSessionActivated => const Stream.empty();
  @override
  Stream<String> get incomingShown => _shown.stream;
  @override
  DateTime? get lastShownIncomingAt => null;
  @override
  String? get lastShownIncomingId => null;
  @override
  Future<void> replayPendingFromBackground() async {}
  @override
  void clearLastShownIncomingId() {}
  @override
  Future<void> endCall(String callId) async {
    ended.add(callId);
    windows.removeWhere((w) => w.windowId == callId);
  }

  @override
  Future<void> showIncoming({required String callId}) async {}
  @override
  Future<void> updateCallerName({
    required String callId,
    required String callerName,
  }) async {}
}

const _alice = 'snow0123456789abcdef0123456789abcdef';
const _mallory = 'snowfedcba9876543210fedcba9876543210';
const _callA = '6f1c2b8e-1d2a-4c3b-9e8f-0a1b2c3d4e5f';
const _callA2 = '8b3e4d0a-3f4c-4e5d-9a01-2c3d4e5f6071';
const _callM = '7a2d3c9f-2e3b-4d4c-8f90-1b2c3d4e5f60';
const _windowA = '0c9d8e7f-6a5b-4c3d-8e2f-1a0b9c8d7e6f';
const _windowA2 = '1d0e9f80-7b6c-4d4e-9f30-2b1cad9e8f70';
const _windowM = '2e1fa091-8c7d-4e5f-a041-3c2dbeaf9081';

CallSignalingEvent _signal(String type, String from, String callId,
        {String? reason}) =>
    CallSignalingEvent(
      type: type,
      senderSnowchatId: from,
      data: {'callId': callId, 'reason': ?reason},
      timestamp: '',
    );

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  });
  tearDown(() => debugDefaultTargetPlatformOverride = null);

  (CallNotifier, CallService, _Signaling, _CallKit) setup() {
    final signaling = _Signaling();
    final callKit = _CallKit();
    final service = CallService(
      signaling: signaling,
      turnManager: _Turn(),
      systemCallWindows: callKit.systemCallWindows,
      isVouched: (_) async => false,
    );
    final notifier = CallNotifier(callService: service, callKitManager: callKit);
    return (notifier, service, signaling, callKit);
  }

  group('CallKitManager.parseSystemCallWindows', () {
    test('Android: the window id is the call id', () {
      final w = CallKitManager.parseSystemCallWindows([
        {'id': _callA, 'isAccepted': true},
      ]);
      expect(w.single.windowId, _callA);
      expect(w.single.callId, _callA);
      expect(w.single.accepted, isTrue);
    });

    test("iOS: a PushKit window's call id is the push's; an outgoing window is its own", () {
      final w = CallKitManager.parseSystemCallWindows(
        [
          {'id': _windowA, 'accepted': false},
          {'id': _windowM.toUpperCase()},
          {'id': _callA2},
          'junk',
        ],
        pushCallIds: {_windowA: _callA, _windowM: ''},
      );
      expect(w.map((e) => (e.windowId, e.callId)), [
        (_windowA, _callA),
        (_windowM.toUpperCase(), null),
        (_callA2, _callA2),
      ]);
    });
  });

  test("the narrowed Fix B closes only its call's window; the close's decline is not "
      'answered', () {
    fakeAsync((async) {
      final (notifier, _, signaling, callKit) = setup();
      callKit.windows.addAll(const [
        SystemCallWindow(windowId: _windowA, callId: _callA, accepted: false),
        SystemCallWindow(windowId: _windowM, callId: _callM, accepted: false),
      ]);
      signaling.push(_signal('call_end', _alice, _callA, reason: 'ended'));
      async.flushMicrotasks();
      expect(callKit.ended, [_windowA]);
      expect(callKit.windows.single.windowId, _windowM, reason: 'the other ring stays');
      // The plugin reports the close as a decline: dropped.
      callKit.emit(CallKitAction.decline, _windowA);
      async.flushMicrotasks();
      expect(callKit.ended, [_windowA], reason: 'nothing else is done for it');
      expect(signaling.sent, isEmpty);
      expect(notifier.state.status, CallStatus.idle);
    });
  });

  test('the next call within 60 s gets its own window, bound to it', () {
    fakeAsync((async) {
      final (notifier, _, signaling, callKit) = setup();
      callKit.windows.add(
          const SystemCallWindow(windowId: _windowA, callId: _callA, accepted: false));
      signaling.push(_signal('call_end', _alice, _callA, reason: 'ended'));
      async.flushMicrotasks();
      // Alice calls again: a new PushKit window, then the invite.
      callKit.show(_windowA2, _callA2);
      signaling.push(_signal('call_invite', _alice, _callA2));
      async.flushMicrotasks();
      expect(notifier.state.status, CallStatus.incoming);
      // The decline on the new window reaches the new call.
      callKit.emit(CallKitAction.decline, _windowA2);
      async.elapse(const Duration(milliseconds: 500));
      final end = signaling.sent.where((s) => s.$2 == 'call_end').single;
      expect(end.$1, _alice);
      expect(end.$3['callId'], _callA2);
      expect(end.$3['reason'], 'declined');
    });
  });

  test("an accept on another call's window never accepts the call ringing here", () {
    fakeAsync((async) {
      final (notifier, service, signaling, callKit) = setup();
      // Mallory's invite is bound first; Alice's PushKit window rings too.
      signaling.push(_signal('call_invite', _mallory, _callM));
      callKit.windows.add(
          const SystemCallWindow(windowId: _windowA, callId: _callA, accepted: false));
      async.flushMicrotasks();
      expect(notifier.state.callId, _callM);
      callKit.emit(CallKitAction.accept, _windowA);
      async.flushMicrotasks();
      expect(service.status, CallServiceStatus.incoming, reason: 'not accepted');
      expect(signaling.sent.where((s) => s.$2 == 'call_answer'), isEmpty);
    });
  });

  test("a window shown for another call is not this call's", () {
    fakeAsync((async) {
      final (notifier, _, signaling, callKit) = setup();
      signaling.push(_signal('call_invite', _alice, _callA));
      async.flushMicrotasks();
      callKit.show(_windowM, _callM);
      async.flushMicrotasks();
      // Its decline does not decline Alice's call.
      callKit.emit(CallKitAction.decline, _windowM);
      async.flushMicrotasks();
      expect(notifier.state.status, CallStatus.incoming);
      expect(signaling.sent, isEmpty);
    });
  });
}
