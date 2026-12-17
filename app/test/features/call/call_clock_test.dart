/// @file        call_clock_test.dart
/// @description The call clock starts once: ICE reports connected, then completed (and connected again after a
///              recovery) — each an `active` from CallService. The call screen's time used to restart at 00:00 on the
///              second one (seen on the emulators during the 2026-12-11 QA-12 check).
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-11
/// @lastUpdated 2026-12-17 (CallState.reconnecting follows CallService.reconnectingEvents, the clock
///              keeps running through it; systemCallLabel(reconnecting:)). Earlier 2026-12-11
///
/// @functions
///  - _Service: a CallService whose events the test sends
///  - main(): the case
library;

import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:snowchat/core/call/call_service.dart';
import 'package:snowchat/features/call/providers/call_provider.dart';

class _Service extends Fake implements CallService {
  final controller = StreamController<CallServiceEvent>.broadcast(sync: true);
  final reconnecting = StreamController<bool>.broadcast(sync: true);

  @override
  Stream<CallServiceEvent> get events => controller.stream;
  @override
  Stream<CallSasEvent> get sasEvents => const Stream.empty();
  @override
  Stream<UnboundCallEnd> get unboundEnds => const Stream.empty();
  @override
  Stream<bool> get reconnectingEvents => reconnecting.stream;
}

const _peer = 'snow0123456789abcdef0123456789abcdef';
const _callId = '6f1c2b8e-1d2a-4c3b-9e8f-0a1b2c3d4e5f';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('a second active (ICE completed, a recovery) keeps the time the call came up', () {
    fakeAsync((async) {
      final service = _Service();
      final notifier = CallNotifier(callService: service);
      service.controller
        ..add(const CallServiceEvent(status: CallServiceStatus.outgoing, callId: _callId, remoteSnowchatId: _peer))
        ..add(const CallServiceEvent(status: CallServiceStatus.connecting, callId: _callId, remoteSnowchatId: _peer))
        ..add(const CallServiceEvent(status: CallServiceStatus.active, callId: _callId, remoteSnowchatId: _peer));
      async.flushMicrotasks();
      final started = notifier.state.callStartedAt;
      expect(started, isNotNull);

      async.elapse(const Duration(seconds: 13));
      service.controller.add(const CallServiceEvent(status: CallServiceStatus.active, callId: _callId, remoteSnowchatId: _peer));
      async.flushMicrotasks();
      expect(notifier.state.status, CallStatus.active);
      expect(notifier.state.callStartedAt, started);
    });
  });

  test('reconnecting: set while connecting or active, cleared when the path is back; the clock goes on', () {
    fakeAsync((async) {
      final service = _Service();
      final notifier = CallNotifier(callService: service);
      service.reconnecting.add(true);
      expect(notifier.state.reconnecting, isFalse, reason: 'no call');
      service.controller
        ..add(const CallServiceEvent(status: CallServiceStatus.outgoing, callId: _callId, remoteSnowchatId: _peer))
        ..add(const CallServiceEvent(status: CallServiceStatus.connecting, callId: _callId, remoteSnowchatId: _peer))
        ..add(const CallServiceEvent(status: CallServiceStatus.active, callId: _callId, remoteSnowchatId: _peer));
      final started = notifier.state.callStartedAt;
      service.reconnecting.add(true);
      expect(notifier.state.reconnecting, isTrue);
      expect(notifier.state.status, CallStatus.active);
      service.reconnecting.add(false);
      service.controller.add(const CallServiceEvent(status: CallServiceStatus.active, callId: _callId, remoteSnowchatId: _peer));
      expect(notifier.state.reconnecting, isFalse);
      expect(notifier.state.callStartedAt, started);
      notifier.dispose();
    });
  });

  test('systemCallLabel: Reconnecting… in front of the safety number', () {
    expect(CallNotifier.systemCallLabel(name: 'Alice', sas: '4781', reconnecting: true),
        'Reconnecting… · 4781 · Alice');
    expect(CallNotifier.systemCallLabel(sas: '4781', reconnecting: true),
        'SnowChat Call · Reconnecting… · 4781');
    expect(CallNotifier.systemCallLabel(name: 'Alice', sas: '4781'), '4781 · Alice');
    expect(CallNotifier.systemCallLabel(sas: '4781'), 'SnowChat Call · 4781');
  });
}
