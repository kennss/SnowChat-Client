/// @file        call_end_ack_after_send_test.dart
/// @description Device test P4 — background end (design Documentation/TO-DO/2026-12-18-native-callkit-design.md §8.1):
///              a system record's end is acknowledged to the plugin only after the call_end of that call has left —
///              sent, failed or given up — never before, while the cleanup does not wait for the send. On iOS the
///              acknowledgement ends the Runner's background task (CallHostDelegate), and the iPhone 13 log showed the
///              app suspended 165 ms after a lock-screen decline, the call_end still waiting for its sender
///              certificate. One case per user-end path of CallNotifier._onCallKitEvent: the bound decline, the DR-8
///              end of an answered ringing record, the end of a call under way, the cancel of an outgoing call, a
///              reset of a call under way, the decline of a window whose invite is unread (the pending path), the
///              pending path that finds the invite bound meanwhile; a failed send still acknowledges; an end that
///              sends nothing acknowledges at once. Review round 3 (merged from its dynamic review): the facade is the
///              one place that acknowledges an end — CallKitManager.holdEnd registers every call_end in flight before
///              the call's record ends, and every acknowledgement of that id waits for it: the pending timeout of an
///              answered window held for the passcode (R3-1), the in-app hang-up whose end the facade acknowledges
///              itself (R3-2, also through the real CallKitManager); an end in hand is not handled again by a notifier
///              built while it waits for its send (R3-3); the real CallKitManager on a fake plugin channel holds an
///              app-caused end until its send settled and acknowledges an end with nothing held at once. Review
///              round 4 (merged from its dynamic review): a taken end is acknowledged or released, never dropped —
///              the pending path whose notifier is disposed while it awaits the window's take still sends its
///              call_end and acknowledges after it (F-1); the acknowledgement gives the take back, so the end of a
///              new record of the same id is handled (R4-1); a take never acknowledged lapses on a Timer (F-2, F-3);
///              an app-made end read back while its call_end is in flight is acknowledged once (R4-2); a fresh facade
///              (new engine) lists an end the old engine took and never acknowledged. Review round 5 (merged from
///              call_end_ack_review5_test.dart): the app rebuilds the notifier with a NEW CallService and CallSignaling
///              when the sign-in state flips (_World does the same) — F-1 with the take answered after the rebuild
///              (its invite read into the disposed signaling, answered from the facts the take kept) and with the
///              take failed (fetched again on the new session); the current CallService drops a later copy of the
///              declined invite (R5-2 dynamic, both take outcomes, and the no-rebuild control); signed out with the
///              invite unknown the end is released and the next real notifier answers it; with the invite known it
///              is parked taken and answered once a session is back, or given back when its facts lapse; the Android
///              cold decline goes back after the end is handled past a rebuild; an acknowledgement the plugin refused
///              keeps the take until it lapses (R5-2 static). Review round 6 (merged from
///              call_end_ack_review6_test.dart): the end state is bound to its account — a parked end, a released end,
///              kept invite facts or an in-flight pending path of account A is never fetched, read or answered under
///              account B signed in on the same engine (each layer alone holds: the account checks and the account
///              change's closing of A's records), the same account still answers; a stashed accept of A is not
///              resumed under B; a take's facts answer an end after a later rebuild with no refetch (dynamic R6-2)
///              and lapse with the TTL; the L-2 timeout across a rebuild sends one call_end (static R6-3); the
///              restart on an account change acknowledges the ends (after their held call_end) and ends the live
///              records with nothing sent before it restarts, through the fake and the real facade. Review round 7
///              (merged from call_end_ack_review7_test.dart): one provider container hosts one account (_World.hosted):
///              an end the signed-out placeholder released is never fetched or answered by another account's
///              notifier on that container (R7-1), a token that names no account acts for nothing (R7-4), an end
///              deferred behind the account change's close is refused (R7-3), a stashed accept is resumed only by a
///              container of its account, and the restart's hand-over goes to its identity once.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-19
/// @lastUpdated 2026-12-19 (review round 7: the cases of call_end_ack_review7_test.dart merged here; _World hosts
///              account A (hostedAccount), the fake's closes replace accountChanges; R7-3 / R7-4 cases. Review round 6: the cases of call_end_ack_review6_test.dart merged here; _World binds each
///              session to an account (sessionAccount) and records fetches and vouch reads per account; R6-1 in-flight,
///              stashed-accept, R6-3 and container-restart cases added; _TombstoneTransport lists live records too.
///              Review round 5: the cases of call_end_ack_review5_test.dart merged here; the F-1 case
///              rebuilds with new CallService / CallSignaling instances (_World) and covers a take that answered and one
///              that failed; signed-out release / park, the cold decline past a rebuild and the refused acknowledgement
///              added. Review round 4: the cases of call_end_ack_review4_test.dart merged here, F-1 / F-2 / F-3
///              cases added; _PluginLikeCallKit takes an app-made end before it acknowledges it, as the facade does.
///              Review round 3: the cases of call_end_ack_review3_test.dart merged here; the registry is
///              the facade's — CallService.endSendSettled is gone, its cases now test CallKitManager.holdEnd)
///
/// @functions
///  - _HeldSignaling: CallSignaling fake whose call_end sends wait until the test releases or fails them
///  - _Service: a CallService whose accept is recorded instead of run
///  - _Pc / _Turn / _Sessions: the peer connection, TURN and session fakes for a call under way
///  - _Rig: CallNotifier + _Service + FakeCallKitManager + the server's pending list
///  - _World: the facade, the current session (signaling + CallService) and the pending list as the providers hold
///    them — rebuild / signOut / signIn replace the session and dispose the old one, as a sign-in state flip does;
///    each session belongs to an account (signIn(idle, who) switches it), fetches and vouch reads recorded per account
///  - _PluginLikeCallKit: FakeCallKitManager whose endCall of a live record raises the plugin's end the way the facade
///    passes it on (app-made causes acknowledged by the facade, the others as events)
///  - _WireTransport: a NativeCallKitTransport whose endCall of a live id pushes the plugin's CallEnded wire event
///  - _TombstoneTransport: a NativeCallKitTransport whose calls() lists the tombstones the test sets (an acknowledged
///    one goes; refuseAcks: the acknowledgement fails) and the live records (endCall of one pushes its CallEnded)
///  - main(): the cases
library;

import 'dart:async';
import 'dart:convert';

import 'package:fake_async/fake_async.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_native_callkit/flutter_native_callkit.dart'
    show CallKitErrorCode, CallKitException, NativeCallKit, NativeCallKitTransport;
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:snowchat/app/app_reset.dart'
    show OnboardingResume, OnboardingResumeKind, isAccountChange, restartForAccountChange, takeOnboardingResume;
import 'package:snowchat/core/call/call_service.dart';
import 'package:snowchat/core/call/call_signaling.dart';
import 'package:snowchat/core/call/callkit_manager.dart';
import 'package:snowchat/core/call/turn_credential_manager.dart';
import 'package:snowchat/core/crypto/signal_session_manager.dart';
import 'package:snowchat/core/network/token_manager.dart';
import 'package:snowchat/features/call/providers/call_provider.dart';

import 'fake_call_kit.dart';

const _alice = 'snow0123456789abcdef0123456789abcdef';
const _bob = 'snowfedcba9876543210fedcba9876543210';
const _callA = '6f1c2b8e-1d2a-4c3b-9e8f-0a1b2c3d4e5f';

CallSignalingEvent _invite(String from, String callId) => CallSignalingEvent(
      type: 'call_invite',
      senderSnowchatId: from,
      data: {'callId': callId},
      timestamp: '',
    );

/// A call_end send the test holds.
class _HeldSend {
  _HeldSend(this.recipient, this.reason);
  final String recipient;
  final String? reason;
  final completer = Completer<SendResult>();
}

class _HeldSignaling extends Fake implements CallSignaling {
  final _events = StreamController<CallSignalingEvent>.broadcast(sync: true);
  final envelopes = <String, CallSignalingEvent>{};

  /// Every call_end, in order; each waits until released or failed.
  final ends = <_HeldSend>[];

  @override
  Stream<CallSignalingEvent> get onSignalingEvent => _events.stream;

  @override
  SignalSessionManager get sessionManager => _Sessions();

  @override
  Future<CallSignalingEvent?> parseEnvelope(String envelopeBase64) async => envelopes[envelopeBase64];

  @override
  Future<SendResult> sendSealedSignaling({
    required String recipientSnowchatId,
    required String eventType,
    required Map<String, dynamic> innerPayload,
    Future<void>? cancel,
    Future<void>? waitUntil,
    Duration connectWait = CallSignaling.defaultConnectWait,
  }) {
    if (eventType != 'call_end') return Future.value(const SendResult.accepted());
    final held = _HeldSend(recipientSnowchatId, innerPayload['reason'] as String?);
    ends.add(held);
    return held.completer.future;
  }

  @override
  void clearProcessedEnvelopes() {}

  /// As CallSignaling: the read event goes to [onRead] before its dispatch; a
  /// disposed signaling ([close]) reads it and dispatches nothing.
  @override
  Future<void> injectEnvelope(
    String envelopeBase64, {
    DateTime? queuedAt,
    void Function(CallSignalingEvent event)? onRead,
  }) async {
    final e = envelopes[envelopeBase64];
    if (e == null) throw StateError('unreadable');
    onRead?.call(e);
    if (_events.isClosed) return;
    _events.add(e);
  }

  /// A signal that reaches this signaling another way (socket, queue).
  void deliver(CallSignalingEvent e) => _events.add(e);

  /// CallSignaling.dispose: the stream closes.
  Future<void> close() => _events.close();

  /// The call_end [i] left (the server took it).
  void release([int i = 0]) => ends[i].completer.complete(const SendResult.accepted());

  /// The call_end [i] failed (no connection within its wait, a refusal).
  void fail([int i = 0]) => ends[i].completer.completeError(StateError('not sent'));

  List<(String, String?)> get sent => [for (final e in ends) (e.recipient, e.reason)];
}

class _Turn extends Fake implements TurnCredentialManager {
  @override
  Future<List<Map<String, dynamic>>> getIceServers() async => const [];
}

class _Sessions extends Fake implements SignalSessionManager {
  @override
  DateTime? lastEncryptTimestamp(String snowId) => DateTime.now();
}

/// A peer connection that does nothing (a call under way, attachCallForTest).
class _Pc extends Fake implements RTCPeerConnection {
  @override
  Function(RTCSignalingState state)? onSignalingState;
  @override
  Function(RTCPeerConnectionState state)? onConnectionState;
  @override
  Function(RTCIceGatheringState state)? onIceGatheringState;
  @override
  Function(RTCIceConnectionState state)? onIceConnectionState;
  @override
  Function(RTCIceCandidate candidate)? onIceCandidate;
  @override
  Function(RTCTrackEvent event)? onTrack;

  @override
  Future<void> close() async {}
}

class _Service extends CallService {
  _Service(
    _HeldSignaling signaling,
    CallKitManager callKit, {
    bool vouched = true,
    Future<MediaStream>? microphone,
    void Function(String peer)? onVouchRead,
  }) : super(
          signaling: signaling,
          turnManager: _Turn(),
          callKit: callKit,
          systemCallWindows: callKit.systemCallWindows,
          isVouched: (peer) async {
            onVouchRead?.call(peer);
            return vouched;
          },
          peerConnectionFactory: (config, _) async => _Pc(),
          getUserMedia: (_) => microphone ?? Completer<MediaStream>().future,
          configureCallAudio: () async {},
        );

  int accepts = 0;

  @override
  Future<void> acceptCall({required bool localAlwaysRelay}) async => accepts++;
}

class _Rig {
  _Rig(this.notifier, this.service, this.signaling, this.callKit, this.pendingLists, this.fetches);
  final CallNotifier notifier;
  final _Service service;
  final _HeldSignaling signaling;
  final FakeCallKitManager callKit;
  final Map<String, List<String>> pendingLists;
  final List<String> fetches;

  /// Holds the next pending-list fetch until completed.
  Completer<void>? holdFetch;
}

/// What the providers hold (review round 5): one facade for the engine; the
/// signaling and the CallService of the current provider build — rebuilt
/// together, the old ones disposed, when the sign-in state flips, as
/// callSignalingProvider / callServiceProvider / callProvider do; the server's
/// one-shot pending list. The notifiers read the current session the way
/// callSessionNowProvider gives it.
///
/// Review round 6: each session belongs to an account ([account], 'A' unless a
/// case signs in as another) — the notifiers read it as CallSessionNow.account.
/// Every pending fetch and vouch read is recorded with the account current
/// then (the providers give the current account's ApiClient and stores).
/// [signIn] with another account models the in-container switch (expiredHard,
/// re-login failed, Welcome → Restore with another phrase): the same facade,
/// the same ledger.
class _World {
  _World([CallKitManager? facade]) : callKit = facade as FakeCallKitManager? ?? FakeCallKitManager() {
    _newSession('A');
  }

  final FakeCallKitManager callKit;
  _HeldSignaling? _signaling;
  _Service? _service;
  String? account;

  /// Review round 7: the account the provider container hosts — A for its
  /// whole life (a sign-in of another account is a fault the account check
  /// refuses: the app restarts the container first).
  String? hosted = 'A';
  final lists = <String, List<String>>{_callA: ['inviteA']};
  final fetches = <String>[];

  /// (account current at the fetch, window id).
  final fetchLog = <(String?, String)>[];

  /// (account of the CallService asked, peer).
  final vouchReads = <(String, String)>[];
  final _signalingAccount = <_HeldSignaling, String>{};
  Completer<void>? holdFetch;
  bool failHeldFetch = false;
  final allSignaling = <_HeldSignaling>[];

  void _newSession(String who) {
    account = who;
    final s = _HeldSignaling();
    _signaling = s;
    _signalingAccount[s] = who;
    _service = _Service(s, callKit, onVouchRead: (peer) => vouchReads.add((who, peer)));
  }

  /// The keyguard and the task (Android cold decline, §7.4) the notifiers use.
  Future<bool> Function()? keyguardLocked;
  Future<bool> Function()? moveAppToBack;

  _HeldSignaling get signaling => _signaling!;
  _Service get service => _service!;

  /// The real notifier of the current session.
  CallNotifier notifier() {
    final s = signaling;
    s.envelopes['inviteA'] = _invite(_alice, _callA);
    if (!allSignaling.contains(s)) allSignaling.add(s);
    return CallNotifier(
      callService: service,
      callKitManager: callKit,
      showCallerNameOnSystemUi: () async => true,
      socketConnection: const Stream<bool>.empty(),
      socketConnected: () => true,
      takePendingEnvelopes: (id) async {
        fetches.add(id);
        fetchLog.add((account, id));
        final hold = holdFetch;
        if (hold != null) {
          holdFetch = null;
          await hold.future;
          if (failHeldFetch) throw StateError('no answer');
        }
        return lists.remove(id);
      },
      pendingSignaling: () => _signaling,
      pendingCallService: () => _service,
      sessionAccount: () => account,
      hostedAccount: () => hosted,
      keyguardLocked: keyguardLocked,
      moveAppToBack: moveAppToBack,
    );
  }

  void _tearDown(CallNotifier old) {
    old.dispose();
    unawaited(_service?.dispose());
    unawaited(_signaling?.close());
  }

  /// The auth token went and came back (a refresh hard-reject and the
  /// automatic re-login): a new session, a new notifier.
  CallNotifier rebuild(CallNotifier old) {
    _tearDown(old);
    _newSession(account!);
    return notifier();
  }

  /// Signed out: no signaling, no CallService, no account — the idle
  /// placeholder (it reads the account too: none).
  CallNotifier signOut(CallNotifier old) {
    _tearDown(old);
    _signaling = null;
    _service = null;
    account = null;
    return CallNotifier(
      callService: _Service(_HeldSignaling(), callKit),
      callKitManager: callKit,
      sessionAccount: () => account,
      hostedAccount: () => hosted,
    );
  }

  /// Signed in again — as [who], else as the account signed in last: a new
  /// session, a new real notifier.
  CallNotifier signIn(CallNotifier idle, [String? who]) {
    idle.dispose();
    _newSession(who ?? _lastAccount);
    return notifier();
  }

  String get _lastAccount => _signalingAccount.values.last;

  List<(String, String?)> get sent => [for (final s in allSignaling) ...s.sent];

  /// Review round 6: what each account's sessions sent, fetched and read.
  List<(String, String?)> sentBy(String who) => [
        for (final s in _signalingAccount.keys)
          if (_signalingAccount[s] == who) ...s.sent,
      ];
  List<String> fetchesBy(String who) => [for (final f in fetchLog) if (f.$1 == who) f.$2];
  List<String> vouchReadsBy(String who) => [for (final v in vouchReads) if (v.$1 == who) v.$2];
}

/// The plugin's end of a live record the app ends, as the real facade passes
/// it on (CallKitManager._onEvent): an end the app made (endedByApp,
/// remoteEnded) is taken and acknowledged by the facade itself — once the
/// call_end held for it settled — and not passed on; any other cause reaches
/// CallNotifier as its CallKitEvent.
class _PluginLikeCallKit extends FakeCallKitManager {
  @override
  Future<void> endCall(String callId, {CallEndCause cause = CallEndCause.endedByApp}) async {
    final live = windows.any((w) => w.windowId == callId) || noUiRecords.any((w) => w.windowId == callId);
    await super.endCall(callId, cause: cause);
    if (!live) return;
    switch (cause) {
      case CallEndCause.endedByApp || CallEndCause.remoteEnded:
        if (takeEnd(callId)) unawaited(acknowledgeEnded(callId));
      case CallEndCause.declinedByUser:
        emit(CallKitAction.decline, callId, cause: CallKitEndCause.declinedByUser);
      case CallEndCause.unanswered:
        emit(CallKitAction.timeout, callId, cause: CallKitEndCause.unanswered);
      case CallEndCause.failed:
        emit(CallKitAction.ended, callId, cause: CallKitEndCause.failed);
    }
  }
}

/// The plugin's channel: endCall of a live id ends it and pushes CallEnded.
class _WireTransport implements NativeCallKitTransport {
  final wire = StreamController<Object?>.broadcast();
  final calls = <(String, Map<String, Object?>?)>[];
  final live = <String>{};
  var seq = 1;

  @override
  Stream<Object?> get wireEvents => wire.stream;

  @override
  Future<Object?> invoke(String method, [Map<String, Object?>? arguments]) async {
    calls.add((method, arguments));
    if (method == 'endCall') {
      final id = arguments!['id'] as String;
      if (live.remove(id)) {
        wire.add({'kind': 'ended', 'id': id, 'seq': ++seq, 'cause': arguments['cause'], 'answered': true});
      }
    }
    if (method == 'calls') return <Object?>[];
    return null;
  }

  /// The plugin's end of [id] with [cause] (a wire event).
  void end(String id, String cause) => wire.add({'kind': 'ended', 'id': id, 'seq': ++seq, 'cause': cause});

  List<String> get acknowledgedEnds => [
        for (final c in calls)
          if (c.$1 == 'acknowledge' && c.$2!['kind'] == 'ended') c.$2!['id'] as String,
      ];
}

/// The plugin's channel: calls() lists [tombstones] (wire maps), every
/// acknowledge is recorded and drops its tombstone, as the plugin does —
/// unless [refuseAcks] (the plugin not started or not attached: the
/// acknowledgement fails and the tombstone stays).
class _TombstoneTransport implements NativeCallKitTransport {
  final wire = StreamController<Object?>.broadcast();
  final calls = <(String, Map<String, Object?>?)>[];
  final tombstones = <Map<String, Object?>>[];

  /// Live records (wire maps) calls() lists too; endCall of one ends it and
  /// pushes the plugin's CallEnded with the app's cause (review round 6).
  final live = <Map<String, Object?>>[];
  var seq = 1;
  bool refuseAcks = false;

  @override
  Stream<Object?> get wireEvents => wire.stream;

  @override
  Future<Object?> invoke(String method, [Map<String, Object?>? arguments]) async {
    calls.add((method, arguments));
    if (method == 'calls') return <Object?>[...tombstones, ...live];
    if (method == 'endCall') {
      final id = arguments!['id'] as String;
      final before = live.length;
      live.removeWhere((r) => r['id'] == id);
      if (live.length != before) {
        wire.add({'kind': 'ended', 'id': id, 'seq': ++seq, 'cause': arguments['cause'], 'answered': false});
      }
      return null;
    }
    if (method == 'acknowledge' && refuseAcks) {
      throw const CallKitException(CallKitErrorCode.failed, 'not attached');
    }
    if (method == 'acknowledge' && arguments!['kind'] == 'ended') {
      tombstones.removeWhere((t) => t['id'] == arguments['id']);
    }
    return null;
  }

  /// A tombstone of [id] ended with [cause], its end not acknowledged.
  void tombstone(String id, String cause) => tombstones.add({
        'id': id,
        'direction': 'incoming',
        'state': 'ended',
        'seq': ++seq,
        'cause': cause,
        'answered': false,
        'pendingAcks': ['ended'],
      });

  /// The plugin's CallEnded of [id] with [cause].
  void end(String id, String cause) => wire.add({'kind': 'ended', 'id': id, 'seq': ++seq, 'cause': cause});

  List<String> get acknowledgedEnds => [
        for (final c in calls)
          if (c.$1 == 'acknowledge' && c.$2!['kind'] == 'ended') c.$2!['id'] as String,
      ];

  List<String> get endedIds => [
        for (final c in calls)
          if (c.$1 == 'endCall') c.$2!['id'] as String,
      ];
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    // The evidence platform: iOS, the app in the background.
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('com.llfbandit.record/messages'),
      (call) async => call.method == 'hasPermission' ? true : null,
    );
  });
  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
    binding.defaultBinaryMessenger.setMockMethodCallHandler(const MethodChannel('com.llfbandit.record/messages'), null);
  });

  /// The socket is down (no ring-time read) unless [socketUp].
  /// [pluginLike]: the record's end comes back the way the plugin and the
  /// facade send it ([_PluginLikeCallKit]).
  _Rig rig({bool vouched = true, bool socketUp = false, bool pluginLike = false}) {
    final signaling = _HeldSignaling();
    final callKit = pluginLike ? _PluginLikeCallKit() : FakeCallKitManager();
    final service = _Service(signaling, callKit, vouched: vouched);
    final lists = <String, List<String>>{};
    final fetches = <String>[];
    late final _Rig r;
    final notifier = CallNotifier(
      callService: service,
      callKitManager: callKit,
      showCallerNameOnSystemUi: () async => true,
      socketConnection: const Stream<bool>.empty(),
      socketConnected: () => socketUp,
      takePendingEnvelopes: (id) async {
        fetches.add(id);
        final hold = r.holdFetch;
        if (hold != null) {
          r.holdFetch = null;
          await hold.future;
        }
        return lists.remove(id);
      },
      pendingSignaling: () => signaling,
    );
    r = _Rig(notifier, service, signaling, callKit, lists, fetches);
    signaling.envelopes['inviteA'] = _invite(_alice, _callA);
    lists[_callA] = ['inviteA'];
    return r;
  }

  /// The call [_callA] from [_alice] ringing here, its invite read (bound).
  void ringing(_Rig r, FakeAsync async) {
    r.callKit.show(_callA, _callA);
    r.service.handleIncomingInvite(callId: _callA, callerSnowchatId: _alice, remoteWantsRelay: false);
    async.flushMicrotasks();
    expect(r.notifier.state.status, CallStatus.incoming);
  }

  /// The call [_callA] with [_alice] under way (connecting).
  void underWay(_Rig r, FakeAsync async) {
    r.callKit.show(_callA, _callA, accepted: true);
    unawaited(r.service.attachCallForTest(callId: _callA, remoteSnowchatId: _alice, offerer: false));
    async.flushMicrotasks();
    expect(r.notifier.state.status, CallStatus.connecting);
  }

  /// The end is acknowledged only after the held call_end settles ([fail]:
  /// it fails), and the call itself ended at once.
  void expectAckAfterSend(_Rig r, FakeAsync async, (String, String?) end, {bool fail = false}) {
    expect(r.signaling.sent, [end]);
    expect(r.service.status, isNot(anyOf(CallServiceStatus.incoming, CallServiceStatus.connecting)),
        reason: 'the cleanup does not wait for the send');
    expect(r.callKit.ackedEnds, isEmpty, reason: 'not acknowledged while its call_end is in flight');
    async.elapse(const Duration(seconds: 5));
    expect(r.callKit.ackedEnds, isEmpty, reason: 'still waiting for the send');
    fail ? r.signaling.fail() : r.signaling.release();
    async.flushMicrotasks();
    expect(r.callKit.ackedEnds, [_callA], reason: 'acknowledged once the call_end settled');
  }

  /// Review round 5: the window of [_callA] rings, its ring-time read (the
  /// window take) is running with its fetch held, and the user declines it —
  /// the pending path took the end and waits for the take.
  CallNotifier declineDuringTake(_World w, FakeAsync async, Completer<void> fetch) {
    w.holdFetch = fetch;
    final n1 = w.notifier();
    w.callKit.show(_callA, _callA);
    async.flushMicrotasks();
    expect(w.fetches, [_callA], reason: 'the ring-time read is running');
    w.callKit.emit(CallKitAction.decline, _callA, cause: CallKitEndCause.declinedByUser);
    async.flushMicrotasks();
    expect(w.sent, isEmpty, reason: 'the pending path waits for the window take');
    expect(w.callKit.endLedger.isTaken(_callA), isTrue);
    return n1;
  }

  group('a user end is acknowledged after its call_end settled', () {
    test('the bound decline (the device evidence: a lock-screen decline after the ring-time read)', () {
      fakeAsync((async) {
        final r = rig();
        ringing(r, async);
        r.callKit.emit(CallKitAction.decline, _callA, cause: CallKitEndCause.declinedByUser);
        async.flushMicrotasks();
        expectAckAfterSend(r, async, (_alice, 'declined'));
        async.elapse(const Duration(seconds: 4));
      });
    });

    test('the bound decline whose call_end fails is still acknowledged', () {
      fakeAsync((async) {
        final r = rig();
        ringing(r, async);
        r.callKit.emit(CallKitAction.decline, _callA, cause: CallKitEndCause.declinedByUser);
        async.flushMicrotasks();
        expectAckAfterSend(r, async, (_alice, 'declined'), fail: true);
        async.elapse(const Duration(seconds: 4));
      });
    });

    test('DR-8: the user ends a ringing record they answered (the accept waited)', () {
      fakeAsync((async) {
        final r = rig();
        ringing(r, async);
        r.callKit.emit(CallKitAction.ended, _callA, answered: true, cause: CallKitEndCause.endedByUser);
        async.flushMicrotasks();
        expectAckAfterSend(r, async, (_alice, 'declined'));
        async.elapse(const Duration(seconds: 4));
      });
    });

    test('the end of a call under way from the CallKit screen', () {
      fakeAsync((async) {
        final r = rig();
        underWay(r, async);
        r.callKit.emit(CallKitAction.ended, _callA, answered: true, cause: CallKitEndCause.endedByUser);
        async.flushMicrotasks();
        expectAckAfterSend(r, async, (_alice, 'ended'));
        async.elapse(const Duration(seconds: 4));
      });
    });

    test('D-22: a reset of a call under way tells the peer failed, then acknowledges', () {
      fakeAsync((async) {
        final r = rig();
        underWay(r, async);
        r.callKit.emit(CallKitAction.reset, _callA, answered: true, cause: CallKitEndCause.reset);
        async.flushMicrotasks();
        expectAckAfterSend(r, async, (_alice, 'failed'));
        async.elapse(const Duration(seconds: 4));
      });
    });

    test('the cancel of an outgoing call from the CallKit screen', () {
      fakeAsync((async) {
        final r = rig();
        unawaited(r.service.startCall(recipientSnowchatId: _alice, alwaysRelay: false));
        async.flushMicrotasks();
        expect(r.notifier.state.status, CallStatus.outgoing);
        final id = r.callKit.outgoing.single;
        r.callKit.emit(CallKitAction.ended, id, cause: CallKitEndCause.endedByUser);
        async.flushMicrotasks();
        expect(r.signaling.sent, [(_alice, 'ended')]);
        expect(r.service.status, isNot(CallServiceStatus.outgoing));
        expect(r.callKit.ackedEnds, isEmpty);
        r.signaling.release();
        async.flushMicrotasks();
        expect(r.callKit.ackedEnds, [id]);
        async.elapse(const Duration(seconds: 4));
      });
    });

    test('the decline of a window whose invite is unread (the pending path)', () {
      fakeAsync((async) {
        final r = rig();
        r.callKit.show(_callA, _callA);
        async.flushMicrotasks();
        expect(r.notifier.state.status, CallStatus.idle, reason: 'the socket is down: no ring-time read');
        r.callKit.emit(CallKitAction.decline, _callA, cause: CallKitEndCause.declinedByUser);
        async.flushMicrotasks();
        expect(r.fetches, [_callA]);
        expect(r.signaling.sent, [(_alice, 'declined')]);
        expect(r.callKit.ackedEnds, isEmpty);
        r.signaling.fail();
        async.flushMicrotasks();
        expect(r.callKit.ackedEnds, [_callA], reason: 'a failed send still acknowledges');
      });
    });

    test('the pending path that finds the invite bound meanwhile declines the bound call, then acknowledges', () {
      fakeAsync((async) {
        final r = rig();
        r.callKit.show(_callA, _callA);
        async.flushMicrotasks();
        final fetch = Completer<void>();
        r.holdFetch = fetch;
        r.callKit.incomingResult = SystemIncomingResult.alreadyEnded;
        r.callKit.emit(CallKitAction.decline, _callA, cause: CallKitEndCause.declinedByUser);
        async.flushMicrotasks();
        // The socket delivers the invite during the fetch: the call binds here.
        r.service.handleIncomingInvite(callId: _callA, callerSnowchatId: _alice, remoteWantsRelay: false);
        async.flushMicrotasks();
        fetch.complete();
        async.flushMicrotasks();
        expectAckAfterSend(r, async, (_alice, 'declined'));
        async.elapse(const Duration(seconds: 45));
        expect(r.signaling.sent, hasLength(1));
      });
    });
  });

  group('an end that sends nothing is acknowledged at once', () {
    test('a ring timeout of a caller not vouched for (SC-43)', () {
      fakeAsync((async) {
        final r = rig(vouched: false);
        ringing(r, async);
        r.callKit.emit(CallKitAction.timeout, _callA, cause: CallKitEndCause.unanswered);
        async.flushMicrotasks();
        expect(r.signaling.sent, isEmpty);
        expect(r.callKit.ackedEnds, [_callA]);
        async.elapse(const Duration(seconds: 4));
      });
    });

    test('a ringing record that only rang, ended by something else, with its invite unread', () {
      fakeAsync((async) {
        final r = rig();
        r.callKit.show(_callA, _callA);
        async.flushMicrotasks();
        r.callKit.emit(CallKitAction.ended, _callA, cause: CallKitEndCause.endedByUser);
        async.flushMicrotasks();
        expect(r.signaling.sent, isEmpty);
        expect(r.callKit.ackedEnds, [_callA]);
      });
    });
  });

  group('review 3: no acknowledgement while a call_end of the call is in flight', () {
    // R3-1. DR-1 / L-2 (CallNotifier._expireDeferredAccept): the user answered
    // a window on the lock screen, "Require PIN for calls" held the accept, the
    // invite is unread here and nobody entered the passcode in time. The
    // pending path closes the still-live record (cause unanswered); the
    // plugin's CallEnded(unanswered) of that close reaches the app-closed
    // branch of _onCallKitEvent. Its call_end is held with the facade before
    // the close, so the acknowledgement waits for it.
    test('R3-1 the pending timeout of an answered window held for the passcode (L-2)', () {
      fakeAsync((async) {
        final r = rig(pluginLike: true);
        r.callKit.show(_callA, _callA, accepted: true);
        async.flushMicrotasks();
        expect(r.notifier.state.status, CallStatus.idle, reason: 'the invite is unread here');
        unawaited(r.notifier.declinePendingVoipCall(nonce: _callA, reason: 'timeout'));
        async.flushMicrotasks();
        expect(r.fetches, [_callA]);
        expect(r.signaling.sent, [(_alice, 'timeout')], reason: 'a vouched caller is told');
        expect(r.callKit.endings, contains((_callA, CallEndCause.unanswered)));
        expect(r.callKit.ackedEnds, isEmpty, reason: 'not acknowledged while its call_end is in flight');
        r.signaling.release();
        async.flushMicrotasks();
        expect(r.callKit.ackedEnds, [_callA]);
        async.elapse(const Duration(seconds: 70));
      });
    });

    // R3-2. The in-app hang-up of a call under way: CallService.endCall holds
    // its call_end and ends the record as endedByApp; the facade acknowledges
    // that end itself — only once the call_end settled.
    test('R3-2 the in-app hang-up of a call under way (endedByApp, rig facade)', () {
      fakeAsync((async) {
        final r = rig(pluginLike: true);
        underWay(r, async);
        unawaited(r.notifier.endCall());
        async.flushMicrotasks();
        expect(r.signaling.sent, [(_alice, 'ended')]);
        expect(r.callKit.endings, contains((_callA, CallEndCause.endedByApp)));
        expect(r.callKit.ackedEnds, isEmpty, reason: 'the app-made end waits for its call_end');
        r.signaling.release();
        async.flushMicrotasks();
        expect(r.callKit.ackedEnds, [_callA]);
        async.elapse(const Duration(seconds: 70));
      });
    });

    // R3-2 again with the real CallKitManager on a fake plugin channel.
    test('R3-2b the in-app hang-up through the real CallKitManager', () async {
      final transport = _WireTransport();
      NativeCallKit.transport = transport;
      final manager = CallKitManager();
      final signaling = _HeldSignaling();
      final service = _Service(signaling, manager);
      transport.live.add(_callA);
      unawaited(service.attachCallForTest(callId: _callA, remoteSnowchatId: _alice, offerer: false));
      await pumpEventQueue();
      await service.endCall();
      // CallNotifier's ended branch closes the call's record as the app's end
      // (_closeSystemWindow → CallKitManager.endCall, endedByApp).
      await manager.endCall(_callA);
      await pumpEventQueue();
      expect(signaling.sent, [(_alice, 'ended')]);
      expect(transport.calls.where((c) => c.$1 == 'endCall'), isNotEmpty);
      expect(transport.acknowledgedEnds, isEmpty, reason: 'not acknowledged while the call_end is in flight');
      signaling.release();
      await pumpEventQueue();
      expect(transport.acknowledgedEnds, [_callA]);
      await manager.dispose();
      await transport.wire.close();
    });
  });

  group('review 3: an end in hand is not handled again by a notifier built meanwhile', () {
    // R3-3. While a user end waits for its call_end, the plugin still lists the
    // end as unacknowledged. A CallNotifier built meanwhile (callProvider
    // rebuilt: sealed sender ready, passcode unlock, account change) reads the
    // unacknowledged ends; the facade keeps the ends in hand, so it neither
    // fetches the pending list nor sends a second call_end.
    test('R3-3 a notifier built while the end waits for its call_end leaves it to its handler', () {
      fakeAsync((async) {
        final r = rig();
        ringing(r, async);
        const end = CallKitEvent(action: CallKitAction.decline, callId: _callA, cause: CallKitEndCause.declinedByUser);
        r.callKit.emit(CallKitAction.decline, _callA, cause: CallKitEndCause.declinedByUser);
        async.flushMicrotasks();
        expect(r.signaling.sent, [(_alice, 'declined')]);
        expect(r.callKit.ackedEnds, isEmpty, reason: 'held for the send');
        // The plugin still holds the end unacknowledged; the provider rebuilds.
        r.callKit.pendingEnds.add(end);
        r.notifier.dispose();
        final rebuilt = CallNotifier(
          callService: r.service,
          callKitManager: r.callKit,
          showCallerNameOnSystemUi: () async => true,
          socketConnection: const Stream<bool>.empty(),
          socketConnected: () => false,
          takePendingEnvelopes: (id) async {
            r.fetches.add(id);
            return r.pendingLists.remove(id);
          },
          pendingSignaling: () => r.signaling,
        );
        async.flushMicrotasks();
        // A replay of the same end (the facade after EventsDropped) is dropped too.
        r.callKit.emit(CallKitAction.decline, _callA, cause: CallKitEndCause.declinedByUser);
        async.flushMicrotasks();
        expect(r.signaling.sent, [(_alice, 'declined')], reason: 'one call_end');
        expect(r.fetches, isEmpty, reason: 'no pending fetch for an end in hand');
        r.signaling.release();
        async.flushMicrotasks();
        expect(r.callKit.ackedEnds, [_callA], reason: 'the first handler acknowledged it once');
        async.elapse(const Duration(seconds: 70));
        rebuilt.dispose();
      });
    });

    test('an end the placeholder gave back is handled by the next notifier', () {
      fakeAsync((async) {
        final signaling = _HeldSignaling();
        final callKit = FakeCallKitManager();
        final service = _Service(signaling, callKit);
        // The placeholder: no pending reader, no sealed sender.
        final idle = CallNotifier(callService: service, callKitManager: callKit);
        callKit.show(_callA, _callA);
        async.flushMicrotasks();
        callKit.emit(CallKitAction.decline, _callA, cause: CallKitEndCause.declinedByUser);
        async.flushMicrotasks();
        expect(callKit.ackedEnds, isEmpty, reason: 'left unacknowledged for a notifier that can answer it');
        expect(callKit.endLedger.isTaken(_callA), isFalse, reason: 'given back');
        idle.dispose();
        callKit.pendingEnds.add(
            const CallKitEvent(action: CallKitAction.decline, callId: _callA, cause: CallKitEndCause.declinedByUser));
        final lists = <String, List<String>>{_callA: ['inviteA']};
        signaling.envelopes['inviteA'] = _invite(_alice, _callA);
        final real = CallNotifier(
          callService: service,
          callKitManager: callKit,
          showCallerNameOnSystemUi: () async => true,
          socketConnection: const Stream<bool>.empty(),
          socketConnected: () => false,
          takePendingEnvelopes: (id) async => lists.remove(id),
          pendingSignaling: () => signaling,
        );
        async.flushMicrotasks();
        expect(signaling.sent, [(_alice, 'declined')]);
        signaling.release();
        async.flushMicrotasks();
        expect(callKit.ackedEnds, [_callA]);
        async.elapse(const Duration(seconds: 70));
        real.dispose();
      });
    });
  });

  group('the facade holds an end until its call_end settled (CallKitManager.holdEnd)', () {
    late _WireTransport transport;
    late CallKitManager manager;

    setUp(() {
      transport = _WireTransport();
      NativeCallKit.transport = transport;
      manager = CallKitManager();
    });
    tearDown(() async {
      await manager.dispose();
      await transport.wire.close();
    });

    test('an app-caused end is acknowledged only after the held call_end settled', () async {
      final send = Completer<void>();
      manager.holdEnd(_callA.toUpperCase(), send.future);
      transport.end(_callA, 'endedByApp');
      await pumpEventQueue();
      expect(transport.acknowledgedEnds, isEmpty, reason: 'the call_end is in flight');
      send.complete();
      await pumpEventQueue();
      expect(transport.acknowledgedEnds, [_callA]);
    });

    test('an end with nothing held is acknowledged at once', () async {
      transport.end(_callA, 'remoteEnded');
      await pumpEventQueue();
      expect(transport.acknowledgedEnds, [_callA]);
    });

    test('the app acknowledgement waits too; a failed send settles; a send held meanwhile is waited for', () async {
      final first = Completer<void>();
      final second = Completer<void>();
      manager.holdEnd(_callA, first.future);
      unawaited(manager.acknowledgeEnded(_callA));
      await pumpEventQueue();
      manager.holdEnd(_callA, second.future);
      first.completeError(StateError('not sent'));
      await pumpEventQueue();
      expect(transport.acknowledgedEnds, isEmpty, reason: 'the second send is still in flight');
      second.complete();
      await pumpEventQueue();
      expect(transport.acknowledgedEnds, [_callA], reason: 'once, after both settled, no error');
    });

    test('takeEnd: one handler per end; given back, it can be taken again', () {
      expect(manager.takeEnd(_callA), isTrue);
      expect(manager.takeEnd(_callA.toUpperCase()), isFalse);
      manager.releaseEnd(_callA);
      expect(manager.takeEnd(_callA), isTrue);
    });

    // Review round 4 (R4-1 / F-2): the acknowledgement gives the take back —
    // no call id stays in hand after its end was acknowledged.
    test('acknowledging an end gives its take back', () async {
      expect(manager.takeEnd(_callA), isTrue);
      await manager.acknowledgeEnded(_callA.toUpperCase());
      expect(transport.acknowledgedEnds, [_callA]);
      expect(manager.takeEnd(_callA), isTrue, reason: 'nobody has it in hand after its acknowledgement');
    });
  });

  group('review 5: a pending end whose session was torn down (the sign-in state flipped)', () {
    // The app rebuilds CallNotifier together with a NEW CallService and a NEW
    // CallSignaling when the auth token passes through null (logout, a refresh
    // failure, re-authentication) — the old ones are disposed. [_World] does
    // the same. The user declines a window whose ring-time read (the window
    // take) is running; the pending path takes the end and waits for the take;
    // the session is torn down meanwhile.

    // F-1 / R5-1. The take's fetch answers after the rebuild (the usual case):
    // its invite goes into the disposed signaling, which dispatches nothing,
    // and the server's list is taken. The take kept the invite it read, so the
    // pending path answers it with the current session.
    test('F-1 the take answers after the rebuild: one call_end on the new session, acknowledged after it settled', () {
      fakeAsync((async) {
        final w = _World();
        final fetch = Completer<void>();
        final n1 = declineDuringTake(w, async, fetch);
        w.callKit.pendingEnds.add(
            const CallKitEvent(action: CallKitAction.decline, callId: _callA, cause: CallKitEndCause.declinedByUser));
        final n2 = w.rebuild(n1);
        async.flushMicrotasks();
        expect(w.fetches, [_callA], reason: 'the new notifier leaves the end in hand to its taker');
        fetch.complete();
        async.flushMicrotasks();
        expect(w.sent, [(_alice, 'declined')], reason: 'the user declined: the caller is told');
        expect(w.signaling.sent, [(_alice, 'declined')], reason: 'on the current session');
        expect(w.fetches, [_callA], reason: 'answered from the invite the take read — no second fetch');
        expect(w.callKit.ackedEnds, isEmpty, reason: 'not acknowledged before its call_end settled');
        w.signaling.release();
        async.flushMicrotasks();
        expect(w.callKit.ackedEnds, [_callA]);
        expect(w.callKit.endLedger.isTaken(_callA), isFalse);
        expect(w.callKit.endLedger.inviteOf(_callA), isNull, reason: 'the invite facts go with the acknowledgement');
        async.elapse(const Duration(seconds: 70));
        expect((w.sent.length, w.callKit.ackedEnds.length), (1, 1));
        n2.dispose();
      });
    });

    // F-1 (round 4). The take failed before an answer: the list is still on
    // the server, the taker fetches it again with the current session.
    test('F-1 the take failed: the taker fetches again with the new session, sends, then acknowledges', () {
      fakeAsync((async) {
        final w = _World();
        final fetch = Completer<void>();
        w.failHeldFetch = true;
        final n1 = declineDuringTake(w, async, fetch);
        final n2 = w.rebuild(n1);
        async.flushMicrotasks();
        fetch.complete();
        async.flushMicrotasks();
        expect(w.fetches, [_callA, _callA]);
        expect(w.signaling.sent, [(_alice, 'declined')]);
        expect(w.callKit.ackedEnds, isEmpty, reason: 'held for the send');
        w.signaling.release();
        async.flushMicrotasks();
        expect(w.callKit.ackedEnds, [_callA]);
        async.elapse(const Duration(seconds: 70));
        expect((w.sent.length, w.callKit.ackedEnds.length), (1, 1));
        n2.dispose();
      });
    });

    // Decision 3: the ring-time read finished after the rebuild with no end in
    // hand yet — its invite went into the disposed signaling and the list is
    // taken. The user then declines: the current notifier answers from the
    // invite facts the take gave the engine.
    test('a take orphaned before the decline: the current notifier answers from the kept invite', () {
      fakeAsync((async) {
        final w = _World();
        final fetch = Completer<void>();
        w.holdFetch = fetch;
        final n1 = w.notifier();
        w.callKit.show(_callA, _callA);
        async.flushMicrotasks();
        expect(w.fetches, [_callA]);
        final n2 = w.rebuild(n1);
        async.flushMicrotasks();
        fetch.complete();
        async.flushMicrotasks();
        expect(w.callKit.endLedger.inviteOf(_callA), isNotNull, reason: 'kept with the engine');
        w.callKit.emit(CallKitAction.decline, _callA, cause: CallKitEndCause.declinedByUser);
        async.flushMicrotasks();
        expect(w.fetches, [_callA], reason: 'no second fetch — the list is taken');
        expect(w.signaling.sent, [(_alice, 'declined')]);
        w.signaling.release();
        async.flushMicrotasks();
        expect(w.callKit.ackedEnds, [_callA]);
        expect(w.callKit.endLedger.inviteOf(_callA), isNull);
        n2.dispose();
      });
    });

    // R5-2 (dynamic). The current CallService — not the disposed one —
    // remembers the declined call as ended: a copy of its invite read later
    // (the case rememberEndedElsewhere exists for) neither rings nor draws a
    // second call_end ('timeout' from the new notifier's report).
    for (final takeFails in [false, true]) {
      test('R5-2 the current CallService drops a later copy of the declined invite (take ${takeFails ? 'failed' : 'answered'})', () {
        fakeAsync((async) {
          final w = _World();
          final fetch = Completer<void>();
          w.failHeldFetch = takeFails;
          final n1 = declineDuringTake(w, async, fetch);
          final n2 = w.rebuild(n1);
          async.flushMicrotasks();
          fetch.complete();
          async.flushMicrotasks();
          expect(w.sent, [(_alice, 'declined')]);
          w.signaling.release();
          async.flushMicrotasks();
          expect(w.callKit.ackedEnds, [_callA]);
          // The plugin remembers the id as ended (35 s): a report of it now is
          // answered alreadyEnded.
          w.callKit.incomingResult = SystemIncomingResult.alreadyEnded;
          w.signaling.deliver(_invite(_alice, _callA));
          async.flushMicrotasks();
          async.elapse(const Duration(seconds: 1));
          expect(w.service.status, isNot(CallServiceStatus.incoming));
          expect(w.sent, [(_alice, 'declined')], reason: 'one end, one call_end');
          expect(w.callKit.raised, isEmpty, reason: 'the declined call is not reported (rung) again');
          n2.dispose();
        });
      });
    }

    test('control: with no rebuild the copy of a declined invite is dropped', () {
      fakeAsync((async) {
        final w = _World();
        final fetch = Completer<void>();
        w.failHeldFetch = true;
        final n1 = declineDuringTake(w, async, fetch);
        fetch.complete();
        async.flushMicrotasks();
        expect(w.sent, [(_alice, 'declined')]);
        w.signaling.release();
        async.flushMicrotasks();
        expect(w.callKit.ackedEnds, [_callA]);
        w.callKit.incomingResult = SystemIncomingResult.alreadyEnded;
        w.signaling.deliver(_invite(_alice, _callA));
        async.flushMicrotasks();
        async.elapse(const Duration(seconds: 1));
        expect(w.service.status, isNot(CallServiceStatus.incoming));
        expect(w.callKit.raised, isEmpty);
        expect(w.sent, [(_alice, 'declined')]);
        n1.dispose();
      });
    });

    // Decision 2: signed out (no session) and the invite unknown (the take
    // failed before an answer — the list is still on the server): the end is
    // released, not acknowledged; the next real notifier reads and answers it.
    test('signed out, invite unknown: released, then answered by the next real notifier', () {
      fakeAsync((async) {
        final w = _World();
        final fetch = Completer<void>();
        w.failHeldFetch = true;
        final n1 = declineDuringTake(w, async, fetch);
        w.callKit.pendingEnds.add(
            const CallKitEvent(action: CallKitAction.decline, callId: _callA, cause: CallKitEndCause.declinedByUser));
        final idle = w.signOut(n1);
        async.flushMicrotasks();
        fetch.complete();
        async.flushMicrotasks();
        expect(w.sent, isEmpty, reason: 'nothing can be sent while signed out');
        expect(w.callKit.ackedEnds, isEmpty, reason: 'never acknowledged without its call_end');
        expect(w.callKit.endLedger.isTaken(_callA), isFalse, reason: 'released for the next handler');
        final n3 = w.signIn(idle);
        async.flushMicrotasks();
        expect(w.signaling.sent, [(_alice, 'declined')], reason: 'the next real notifier fetched and answered it');
        w.signaling.release();
        async.flushMicrotasks();
        expect(w.callKit.ackedEnds, [_callA]);
        async.elapse(const Duration(seconds: 70));
        expect((w.sent.length, w.callKit.ackedEnds.length), (1, 1));
        n3.dispose();
      });
    });

    // Decision 2: signed out, but the take read the invite (the server's list
    // is taken): the end stays taken, parked with the engine, until a session
    // exists again — then the next real notifier answers it, once.
    test('signed out, invite known: parked taken, answered once the session is back', () {
      fakeAsync((async) {
        final w = _World();
        final fetch = Completer<void>();
        final n1 = declineDuringTake(w, async, fetch);
        w.callKit.pendingEnds.add(
            const CallKitEvent(action: CallKitAction.decline, callId: _callA, cause: CallKitEndCause.declinedByUser));
        final idle = w.signOut(n1);
        async.flushMicrotasks();
        fetch.complete();
        async.flushMicrotasks();
        expect(w.sent, isEmpty);
        expect(w.callKit.ackedEnds, isEmpty);
        expect(w.callKit.endLedger.isTaken(_callA), isTrue, reason: 'kept taken until a session can answer it');
        expect(w.callKit.endLedger.inviteOf(_callA), isNotNull);
        async.elapse(const Duration(seconds: 5));
        final n3 = w.signIn(idle);
        async.flushMicrotasks();
        expect(w.fetches, [_callA], reason: 'answered from the kept invite — the list was taken');
        expect(w.signaling.sent, [(_alice, 'declined')]);
        expect(w.callKit.ackedEnds, isEmpty, reason: 'held for the send');
        w.signaling.release();
        async.flushMicrotasks();
        expect(w.callKit.ackedEnds, [_callA]);
        expect(w.callKit.endLedger.inviteOf(_callA), isNull);
        async.elapse(const Duration(seconds: 70));
        expect((w.sent.length, w.callKit.ackedEnds.length), (1, 1));
        n3.dispose();
      });
    });

    test('a parked end whose invite facts lapse is given back, never acknowledged', () {
      fakeAsync((async) {
        final w = _World();
        final fetch = Completer<void>();
        final n1 = declineDuringTake(w, async, fetch);
        final idle = w.signOut(n1);
        async.flushMicrotasks();
        fetch.complete();
        async.flushMicrotasks();
        expect(w.callKit.endLedger.isTaken(_callA), isTrue);
        async.elapse(CallEndLedger.inviteTtl);
        expect(w.callKit.endLedger.inviteOf(_callA), isNull);
        expect(w.callKit.endLedger.isTaken(_callA), isFalse);
        expect(w.callKit.endLedger.takeParked(), isEmpty);
        expect(w.sent, isEmpty);
        expect(w.callKit.ackedEnds, isEmpty);
        idle.dispose();
      });
    });

    // Decision 5: the Android cold decline's moveTaskToBack runs with the
    // handling — from the path that outlived its notifier — once the call_end
    // settled, the screen unlocked and no call running in the current session.
    test('Android cold decline: the app goes back after the end is handled past a rebuild', () {
      fakeAsync((async) {
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        final moves = <String>[];
        final w = _World()
          ..keyguardLocked = (() async {
            moves.add('isKeyguardLocked');
            return false;
          })
          ..moveAppToBack = (() async {
            moves.add('moveTaskToBack');
            return true;
          });
        w.callKit.endedAtAttach.add(_callA);
        final fetch = Completer<void>();
        final n1 = declineDuringTake(w, async, fetch);
        final n2 = w.rebuild(n1);
        async.flushMicrotasks();
        fetch.complete();
        async.flushMicrotasks();
        expect(w.signaling.sent, [(_alice, 'declined')]);
        expect(moves, isNot(contains('moveTaskToBack')), reason: 'only after the call_end settled');
        w.signaling.release();
        async.flushMicrotasks();
        expect(w.callKit.ackedEnds, [_callA]);
        expect(moves.where((m) => m == 'moveTaskToBack'), hasLength(1));
        n2.dispose();
      });
    });
  });

  group('review 5: an acknowledgement the plugin refused (R5-2 static)', () {
    test('the take stays until it lapses; a read meanwhile does not hand the end out again', () {
      fakeAsync((async) {
        final transport = _TombstoneTransport()..refuseAcks = true;
        NativeCallKit.transport = transport;
        final manager = CallKitManager();
        async.flushMicrotasks();
        transport.tombstone(_callA, 'declinedByUser');
        expect(manager.takeEnd(_callA), isTrue);
        manager.endLedger.rememberInvite(_callA, PendingInvite(caller: _alice, callId: _callA));
        unawaited(manager.acknowledgeEnded(_callA));
        async.flushMicrotasks();
        expect(transport.acknowledgedEnds, [_callA], reason: 'asked');
        expect(manager.endLedger.isTaken(_callA), isTrue, reason: 'refused: the plugin still lists the end');
        List<CallKitEvent>? listed;
        manager.unacknowledgedEnds().then((e) => listed = e);
        async.flushMicrotasks();
        expect(listed, isEmpty, reason: 'still in hand — not handled a second time');
        async.elapse(CallEndLedger.takenTtl);
        expect(manager.endLedger.isTaken(_callA), isFalse, reason: 'lapsed');
        unawaited(manager.dispose());
        unawaited(transport.wire.close());
        async.flushMicrotasks();
      });
    });

    test('an accepted acknowledgement gives the take and the invite facts back', () {
      fakeAsync((async) {
        final transport = _TombstoneTransport();
        NativeCallKit.transport = transport;
        final manager = CallKitManager();
        async.flushMicrotasks();
        expect(manager.takeEnd(_callA), isTrue);
        manager.endLedger.rememberInvite(_callA, PendingInvite(caller: _alice, callId: _callA));
        unawaited(manager.acknowledgeEnded(_callA));
        async.flushMicrotasks();
        expect(manager.endLedger.isTaken(_callA), isFalse);
        expect(manager.endLedger.inviteOf(_callA), isNull);
        unawaited(manager.dispose());
        unawaited(transport.wire.close());
        async.flushMicrotasks();
      });
    });
  });

  group('review 4: the take of an end', () {
    // R4-1 (dynamic). The plugin forgets an id 35 s after its end (tombstone
    // and recently-ended), so a new record of the same id can exist later (on
    // iOS CallKit's alreadyExists answer for a UUID it still knows ends it as
    // failed). Its end must be handled and acknowledged: the first take went
    // with the first acknowledgement.
    test('R4-1 the end of a new record of an acknowledged id is handled (take released on acknowledgement)', () {
      fakeAsync((async) {
        final r = rig();
        // A window whose invite is unread here: the user declines it.
        r.callKit.show(_callA, _callA);
        async.flushMicrotasks();
        r.callKit.emit(CallKitAction.decline, _callA, cause: CallKitEndCause.declinedByUser);
        async.flushMicrotasks();
        expect(r.signaling.sent, [(_alice, 'declined')]);
        r.signaling.release();
        async.flushMicrotasks();
        expect(r.callKit.ackedEnds, [_callA], reason: 'the first end handled and acknowledged');
        // The plugin forgot the id (35 s); a new record of it rings and ends.
        async.elapse(const Duration(seconds: 40));
        r.callKit.show(_callA, _callA);
        async.flushMicrotasks();
        r.callKit.emit(CallKitAction.ended, _callA, cause: CallKitEndCause.failed);
        async.flushMicrotasks();
        expect(r.callKit.ackedEnds, [_callA, _callA],
            reason: 'the second record\'s end is acknowledged — the first take did not outlive its end');
        r.notifier.dispose();
      });
    });

    // F-2 / F-3 (static). Only a take never acknowledged lapses, after
    // CallEndLedger.takenTtl, on a Timer (no wall clock — fakeAsync drives it);
    // a take given back leaves no timer holding its id.
    test('a take never acknowledged lapses after takenTtl; one given back leaves nothing behind', () {
      fakeAsync((async) {
        final ledger = CallEndLedger();
        expect(ledger.take(_callA), isTrue);
        async.elapse(CallEndLedger.takenTtl - const Duration(seconds: 1));
        expect(ledger.isTaken(_callA.toUpperCase()), isTrue);
        expect(ledger.take(_callA), isFalse);
        async.elapse(const Duration(seconds: 1));
        expect(ledger.isTaken(_callA), isFalse, reason: 'lapsed on its timer');
        expect(async.pendingTimers, isEmpty);
        expect(ledger.take(_callA), isTrue, reason: 'taken again after it lapsed');
        ledger.release(_callA);
        expect(ledger.isTaken(_callA), isFalse);
        expect(async.pendingTimers, isEmpty, reason: 'no timer keeps a released id');
        // A take after a release lapses on its own timer, not the old one.
        expect(ledger.take(_callA), isTrue);
        async.elapse(CallEndLedger.takenTtl ~/ 2);
        ledger.release(_callA);
        expect(ledger.take(_callA), isTrue);
        async.elapse(CallEndLedger.takenTtl ~/ 2 + const Duration(seconds: 1));
        expect(ledger.isTaken(_callA), isTrue, reason: 'the released take\'s timer does not end the new one');
        ledger.clear();
        expect(async.pendingTimers, isEmpty);
      });
    });

    // Required behaviour: a new engine (Android cold decline after the process
    // died, or the activity's engine destroyed) gets a fresh facade — the end
    // the old engine took and never acknowledged is listed again.
    test('a fresh facade (new engine) lists an end the old engine took and never acknowledged', () async {
      final transport = _TombstoneTransport();
      NativeCallKit.transport = transport;
      transport.tombstone(_callA, 'declinedByUser');
      final old = CallKitManager();
      expect(old.takeEnd(_callA), isTrue, reason: 'the old engine has it in hand');
      expect(await old.unacknowledgedEnds(), isEmpty);
      await old.dispose();
      final fresh = CallKitManager();
      final ends = await fresh.unacknowledgedEnds();
      expect(ends.map((e) => e.callId), [_callA]);
      expect(ends.single.action, CallKitAction.decline);
      expect(fresh.takeEnd(_callA), isTrue);
      await fresh.dispose();
      await transport.wire.close();
    });
  });

  group('review 4: one acknowledgement per end', () {
    // R4-2 (dynamic). An end the app made (endedByApp) is acknowledged by the
    // facade itself — on its event and on a read of the unacknowledged ends,
    // each waiting for the held call_end. While the send is in flight the
    // plugin still lists the tombstone; the facade takes the end before it
    // acknowledges, so a notifier built meanwhile or an EventsDropped replay
    // adds no second acknowledgement.
    test('R4-2 an app-made end read back while its call_end is in flight is acknowledged once', () async {
      final transport = _TombstoneTransport();
      NativeCallKit.transport = transport;
      final manager = CallKitManager();
      final send = Completer<void>();
      manager.holdEnd(_callA, send.future);
      transport.tombstone(_callA, 'endedByApp');
      transport.end(_callA, 'endedByApp');
      await pumpEventQueue();
      // Two notifiers built while the send is in flight read the ends.
      expect(await manager.unacknowledgedEnds(), isEmpty);
      expect(await manager.unacknowledgedEnds(), isEmpty);
      expect(transport.acknowledgedEnds, isEmpty, reason: 'held for the send');
      send.complete();
      await pumpEventQueue();
      expect(transport.acknowledgedEnds, [_callA], reason: 'one end, one acknowledgement');
      expect(manager.takeEnd(_callA), isTrue, reason: 'the acknowledgement gave the take back');
      await manager.dispose();
      await transport.wire.close();
    });

    test('an app-made end read back with nothing held is acknowledged once', () async {
      final transport = _TombstoneTransport();
      NativeCallKit.transport = transport;
      final manager = CallKitManager();
      transport.tombstone(_callA, 'remoteEnded');
      await Future.wait([manager.unacknowledgedEnds(), manager.unacknowledgedEnds()]);
      await pumpEventQueue();
      expect(transport.acknowledgedEnds, [_callA]);
      await manager.dispose();
      await transport.wire.close();
    });
  });

  group('CallService holds its call_end with the facade before its cleanup', () {
    test('held while in flight, gone once it settled; the decline does not wait for it', () {
      fakeAsync((async) {
        final signaling = _HeldSignaling();
        final callKit = FakeCallKitManager();
        final service = _Service(signaling, callKit);
        expect(callKit.endLedger.holds(_callA), isFalse);
        service.handleIncomingInvite(callId: _callA, callerSnowchatId: _alice, remoteWantsRelay: false);
        async.flushMicrotasks();
        var declined = false;
        service.declineCall().then((_) => declined = true);
        async.flushMicrotasks();
        expect(declined, isTrue, reason: 'the decline does not wait for its call_end');
        expect(service.status, CallServiceStatus.idle);
        expect(callKit.endLedger.holds(_callA.toUpperCase()), isTrue);
        async.elapse(const Duration(seconds: 9));
        expect(callKit.endLedger.holds(_callA), isTrue);
        signaling.release();
        async.flushMicrotasks();
        expect(callKit.endLedger.holds(_callA), isFalse, reason: 'a settled send leaves the ledger');
      });
    });

    test('a failed send settles too, with no error', () {
      fakeAsync((async) {
        final signaling = _HeldSignaling();
        final callKit = FakeCallKitManager();
        final service = _Service(signaling, callKit);
        service.handleIncomingInvite(callId: _callA, callerSnowchatId: _alice, remoteWantsRelay: false);
        async.flushMicrotasks();
        unawaited(service.declineCall());
        async.flushMicrotasks();
        Object? error;
        var settled = false;
        callKit.endLedger.settled(_callA).then((_) => settled = true, onError: (Object e) {
          error = e;
          return false;
        });
        signaling.fail();
        async.flushMicrotasks();
        expect(settled, isTrue);
        expect(error, isNull);
        expect(callKit.endLedger.holds(_callA), isFalse);
      });
    });
  });

  /// Review round 6: account A — the window of [_callA] rings, its ring-time
  /// read runs with its fetch held, and the plugin's end [action] arrives: the
  /// pending path takes the end and waits for the take.
  CallNotifier endDuringTake(_World w, FakeAsync async, Completer<void> fetch, CallKitAction action) {
    w.holdFetch = fetch;
    final n1 = w.notifier();
    w.callKit.show(_callA, _callA);
    async.flushMicrotasks();
    expect(w.fetchesBy('A'), [_callA]);
    final cause = action == CallKitAction.timeout ? CallKitEndCause.unanswered : CallKitEndCause.declinedByUser;
    w.callKit.emit(action, _callA, cause: cause);
    async.flushMicrotasks();
    expect(w.callKit.endLedger.isTaken(_callA), isTrue);
    return n1;
  }

  group('review 6 / 7: one container, one account — the end state is never used for another (R6-1, R7-1)', () {
    tearDown(CallNotifier.forgetPendingNonce);

    for (final action in [CallKitAction.decline, CallKitAction.timeout]) {
      test('a parked end of account A (${action.name}) is not answered under account B', () {
        fakeAsync((async) {
          final w = _World();
          final fetch = Completer<void>();
          final n1 = endDuringTake(w, async, fetch, action);
          w.callKit.pendingEnds.add(CallKitEvent(action: action, callId: _callA));
          final idle = w.signOut(n1);
          async.flushMicrotasks();
          fetch.complete();
          async.flushMicrotasks();
          expect(w.callKit.endLedger.inviteOf(_callA), isNotNull, reason: 'precondition: parked with A\'s facts');
          async.elapse(const Duration(seconds: 10));
          final nB = w.signIn(idle, 'B');
          async.flushMicrotasks();
          async.elapse(const Duration(seconds: 1));
          expect(w.sentBy('B'), isEmpty, reason: 'B\'s socket must not tell A\'s caller anything (links A and B)');
          expect(w.vouchReadsBy('B'), isEmpty, reason: 'A\'s caller is not looked up in B\'s vouch store');
          expect(w.fetchesBy('B'), isEmpty, reason: 'no pending fetch of A\'s call with B\'s token');
          expect(w.callKit.ackedEnds, [_callA], reason: 'acknowledged with nothing sent');
          // Review 7: B's notifier (not the container's account) closed the container's records first.
          expect(w.callKit.closes, 1);
          async.elapse(const Duration(seconds: 70));
          expect(w.callKit.endLedger.inviteOf(_callA), isNull);
          expect(w.callKit.endLedger.isTaken(_callA), isFalse);
          nB.dispose();
        });
      });
    }

    test('a released end of account A (invite unknown) is not fetched with account B\'s token', () {
      fakeAsync((async) {
        final w = _World();
        final fetch = Completer<void>();
        w.failHeldFetch = true;
        final n1 = endDuringTake(w, async, fetch, CallKitAction.decline);
        w.callKit.pendingEnds.add(
            const CallKitEvent(action: CallKitAction.decline, callId: _callA, cause: CallKitEndCause.declinedByUser));
        final idle = w.signOut(n1);
        async.flushMicrotasks();
        fetch.complete();
        async.flushMicrotasks();
        expect(w.callKit.endLedger.isTaken(_callA), isFalse, reason: 'precondition: released');
        async.elapse(const Duration(seconds: 10));
        final nB = w.signIn(idle, 'B');
        async.flushMicrotasks();
        async.elapse(const Duration(seconds: 1));
        expect(w.fetchesBy('B'), isEmpty, reason: 'GET /calls/pending/<A\'s call id> with B\'s token links A and B');
        expect(w.sentBy('B'), isEmpty);
        expect(w.callKit.ackedEnds, [_callA]);
        nB.dispose();
      });
    });

    test('invite facts a take of account A kept are not used when B declines A\'s still-ringing window', () {
      fakeAsync((async) {
        final w = _World();
        final fetch = Completer<void>();
        w.holdFetch = fetch;
        final n1 = w.notifier();
        w.callKit.show(_callA, _callA);
        async.flushMicrotasks();
        final idle = w.signOut(n1);
        async.flushMicrotasks();
        fetch.complete();
        async.flushMicrotasks();
        expect(w.callKit.endLedger.inviteOf(_callA), isNotNull, reason: 'precondition: facts of A kept');
        final nB = w.signIn(idle, 'B');
        async.flushMicrotasks();
        w.callKit.emit(CallKitAction.decline, _callA, cause: CallKitEndCause.declinedByUser);
        async.flushMicrotasks();
        async.elapse(const Duration(seconds: 1));
        expect(w.sentBy('B'), isEmpty, reason: 'A\'s caller must not hear from B');
        expect(w.sentBy('A'), isEmpty);
        expect(w.fetchesBy('B'), isEmpty);
        expect(w.vouchReadsBy('B'), isEmpty);
        // Review 7: B's notifier closed the container's records — A's live one ended as the app's end.
        expect(w.callKit.endings.first, (_callA, CallEndCause.endedByApp));
        nB.dispose();
      });
    });

    test('A\'s pending path in flight when B signs in: refused after the take — nothing read or sent, acknowledged', () {
      fakeAsync((async) {
        final w = _World();
        final fetch = Completer<void>();
        final n1 = endDuringTake(w, async, fetch, CallKitAction.decline);
        final idle = w.signOut(n1);
        async.flushMicrotasks();
        final nB = w.signIn(idle, 'B');
        async.flushMicrotasks();
        fetch.complete();
        async.flushMicrotasks();
        async.elapse(const Duration(seconds: 1));
        expect(w.sentBy('A'), isEmpty);
        expect(w.sentBy('B'), isEmpty);
        expect(w.vouchReadsBy('B'), isEmpty);
        expect(w.fetchesBy('B'), isEmpty);
        expect(w.callKit.ackedEnds, contains(_callA));
        expect(w.callKit.endLedger.inviteOf(_callA), isNull, reason: 'A\'s facts dropped');
        nB.dispose();
      });
    });

    test('the account changes during the pending fetch (no rebuild): nothing read or sent, acknowledged', () {
      fakeAsync((async) {
        final w = _World();
        final n = w.notifier();
        w.callKit.show(_callA, _callA, accepted: true);
        async.flushMicrotasks();
        final fetch = Completer<void>();
        w.holdFetch = fetch;
        w.callKit.pendingEnds.add(
            const CallKitEvent(action: CallKitAction.decline, callId: _callA, cause: CallKitEndCause.declinedByUser));
        unawaited(n.declinePendingVoipCall(nonce: _callA, reason: 'declined'));
        async.flushMicrotasks();
        expect(w.fetchesBy('A'), [_callA]);
        w.account = 'B';
        fetch.complete();
        async.flushMicrotasks();
        async.elapse(const Duration(seconds: 1));
        expect(w.sent, isEmpty, reason: 'the list A fetched is not read or answered under B');
        expect(w.vouchReads, isEmpty);
        expect(w.callKit.endLedger.inviteOf(_callA), isNull);
        n.dispose();
      });
    });

    test('control: the same account signing in again answers the parked end once', () {
      fakeAsync((async) {
        final w = _World();
        final fetch = Completer<void>();
        final n1 = endDuringTake(w, async, fetch, CallKitAction.decline);
        final idle = w.signOut(n1);
        async.flushMicrotasks();
        fetch.complete();
        async.flushMicrotasks();
        final n2 = w.signIn(idle, 'A');
        async.flushMicrotasks();
        expect(w.callKit.closes, 0, reason: 'the container\'s account: nothing closed');
        expect(w.sentBy('A'), [(_alice, 'declined')]);
        w.signaling.release();
        async.flushMicrotasks();
        expect(w.callKit.ackedEnds, [_callA]);
        n2.dispose();
      });
    });

    test('an accept stashed under account A is not resumed under B: dropped, its window closed', () {
      fakeAsync((async) {
        final w = _World();
        w.account = 'B';
        w.callKit.show(_callA, _callA, accepted: true);
        CallNotifier.rememberPendingNonce(_callA, account: 'A');
        final n = w.notifier();
        async.flushMicrotasks();
        expect(CallNotifier.pendingVoipForTest, isNull);
        expect(w.callKit.endings.map((e) => e.$1), [_callA]);
        expect(w.fetchLog, isEmpty);
        n.dispose();
      });
    });

    test('an accept stashed for the container of A is not resumed by a container of B (the stash outlives a restart)', () {
      fakeAsync((async) {
        final w = _World();
        w.hosted = 'B';
        w.account = 'B';
        w.callKit.show(_callA, _callA, accepted: true);
        CallNotifier.rememberPendingNonce(_callA, account: 'A');
        final n = w.notifier();
        async.flushMicrotasks();
        expect(CallNotifier.pendingVoipForTest, isNull);
        expect(w.callKit.endings.map((e) => e.$1), [_callA], reason: 'its window closed');
        expect(w.callKit.closes, 0, reason: 'B is this container\'s account: nothing else closed');
        expect(w.fetchLog, isEmpty);
        n.dispose();
      });
    });

    test('an accept stashed while the container\'s account is unknown is never resumed (fails closed)', () {
      fakeAsync((async) {
        final w = _World();
        w.hosted = null;
        w.callKit.show(_callA, _callA, accepted: true);
        CallNotifier.rememberPendingNonce(_callA);
        final n = w.notifier();
        async.flushMicrotasks();
        expect(CallNotifier.pendingVoipForTest, isNull);
        expect(w.fetchLog, isEmpty);
        expect(w.sent, isEmpty);
        n.dispose();
      });
    });

    test('an accept stashed under account A stays for A; an account change drops it', () {
      fakeAsync((async) {
        final w = _World();
        w.callKit.show(_callA, _callA, accepted: true);
        CallNotifier.rememberPendingNonce(_callA, account: 'A');
        final n1 = w.notifier();
        async.flushMicrotasks();
        expect(CallNotifier.pendingVoipForTest?.nonce, _callA, reason: 'kept for A (resumed by the real provider build)');
        expect(w.callKit.endings, isEmpty);
        // Stashed signed out (no account), then another account signs in.
        CallNotifier.rememberPendingNonce(_callA);
        final idle = w.signOut(n1);
        final nB = w.signIn(idle, 'B');
        async.flushMicrotasks();
        expect(CallNotifier.pendingVoipForTest, isNull, reason: 'the account change dropped it');
        expect(w.callKit.closes, 1);
        nB.dispose();
      });
    });
  });

  group('review 7: the container\'s account, also for an end released while signed out (R7-1, R7-3, R7-4)', () {
    tearDown(CallNotifier.forgetPendingNonce);

    /// The container of A starts signed out (an Android cold decline, or a
    /// PushKit cold launch whose refresh the server refused): A's window rings
    /// and is declined while only the idle placeholder listens — it cannot
    /// read the invite and gives the end back unacknowledged.
    (CallNotifier, _World) releasedWhileSignedOut(FakeAsync async) {
      final w = _World();
      final placeholder = w.signOut(w.notifier());
      w.callKit.show(_callA, _callA);
      async.flushMicrotasks();
      w.callKit.pendingEnds.add(
          const CallKitEvent(action: CallKitAction.decline, callId: _callA, cause: CallKitEndCause.declinedByUser));
      w.callKit.emit(CallKitAction.decline, _callA, cause: CallKitEndCause.declinedByUser);
      async.flushMicrotasks();
      expect(w.callKit.endLedger.isTaken(_callA), isFalse, reason: 'precondition: released for the next notifier');
      return (placeholder, w);
    }

    test('B signing in on A\'s container does not fetch, read or answer A\'s released end (R7-1)', () {
      fakeAsync((async) {
        final (placeholder, w) = releasedWhileSignedOut(async);
        async.elapse(const Duration(seconds: 10));
        final nB = w.signIn(placeholder, 'B');
        async.flushMicrotasks();
        async.elapse(const Duration(seconds: 1));
        expect(w.fetchesBy('B'), isEmpty,
            reason: 'GET /calls/pending/<A\'s call id> with B\'s token tells the server A and B are one device');
        expect(w.sentBy('B'), isEmpty, reason: 'B\'s socket must not answer A\'s caller');
        expect(w.vouchReadsBy('B'), isEmpty, reason: 'A\'s caller is not looked up in B\'s vouch store');
        expect(w.callKit.ackedEnds, [_callA], reason: 'closed and acknowledged with nothing sent');
        expect(w.callKit.closes, 1);
        nB.dispose();
      });
    });

    test('control: A signing in again on its container answers its released end once', () {
      fakeAsync((async) {
        final (placeholder, w) = releasedWhileSignedOut(async);
        final nA = w.signIn(placeholder, 'A');
        async.flushMicrotasks();
        async.elapse(const Duration(seconds: 1));
        expect(w.fetchesBy('A'), [_callA]);
        expect(w.sentBy('A'), [(_alice, 'declined')]);
        expect(w.callKit.closes, 0);
        w.signaling.release();
        async.flushMicrotasks();
        expect(w.callKit.ackedEnds, [_callA]);
        nA.dispose();
      });
    });

    test('a session whose token names no account acts for nothing (R7-4: fails closed)', () {
      fakeAsync((async) {
        final w = _World();
        // An access token with no snowchatId claim: its account cannot be read.
        String b64(Map<String, Object> m) => base64Url.encode(utf8.encode(jsonEncode(m))).replaceAll('=', '');
        final token = '${b64({'alg': 'HS256'})}.${b64({'exp': 4102444800})}.sig';
        w.account = TokenSnapshot.accountOf(token);
        expect(w.account, isNull, reason: 'precondition: no account in the token');
        w.callKit.show(_callA, _callA);
        final n = w.notifier();
        async.flushMicrotasks();
        w.callKit.emit(CallKitAction.decline, _callA, cause: CallKitEndCause.declinedByUser);
        async.flushMicrotasks();
        async.elapse(const Duration(seconds: 1));
        expect(w.fetchLog, isEmpty, reason: 'nothing fetched with a token of an unknown account');
        expect(w.sent, isEmpty);
        expect(w.vouchReads, isEmpty);
        expect(w.callKit.closes, 1, reason: 'the container\'s records closed, nothing sent');
        expect(w.callKit.endings.first, (_callA, CallEndCause.endedByApp));
        n.dispose();
      });
    });

    test('an end the plugin sent just before the account change\'s close waits for it and is refused (R7-3)', () {
      fakeAsync((async) {
        final w = _World();
        final n = w.notifier();
        w.callKit.show(_callA, _callA);
        async.flushMicrotasks();
        expect(w.fetchesBy('A'), [_callA], reason: 'ring-time read done under A');
        const callB = '7a2d3c9f-2e3b-4d4c-8f9a-1b2c3d4e5f60';
        w.callKit.show(callB, callB);
        // A call_end of another call is still on its way: the close waits for it.
        final send = Completer<void>();
        w.callKit.holdEnd(callB, send.future);
        w.callKit.pendingEnds.add(
            const CallKitEvent(action: CallKitAction.decline, callId: callB, cause: CallKitEndCause.declinedByUser));
        // The user declines A's window; before the notifier hears it, the
        // container closes for an account change (onboarding of B).
        w.callKit.emit(CallKitAction.decline, _callA, cause: CallKitEndCause.declinedByUser);
        var closed = false;
        w.callKit.closeForAccountChange().then((_) => closed = true);
        async.flushMicrotasks();
        expect(closed, isFalse, reason: 'precondition: the close waits for the call_end in flight');
        w.account = 'B';
        send.complete();
        async.flushMicrotasks();
        async.elapse(const Duration(seconds: 1));
        expect(closed, isTrue);
        expect(w.sent, isEmpty, reason: 'the deferred end is refused, not answered');
        expect(w.fetchesBy('B'), isEmpty);
        expect(w.vouchReads, isEmpty);
        expect(w.callKit.ackedEnds, containsAll([_callA, callB]));
        expect(w.callKit.endLedger.inviteOf(_callA), isNull, reason: 'its facts dropped');
        n.dispose();
      });
    });
  });

  group('review 6: a take that finished before its session was torn down (dynamic R6-2)', () {
    test('the take bound the call, the session is rebuilt, then the user declines: the caller is told once', () {
      fakeAsync((async) {
        final w = _World();
        final n1 = w.notifier();
        w.callKit.show(_callA, _callA);
        async.flushMicrotasks();
        expect(w.fetchesBy('A'), [_callA], reason: 'ring-time read done');
        expect(w.service.status, CallServiceStatus.incoming, reason: 'bound in session 1');
        final n2 = w.rebuild(n1);
        async.flushMicrotasks();
        w.callKit.emit(CallKitAction.decline, _callA, cause: CallKitEndCause.declinedByUser);
        async.flushMicrotasks();
        async.elapse(const Duration(seconds: 1));
        expect(w.sentBy('A'), [(_alice, 'declined')],
            reason: 'the server list is taken and the bound call died with session 1: only the take\'s facts can answer');
        expect(w.fetchLog, [('A', _callA)], reason: 'no refetch');
        w.signaling.release();
        async.flushMicrotasks();
        expect(w.callKit.ackedEnds, [_callA]);
        expect(w.callKit.endLedger.inviteOf(_callA), isNull, reason: 'facts cleared on the acknowledgement');
        n2.dispose();
      });
    });

    test('the take\'s facts lapse with the window TTL (Zero-Trace)', () {
      fakeAsync((async) {
        final w = _World();
        final n1 = w.notifier();
        w.callKit.show(_callA, _callA);
        async.flushMicrotasks();
        expect(w.callKit.endLedger.inviteOf(_callA), isNotNull);
        async.elapse(CallEndLedger.inviteTtl + const Duration(seconds: 1));
        expect(w.callKit.endLedger.inviteOf(_callA), isNull);
        n1.dispose();
      });
    });
  });

  group('review 6: the L-2 timeout ends its record once across a rebuild (static R6-3)', () {
    test('accept deferred for the passcode expires, the session is rebuilt mid-path: one call_end', () {
      fakeAsync((async) {
        final w = _World();
        final n1 = w.notifier();
        w.callKit.show(_callA, _callA, accepted: true);
        async.flushMicrotasks();
        final fetch = Completer<void>();
        w.holdFetch = fetch;
        unawaited(n1.declinePendingVoipCall(nonce: _callA, reason: 'timeout'));
        async.flushMicrotasks();
        expect(w.fetchesBy('A'), [_callA]);
        expect(w.callKit.endLedger.isAppClosed(_callA), isTrue, reason: 'marked engine-wide');
        final n2 = w.rebuild(n1);
        async.flushMicrotasks();
        fetch.complete();
        async.flushMicrotasks();
        expect(w.sent, [(_alice, 'timeout')], reason: 'the pending path answers with the session current now');
        // The record's own end, raised by the path's close, heard by n2.
        w.callKit.emit(CallKitAction.timeout, _callA, answered: true, cause: CallKitEndCause.unanswered);
        async.flushMicrotasks();
        async.elapse(const Duration(seconds: 1));
        expect(w.sent, [(_alice, 'timeout')], reason: 'exactly one call_end — n2 does not answer the app\'s close');
        expect(w.callKit.ackedEnds, isEmpty, reason: 'not before the call_end settled');
        w.signaling.release();
        async.flushMicrotasks();
        expect(w.callKit.ackedEnds, [_callA]);
        n2.dispose();
      });
    });
  });

  group('review 6 / 7: the container restart on an account change (R6-1 (b), R7-1)', () {
    tearDown(CallNotifier.forgetPendingNonce);

    test('isAccountChange: another account only', () {
      expect(isAccountChange('A', 'B'), isTrue);
      expect(isAccountChange('A', 'A'), isFalse);
      expect(isAccountChange(null, 'A'), isFalse);
    });

    test('ends acknowledged (after their held call_end), live records ended, nothing sent, then the restart', () {
      fakeAsync((async) {
        const callB = '7a2d3c9f-2e3b-4d4c-8f9a-1b2c3d4e5f60';
        final callKit = FakeCallKitManager();
        callKit.show(callB, callB);
        callKit.pendingEnds.add(
            const CallKitEvent(action: CallKitAction.decline, callId: _callA, cause: CallKitEndCause.declinedByUser));
        callKit.endLedger.rememberInvite(_callA, PendingInvite(caller: _alice, callId: _callA));
        final send = Completer<void>();
        callKit.holdEnd(_callA, send.future);
        CallNotifier.rememberPendingNonce(callB, account: 'A');
        var restarts = 0;
        bool? done;
        restartForAccountChange(callKit, resume: const OnboardingResume.restore(_bob), restart: () {
          restarts++;
          return true;
        }).then((r) => done = r);
        async.flushMicrotasks();
        expect(callKit.endings, [(callB, CallEndCause.endedByApp)]);
        expect(callKit.endLedger.inviteOf(_callA), isNull, reason: 'the previous account\'s facts are gone');
        expect(CallNotifier.pendingVoipForTest, isNull);
        expect(restarts, 0, reason: 'not before the end is acknowledged');
        expect(callKit.ackedEnds, isEmpty, reason: 'waits for the call_end already on its way');
        send.complete();
        async.flushMicrotasks();
        expect(callKit.ackedEnds, [_callA]);
        expect(restarts, 1);
        expect(done, isTrue);
        expect(callKit.endLedger.closedForAccountChange, isTrue, reason: 'the old container acts for nothing more');
        // The restarted container's start-up takes the hand-over — once, for B only.
        expect(takeOnboardingResume(_bob)?.kind, OnboardingResumeKind.restore);
        expect(takeOnboardingResume(_bob), isNull);
      });
    });

    test('the hand-over goes to the identity it was made for only; a restart that did not run drops it', () {
      fakeAsync((async) {
        final callKit = FakeCallKitManager();
        restartForAccountChange(callKit, resume: const OnboardingResume.signUp(_bob, displayName: 'bob'), restart: () => true);
        async.flushMicrotasks();
        expect(takeOnboardingResume(_alice), isNull, reason: 'another identity on the device: nothing continued');
        expect(takeOnboardingResume(_bob), isNull, reason: 'taken once (dropped by the mismatch)');
        bool? done;
        restartForAccountChange(FakeCallKitManager(), resume: const OnboardingResume.restore(_bob), restart: () => false)
            .then((r) => done = r);
        async.flushMicrotasks();
        expect(done, isFalse);
        expect(takeOnboardingResume(_bob), isNull);
      });
    });

    test('the real facade closes a live record and acknowledges a tombstone of the previous account', () {
      fakeAsync((async) {
        const callB = '7a2d3c9f-2e3b-4d4c-8f9a-1b2c3d4e5f60';
        final transport = _TombstoneTransport()
          ..live.add({'id': callB, 'direction': 'incoming', 'state': 'ringing', 'seq': 1});
        NativeCallKit.transport = transport;
        final manager = CallKitManager();
        async.flushMicrotasks();
        transport.tombstone(_callA, 'declinedByUser');
        manager.endLedger.rememberInvite(_callA, PendingInvite(caller: _alice, callId: _callA));
        var done = false;
        manager.closeForAccountChange().then((_) => done = true);
        async.flushMicrotasks();
        expect(done, isTrue);
        expect(transport.endedIds, [callB]);
        expect(transport.acknowledgedEnds, containsAll([_callA, callB]));
        expect(manager.endLedger.inviteOf(_callA), isNull);
        expect(manager.endLedger.isTaken(_callA), isFalse);
        expect(manager.endLedger.closedForAccountChange, isTrue);
        expect(manager.unacknowledgedEnds(), completion(isEmpty), reason: 'a closed facade lists no end');
        unawaited(manager.dispose());
        unawaited(transport.wire.close());
        async.flushMicrotasks();
      });
    });
  });
}
