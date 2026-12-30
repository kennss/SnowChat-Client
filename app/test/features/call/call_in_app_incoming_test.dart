/// @file        call_in_app_incoming_test.dart
/// @description V3 of the VoIP ring-end design (TO-DO/2026-11-21-voip-ring-end-design.md), decided since
///              2026-12-19 by the system report's result (design 2026-12-18-native-callkit-design.md §6.1):
///              the ringing call is reported on both platforms; on iOS a CallKit refusal
///              (SystemIncomingResult.noSystemUi) makes the in-app incoming screen the call's UI at once; a
///              shown report never does; a late window takes over a call still ringing in-app; a late window
///              for a call already handled in-app is closed and its events never touch the call. The in-app
///              Accept answers the system call too. Android: D-11 — the incoming screen of a ringing call
///              opens while the app is visible, and when the app comes back.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-11-21
/// @lastUpdated 2026-12-30 (acceptInAppCall() takes no relay setting). Earlier 2026-12-19 (P4 review: the window id is the call id; a busy / alreadyEnded report ends the call with
///              no in-app screen, M-1). Earlier 2026-12-19 (flutter_native_callkit: V3 by the report's result, no grace timer; the fake is
///              FakeCallKitManager; D-11 and the in-app answer cases). Earlier 2026-12-18 (the CallKit fake has no mute events: CallKitManager.muteEvents, systemMuted). Earlier 2026-12-15 (the signaling fake takes the wait arguments of a send (cancel, waitUntil, connectWait)). Earlier 2026-12-01 (SC-36: a window counts for the ringing call only when the plugin's
///              window list gives it that call id — the fake lists its windows; the nonce is a
///              UUID). Earlier 2026-11-29 (W-14: the fake signaling answers SendResult.accepted). Earlier 2026-11-23 (_CallKit records showIncoming / updateCallerName: the Android branch
///              of CallNotifier now runs under debugDefaultTargetPlatformOverride)
///
/// @functions
///  - _Signaling: records sealed signaling; no events of its own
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
  final sent = <(String, Map<String, dynamic>)>[];
  final _events = StreamController<CallSignalingEvent>.broadcast();

  @override
  Stream<CallSignalingEvent> get onSignalingEvent => _events.stream;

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

class _Turn extends Fake implements TurnCredentialManager {}

const _caller = 'snow0123456789abcdef0123456789abcdef';
const _callId = '6f1c2b8e-1d2a-4c3b-9e8f-0a1b2c3d4e5f';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  });
  tearDown(() => debugDefaultTargetPlatformOverride = null);

  (CallNotifier, CallService, _Signaling, FakeCallKitManager) ringing(FakeAsync async,
      {SystemIncomingResult report = SystemIncomingResult.shown}) {
    final signaling = _Signaling();
    final callKit = FakeCallKitManager()..incomingResult = report;
    final service = CallService(signaling: signaling, turnManager: _Turn());
    final notifier = CallNotifier(callService: service, callKitManager: callKit);
    service.handleIncomingInvite(
      callId: _callId,
      callerSnowchatId: _caller,
      remoteWantsRelay: false,
    );
    async.flushMicrotasks();
    expect(notifier.state.status, CallStatus.incoming);
    return (notifier, service, signaling, callKit);
  }

  test('the ringing call is reported to the plugin, anonymous', () {
    fakeAsync((async) {
      final (_, _, _, callKit) = ringing(async);
      expect(callKit.raised, [_callId]);
    });
  });

  test('CallKit refused the report: the in-app screen at once', () {
    fakeAsync((async) {
      final (notifier, _, _, _) = ringing(async, report: SystemIncomingResult.noSystemUi);
      expect(notifier.state.inAppIncoming, isTrue);
    });
  });

  test('a shown report: never the in-app screen', () {
    fakeAsync((async) {
      final (notifier, _, _, _) = ringing(async);
      async.elapse(const Duration(seconds: 20));
      expect(notifier.state.inAppIncoming, isFalse);
    });
  });

  test('M-1: a report the plugin answers busy or alreadyEnded never gets the in-app screen', () {
    for (final report in [SystemIncomingResult.busy, SystemIncomingResult.alreadyEnded]) {
      fakeAsync((async) {
        final callKit = FakeCallKitManager()..incomingResult = report;
        final service = CallService(signaling: _Signaling(), turnManager: _Turn());
        final notifier = CallNotifier(callService: service, callKitManager: callKit);
        service.handleIncomingInvite(callId: _callId, callerSnowchatId: _caller, remoteWantsRelay: false);
        async.elapse(const Duration(milliseconds: 500));
        expect(notifier.state.inAppIncoming, isFalse, reason: '$report');
        expect(notifier.state.status, CallStatus.ended, reason: '$report: no invisible incoming call');
        async.elapse(const Duration(seconds: 4));
      });
    }
  });

  test('a late CallKit window takes over a call still ringing in-app', () {
    fakeAsync((async) {
      final (notifier, _, _, callKit) = ringing(async, report: SystemIncomingResult.noSystemUi);
      expect(notifier.state.inAppIncoming, isTrue);
      callKit.show(_callId, _callId);
      async.flushMicrotasks();
      expect(notifier.state.inAppIncoming, isFalse);
      expect(notifier.state.status, CallStatus.incoming);
      expect(callKit.ended, isEmpty, reason: 'the window is the UI now');
    });
  });

  test('a late window for a call handled in-app is closed and ignored', () {
    fakeAsync((async) {
      final (notifier, _, signaling, callKit) = ringing(async, report: SystemIncomingResult.noSystemUi);
      expect(notifier.state.inAppIncoming, isTrue);
      // Declined on the in-app screen.
      unawaited(notifier.declineCall());
      // _cleanup finishes on a later macrotask; stay inside the 3 s ended
      // phase (ended → idle).
      async.elapse(const Duration(milliseconds: 500));
      expect(notifier.state.status, CallStatus.ended);
      expect(callKit.endings.where((e) => e.$1 == _callId).map((e) => e.$2),
          contains(CallEndCause.declinedByUser),
          reason: 'the record ends as the user declined it');
      final sentBefore = signaling.sent.length;

      final endedBefore = callKit.ended.length;
      callKit.show(_callId, _callId);
      async.flushMicrotasks();
      expect(callKit.ended.skip(endedBefore), [_callId],
          reason: 'the stray window is closed');
      // Closing it fires its own end event: it must not reach the call.
      callKit.emit(CallKitAction.decline, _callId);
      async.flushMicrotasks();
      expect(signaling.sent.length, sentBefore);
      expect(callKit.ackedEnds, contains(_callId), reason: 'a dropped end is acknowledged');
    });
  });

  test("the in-app Accept answers the system call", () {
    fakeAsync((async) {
      final (notifier, _, _, callKit) = ringing(async, report: SystemIncomingResult.noSystemUi);
      unawaited(notifier.acceptInAppCall());
      async.flushMicrotasks();
      expect(callKit.answered, [_callId]);
    });
  });

  test('Android: no in-app screen; D-11 opens the incoming screen while visible', () {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    fakeAsync((async) {
      final (notifier, _, _, callKit) = ringing(async);
      expect(notifier.state.inAppIncoming, isFalse);
      expect(callKit.incomingScreens, [_callId]);
    });
  });

  test('Android D-11: a call ringing while hidden gets its screen when the app comes back', () {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    fakeAsync((async) {
      binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      final (notifier, _, _, callKit) = ringing(async);
      expect(callKit.incomingScreens, isEmpty, reason: 'not while hidden');
      callKit.show(_callId, _callId);
      binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      notifier.didChangeAppLifecycleState(AppLifecycleState.resumed);
      async.flushMicrotasks();
      expect(callKit.incomingScreens, [_callId]);
    });
  });
}
