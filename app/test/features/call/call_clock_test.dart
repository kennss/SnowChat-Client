/// @file        call_clock_test.dart
/// @description The call clock starts once: ICE reports connected, then completed (and connected again after a
///              recovery) — each an `active` from CallService. The call screen's time used to restart at 00:00 on the
///              second one (seen on the emulators during the 2026-12-11 QA-12 check).
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-11
/// @lastUpdated 2026-12-11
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

  @override
  Stream<CallServiceEvent> get events => controller.stream;
  @override
  Stream<CallSasEvent> get sasEvents => const Stream.empty();
  @override
  Stream<UnboundCallEnd> get unboundEnds => const Stream.empty();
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
}
