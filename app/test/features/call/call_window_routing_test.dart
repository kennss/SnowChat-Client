/// @file        call_window_routing_test.dart
/// @description SC-36 / SC-43 in CallNotifier: the system call windows are read from the plugin with
///              their call ids (the record id is the call id on both platforms since 2026-12-19); the narrowed Fix B closes only the window of its call id and drops the
///              close's own decline event (an app-closed window never answers); the next call's
///              window is bound to that call; an accept on another call's window never accepts the
///              call that rings here; a window shown for another call is not taken as this call's.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-01
/// @lastUpdated 2026-12-19 (P4 review F-1: the windows are raised under their call ids; flutter_native_callkit: the parser cases are gone with the fork's list format — the facade reads CallSnapshot records, covered by callkit_manager_test.dart; the fake is FakeCallKitManager). Earlier 2026-12-18 (the CallKit fake has no mute events: CallKitManager.muteEvents, systemMuted). Earlier 2026-12-15 (the signaling fake takes the wait arguments of a send (cancel, waitUntil, connectWait)). Earlier 2026-12-01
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

import 'fake_call_kit.dart';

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

class _CallKit extends FakeCallKitManager {}

const _alice = 'snow0123456789abcdef0123456789abcdef';
const _mallory = 'snowfedcba9876543210fedcba9876543210';
const _callA = '6f1c2b8e-1d2a-4c3b-9e8f-0a1b2c3d4e5f';
const _callA2 = '8b3e4d0a-3f4c-4e5d-9a01-2c3d4e5f6071';
const _callM = '7a2d3c9f-2e3b-4d4c-8f90-1b2c3d4e5f60';
// A record's id is its call id on both platforms (design §8, P4 review F-1).
const _windowA = _callA;
const _windowA2 = _callA2;
const _windowM = _callM;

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
