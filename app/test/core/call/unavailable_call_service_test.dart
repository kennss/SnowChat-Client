/// @file        unavailable_call_service_test.dart
/// @description The CallService stand-in of a container with no call service: a CallNotifier builds on it (every
///              stream it subscribes to is there — the 2026-12-20 emulator test found reconnectingEvents missing,
///              which made callProvider fail with no session and blocked the app lock), its state says "no call",
///              and every operation throws a StateError.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-20
/// @lastUpdated 2026-12-20
///
/// @functions
///  - main(): the cases
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:snowchat/core/call/call_service.dart';
import 'package:snowchat/core/call/unavailable_call_service.dart';
import 'package:snowchat/features/call/providers/call_provider.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('a CallNotifier builds on it and stays idle', () async {
    final notifier = CallNotifier(callService: UnavailableCallService());
    expect(notifier.state.status, CallStatus.idle);
    await Future<void>.delayed(Duration.zero);
    expect(notifier.state.status, CallStatus.idle);
    notifier.dispose();
  });

  test('state: no call', () async {
    final s = UnavailableCallService();
    expect(s.status, CallServiceStatus.idle);
    expect(s.callId, isNull);
    expect(s.remoteSnowchatId, isNull);
    expect(s.remoteDisplayName, isNull);
    expect(s.isMuted, isFalse);
    expect(s.isCallPeer('snow0123456789abcdef0123456789abcdef'), isFalse);
    expect(s.bufferedOfferOf('snow0123456789abcdef0123456789abcdef'), isNull);
    await s.remoteEventsSettled();
    await s.dispose();
    expect(await s.reconnectingEvents.isEmpty, isTrue);
    expect(await s.events.isEmpty, isTrue);
    expect(await s.sasEvents.isEmpty, isTrue);
    expect(await s.unboundEnds.isEmpty, isTrue);
  });

  test('operations throw a StateError', () async {
    final s = UnavailableCallService();
    const peer = 'snow0123456789abcdef0123456789abcdef';
    await expectLater(s.startCall(recipientSnowchatId: peer, alwaysRelay: false), throwsStateError);
    await expectLater(s.acceptCall(localAlwaysRelay: false), throwsStateError);
    await expectLater(s.declineCall(), throwsStateError);
    await expectLater(s.endCall(), throwsStateError);
    await expectLater(s.isVouchedPeer(peer), throwsStateError);
    expect(() => s.handleIncomingInvite(callId: 'c', callerSnowchatId: peer, remoteWantsRelay: false),
        throwsStateError);
    expect(() => s.rememberEndedElsewhere('c'), throwsStateError);
    expect(() => s.setMuted(true), throwsStateError);
    expect(s.toggleMute, throwsStateError);
  });
}
