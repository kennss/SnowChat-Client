/// @file        callkit_manager.dart
/// @description The app's one door to the system call UI — iOS CallKit / PushKit and Android
///              core-telecom — through Calida Lab's plugin flutter_native_callkit (design
///              Documentation/TO-DO/2026-12-18-native-callkit-design.md §8, §8.1). The only listener
///              of NativeCallKit.events in the app: the plugin's events become the app's models
///              (SystemCallWindow, CallKitEvent, CallKitMuteEvent, CallKitRouteEvent), ids are
///              lowercased at the door, labels cut to the plugin's limit, unsupported calls are not
///              made on the platform that lacks them, and events the app closed itself are
///              acknowledged here.
///
///              Policy (core/call/CLAUDE.md §7): calls stay out of the Phone app's Recents, voice only,
///              one call at a time, Android self-managed — all fixed inside the plugin (Info.plist /
///              strings) since 2026-12-19; nothing here can turn them on.
///
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-04-19
/// @lastUpdated 2026-12-19 (device test P4, background end — review round 7: one provider container (engine) hosts
///              one account for its whole life, so the ledger — one per container — holds that account's end state
///              only: the per-window account bindings (bindAccount / accountOf / noteAccount, PendingInvite.account,
///              ParkedEnd.account) are gone. closeForAccountChange() closes the container for good before it restarts
///              for another account: every record closed with nothing sent, the ledger cleared and marked closed
///              (closedForAccountChange), and from then on every plugin event is closed here and never passed on,
///              an end given back (releaseEnd) is acknowledged, no end is listed — nothing of the previous account
///              is left for the next container. Review round 6: a window take's invite facts
///              remember the session they were dispatched into (dispatchedInto, held weakly); the windows a pending
///              path ends itself are marked engine-wide (markAppClosed, R6-3). Review round 5: the engine-lifetime state of the pending ends
///              lives in CallEndLedger (CallKitManager.endLedger), not in a notifier — a CallNotifier, its CallService
///              and its CallSignaling are rebuilt together when the sign-in state flips, so the invite facts a window's
///              take read (PendingInvite: caller + call id, memory only, CallEndLedger.inviteTtl, gone with the end's
///              acknowledgement), the pending ends running now and the ends parked until a session can answer them
///              outlive the notifier that took them; acknowledgeEnded gives the take back only when the plugin
///              accepted the acknowledgement (a refused one leaves the take to its lapse — review 5, R5-2).
///              Review round 4: a taken end is acknowledged or released,
///              never dropped; acknowledgeEnded gives the take back once the plugin heard the acknowledgement (no
///              call id stays in memory after it — Zero-Trace), and only a take never acknowledged lapses, after
///              CallEndLedger.takenTtl on a Timer (no wall clock); an end the app made (endedByApp / remoteEnded) is
///              taken by the facade before it acknowledges it and skipped when taken already — one acknowledgement
///              per end, however often it is read back while its call_end is in flight.
///              Review round 3: the facade is the one place that decides
///              when an end is acknowledged: holdEnd(callId, settled) registers a call_end in flight before its record
///              ends, and every acknowledgement of that id — the app's (acknowledgeEnded) and the facade's own of an
///              end the app made (endedByApp / remoteEnded, live or read back) — waits for it; takeEnd / releaseEnd
///              mark an end one handler has in hand, which unacknowledgedEnds and the replay skip, so a notifier built
///              meanwhile does not handle it twice (CallEndLedger). Earlier: rewritten on flutter_native_callkit — the fork flutter_callkit_incoming is gone. The
///              public shape is kept: a system call window is a live plugin record shown by the system
///              (window id = call id on both platforms — no PushKit nonce map); the plugin's events map to
///              CallKitAction (accept / decline / ended / timeout, reset for D-22; an end the app asked for
///              is dropped and acknowledged here); mute events carry the record's seq. New members:
///              answer, reportConnecting / reportConnected, playTone / stopTone, setSpeaker /
///              routeEvents / systemRoute, showIncomingScreen and the full-screen intent pair (Android),
///              voipToken (iOS), acknowledgeAnswered / acknowledgeEnded, unacknowledgedEnds,
///              endedBeforeAttach. Removed: endAllCalls, replayPendingFromBackground (the plugin's hub
///              replays to an engine), parseSystemCallWindows / pushCallIds, lastShownIncomingAt (V3 now
///              asks the plugin whether the system UI came up). P4 review: a CallKitEvent of an end carries the
///              record's answered flag and the plugin's end cause (CallKitEndCause) — DR-8 reads them instead of
///              notifier memory; showIncoming reads the record after the report and answers with what the plugin
///              holds (shown / noSystemUi from its systemUi on both platforms — no iOS branch — busy,
///              alreadyEnded, failed), so a success for a re-report of a record CallKit never showed is not
///              "shown". P4 review round 2: SystemCallWindow carries the record's systemUi flag and
///              liveIncomingRecords() lists every live incoming record, an iOS record with no system UI (V3) too —
///              the I-1 ring-time read reaches a record the push reported and CallKit refused (N-3). Earlier
///              history: git log.)
///
/// @functions
///  - CallKitManager.showIncoming(callId): report an incoming call — anonymous; the result is the record the plugin holds after it
///  - CallKitManager.startOutgoing(callId, calleeName): report an outgoing call (both platforms); false = fold the call (D-17)
///  - CallKitManager.updateCallerName(callId, callerName): the line the system UI shows, cut to the plugin's limit
///  - CallKitManager.answer(callId): answer from the app's own incoming screen
///  - CallKitManager.reportConnecting(callId) / reportConnected(callId): the call's progress
///  - CallKitManager.endCall(callId, cause): end the call's record with the cause the app knows
///  - CallKitManager.requestMute(windowId, muted) / systemMuted(windowId): the record's mute
///  - CallKitManager.setSpeaker(windowId, on) / systemRoute(windowId): the record's audio route
///  - CallKitManager.playTone(callId, tone) / stopTone(callId): ringback / busy, played by the plugin
///  - CallKitManager.systemCallWindows(): the live records the system shows
///  - CallKitManager.liveIncomingRecords(): every live incoming record, with or without system UI (I-1 read, V3)
///  - CallKitManager.acknowledgeAnswered(callId) / acknowledgeEnded(callId): the app handled the event (an end:
///    once every call_end held for it settled)
///  - CallKitManager.holdEnd(callId, settled): a call_end of the call in flight — its end's acknowledgement waits for it
///  - CallKitManager.takeEnd(callId) / releaseEnd(callId): one handler has the end in hand / gave it back (a taken end
///    is acknowledged or released, never dropped; the acknowledgement gives the take back)
///  - CallKitManager.unacknowledgedEnds(): the ends the app has not handled yet and nobody has in hand, as events
///  - CallKitManager.endedBeforeAttach(callId): whether a call had ended before this engine listened (cold decline)
///  - CallKitManager.showIncomingScreen(callId): Android — open the incoming screen of a ringing call (D-11)
///  - CallKitManager.canUseFullScreenIntent() / openFullScreenIntentSettings(): Android 14+
///  - CallKitManager.voipToken() / voipTokenUpdates: iOS PushKit token
///  - CallKitManager.events / incomingShown / audioSessionActivated / muteEvents / routeEvents: event streams
///  - CallKitManager.systemLabel(label): a label cut to the plugin's limit without splitting a character (pure; tests)
///  - CallKitManager.actionFor(cause): the app's action for an end cause, or null for an end the app made (pure; tests)
///  - CallEndLedger: the ends in hand and the call_end sends each end waits for (the facade's; the call tests' fake
///    shares it); review 5: the pending ends' engine-lifetime state — the invite facts a window's take read
///    (rememberInvite / inviteOf), the pending ends running (startPending / finishPending / pendingRunning), the ends
///    parked until a session can answer them (park / takeParked), all gone with the end's acknowledgement (acknowledged)
///    review 6: the facts of another session dropped (forgetFacts), the windows a pending path ends itself
///    (markAppClosed / isAppClosed); review 7: the container closed for an account change (closeForAccountChange /
///    closedForAccountChange / accountFence)
///  - CallKitManager.closeForAccountChange(): the container restarts for another account — every record closed with
///    nothing sent (live ones ended, unacknowledged ends acknowledged), the ledger cleared and closed for good, every
///    later event closed here (review 7)
///  - CallKitManager.endLedger: that ledger, one per engine (the pending path reads and writes it past its notifier)
///  - PendingInvite / ParkedEnd: what the pending path keeps per window (memory only, never logged)
///  - SystemCallWindow / CallKitEvent / CallKitAction / CallKitEndCause / CallKitMuteEvent / CallKitRouteEvent /
///    CallEndCause / CallKitTone / SystemIncomingResult: models
library;

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show StringCharacters;
import 'package:flutter_native_callkit/flutter_native_callkit.dart';

/// The caller name every system call UI shows until the app names the call —
/// and for good when the user turned "Show caller name on calls" off. The
/// plugin shows the same text on every report (iOS Info.plist NativeCallKit
/// AnonymousLabel, Android string nck_anonymous_label): §2.6.1.
const String kAnonymousCallName = 'SnowChat Call';

/// Stage 4 (design 2026-12-08 §6.4): the mark the system call line carries for
/// a caller its organisation has not confirmed (organisation builds,
/// ORG_UNPROVEN_POLICY warn). Names nobody — core/call/CLAUDE.md §2.6.1.
const String kUnconfirmedCallMark = '⚠ Unconfirmed';

/// What the user (or the system) did to a system call — mapped from the
/// plugin's events (design §8.1).
enum CallKitAction {
  /// The call was answered (CallAnswered).
  accept,

  /// The user declined it while it rang (CallEnded declinedByUser).
  decline,

  /// DR-8: the user ended it after answering, or while it was dialing
  /// (CallEnded endedByUser; failed is read the same way). Never a decline of
  /// a ringing call.
  ended,

  /// It rang until the plugin's ring time ran out (CallEnded unanswered).
  timeout,

  /// iOS: the call provider reset and ended the call (CallEnded reset) — D-22:
  /// the app ends its call and tells the peer.
  reset,
}

/// Why the app ends a call's record (design §8.1 cause table). The plugin's
/// own causes for ends the app did not make reach the app as [CallKitAction].
enum CallEndCause {
  /// The app ended it — the default (the user's End on the app's screen, a
  /// call that ended in the app, a window that is not the call's).
  endedByApp,

  /// The peer ended it: a call_end with no bound call, a cancel push.
  remoteEnded,

  /// Nobody answered: the incoming ring backstop, the outgoing 30 s.
  unanswered,

  /// The user declined it on the app's own incoming screen.
  declinedByUser,

  /// The call failed.
  failed,
}

/// Why the plugin ended a record the app did not end itself (the plugin's
/// EndCause of an end that reaches the app — design §8.1). Carried by
/// [CallKitEvent.cause].
enum CallKitEndCause {
  /// The user declined it while it rang.
  declinedByUser,

  /// The user ended it (after answering, or while it was dialing).
  endedByUser,

  /// The system call failed (CallKit / Telecom ended it).
  failed,

  /// It rang until the plugin's ring time ran out.
  unanswered,

  /// iOS: the call provider reset (D-22).
  reset,
}

/// A tone the plugin plays for a live call without touching the audio
/// session (design §6.3) — the app's own sounds (D-23).
enum CallKitTone { ringback, busy }

/// The result of [CallKitManager.showIncoming]: the record the plugin holds
/// for the call once the report was answered (design §6.1, P4 review M-1).
enum SystemIncomingResult {
  /// A live record the system UI shows.
  shown,

  /// A live record with no system UI (iOS: CallKit refused a report of it,
  /// whichever path reported first — the plugin keeps it, §5): the app's own
  /// incoming screen is the call's only UI (V3).
  noSystemUi,

  /// The plugin holds another live call (I-2) and made no record for this
  /// one.
  busy,

  /// The plugin had ended this id already (a tombstone or a recent end), or
  /// it ended while the report ran.
  alreadyEnded,

  /// No record: the platform refused it (Android Telecom), the id is no
  /// call id, or the plugin failed.
  failed,
}

/// One system call window: a live plugin record the system shows (design
/// §8). Read from the plugin when needed — never remembered from the events
/// Dart happened to receive.
@immutable
class SystemCallWindow {
  const SystemCallWindow({
    required this.windowId,
    required this.callId,
    required this.accepted,
    this.incoming = true,
    this.ringing = false,
    this.systemUi = true,
  });

  /// The id the record was reported with — the call id (lower case).
  final String windowId;

  /// The call id the window belongs to: the same as [windowId] (nullable for
  /// the callers that compare it; never null for a window read from the
  /// plugin).
  final String? callId;

  /// The call was answered (by the user, or from the app's screen).
  final bool accepted;

  /// An incoming call (false: outgoing).
  final bool incoming;

  /// It rings now (incoming, not answered).
  final bool ringing;

  /// The system shows it (false: an iOS record CallKit refused — V3, design
  /// §5; listed only by [CallKitManager.liveIncomingRecords]).
  final bool systemUi;
}

/// User action event emitted by the system call UI.
@immutable
class CallKitEvent {
  final CallKitAction action;
  final String callId;

  /// For an end: the record had been answered when it ended (CallEnded /
  /// CallSnapshot `answered` — the plugin's word, design §4.1). DR-8: the
  /// user's end of an answered call tells the caller. False for an accept.
  final bool answered;

  /// For an end: why the plugin ended the record. Null for an accept.
  final CallKitEndCause? cause;

  const CallKitEvent({required this.action, required this.callId, this.answered = false, this.cause});

  @override
  bool operator ==(Object other) =>
      other is CallKitEvent &&
      other.action == action &&
      other.callId == callId &&
      other.answered == answered &&
      other.cause == cause;

  @override
  int get hashCode => Object.hash(action, callId, answered, cause);

  @override
  String toString() => 'CallKitEvent($action)';
}

/// The record's mute changed (the system UI's Mute, or the result of
/// [CallKitManager.requestMute] — also sent when nothing changed). [seq] is
/// the record's change count: a value read or received with a lower [seq]
/// than one already applied is older (F5-07).
@immutable
class CallKitMuteEvent {
  const CallKitMuteEvent({required this.windowId, required this.muted, this.seq = 0});

  /// The window's id — the call id.
  final String windowId;
  final bool muted;
  final int seq;

  @override
  String toString() => 'CallKitMuteEvent(muted: $muted, seq $seq)';
}

/// The record's audio route changed (the system UI, a headset, or the result
/// of [CallKitManager.setSpeaker] — also sent when nothing changed).
@immutable
class CallKitRouteEvent {
  const CallKitRouteEvent({required this.windowId, required this.speakerOn, this.seq = 0});

  /// The window's id — the call id.
  final String windowId;

  /// The route is the loudspeaker.
  final bool speakerOn;
  final int seq;

  @override
  String toString() => 'CallKitRouteEvent(speaker: $speakerOn, seq $seq)';
}

/// The ends of system call records the app handles (design 2026-12-18 §8.1,
/// device test P4 — background end), one per engine: [CallKitManager] owns it,
/// the call tests' fake facade shares the same rules. Two things per call id
/// (lower case; memory only, never logged):
///
/// - the call_end sends in flight ([hold]): the end's acknowledgement lets iOS
///   suspend a backgrounded app (the Runner's background task ends with it),
///   so it waits until every send held for the id settled — sent, failed, or
///   its connection wait gave up. A send that never settles cannot exist: the
///   signal's connection wait and HTTP timeouts bound it;
/// - the ends a handler has in hand ([take]): taken, the end is not handed to
///   anyone else — a notifier built while the acknowledgement waits for its
///   send reads the plugin's unacknowledged ends and would answer it again (a
///   second call_end, a second pending fetch). A taken end is acknowledged or
///   released, never dropped. The take goes when the end is acknowledged
///   (CallKitManager.acknowledgeEnded releases it once the plugin heard it —
///   the plugin then neither lists nor replays the end, and the id leaves
///   memory with its work, Zero-Trace) or given back ([release]). Only a take
///   never acknowledged lapses on its own, [takenTtl] after it was taken, past
///   the plugin's tombstone (35 s): no replay of the end outlives it, and a new
///   record of the same id later is handled again (P4 review round 4, R4-1).
///
/// No wall clock: each take lapses on its own [Timer] (monotonic; fakeAsync
/// drives it), like the facade's emitted-event entries — a clock change can
/// neither expire a take early nor stretch it (review round 4, F-3).
///
/// Review round 5: the pending path's state lives here too, for the engine's
/// lifetime — a CallNotifier, its CallService and its CallSignaling are built
/// and disposed together whenever the sign-in state flips (logout, a refresh
/// failure, re-authentication), so nothing a pending end needs past such a
/// rebuild may live in them:
///
/// - the invite facts a window's take read ([rememberInvite] / [inviteOf]):
///   the caller and the call id a call_end needs, kept [inviteTtl] (the
///   server's pending lifetime, the take's) and gone with the end's
///   acknowledgement ([acknowledged]);
/// - the pending ends running now ([startPending] / [pendingRunning]): the
///   current notifier leaves the call such an end's invite binds to that path
///   (N-2), whichever notifier started it;
/// - the ends parked ([park] / [takeParked]): taken, their invite known, but
///   no session to answer with (signed out) — the next real notifier (built
///   when a session exists again) answers them. One that outlives its invite
///   facts is given back ([release]).
///
/// Review round 7: one provider container hosts one account for its whole
/// life, and this ledger lives in one container — all of it is that account's.
/// A step whose session is not the container's account (or whose account
/// cannot be read) drops the facts and only closes and acknowledges — no
/// fetch, no read, no send (CallNotifier). Before the container restarts for
/// another account it is closed for good ([closeForAccountChange] /
/// [closedForAccountChange], [CallKitManager.closeForAccountChange]). A pending
/// path that ends a live record itself marks it ([markAppClosed], R6-3): its
/// end event is the app's, whichever notifier hears it.
class CallEndLedger {
  final Map<String, Future<void>> _held = {};

  /// The ends in hand (lower-case call id) and the timer that lets each lapse
  /// if it is never acknowledged.
  final Map<String, Timer> _taken = {};

  /// How long a take never acknowledged stays taken (the plugin drops an
  /// unacknowledged end with its tombstone 35 s after the end).
  static const Duration takenTtl = Duration(seconds: 60);

  /// A call_end of [callId] in flight; [settled] completes when it settled.
  /// Its errors are swallowed here. Several sends of one id are all waited
  /// for. The entry goes once everything held for the id settled.
  void hold(String callId, Future<void> settled) {
    final key = callId.toLowerCase();
    final safe = settled.then<void>((_) {}, onError: (Object _) {});
    final previous = _held[key];
    final all = previous == null ? safe : Future.wait([previous, safe]).then<void>((_) {});
    _held[key] = all;
    unawaited(all.whenComplete(() {
      if (identical(_held[key], all)) _held.remove(key);
    }));
  }

  /// Whether a send of [callId] is held now.
  bool holds(String callId) => _held.containsKey(callId.toLowerCase());

  /// Completes once every send held for [callId] settled — sends held while
  /// it waits included. Never an error.
  Future<void> settled(String callId) async {
    final key = callId.toLowerCase();
    Future<void>? waited;
    for (var h = _held[key]; h != null && !identical(h, waited); h = _held[key]) {
      waited = h;
      await h;
    }
  }

  /// Takes the end of [callId] for one handler: false when someone has it in
  /// hand already.
  bool take(String callId) {
    final key = callId.toLowerCase();
    if (_taken.containsKey(key)) return false;
    late final Timer lapse;
    lapse = Timer(takenTtl, () {
      if (identical(_taken[key], lapse)) _taken.remove(key);
    });
    _taken[key] = lapse;
    return true;
  }

  /// The end of [callId] is out of hand: acknowledged (the plugin heard it),
  /// or given back unhandled (the handler cannot answer it) — the next one
  /// may take it.
  void release(String callId) => _taken.remove(callId.toLowerCase())?.cancel();

  /// Whether a handler has the end of [callId] in hand.
  bool isTaken(String callId) => _taken.containsKey(callId.toLowerCase());

  /// The window's invite facts (lower-case window id) and the timer that
  /// drops them.
  final Map<String, (PendingInvite, Timer)> _invites = {};

  /// The windows whose pending end runs now (lower case).
  final Set<String> _running = {};

  /// The ends parked until a session can answer them (lower case).
  final Map<String, ParkedEnd> _parked = {};

  /// How long a window's invite facts are kept: the server's pending lifetime
  /// (a pending list is never handed out later than this).
  static const Duration inviteTtl = Duration(seconds: 60);

  /// What the invite of window [windowId] says — read by the window's take or
  /// by the pending path's fetch. Replaces any earlier facts of the window.
  void rememberInvite(String windowId, PendingInvite invite) {
    final key = windowId.toLowerCase();
    _invites.remove(key)?.$2.cancel();
    late final Timer lapse;
    lapse = Timer(inviteTtl, () {
      if (!identical(_invites[key]?.$2, lapse)) return;
      _invites.remove(key);
      // A parked end cannot be answered without its invite: given back, so
      // the next handler may read it.
      if (_parked.remove(key) != null) release(key);
    });
    _invites[key] = (invite, lapse);
  }

  /// The invite facts of window [windowId], or null when none are kept.
  PendingInvite? inviteOf(String windowId) => _invites[windowId.toLowerCase()]?.$1;

  /// The pending end of [windowId] starts running.
  void startPending(String windowId) => _running.add(windowId.toLowerCase());

  /// The pending end of [windowId] stopped running (handled, released or
  /// parked).
  void finishPending(String windowId) => _running.remove(windowId.toLowerCase());

  /// Whether a pending end of [windowId] runs now.
  bool pendingRunning(String windowId) => _running.contains(windowId.toLowerCase());

  /// The end of [windowId] — taken by its handler, its invite known — waits
  /// for a session to answer it with: it stays taken. Not parked when its
  /// invite facts are gone (nothing could answer it).
  void park(String windowId, ParkedEnd end) {
    final key = windowId.toLowerCase();
    if (!_invites.containsKey(key)) return;
    _parked[key] = end;
  }

  /// The parked ends (window id, what to answer), handed to the caller — the
  /// notifier that has a session now — and no longer parked.
  List<(String, ParkedEnd)> takeParked() {
    final out = [for (final e in _parked.entries) (e.key, e.value)];
    _parked.clear();
    return out;
  }

  /// The plugin heard the acknowledgement of [callId]'s end: its take, its
  /// invite facts and any parked work go — no id stays in memory after its
  /// work (Zero-Trace).
  void acknowledged(String callId) {
    final key = callId.toLowerCase();
    release(key);
    _invites.remove(key)?.$2.cancel();
    _parked.remove(key);
    _appClosed.remove(key)?.cancel();
  }

  /// Review round 7: the container is closed for an account change — it
  /// restarts for another account, and nothing here is answered any more.
  bool _closed = false;

  /// The closing of the container's records, while it runs.
  Future<void>? _accountFence;

  /// Review round 6 (R6-3): the windows a pending path ends itself with no end
  /// in hand (L-2: an answered record whose accept waited too long) — the
  /// record's own end event is the app's close, not a user's end, whichever
  /// notifier hears it. Lower case; gone with the acknowledgement or after
  /// [takenTtl].
  final Map<String, Timer> _appClosed = {};

  /// Review round 7: whether the container is closed for an account change
  /// ([closeForAccountChange]) — for good: every later step only closes and
  /// acknowledges, nothing is fetched, read or sent.
  bool get closedForAccountChange => _closed;

  /// The closing of the container's records while it runs: the notifiers read
  /// the plugin's records and handle its events only after it, then find the
  /// container closed (null when none runs).
  Future<void>? get accountFence => _accountFence;

  /// [fence] closes the container's records ([CallKitManager.closeForAccountChange]).
  void runAccountFence(Future<void> fence) {
    final safe = fence.then<void>((_) {}, onError: (Object _) {});
    _accountFence = safe;
    unawaited(safe.whenComplete(() {
      if (identical(_accountFence, safe)) _accountFence = null;
    }));
  }

  /// R6-3: a pending path ends the live record of [windowId] itself.
  void markAppClosed(String windowId) {
    final key = windowId.toLowerCase();
    _appClosed.remove(key)?.cancel();
    late final Timer lapse;
    lapse = Timer(takenTtl, () {
      if (identical(_appClosed[key], lapse)) _appClosed.remove(key);
    });
    _appClosed[key] = lapse;
  }

  /// Whether a pending path ended the record of [windowId] itself ([markAppClosed]).
  bool isAppClosed(String windowId) => _appClosed.containsKey(windowId.toLowerCase());

  /// The invite facts and any parked work of [windowId] go — the session now
  /// may not use them (it is not the container's account, or the container is
  /// closed for an account change).
  void forgetFacts(String windowId) {
    final key = windowId.toLowerCase();
    _invites.remove(key)?.$2.cancel();
    _parked.remove(key);
  }

  /// Review round 7: the container restarts for another account — it is
  /// closed for good ([closedForAccountChange]) and everything its account
  /// left goes (takes, invite facts, running marks, parked ends, marks). The
  /// sends in flight are kept: an acknowledgement still waits for them.
  void closeForAccountChange() {
    _closed = true;
    for (final t in _taken.values) {
      t.cancel();
    }
    _taken.clear();
    for (final i in _invites.values) {
      i.$2.cancel();
    }
    _invites.clear();
    _running.clear();
    _parked.clear();
    for (final t in _appClosed.values) {
      t.cancel();
    }
    _appClosed.clear();
  }

  void clear() {
    _held.clear();
    for (final t in _taken.values) {
      t.cancel();
    }
    _taken.clear();
    for (final i in _invites.values) {
      i.$2.cancel();
    }
    _invites.clear();
    _running.clear();
    _parked.clear();
    for (final t in _appClosed.values) {
      t.cancel();
    }
    _appClosed.clear();
    _closed = false;
    _accountFence = null;
  }
}

/// What a window's invite says that a call_end needs (review round 5): its
/// caller and its call id. Review round 6: for an invite a window's take
/// dispatched, also that session (dynamic R6-2 — held weakly: a disposed
/// session is not kept alive by it). It is the container's account's, like the
/// whole ledger (review round 7). Memory only, never logged.
@immutable
class PendingInvite {
  PendingInvite({required this.caller, required this.callId, Object? session})
      : _session = session == null ? null : WeakReference<Object>(session);

  final String caller;
  final String callId;

  final WeakReference<Object>? _session;

  /// Whether the invite was dispatched into [session] (a window take's read in
  /// it) — that session's CallService then handled it by its own rules.
  bool dispatchedInto(Object? session) => session != null && identical(_session?.target, session);
}

/// A parked end: the reason its call_end gives, and whether it was a decline
/// that started the app (Android cold decline, §7.4 — the app goes back after
/// it is handled).
typedef ParkedEnd = ({String reason, bool coldDecline});

class CallKitManager {
  CallKitManager() {
    _sub = NativeCallKit.events.listen(_onEvent, onError: (Object e) {
      debugPrint('[CallKit] event stream error (${e.runtimeType})');
    });
    // The ends already recorded when this engine started listening: a decline
    // made with no engine attached (Android cold decline, design §7.4).
    _endedAtAttach = _readEndedAtAttach();
  }

  StreamSubscription<CallEvent>? _sub;
  late final Future<Set<String>> _endedAtAttach;

  final _eventController = StreamController<CallKitEvent>.broadcast();

  /// The ends in hand and the call_end sends their acknowledgements wait for.
  final CallEndLedger _ends = CallEndLedger();

  /// The engine's end state (review round 5): besides the takes and the held
  /// sends, the pending path's invite facts, running marks and parked ends —
  /// read and written by CallNotifier's pending path, which outlives the
  /// notifier that started it.
  CallEndLedger get endLedger => _ends;
  final _audioActivatedController = StreamController<String>.broadcast();
  final _incomingShownController = StreamController<String>.broadcast();
  final _muteController = StreamController<CallKitMuteEvent>.broadcast();
  final _routeController = StreamController<CallKitRouteEvent>.broadcast();
  final _voipTokenController = StreamController<String>.broadcast();

  /// The answered / ended events this manager emitted (`id|kind`), so the
  /// replay after EventsDropped does not emit them twice. Each entry goes
  /// after [_emittedTtl] — past the plugin's tombstone time.
  final Map<String, Timer> _emitted = {};
  static const Duration _emittedTtl = Duration(seconds: 40);

  // defaultTargetPlatform (not dart:io Platform) so tests can run either
  // branch; in an app build it is the real platform.
  static bool get _isIOS => !kIsWeb && defaultTargetPlatform == TargetPlatform.iOS;
  static bool get _isAndroid => !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  /// User actions on the system call UI (design §8.1 mapping).
  Stream<CallKitEvent> get events => _eventController.stream;

  /// iOS: the audio session of a call came up (AudioActivated) — the call id.
  Stream<String> get audioSessionActivated => _audioActivatedController.stream;

  /// An incoming call's system UI came up (CallShown) — the call id.
  Stream<String> get incomingShown => _incomingShownController.stream;

  /// The record's mute, each time it is reported (both platforms).
  Stream<CallKitMuteEvent> get muteEvents => _muteController.stream;

  /// The record's audio route, each time it is reported (both platforms).
  Stream<CallKitRouteEvent> get routeEvents => _routeController.stream;

  /// iOS: the PushKit VoIP token, each time the plugin reports one (an
  /// empty or withdrawn token is not passed on).
  Stream<String> get voipTokenUpdates => _voipTokenController.stream;

  String? _lastShownIncomingId;
  DateTime? _lastShownIncomingAt;

  /// The plugin's ring time (design D-4): a shown id older than this rings no
  /// more.
  static const Duration _incomingIdTtl = Duration(seconds: 35);

  /// The id of the last incoming call whose system UI came up, while it can
  /// still ring. Memory only.
  String? get lastShownIncomingId {
    final at = _lastShownIncomingAt;
    if (at == null || DateTime.now().difference(at) > _incomingIdTtl) return null;
    return _lastShownIncomingId;
  }

  void clearLastShownIncomingId() {
    _lastShownIncomingId = null;
    _lastShownIncomingAt = null;
  }

  /// The longest label the plugin takes, cut at a character boundary (a
  /// grapheme cluster is never split, so neither is a surrogate pair). The
  /// plugin counts UTF-16 units (maxLabelLength).
  static String systemLabel(String label) {
    if (label.length <= maxLabelLength) return label;
    final out = StringBuffer();
    var units = 0;
    for (final c in label.characters) {
      if (units + c.length > maxLabelLength) break;
      out.write(c);
      units += c.length;
    }
    return out.toString();
  }

  /// The app's action for a call the plugin ended with [cause]; null for an
  /// end the app made itself (endedByApp, remoteEnded) or one no user saw
  /// (answeredElsewhere) — nothing for the app to do.
  static CallKitAction? actionFor(EndCause cause) => switch (cause) {
        EndCause.declinedByUser => CallKitAction.decline,
        EndCause.endedByUser => CallKitAction.ended,
        EndCause.failed => CallKitAction.ended,
        EndCause.unanswered => CallKitAction.timeout,
        EndCause.reset => CallKitAction.reset,
        EndCause.endedByApp || EndCause.remoteEnded || EndCause.answeredElsewhere => null,
      };

  /// The app's name for the plugin's end [cause]; null for an end the app
  /// made or no user saw (the facade drops those).
  static CallKitEndCause? endCauseFor(EndCause cause) => switch (cause) {
        EndCause.declinedByUser => CallKitEndCause.declinedByUser,
        EndCause.endedByUser => CallKitEndCause.endedByUser,
        EndCause.failed => CallKitEndCause.failed,
        EndCause.unanswered => CallKitEndCause.unanswered,
        EndCause.reset => CallKitEndCause.reset,
        EndCause.endedByApp || EndCause.remoteEnded || EndCause.answeredElsewhere => null,
      };

  static EndCause _pluginCause(CallEndCause cause) => switch (cause) {
        CallEndCause.endedByApp => EndCause.endedByApp,
        CallEndCause.remoteEnded => EndCause.remoteEnded,
        CallEndCause.unanswered => EndCause.unanswered,
        CallEndCause.declinedByUser => EndCause.declinedByUser,
        CallEndCause.failed => EndCause.failed,
      };

  /// [id] as the plugin takes it, or null when it is no call id.
  static String? _id(String id) {
    final lower = id.toLowerCase();
    return isCallId(lower) ? lower : null;
  }

  void _onEvent(CallEvent event) {
    // Review round 7: the container is closed for an account change — every
    // record event is closed here, nothing reaches a notifier.
    if (_ends.closedForAccountChange && _closeAfterAccountChange(event)) return;
    switch (event) {
      case CallShown(:final id):
        _lastShownIncomingId = id;
        _lastShownIncomingAt = DateTime.now();
        _incomingShownController.add(id);
      case CallAnswered(:final id):
        _emit(CallKitEvent(action: CallKitAction.accept, callId: id), 'answered');
      case CallEnded(:final id, :final cause, :final answered):
        if (_lastShownIncomingId == id) clearLastShownIncomingId();
        final action = actionFor(cause);
        if (action == null) {
          // The app ended it (or nobody here saw it): handled already — the
          // acknowledgement waits for a call_end the app holds for it. Taken
          // first, so a read of the unacknowledged ends while that call_end is
          // in flight does not acknowledge it again (review round 4, R4-2).
          if (_ends.take(id)) unawaited(acknowledgeEnded(id));
          return;
        }
        _emit(CallKitEvent(action: action, callId: id, answered: answered, cause: endCauseFor(cause)), 'ended');
      case MuteChanged(:final id, :final muted, :final seq):
        _muteController.add(CallKitMuteEvent(windowId: id, muted: muted, seq: seq));
      case AudioActivated(:final id):
        _audioActivatedController.add(id);
      case AudioDeactivated():
        break;
      case AudioRouteChanged(:final id, :final route, :final seq):
        _routeController.add(
            CallKitRouteEvent(windowId: id, speakerOn: route == AudioRoute.speaker, seq: seq));
      case ActionTimedOut(:final action):
        debugPrint('[CallKit] CallKit timed out performing ${action.name}');
      case ProviderReset():
        // Each live record got its own CallEnded(reset) first (I-10): the
        // call was handled there.
        debugPrint('[CallKit] call provider reset');
      case VoipToken(:final token):
        if (token != null && token.isNotEmpty) _voipTokenController.add(token);
      case EventsDropped(:final count):
        debugPrint('[CallKit] $count call event(s) dropped — reading the records');
        unawaited(_replayUnacknowledged());
    }
  }

  void _emit(CallKitEvent event, String kind) {
    final key = '${event.callId}|$kind';
    _emitted.remove(key)?.cancel();
    _emitted[key] = Timer(_emittedTtl, () => _emitted.remove(key));
    if (!_eventController.isClosed) _eventController.add(event);
  }

  /// EventsDropped: what the records say the app has not handled, emitted
  /// once each.
  Future<void> _replayUnacknowledged() async {
    final records = await _calls();
    for (final r in records) {
      if (r.pendingAcks.contains(AckKind.answered) && !r.isEnded && !_emitted.containsKey('${r.id}|answered')) {
        _emit(CallKitEvent(action: CallKitAction.accept, callId: r.id), 'answered');
      }
    }
    for (final e in await _endsOf(records)) {
      if (!_emitted.containsKey('${e.callId}|ended')) _emit(e, 'ended');
    }
  }

  Future<List<CallSnapshot>> _calls() async {
    try {
      return await NativeCallKit.calls();
    } on CallKitException catch (e) {
      debugPrint('[CallKit] calls failed (${e.code.name})');
      return const [];
    }
  }

  /// The ended records whose end the app has not acknowledged and no handler
  /// has in hand ([takeEnd]), as the events the app handles; an end the app
  /// made is taken and acknowledged here (once the call_end held for it
  /// settled — not awaited, so the read does not wait for a send; taken, a
  /// later read skips it: one acknowledgement per end, R4-2).
  Future<List<CallKitEvent>> _endsOf(List<CallSnapshot> records) async {
    final out = <CallKitEvent>[];
    for (final r in records) {
      if (!r.isEnded || !r.pendingAcks.contains(AckKind.ended)) continue;
      if (_ends.isTaken(r.id)) continue;
      final cause = r.cause;
      final action = cause == null ? null : actionFor(cause);
      if (cause == null || action == null) {
        if (_ends.take(r.id)) unawaited(acknowledgeEnded(r.id));
        continue;
      }
      out.add(CallKitEvent(action: action, callId: r.id, answered: r.answered, cause: endCauseFor(cause)));
    }
    return out;
  }

  /// The ends the app has not handled yet (tombstones whose end is not
  /// acknowledged, none a handler has in hand — device test P4 review 3,
  /// R3-3) — a decline made while no engine listened (Android cold
  /// decline, design §7.4), or one an earlier listener could not handle.
  /// None once the container is closed for an account change (review round 7).
  Future<List<CallKitEvent>> unacknowledgedEnds() async {
    if (_ends.closedForAccountChange) return const [];
    return _endsOf(await _calls());
  }

  Future<Set<String>> _readEndedAtAttach() async {
    final ended = <String>{};
    for (final r in await _calls()) {
      if (r.isEnded && r.pendingAcks.contains(AckKind.ended)) ended.add(r.id);
    }
    return ended;
  }

  /// Whether [callId] had already ended, its end not handled, when this
  /// engine started listening — the decline started the app (design §7.4).
  Future<bool> endedBeforeAttach(String callId) async {
    final id = _id(callId);
    if (id == null) return false;
    return (await _endedAtAttach).contains(id);
  }

  /// Report an incoming call (Android: every path; iOS: the socket path — a
  /// PushKit report of the same id merges with it). Always anonymous: no
  /// name goes with the report (§2.6.1); [updateCallerName] names it later.
  ///
  /// The result is the record the plugin holds once the report was answered
  /// (P4 review M-1, M-2): a success is read back — a report of an id whose
  /// record CallKit refused to show succeeds too (the same live record), and
  /// that record has no system UI. A refusal that kept such a record is
  /// [SystemIncomingResult.noSystemUi] as well; one that kept nothing is
  /// [SystemIncomingResult.alreadyEnded] (CallKit filtered it, it knew the
  /// UUID) or [SystemIncomingResult.failed] (Android Telecom refused it).
  Future<SystemIncomingResult> showIncoming({required String callId}) async {
    final id = _id(callId);
    if (id == null) return SystemIncomingResult.failed;
    try {
      await NativeCallKit.reportIncoming(id);
    } on CallKitException catch (e) {
      debugPrint('[CallKit] reportIncoming refused (${e.code.name})');
      return switch (e.code) {
        CallKitErrorCode.busy => SystemIncomingResult.busy,
        CallKitErrorCode.alreadyEnded => SystemIncomingResult.alreadyEnded,
        CallKitErrorCode.platformRefused =>
          await _recordAfterReport(id, unreadable: SystemIncomingResult.failed, missing: SystemIncomingResult.failed),
        _ => SystemIncomingResult.failed,
      };
    }
    return _recordAfterReport(id, unreadable: SystemIncomingResult.shown, missing: SystemIncomingResult.alreadyEnded);
  }

  /// What the plugin holds for [id] right after its report was answered.
  /// [unreadable]: the answer when the records cannot be read — and for a
  /// live record CallKit is still deciding on (systemUi not yet false) after
  /// a refusal, no UI the app can count on. [missing]: no record of [id] (a
  /// success: it ended and went between the report and the read; a refusal:
  /// the platform kept none — Android Telecom).
  Future<SystemIncomingResult> _recordAfterReport(
    String id, {
    required SystemIncomingResult unreadable,
    required SystemIncomingResult missing,
  }) async {
    final List<CallSnapshot> records;
    try {
      records = await NativeCallKit.calls();
    } on CallKitException catch (e) {
      debugPrint('[CallKit] calls failed (${e.code.name})');
      return unreadable;
    }
    for (final r in records) {
      if (r.id != id) continue;
      if (r.isEnded) return SystemIncomingResult.alreadyEnded;
      if (!r.systemUi) return SystemIncomingResult.noSystemUi;
      return unreadable;
    }
    return missing;
  }

  /// Report an outgoing call (both platforms; Android: before the microphone
  /// opens — design §7.5). False when it could not start: the app folds the
  /// call (D-17).
  Future<bool> startOutgoing({required String callId, required String calleeName}) async {
    final id = _id(callId);
    if (id == null) return false;
    try {
      await NativeCallKit.startOutgoing(id, label: calleeName.isEmpty ? null : systemLabel(calleeName));
      return true;
    } on CallKitException catch (e) {
      debugPrint('[CallKit] startOutgoing failed (${e.code.name})');
      return false;
    }
  }

  /// The line the system UI shows for the call (the name, the safety number —
  /// CallNotifier.systemCallLabel). In plugin memory only (I-5). An empty
  /// label is not sent.
  Future<void> updateCallerName({required String callId, required String callerName}) async {
    final id = _id(callId);
    if (id == null || callerName.isEmpty) return;
    await _quiet('updateLabel', () => NativeCallKit.updateLabel(id, systemLabel(callerName)));
  }

  /// Answer from the app's own incoming screen, so the system call and the
  /// app agree (iOS RA-05; Android: only while the app is visible). False
  /// when the plugin refused.
  Future<bool> answer(String callId) async {
    final id = _id(callId);
    if (id == null) return false;
    try {
      await NativeCallKit.answer(id);
      return true;
    } on CallKitException catch (e) {
      debugPrint('[CallKit] answer refused (${e.code.name})');
      return false;
    }
  }

  /// iOS: the outgoing call started connecting (no effect on Android).
  Future<void> reportConnecting(String callId) async {
    final id = _id(callId);
    if (id == null || !_isIOS) return;
    await _quiet('reportConnecting', () => NativeCallKit.reportConnecting(id));
  }

  /// The media is connected. An incoming call must be answered first.
  Future<void> reportConnected(String callId) async {
    final id = _id(callId);
    if (id == null) return;
    await _quiet('reportConnected', () => NativeCallKit.reportConnected(id));
  }

  /// End the call's record with [cause] (design §8.1 cause table). An id the
  /// plugin does not hold is remembered as recently ended, so a late report
  /// of it does not ring.
  Future<void> endCall(String callId, {CallEndCause cause = CallEndCause.endedByApp}) async {
    final id = _id(callId);
    if (id == null) return;
    await _quiet('endCall', () => NativeCallKit.endCall(id, _pluginCause(cause)));
  }

  /// Ask for the call's mute. True: asked — the state follows the
  /// [muteEvents] that comes back. False: refused (no record, CallKit said
  /// no) — D-20 is the caller's.
  Future<bool> requestMute({required String windowId, required bool muted}) async {
    final id = _id(windowId);
    if (id == null) return false;
    try {
      await NativeCallKit.setMuted(id, muted);
      return true;
    } on CallKitException catch (e) {
      debugPrint('[CallKit] setMuted refused (${e.code.name})');
      return false;
    }
  }

  /// The mute the live record of [windowId] holds, with its seq; null with
  /// no live record.
  Future<CallKitMuteEvent?> systemMuted(String windowId) async {
    final r = await _live(windowId);
    if (r == null) return null;
    return CallKitMuteEvent(windowId: r.id, muted: r.muted, seq: r.seq);
  }

  /// Ask for the loudspeaker on / off. True: asked — the route follows the
  /// [routeEvents] that comes back.
  Future<bool> setSpeaker({required String windowId, required bool on}) async {
    final id = _id(windowId);
    if (id == null) return false;
    try {
      await NativeCallKit.setSpeaker(id, on);
      return true;
    } on CallKitException catch (e) {
      debugPrint('[CallKit] setSpeaker refused (${e.code.name})');
      return false;
    }
  }

  /// The route the live record of [windowId] reports, with its seq; null
  /// with no live record or no route known yet.
  Future<CallKitRouteEvent?> systemRoute(String windowId) async {
    final r = await _live(windowId);
    final route = r?.route;
    if (r == null || route == null) return null;
    return CallKitRouteEvent(windowId: r.id, speakerOn: route == AudioRoute.speaker, seq: r.seq);
  }

  /// Play [tone] for the live call (iOS: once its audio session is up). An
  /// ended call plays nothing.
  Future<void> playTone(String callId, CallKitTone tone) async {
    final id = _id(callId);
    if (id == null) return;
    final t = switch (tone) {
      CallKitTone.ringback => CallTone.ringback,
      CallKitTone.busy => CallTone.busy,
    };
    await _quiet('playTone', () => NativeCallKit.playTone(id, t));
  }

  /// Stop the call's tone; an unknown or ended call is no error.
  Future<void> stopTone(String callId) async {
    final id = _id(callId);
    if (id == null) return;
    await _quiet('stopTone', () => NativeCallKit.stopTone(id));
  }

  /// The app handled the call's answer (CallService.acceptCall).
  Future<void> acknowledgeAnswered(String callId) async {
    final id = _id(callId);
    if (id == null) return;
    await _quiet('acknowledge', () => NativeCallKit.acknowledge(id, AckKind.answered));
  }

  /// The app handled the call's end (call_end sent, missed-call row added) —
  /// the plugin forgets the tombstone and stops keeping the process up (iOS:
  /// the Runner's background task ends — design §8.1, device test P4).
  ///
  /// The one place that decides when an end is acknowledged: the plugin hears
  /// of it only once every call_end held for the call ([holdEnd]) settled,
  /// whoever asks — the app after handling the end, or this facade for an end
  /// the app made (endedByApp / remoteEnded). An end with nothing held is
  /// acknowledged at once.
  ///
  /// Once the plugin heard it, the end's take is given back (review round 4,
  /// R4-1 / F-2): the plugin no longer lists or replays an acknowledged end,
  /// so nothing can handle it twice, a new record of the same id is handled
  /// again, and the id does not stay in memory after its work (Zero-Trace) —
  /// its invite facts and any parked work go with it (review round 5).
  /// Only when the plugin accepted it (review round 5, R5-2): a refused
  /// acknowledgement (plugin not started or not attached) leaves the end
  /// listed by the plugin, so its take stays until it lapses
  /// ([CallEndLedger.takenTtl], past the plugin's 35 s tombstone) — a read
  /// meanwhile does not hand it out for a second handling.
  Future<void> acknowledgeEnded(String callId) async {
    final id = _id(callId);
    if (id == null) return;
    if (_ends.holds(id)) await _ends.settled(id);
    if (await _quiet('acknowledge', () => NativeCallKit.acknowledge(id, AckKind.ended))) {
      _ends.acknowledged(id);
    }
  }

  /// A call_end of [callId] is in flight; [settled] completes when it settled
  /// (sent, failed, or its connection wait gave up — errors are swallowed).
  /// The end of the call's record is acknowledged only after it (device test
  /// P4 review 3: an in-app hang-up's or a pending path's call_end was
  /// acknowledged before it left). Registered synchronously before the call's
  /// record is ended, so the record's end event always finds it.
  void holdEnd(String callId, Future<void> settled) => _ends.hold(callId, settled);

  /// One handler takes the end of [callId] (the end event, or a read of the
  /// unacknowledged ends): false when another has it in hand already — that
  /// one sends its call_end and acknowledges it (R3-3).
  ///
  /// The rule: a taken end is acknowledged ([acknowledgeEnded]) or released
  /// ([releaseEnd]), never dropped — its taker owns it until then, also after
  /// the notifier that took it was disposed (review round 4, F-1). Nobody
  /// else lists or answers it meanwhile. Review round 5: what the taker needs
  /// to finish it lives in [endLedger] (engine lifetime), and every step reads
  /// the call session current then — never the disposed notifier's own. An end
  /// whose invite is unknown and that cannot be answered now (no session) is
  /// released; one whose invite is known waits taken, parked, for the next
  /// session (or is released when its invite facts lapse). A take never
  /// acknowledged lapses after [CallEndLedger.takenTtl].
  bool takeEnd(String callId) => _ends.take(callId);

  /// The handler that took the end of [callId] cannot handle it (no notifier
  /// here can read its invite yet): the next one may. Review round 7: in a
  /// container closed for an account change there is no next one here, and
  /// the next container is another account's — the end is acknowledged
  /// instead (kept taken until then).
  void releaseEnd(String callId) {
    if (_ends.closedForAccountChange) {
      unawaited(acknowledgeEnded(callId));
      return;
    }
    _ends.release(callId);
  }

  /// Review round 7 — the invariant: one provider container hosts one account
  /// for its whole life. The container restarts for another account (a
  /// restore or sign-up of another identity — before anything of it runs here
  /// — or the app reset), or a notifier finds a session that is not the
  /// container's account. Nothing of this account's calls may be left for the
  /// next container: the container is closed for good
  /// ([CallEndLedger.closeForAccountChange] — its ledger cleared, every later
  /// step refused), every record the plugin holds is closed with nothing sent
  /// — a live one ended as the app's end (endedByApp: the facade acknowledges
  /// its end itself), an unacknowledged end taken and acknowledged — and from
  /// then on every plugin event is closed here, never passed on
  /// ([_closeAfterAccountChange]). Never throws; a second call joins the first.
  ///
  /// Returns once the unacknowledged ends are acknowledged (each after the
  /// call_end held for it settled, the facade's rule) — the container that
  /// starts after it has no end of this account to hand out. The notifiers
  /// wait for it ([CallEndLedger.accountFence]) before they read a record or
  /// handle an event, and then find the container closed.
  Future<void> closeForAccountChange() {
    if (_ends.closedForAccountChange) return _ends.accountFence ?? Future<void>.value();
    _ends.closeForAccountChange();
    clearLastShownIncomingId();
    final run = _closeRecords();
    _ends.runAccountFence(run);
    return run;
  }

  /// Every record the plugin holds, closed with nothing sent (see
  /// [closeForAccountChange]).
  Future<void> _closeRecords() async {
    final records = await _calls();
    final acks = <Future<void>>[];
    for (final r in records) {
      if (!r.isEnded) {
        await endCall(r.id);
      } else if (r.pendingAcks.contains(AckKind.ended) && _ends.take(r.id)) {
        acks.add(acknowledgeEnded(r.id));
      }
    }
    await Future.wait(acks);
  }

  /// Review round 7: [event] reached a container closed for an account change
  /// — a record's event is closed here (a live record ended as the app's end,
  /// an end acknowledged), the records are closed again after dropped events.
  /// Returns whether it was handled here (false: an event of no record — mute,
  /// route, audio, token — goes on as usual).
  bool _closeAfterAccountChange(CallEvent event) {
    switch (event) {
      case CallShown(:final id):
      case CallAnswered(:final id):
        unawaited(endCall(id));
        return true;
      case CallEnded(:final id):
        if (_ends.take(id)) unawaited(acknowledgeEnded(id));
        return true;
      case EventsDropped():
        unawaited(_closeRecords());
        return true;
      default:
        return false;
    }
  }

  /// The live records the system shows — tombstones and iOS records with no
  /// system UI (V3) are no window.
  Future<List<SystemCallWindow>> systemCallWindows() async {
    return [
      for (final r in await _calls())
        if (!r.isEnded && r.systemUi)
          SystemCallWindow(
            windowId: r.id,
            callId: r.id,
            accepted: r.answered,
            incoming: r.direction == CallDirection.incoming,
            ringing: r.state == CallState.ringing,
          ),
    ];
  }

  /// Every live incoming record, the ones with no system UI too (iOS V3: a
  /// report CallKit refused, kept by the plugin whichever path reported first
  /// — design §6.1). The I-1 ring-time read looks here: a record the push
  /// reported and CallKit refused raises no CallShown and is no window, yet
  /// its invite must be read so the app can ring it on its own screen and end
  /// it under the ring-timeout rule (P4 review round 2, N-3).
  Future<List<SystemCallWindow>> liveIncomingRecords() async {
    return [
      for (final r in await _calls())
        if (!r.isEnded && r.direction == CallDirection.incoming)
          SystemCallWindow(
            windowId: r.id,
            callId: r.id,
            accepted: r.answered,
            ringing: r.state == CallState.ringing,
            systemUi: r.systemUi,
          ),
    ];
  }

  Future<CallSnapshot?> _live(String callId) async {
    final id = _id(callId);
    if (id == null) return null;
    for (final r in await _calls()) {
      if (r.id == id && !r.isEnded) return r;
    }
    return null;
  }

  /// Android: open the incoming screen of a ringing call while the app is
  /// visible (D-11). False when refused (iOS: never asked).
  Future<bool> showIncomingScreen(String callId) async {
    final id = _id(callId);
    if (id == null || !_isAndroid) return false;
    try {
      await NativeCallKit.showIncomingScreen(id);
      return true;
    } on CallKitException catch (e) {
      debugPrint('[CallKit] showIncomingScreen refused (${e.code.name})');
      return false;
    }
  }

  /// Android 14+: whether full-screen incoming calls are allowed. True on
  /// iOS and where it cannot be read (no nagging on a guess).
  Future<bool> canUseFullScreenIntent() async {
    if (!_isAndroid) return true;
    try {
      return await NativeCallKit.canUseFullScreenIntent();
    } on CallKitException catch (e) {
      debugPrint('[CallKit] canUseFullScreenIntent failed (${e.code.name})');
      return true;
    }
  }

  /// Android 14+: open the system setting for full-screen intents.
  Future<void> openFullScreenIntentSettings() async {
    if (!_isAndroid) return;
    await _quiet('openFullScreenIntentSettings', NativeCallKit.openFullScreenIntentSettings);
  }

  /// iOS: the current VoIP push token, or null (Android: none).
  Future<String?> voipToken() async {
    if (!_isIOS) return null;
    try {
      final token = await NativeCallKit.voipToken();
      return token == null || token.isEmpty ? null : token;
    } on CallKitException catch (e) {
      debugPrint('[CallKit] voipToken failed (${e.code.name})');
      return null;
    }
  }

  /// Runs a plugin call whose failure the app has no use for — one line with
  /// the error code (never an id or a label). True when the plugin accepted it.
  static Future<bool> _quiet(String what, Future<void> Function() call) async {
    try {
      await call();
      return true;
    } on CallKitException catch (e) {
      debugPrint('[CallKit] $what failed (${e.code.name})');
      return false;
    }
  }

  Future<void> dispose() async {
    await _sub?.cancel();
    _sub = null;
    for (final t in _emitted.values) {
      t.cancel();
    }
    _emitted.clear();
    _ends.clear();
    await _eventController.close();
    await _audioActivatedController.close();
    await _incomingShownController.close();
    await _muteController.close();
    await _routeController.close();
    await _voipTokenController.close();
  }
}
