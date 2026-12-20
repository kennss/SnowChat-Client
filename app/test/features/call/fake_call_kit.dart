/// @file        fake_call_kit.dart
/// @description A CallKitManager the call tests drive (design Documentation/TO-DO/2026-12-18-native-callkit-design.md
///              §8): every facade member answers with a recorded, harmless default so a test overrides only what
///              it checks. No plugin channel is touched (it implements the facade; the real one would listen to
///              NativeCallKit.events).
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-19
/// @lastUpdated 2026-12-19 (device test P4 review 7: closeForAccountChange closes the container's facade for good, as
///              the real one — every record closed with nothing sent, the ledger closed (closes counts each); after it
///              an end is acknowledged instead of given back, no end is listed, and an event the plugin sends is
///              handled here (a record ended, an end acknowledged) and never reaches the notifier. Review 6: the first
///              closeForAccountChange. Review 5: endLedger overrides CallKitManager.endLedger — the pending ends'
///              engine state (invite facts, running marks, parked ends) is shared like the real facade's; an
///              acknowledgement clears the end's take and invite facts, and ackTakes false models a plugin that refuses
///              it (the take stays). Review 4: acknowledgeEnded, like the facade's, gives the end's take back once
///              it is recorded, and the plugin then no longer lists the end (pendingEnds). Review 3: the ends in hand and the call_end sends an end's acknowledgement
///              waits for are the real facade's CallEndLedger — holdEnd / takeEnd / releaseEnd, acknowledgeEnded waits for
///              what is held, unacknowledgedEnds skips the ends in hand. P4 review: an end event carries the record's answered flag and cause and leaves only a
///              tombstone — no window; startOutgoing is recorded; [calls] keeps the order of the plugin calls. Round 2:
///              records with no system UI (iOS V3 — kept by the plugin with no CallShown, no window) and
///              liveIncomingRecords; a report is recorded in [calls] too)
///
/// @functions
///  - FakeCallKitManager: the recorded facade — windows, events, mute / route events, ends and acks
///  - FakeCallKitManager.emit(action, id, answered:, cause:) / show(windowId, callId) / pushMute(...) / pushRoute(...): drive it
///  - FakeCallKitManager.endLedger: the facade's CallEndLedger (holds and takes), as the real facade keeps them
///  - FakeCallKitManager.closeForAccountChange(): the container's account changes (review 6 / 7) — live records ended,
///    unacknowledged ends acknowledged, the ledger closed for good
///  - FakeCallKitManager.keepWithoutUi(id): a record CallKit refused and the plugin keeps (V3) — no event, no window
library;

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:snowchat/core/call/callkit_manager.dart';

class FakeCallKitManager extends Fake implements CallKitManager {
  final eventsController = StreamController<CallKitEvent>.broadcast();
  final shownController = StreamController<String>.broadcast();
  final muteController = StreamController<CallKitMuteEvent>.broadcast();
  final routeController = StreamController<CallKitRouteEvent>.broadcast();
  final audioController = StreamController<String>.broadcast();

  /// The live records the system shows (CallKitManager.systemCallWindows).
  final windows = <SystemCallWindow>[];

  /// The live incoming records with no system UI (iOS V3): no window, listed
  /// by liveIncomingRecords only.
  final noUiRecords = <SystemCallWindow>[];

  /// Ids passed to showIncoming (the API takes no name).
  final raised = <String>[];

  /// What showIncoming answers.
  SystemIncomingResult incomingResult = SystemIncomingResult.shown;

  /// Ids passed to showIncomingScreen.
  final incomingScreens = <String>[];

  /// (id, cause) of every endCall.
  final endings = <(String, CallEndCause)>[];

  /// The ids of every endCall.
  List<String> get ended => [for (final e in endings) e.$1];

  /// (window id, label) of every updateCallerName.
  final named = <(String, String)>[];

  /// Ids passed to answer, and what it answers.
  final answered = <String>[];
  bool answerTakes = true;

  /// The ends in hand and the call_end sends held per call — the real
  /// facade's rules (CallEndLedger), with the pending ends' engine state.
  @override
  final endLedger = CallEndLedger();

  /// Whether the plugin accepts an acknowledgement of an end (false: refused —
  /// the end stays listed and its take is kept, review round 5, R5-2).
  bool ackTakes = true;

  /// Ids whose end / answer was acknowledged.
  final ackedEnds = <String>[];
  final ackedAnswers = <String>[];

  /// The ends the plugin holds unacknowledged (CallKitManager.unacknowledgedEnds).
  final pendingEnds = <CallKitEvent>[];

  /// The ends recorded when the engine attached (endedBeforeAttach).
  final endedAtAttach = <String>{};

  /// (id, muted) of every requestMute; whether the record takes it.
  final muteRequests = <(String, bool)>[];
  bool muteTakes = true;

  /// The record's mute per id, with its seq.
  final systemMute = <String, CallKitMuteEvent>{};

  /// (id, on) of every setSpeaker; the record's route per id.
  final speakerRequests = <(String, bool)>[];
  final systemRoutes = <String, CallKitRouteEvent>{};

  /// (id, tone) of every playTone, ids of stopTone, reportConnected.
  final tones = <(String, CallKitTone)>[];
  final stoppedTones = <String>[];
  final connected = <String>[];

  /// Ids passed to startOutgoing, and what it answers.
  final outgoing = <String>[];
  bool outgoingTakes = true;

  /// The order of the plugin calls that change a record ('start id',
  /// 'end id', 'stopTone id').
  final calls = <String>[];

  String? shownId;

  /// The plugin's event for record [id]. An end leaves only a tombstone, so
  /// the window is gone ([answered]: the record had been answered).
  void emit(CallKitAction action, String id, {bool answered = false, CallKitEndCause? cause}) {
    if (action != CallKitAction.accept) {
      windows.removeWhere((w) => w.windowId == id);
      noUiRecords.removeWhere((w) => w.windowId == id);
    }
    // Review round 7: a facade closed for an account change handles the
    // plugin's event itself, as the real one — nothing reaches the notifier.
    if (endLedger.closedForAccountChange) {
      if (action == CallKitAction.accept) {
        unawaited(endCall(id));
      } else if (endLedger.take(id)) {
        unawaited(acknowledgeEnded(id));
      }
      return;
    }
    eventsController.add(CallKitEvent(action: action, callId: id, answered: answered, cause: cause));
  }

  /// CallKit refused the report of [id] and the plugin keeps its record with
  /// no system UI (design §6.1 V3): no CallShown, no window — as the plugin
  /// does.
  void keepWithoutUi(String id) {
    noUiRecords.add(SystemCallWindow(windowId: id, callId: id, accepted: false, ringing: true, systemUi: false));
  }

  /// The plugin shows an incoming record [windowId] for the call [callId].
  void show(String windowId, String callId, {bool accepted = false}) {
    shownId = windowId;
    windows.add(SystemCallWindow(
        windowId: windowId, callId: callId, accepted: accepted, ringing: !accepted));
    shownController.add(windowId);
  }

  void pushMute(String id, bool muted, {int seq = 0}) {
    final e = CallKitMuteEvent(windowId: id, muted: muted, seq: seq);
    systemMute[id] = e;
    muteController.add(e);
  }

  void pushRoute(String id, bool speakerOn, {int seq = 0}) {
    final e = CallKitRouteEvent(windowId: id, speakerOn: speakerOn, seq: seq);
    systemRoutes[id] = e;
    routeController.add(e);
  }

  @override
  Stream<CallKitEvent> get events => eventsController.stream;
  @override
  Stream<String> get incomingShown => shownController.stream;
  @override
  Stream<CallKitMuteEvent> get muteEvents => muteController.stream;
  @override
  Stream<CallKitRouteEvent> get routeEvents => routeController.stream;
  @override
  Stream<String> get audioSessionActivated => audioController.stream;
  @override
  Stream<String> get voipTokenUpdates => const Stream.empty();

  @override
  String? get lastShownIncomingId => shownId;
  @override
  void clearLastShownIncomingId() => shownId = null;

  @override
  Future<List<SystemCallWindow>> systemCallWindows() async => List.of(windows);

  @override
  Future<List<SystemCallWindow>> liveIncomingRecords() async =>
      [for (final w in windows) if (w.incoming) w, ...noUiRecords];

  @override
  Future<SystemIncomingResult> showIncoming({required String callId}) async {
    calls.add('report $callId');
    raised.add(callId);
    return incomingResult;
  }

  @override
  Future<bool> showIncomingScreen(String callId) async {
    incomingScreens.add(callId);
    return true;
  }

  @override
  Future<bool> startOutgoing({required String callId, required String calleeName}) async {
    calls.add('start $callId');
    outgoing.add(callId);
    return outgoingTakes;
  }

  @override
  Future<void> updateCallerName({required String callId, required String callerName}) async =>
      named.add((callId, callerName));

  @override
  Future<bool> answer(String callId) async {
    answered.add(callId);
    return answerTakes;
  }

  @override
  Future<void> reportConnecting(String callId) async {}
  @override
  Future<void> reportConnected(String callId) async => connected.add(callId);

  @override
  Future<void> endCall(String callId, {CallEndCause cause = CallEndCause.endedByApp}) async {
    calls.add('end $callId');
    endings.add((callId, cause));
    windows.removeWhere((w) => w.windowId == callId);
    noUiRecords.removeWhere((w) => w.windowId == callId);
  }

  @override
  Future<bool> requestMute({required String windowId, required bool muted}) async {
    muteRequests.add((windowId, muted));
    if (!muteTakes) return false;
    // The record performs it and its event comes back.
    final seq = (systemMute[windowId]?.seq ?? 0) + 1;
    pushMute(windowId, muted, seq: seq);
    return true;
  }

  @override
  Future<CallKitMuteEvent?> systemMuted(String windowId) async => systemMute[windowId];

  @override
  Future<bool> setSpeaker({required String windowId, required bool on}) async {
    speakerRequests.add((windowId, on));
    final seq = (systemRoutes[windowId]?.seq ?? 0) + 1;
    pushRoute(windowId, on, seq: seq);
    return true;
  }

  @override
  Future<CallKitRouteEvent?> systemRoute(String windowId) async => systemRoutes[windowId];

  @override
  Future<void> playTone(String callId, CallKitTone tone) async => tones.add((callId, tone));
  @override
  Future<void> stopTone(String callId) async {
    calls.add('stopTone $callId');
    stoppedTones.add(callId);
  }

  @override
  Future<void> acknowledgeAnswered(String callId) async => ackedAnswers.add(callId);
  /// Recorded once every call_end held for [callId] settled — at once when
  /// none is (CallKitManager.acknowledgeEnded). Then, as the plugin and the
  /// facade do, the end is no longer listed and its take, invite facts and
  /// parked work go — only when the plugin accepted it ([ackTakes]).
  @override
  Future<void> acknowledgeEnded(String callId) async {
    if (endLedger.holds(callId)) await endLedger.settled(callId);
    if (!ackTakes) return;
    ackedEnds.add(callId);
    final key = callId.toLowerCase();
    pendingEnds.removeWhere((e) => e.callId.toLowerCase() == key);
    endLedger.acknowledged(callId);
  }

  @override
  void holdEnd(String callId, Future<void> settled) => endLedger.hold(callId, settled);
  @override
  bool takeEnd(String callId) => endLedger.take(callId);
  @override
  void releaseEnd(String callId) {
    // Review round 7: a closed facade acknowledges an end given back.
    if (endLedger.closedForAccountChange) {
      unawaited(acknowledgeEnded(callId));
      return;
    }
    endLedger.release(callId);
  }

  /// How many times closeForAccountChange ran (review rounds 6 and 7).
  int closes = 0;

  /// As the facade (review round 7): the container's facade closes for good —
  /// every record is closed with nothing sent (a live one ended as the app's
  /// end, an unacknowledged end taken and acknowledged), the ledger's end
  /// state goes, and the reads and events wait for it (accountFence). Once
  /// closed, it returns the same run.
  @override
  Future<void> closeForAccountChange() {
    if (endLedger.closedForAccountChange) return endLedger.accountFence ?? Future<void>.value();
    closes++;
    endLedger.closeForAccountChange();
    shownId = null;
    final run = _closeRecords();
    endLedger.runAccountFence(run);
    return run;
  }

  Future<void> _closeRecords() async {
    final live = [for (final w in [...windows, ...noUiRecords]) w.windowId];
    final ended = [for (final e in pendingEnds) e.callId];
    for (final id in live) {
      await endCall(id);
    }
    final acks = <Future<void>>[];
    for (final id in ended) {
      if (endLedger.take(id)) acks.add(acknowledgeEnded(id));
    }
    await Future.wait(acks);
  }

  @override
  Future<List<CallKitEvent>> unacknowledgedEnds() async => endLedger.closedForAccountChange
      ? const []
      : [for (final e in pendingEnds) if (!endLedger.isTaken(e.callId)) e];
  @override
  Future<bool> endedBeforeAttach(String callId) async => endedAtAttach.contains(callId);

  @override
  Future<bool> canUseFullScreenIntent() async => true;
  @override
  Future<String?> voipToken() async => null;

  @override
  Future<void> dispose() async {}
}
