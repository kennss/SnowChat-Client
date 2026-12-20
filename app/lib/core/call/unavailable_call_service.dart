/// @file        unavailable_call_service.dart
/// @description The CallService stand-in of a container with no call service — no account signed in, a start-up
///              login refused (404 / 403), or a build that pins no group server keys. CallNotifier listens to the
///              service's streams in its constructor, so every stream is a silent empty stream; state getters say
///              "no call"; operations throw a clear StateError (nothing can be called, accepted or ended without
///              the sealed sender service).
///
///              Every member is written out: no noSuchMethod. Until 2026-12-20 the stand-in (then
///              _UnavailableCallService in providers.dart) forwarded unknown members to a throwing noSuchMethod,
///              so a stream added to CallService on 2026-12-17 (reconnectingEvents) compiled and threw when the
///              idle CallNotifier subscribed to it — callProvider failed whenever no session existed, and the
///              lock screen's call layer (_CallAboveLock) drew an ErrorWidget over the keypad: the app lock could
///              not be opened with the right passcode (emulator test of the account switch, 2026-12-20). Now a
///              member added to CallService is a compile error here.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-20
/// @lastUpdated 2026-12-20
///
/// @functions
///  - UnavailableCallService: empty streams, idle state getters, throwing operations
library;

import 'call_service.dart';
import 'callkit_manager.dart' show kAnonymousCallName;
import 'call_signaling.dart' show CallSignalingEvent;

/// A CallService with no call behind it. See the file header.
class UnavailableCallService implements CallService {
  static Never _unavailable() =>
      throw StateError('VoIP not initialized — SealedSender service unavailable');

  // ── Streams CallNotifier subscribes to: silent ──
  @override
  Stream<CallServiceEvent> get events => const Stream<CallServiceEvent>.empty();
  @override
  Stream<CallSasEvent> get sasEvents => const Stream<CallSasEvent>.empty();
  @override
  Stream<UnboundCallEnd> get unboundEnds => const Stream<UnboundCallEnd>.empty();
  @override
  Stream<bool> get reconnectingEvents => const Stream<bool>.empty();

  // ── State: no call ──
  @override
  CallServiceStatus get status => CallServiceStatus.idle;
  @override
  String? get callId => null;
  @override
  String? get remoteSnowchatId => null;
  @override
  String? get remoteDisplayName => null;
  @override
  bool get isMuted => false;
  @override
  bool isCallPeer(String snowId) => false;
  @override
  CallSignalingEvent? bufferedOfferOf(String sender) => null;
  @override
  Future<void> remoteEventsSettled() => Future<void>.value();

  // ── Operations: unavailable ──
  @override
  Future<void> startCall({
    required String recipientSnowchatId,
    required bool alwaysRelay,
    String? remoteDisplayName,
    String systemCallName = kAnonymousCallName,
  }) async =>
      _unavailable();
  @override
  void handleIncomingInvite({
    required String callId,
    required String callerSnowchatId,
    required bool remoteWantsRelay,
    String? callerDisplayName,
  }) =>
      _unavailable();
  @override
  Future<void> acceptCall({required bool localAlwaysRelay}) async => _unavailable();
  @override
  Future<void> declineCall({String reason = 'declined'}) async => _unavailable();
  @override
  Future<void> endCall({String reason = 'ended'}) async => _unavailable();
  @override
  Future<bool> isVouchedPeer(String snowId) async => _unavailable();
  @override
  void rememberEndedElsewhere(String callId) => _unavailable();
  @override
  void setMuted(bool muted) => _unavailable();
  @override
  void toggleMute() => _unavailable();
  @override
  void emitSasForTest(String sas) => _unavailable();
  @override
  Future<void> attachCallForTest({
    required String callId,
    required String remoteSnowchatId,
    required bool offerer,
    bool relay = false,
  }) async =>
      _unavailable();

  // Nothing is held.
  @override
  Future<void> dispose() => Future<void>.value();
}
