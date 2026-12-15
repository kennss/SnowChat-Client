/// @file        call_start_failure_test.dart
/// @description A call whose start fails once it is outgoing (no call relay credentials, no microphone, a signal
///              that cannot be sent — here the first collaborator the start touches throws) ends at once: the
///              service emits ended with a reason the call screen names ('failed' / 'permission_denied'), goes
///              back to idle, sends no call_end (the invite never left), and the next call can start.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-09
/// @lastUpdated 2026-12-15 (the signaling fake takes the wait arguments of a send (cancel, waitUntil, connectWait)). Earlier 2026-12-09
///
/// @functions
///  - main(): the cases.
library;

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:snowchat/core/call/call_service.dart';
import 'package:snowchat/core/call/call_signaling.dart';
import 'package:snowchat/core/call/turn_credential_manager.dart';
import 'package:snowchat/features/call/providers/call_provider.dart' show callStartFailureText;

class _Signaling extends Fake implements CallSignaling {
  final _events = StreamController<CallSignalingEvent>.broadcast();
  final sent = <String>[];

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
    sent.add(eventType);
    return const SendResult.accepted();
  }
}

class _Turn extends Fake implements TurnCredentialManager {}

const _peer = 'snow0123456789abcdef0123456789abcdef';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  // The microphone check (record plugin): no permission on this "device".
  setUp(() {
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('com.llfbandit.record/messages'),
      (call) async => call.method == 'hasPermission' ? false : null,
    );
  });

  test('a start that fails once outgoing ends the call and frees the service', () async {
    final signaling = _Signaling();
    final service = CallService(signaling: signaling, turnManager: _Turn());
    final events = <CallServiceEvent>[];
    final sub = service.events.listen(events.add);

    await service.startCall(recipientSnowchatId: _peer, alwaysRelay: false);
    await Future<void>.delayed(Duration.zero);

    expect(events.first.status, CallServiceStatus.outgoing);
    final ended = events.where((e) => e.status == CallServiceStatus.ended).toList();
    expect(ended, hasLength(1));
    expect(ended.single.endedReason, 'permission_denied', reason: 'no microphone permission here');
    expect(service.status, CallServiceStatus.idle);
    expect(signaling.sent, isNot(contains('call_end')), reason: 'no invite left, nobody to tell');

    // The next call is not refused as "already in progress".
    events.clear();
    await service.startCall(recipientSnowchatId: _peer, alwaysRelay: false);
    await Future<void>.delayed(Duration.zero);
    expect(events.map((e) => e.status), containsAllInOrder([CallServiceStatus.outgoing, CallServiceStatus.ended]));
    await sub.cancel();
  });

  test('the words of a call button that could not start', () {
    expect(callStartFailureText(StateError('Already in a call')), "You're already in a call.");
    expect(callStartFailureText(Exception('x')), 'Could not start the call.');
  });
}
