/// @file        call_system_end_test.dart
/// @description How CallNotifier handles the ends of system call records on flutter_native_callkit (design
///              2026-12-18-native-callkit-design.md §8.1): an end of the bound call is handled through CallService
///              (decline / end / ring timeout; D-22: a provider reset ends the call — an answered or
///              connected call tells the peer 'failed', a call that only rang goes the ring-timeout rule) and acknowledged only after that; a stray end is acknowledged at once; the ends
///              the plugin held before this notifier listened are handled at construction, and one no notifier
///              here can answer (no signaling) is left unacknowledged for the notifier that can; the call's
///              records end with the call's cause, a busy end after the busy tone (D-25).
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-19
/// @lastUpdated 2026-12-19 (device test P4 review 3: the call_end holds are the facade's — CallKitManager.holdEnd —
///              so this CallService fake answers no endSendSettled; its declineCall / endCall model the send by their
///              hold. P4 review round 2, N-2: an end of a ringing record that only rang ends the call under the
///              ring-timeout rule. P4 review F-3: D-22 as one rule — a reset of an answered, active or outgoing call tells the
///              peer 'failed' (endCall(reason: 'failed')), a reset of a call that only rang is its ring timeout;
///              F-2: an ENDED of a ringing record is the user's end only when the record had been answered)
///
/// @functions
///  - _Service: CallService fake — status events pushed by the test, records declineCall / endCall (the held future
///    stands for the call_end in flight, so nothing is held with the facade)
///  - main(): the cases
library;

import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:snowchat/core/call/call_service.dart';
import 'package:snowchat/core/call/callkit_manager.dart';
import 'package:snowchat/features/call/providers/call_provider.dart';

import 'fake_call_kit.dart';

const _peer = 'snow0123456789abcdef0123456789abcdef';
const _callId = '6f1c2b8e-1d2a-4c3b-9e8f-0a1b2c3d4e5f';
const _strayId = '1d2e3f40-5a6b-4c7d-8e9f-a0b1c2d3e4f5';

class _Service extends Fake implements CallService {
  final _events = StreamController<CallServiceEvent>.broadcast();
  CallServiceStatus _status = CallServiceStatus.idle;
  String? _current;

  /// The reason of every declineCall, in order.
  final declines = <String>[];
  int ends = 0;

  /// The reason of every endCall, in order.
  final endReasons = <String>[];

  /// Holds declineCall / endCall until completed by the test.
  Completer<void>? hold;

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
  bool get isMuted => false;

  @override
  Future<void> declineCall({String reason = 'declined'}) async {
    declines.add(reason);
    await hold?.future;
  }

  @override
  Future<void> endCall({String reason = 'ended'}) async {
    ends++;
    endReasons.add(reason);
    await hold?.future;
  }

  void emit(
    CallServiceStatus status, {
    String? callId,
    String? endedReason,
    CallEndCause endCause = CallEndCause.endedByApp,
    Duration systemEndDelay = Duration.zero,
  }) {
    _status = status;
    _current = callId ?? _current;
    _events.add(CallServiceEvent(
      status: status,
      callId: _current,
      remoteSnowchatId: _peer,
      endedReason: endedReason,
      endCause: endCause,
      systemEndDelay: systemEndDelay,
    ));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  tearDown(() => debugDefaultTargetPlatformOverride = null);

  /// A notifier whose call [_callId] is [status] (Android: the record id is
  /// the call id).
  Future<(CallNotifier, _Service, FakeCallKitManager)> call(CallServiceStatus status) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    final service = _Service();
    final callKit = FakeCallKitManager();
    final notifier = CallNotifier(callService: service, callKitManager: callKit);
    if (status == CallServiceStatus.incoming) {
      service.emit(CallServiceStatus.incoming, callId: _callId);
    } else {
      service.emit(CallServiceStatus.connecting, callId: _callId);
      if (status == CallServiceStatus.active) service.emit(CallServiceStatus.active);
    }
    await pumpEventQueue();
    return (notifier, service, callKit);
  }

  group('the bound call', () {
    test("the user's decline goes through CallService and is acknowledged after it", () async {
      final (_, service, callKit) = await call(CallServiceStatus.incoming);
      service.hold = Completer<void>();
      callKit.emit(CallKitAction.decline, _callId);
      await pumpEventQueue();
      expect(service.declines, ['declined']);
      expect(callKit.ackedEnds, isEmpty, reason: 'not before the call_end went out');
      service.hold!.complete();
      await pumpEventQueue();
      expect(callKit.ackedEnds, [_callId]);
    });

    test('the ring time out is a timeout decline', () async {
      final (_, service, callKit) = await call(CallServiceStatus.incoming);
      callKit.emit(CallKitAction.timeout, _callId);
      await pumpEventQueue();
      expect(service.declines, ['timeout']);
      expect(callKit.ackedEnds, [_callId]);
    });

    test('the user ends a call under way on the system UI', () async {
      final (_, service, callKit) = await call(CallServiceStatus.active);
      callKit.emit(CallKitAction.ended, _callId);
      await pumpEventQueue();
      expect(service.ends, 1);
      expect(callKit.ackedEnds, [_callId]);
    });

    test('D-22 / F-3: a provider reset of a call that only rang is its ring timeout', () async {
      final (_, service, callKit) = await call(CallServiceStatus.incoming);
      callKit.emit(CallKitAction.reset, _callId, cause: CallKitEndCause.reset);
      await pumpEventQueue();
      expect(service.declines, ['timeout']);
      expect(callKit.ackedEnds, [_callId]);
    });

    test('D-22 / F-3: a provider reset of an answered call still ringing here tells the caller failed', () async {
      final (_, service, callKit) = await call(CallServiceStatus.incoming);
      callKit.emit(CallKitAction.reset, _callId, answered: true, cause: CallKitEndCause.reset);
      await pumpEventQueue();
      expect(service.declines, ['failed']);
      expect(callKit.ackedEnds, [_callId]);
    });

    test('D-22 / F-3: a provider reset ends a call under way and tells the peer failed', () async {
      final (_, service, callKit) = await call(CallServiceStatus.active);
      callKit.emit(CallKitAction.reset, _callId, answered: true, cause: CallKitEndCause.reset);
      await pumpEventQueue();
      expect(service.endReasons, ['failed']);
      expect(callKit.ackedEnds, [_callId]);
    });

    test('F-2: an ENDED of a ringing record is the user\'s end only when the plugin says it was answered', () async {
      final (_, service, callKit) = await call(CallServiceStatus.incoming);
      callKit.emit(CallKitAction.ended, _callId, cause: CallKitEndCause.failed);
      await pumpEventQueue();
      // P4 review round 2 (N-2): a record that only rang is not the user's
      // decline, but the call cannot ring without it — the ring-timeout rule.
      expect(service.declines, ['timeout'], reason: 'a record that only rang: no user decline');
      final (_, service2, callKit2) = await call(CallServiceStatus.incoming);
      callKit2.emit(CallKitAction.ended, _callId, answered: true, cause: CallKitEndCause.endedByUser);
      await pumpEventQueue();
      expect(service2.declines, ['declined']);
    });

    test('the same end replayed while it is handled is handled once', () async {
      final (_, service, callKit) = await call(CallServiceStatus.incoming);
      service.hold = Completer<void>();
      callKit.emit(CallKitAction.decline, _callId);
      callKit.emit(CallKitAction.decline, _callId);
      await pumpEventQueue();
      expect(service.declines, ['declined']);
      service.hold!.complete();
      await pumpEventQueue();
    });

    test('a stray end (no call of this device) is acknowledged at once', () async {
      final (_, service, callKit) = await call(CallServiceStatus.active);
      callKit.emit(CallKitAction.ended, _strayId);
      await pumpEventQueue();
      expect(service.ends, 0);
      expect(callKit.ackedEnds, [_strayId]);
    });
  });

  group("the call's records end with its cause", () {
    test('a declined call ends its record as declinedByUser', () async {
      final (_, service, callKit) = await call(CallServiceStatus.incoming);
      service.emit(CallServiceStatus.ended,
          endedReason: 'declined', endCause: CallEndCause.declinedByUser);
      await pumpEventQueue();
      expect(callKit.endings, contains((_callId, CallEndCause.declinedByUser)));
    });

    test('D-25: a busy end keeps the record up while the busy tone plays', () {
      fakeAsync((async) {
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        final service = _Service();
        final callKit = FakeCallKitManager();
        CallNotifier(callService: service, callKitManager: callKit);
        service.emit(CallServiceStatus.connecting, callId: _callId);
        async.flushMicrotasks();
        service.emit(CallServiceStatus.ended,
            endedReason: 'busy',
            endCause: CallEndCause.remoteEnded,
            systemEndDelay: CallService.busyToneDuration);
        async.flushMicrotasks();
        expect(callKit.endings, isEmpty);
        async.elapse(CallService.busyToneDuration);
        expect(callKit.endings, contains((_callId, CallEndCause.remoteEnded)));
      });
    });
  });

  group('ends held before this notifier listened (§8.1)', () {
    test('a decline no notifier here can answer (no signaling) is left unacknowledged', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      final callKit = FakeCallKitManager()
        ..pendingEnds.add(const CallKitEvent(action: CallKitAction.decline, callId: _callId));
      CallNotifier(callService: _Service(), callKitManager: callKit);
      await pumpEventQueue();
      expect(callKit.ackedEnds, isEmpty);
    });

    test('an end that asks nothing of anyone (a ringing record ended) is acknowledged', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      final callKit = FakeCallKitManager()
        ..pendingEnds.add(const CallKitEvent(action: CallKitAction.ended, callId: _callId));
      CallNotifier(callService: _Service(), callKitManager: callKit);
      await pumpEventQueue();
      expect(callKit.ackedEnds, [_callId]);
    });
  });
}
