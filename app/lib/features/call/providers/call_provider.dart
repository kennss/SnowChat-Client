/// @file        call_provider.dart
/// @description CallNotifier state machine + Riverpod provider (Phase 8.2 §2, §5).
///              Wraps CallService and emits CallState for the UI to subscribe to.
///              Terminated-call metadata is not retained in state (§23 Zero-Trace).
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-04-17
/// @lastUpdated 2026-12-17 (CallState.reconnecting from CallService.reconnectingEvents — a connected call that lost
///              its path; the iOS CallKit line says kReconnectingCallMark in front of the safety number,
///              systemCallLabel(reconnecting:). Design Documentation/TO-DO/2026-12-17-call-reconnect-design.md §6.5).
///              Earlier 2026-12-15 (a call window coming up connects the socket at once (SocketManager.connectNow) — a push
///              that woke the app found its socket dead and a reconnect 5 s away; a declined window's call_end is not
///              awaited, the window closes at once). Earlier 2026-12-14 (DR-1, security delta review 2026-12-13: an accept that waits for the passcode (SC-37) is
///              bound to its window and no longer outlives it — one at a time (a newer one replaces it), cancelled when the
///              app closes that window, when the window is declined or ends, and after CallService.incomingRingTimeout; when
///              the lock opens it answers only if the plugin still lists that window as accepted (no Android id fallback),
///              and a bound call's accept also checks the caller it was given for. DR-8: an ENDED window
///              (CallKitAction.ended) is not the user's decline of a ringing call — only a window the user accepted
///              here and then ended answers its caller; a ringing window the background isolate's cancel push ended
///              sends nothing, and the caller's end adds the missed-call row. DR-3: acceptInAppCall — the app's own
///              incoming screen answers only past the passcode when "Require PIN for calls" asks for it. Before, the wait never expired and
///              answered whatever call next rang under the same id at the next unlock — microphone open, no tap).
///              Earlier 2026-12-13 (I-1, design 2026-12-13-i1-ringing-caller-name: a ringing system call window's invite is fetched
///              and read before the answer — once this isolate's sealed sender is ready and the socket is up (window shown,
///              socket connected, notifier built, app resumed) — so the window is named while it rings; the fetch is one per
///              window (_take), shared by that prefetch, the accept and the decline; SC-37 "Require PIN for calls" is
///              checked on every accept of a system call window (CallAcceptGate — it held only for a resumed accept
///              before); a call bound by a take never gets the V3 in-app incoming screen).
///              Earlier 2026-12-11 (the call clock starts once — a second active (ICE completed, a recovery) no longer restarts it; QA-12: callEndedText() — the §3.5 words for an ended call, shared by both call screens). Earlier 2026-12-09 (F-25: a missed-call row shows its date when it is not today — missedCallLabel; the system call line carries "⚠ Unconfirmed" for a caller the organisation has not
///              confirmed — organisation builds under ORG_UNPROVEN_POLICY warn, design 2026-12-08 §6.4). Earlier 2026-12-06 (the missed-call row of a call_end that waited in the 1:1 queue shows the
///              server's time of it (missedCallTime) — after a BFU wait it showed when the app got to the
///              signal; §3.5-1 of the 1130 fixes design). Earlier 2026-12-06 (the build-1012 diagnostic callTrace lines are gone again; owner decision A: the iOS CallKit line carries the safety number once it is known —
///              "4781 · Alice", or "SnowChat Call · 4781" with the name setting off; _labelSystemCallWindow sends a
///              label whenever it changes (was: a name once per window)).
///              Earlier 2026-12-01 (comments translated to English). Earlier 2026-12-01 (SC-36 / SC-43 / SC-48: system call windows are read from the plugin
///              (CallKitManager.systemCallWindows) — a window is aliased to the ringing call, renamed
///              or taken over only when its call id is that call's; an accept on another call's
///              window goes to that window's own invite path, never to the bound call; the narrowed
///              Fix B (CallService.unboundEnds) closes only the windows of that call id, cancels a
///              resume waiting for them and adds the missed-call row; every window the app closes is
///              marked and its end / decline events are dropped — an app-closed window never answers
///              call_end(declined); declinePendingVoipCall answers only the invite's own caller (the
///              any-sender fallback is gone) and a ring timeout answers only a vouched caller; the
///              native accept fetch is gone (no acceptPendingVoipCallWithEnvelopes) — a 410 means
///              expired or consumed: a second accept of the same nonce or a running call yields,
///              else the window is closed; accepts in progress are per nonce; no diagLog, no id in a
///              log line). Earlier 2026-12-01 (SC-37: a pending VoIP accept waits for the passcode when "Require PIN for
///              calls" is on (read from storage, awaited; unreadable = on) and the app lock is up OR
///              would come up if the app resumed now (AppLockController.wouldLockIfResumedNow — the
///              lock is decided at resume, so before it the state still says open); it resumes once,
///              when the lock opens. D15: the native "call may show over the keyguard" value follows
///              the call — true on outgoing / connecting / active, false when the call ends and when
///              an accept came to nothing (_syncCallOverKeyguard)). Earlier 2026-11-30 (the VoIP nonce pattern is UUID only — the server accepts nothing else). Earlier 2026-11-23 ("Show caller name on calls": a system call UI is always raised
///              anonymous ("SnowChat Call"); once this isolate has decrypted the invite and the
///              user's setting is on, every window of the call — PushKit nonce, FCM / socket call
///              id — is renamed with the name this device knows (CallKitManager.updateCallerName);
///              off, it stays anonymous. The iOS outgoing window gets the callee's name only when
///              the setting is on. Missed-call / cold-fallback logs carry logRef, not ids).
///              Earlier 2026-11-22 (no account or conversation id in a log line — logRef). Earlier 2026-11-22 (startCall takes no own name — the callee names the caller from what it
///              knows, never from the invite). Earlier 2026-11-21 (V3: iOS in-app incoming screen when no CallKit window came up —
///              CallState.inAppIncoming after inAppIncomingGrace (3 s) in the foreground, re-armed
///              on resume; a late CallKit window takes over a call still ringing in-app; one that
///              comes after the call was handled in-app is closed and its events ignored
///              (_strayCallKitIds) so its end event cannot end the live call). Earlier 2026-05-06 (Fix B revised — _onServiceEvent ended branch now
///              recognizes endedReason=='cold_fallback' from CallService and
///              inserts the missed-call message using event.remoteSnowchatId
///              instead of state.remoteSnowchatId. Cold fallback fires when
///              CallService._handleRemoteEnd hits _callId == null (invite was
///              lost in long-idle ratchet desync + call_invite cache exclusion);
///              the standard prevStatus==incoming gate would block the missed-
///              call insert because no _emit(incoming) ever ran. The terminal
///              ended event carries callId/remoteSnowchatId via _emit override
///              params CallService added so the existing endingIds set
///              (alias + state.callId + event.callId + lastShownIncomingId)
///              still finds the right Telecom Connection id for endCall.
///              2026-05-06 (Tier 1 trap surfacing: WARNING log when 410 fires
///              on Android in acceptPendingVoipCall. Android has no native
///              envelope pre-fetcher, so 410 there is always a regression
///              signal — not a benign "parallel native path won" race like
///              iOS PushKit. Behavior unchanged (still yields) to keep risk
///              zero; future regressions will surface in logcat instantly
///              instead of being silent-swallowed like the 2026-05-06 server
///              dist stale incident). 2026-05-05 (Z-5 §2.6.2: _NonceAliasMap.allKnownIds() + endCall
///              broadcast to all alias UUIDs at ended-event handling. Galaxy
///              21:04:47 logcat surfaced TC@222 ON_HOLD zombie surviving 7m
///              after endCall — root cause: BG isolate registered Telecom
///              Connection with FCM nonce id while main isolate registered
///              another with envelope callId, and only one received the
///              dispatch when the call ended. Z-1~3 (server callId echo) +
///              Z-4 (voip_push_handler unifiedId) make both paths share id
///              up-front so fork's same-id dedup gate (line 116-119) silent-
///              skips the second showCallkitIncoming. Z-5 here is the layered
///              defense: when ended fires, fan endCall out to every id we
///              ever bound — alias map keys + state.callId + event.callId +
///              lastShownIncomingId — so any pre-Z-fix lingering Connection
///              still gets reaped (fork no-ops on unknown ids, so the spray
///              is safe). Earlier 2026-05-05 (+241: declinePending DIAG →
///              diagLog (release-mode logcat). Only the first 8 chars of senderHash/callId
///              exposed — Zero-Trace §2.5 compliant). 2026-05-03 (v214: added _callKitManager?.
///              clearLastShownIncomingId() to the ended case. After the 1st call ended,
///              CallKitManager._lastShownIncomingId lingered within the 60s TTL
///              → the next call's alias auto-register mapped to the 1st nonce
///              wrongly → endCall went to the stale nonce and the incoming UI
///              did not dismiss either. User matrix "2nd call no response" log
///              confirmed alias=8f169adb(1st)↔d6f32d1e(2nd). Earlier
///              v210: outdated cert-era comments cleanup in the
///              CallServiceStatus.incoming branch. The Platform.isAndroid
///              guard is correct (iOS PushKit-native owns the CallKit
///              window) but surrounding notes still said "iOS uses Flutter
///              IncomingCallScreen" which is no longer true once router
///              v210 stops rendering it on iOS. Behavior unchanged. Earlier
///              Phase 8.2 v2.5: cold-launch-from-PushKit alias
///              recovery on accept event. v2.4's `incomingShown` stream listener
///              cannot fix the case where plugin's `actionCallIncoming` never
///              reaches Dart (cold-launch fires the event before FlutterEngine
///              isolate is wired; replay only covers ACCEPT/ACTIVATED, not
///              INCOMING). The alias map is stuck at `nonce → nonce` self-
///              mapping (registered when `acceptPendingVoipCallWithEnvelopes`
///              ran with state.callId=null), so the user's first ACCEPT tap
///              hits the stale guard. v2.5 (a) re-registers the alias inside
///              WithEnvelopes after envelope injection completes (state.callId
///              now holds the real hash), and (b) opportunistically binds the
///              alias inside `_onCallKitEvent` accept case before the stale
///              guard fires, when state.status==incoming AND event.callId is
///              a voip nonce pattern AND alias not bound. Earlier 2026-05-02
///              (v204 Phase 8.2 v2.1: bidirectional nonce alias —
///              _activeCallKitNonce single value → _NonceAliasMap with bidirectional
///              register + isAliasMatch + 60s TTL. Fixes race A residual where
///              slow-APNs scenario left the alias unregistered when socket
///              envelope arrived first; the new map self-registers on socket
///              path too. Also calls CallService.prepareAudioSessionAwaiter()
///              right after actionCallAccept to avoid Completer-creation race
///              with CallKit's didActivate firing. Earlier v198 (2026-05-01):
///              (a) Stale-event guard now treats _activeCallKitNonce as a
///              valid alias for state.callId — push-path CallKit UI is keyed
///              by the server nonce (UUID-36), but CallService's internal
///              callId is the hash from the decrypted call_invite envelope,
///              so local CallKit End fired event.callId == nonce and the
///              guard silently rejected it. Field-confirmed via TestFlight
///              v197: Android→iOS call connected, iOS End button dropped,
///              call only terminated when remote hung up.
///              (b) ended-case dismiss now runs on iOS too (was Android-only
///              under the pre-Apple-Dev-cert workaround) and uses
///              _activeCallKitNonce when set, so push-path CallKit windows
///              are dismissed on remote-end / in-app End. Cert obtained
///              2026-04-29 with PushKit activation, so the 2026-04-19
///              "endCall blocks UI thread 30s+" symptom is gone.
///              Earlier 2026-04-29 (v197): sync broadcast streams + post-inject
///              sentinel close iOS Accept race. Earlier (v196): read
///              _callService.status not state.status in accept guards. Earlier
///              (v195): race guard between native CallAcceptCoordinator and
///              Dart _onCallKitEvent — 410 → softCleanup, no endAllCalls.
///              Earlier 2026-04-30 (Phase E-2 v3.1):
///              acceptPendingVoipCallWithEnvelopes hot path + isAccepted
///              recovery + WidgetsBindingObserver resume re-run.)
///
/// @functions
///  - CallNotifier.startCall(): start outgoing call
///  - CallNotifier.acceptCall() / declineCall(): accept/decline incoming call
///  - CallNotifier.acceptInAppCall(): DR-3 — Accept on the app's own incoming screen, only past the passcode when it is required
///  - CallNotifier.endCall(): end call
///  - CallNotifier.toggleMute() / toggleSpeaker()
///  - CallNotifier._onCallKitEvent(): Phase E-1 system UI action routing
///  - CallNotifier._maybeInsertMissedCallMessage(): V1.0.1 missed-call system message
///  - missedCallTime(queuedAt, now): the time a missed-call row shows (server time of a queued end)
///  - missedCallLabel(at, now): that time as shown — with its date when it is not today (F-25)
///  - callStartFailureText(error): the words for a call that could not start
///  - CallNotifier.acceptPendingVoipCall(): Phase I FCM Voice Push — nonce path accept
///  - CallNotifier._take(windowId) / _runTake(windowId): the one fetch + read of a window's pending invite (I-1)
///  - CallNotifier._maybePrefetch(windowId) / _prefetchRingingWindows(): fetch a ringing window's invite before the answer (I-1)
///  - CallNotifier._acceptWhenUnlocked(windowId, accept): SC-37 — accept now, or once the app lock opens
///  - CallNotifier._runDeferredAccept / _windowStillAccepted / _cancelDeferredAccept: DR-1 — the one accept waiting
///    for the passcode, bound to its window, cancelled with it, answered only while the plugin still holds it accepted
///  - CallAcceptGate / AppLockCallAcceptGate: whether an accept waits for the passcode, and the wait
///  - CallNotifier._labelSystemCallWindow(windowId): the system call UI line — name (setting on), safety number in front (iOS)
///  - CallNotifier.systemCallLabel(name, sas, unconfirmed, reconnecting): that line, "4781 · Alice" /
///    "SnowChat Call · 4781", "Reconnecting… · 4781 · Alice" while the call reconnects
///  - CallNotifier._onReconnecting(on) / _relabelSystemCallWindows(): a call lost its path or got it back
///  - CallNotifier.deviceCallerName(displayName, snowId): the name in-app call screens show
///  - CallNotifier._syncCallOverKeyguard(): tell MainActivity whether a call is under way (D15)
///  - CallNotifier._onUnboundEnd(end): narrowed Fix B — close that call id's windows (SC-36)
///  - CallNotifier._closeSystemWindow(id): close a window and mark it app-closed (its events are dropped)
///  - CallNotifier._windowCallId(id) / _bindSystemWindowsOf(callId): a window's call id, from the plugin
///  - CallNotifier._acceptOtherWindow(id): an accept on a window not aliased to the ringing call

import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show MethodChannel;
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:dio/dio.dart' show DioException;
import 'package:flutter_callkit_incoming/flutter_callkit_incoming.dart';

import '../../../app/providers.dart';
import '../../../core/call/call_service.dart';
import '../../../core/call/call_signaling.dart' show CallSignaling, CallSignalingEvent;
import '../../../core/call/callkit_manager.dart';
import '../../../core/network/api_client.dart';
import '../../../core/security/app_lock.dart';
import '../../../core/security/keyguard_overlay.dart';
import '../../settings/settings_provider.dart';
import '../../../core/diagnostics/log_ref.dart';

/// Phase 8.2 v2.1 (v204) — Bidirectional nonce alias map.
///
/// Replaces the v198 single-value `_activeCallKitNonce`. The previous design
/// only mapped `pushKitNonce → state.callId`, so when socket envelope arrived
/// before PushKit (slow APNs scenario, ~5–10% of cases) the alias never got
/// registered, and the stale guard rejected CallKit's `actionCallAccept`
/// fired with the PushKit nonce. The bidirectional map covers both directions.
///
/// Lifecycle:
///   - `register(nonce, callId)` on PushKit envelope receipt OR on Dart
///     state.callId assignment (whichever happens first).
///   - `isAliasMatch(eventId, stateId)` checks all 4 directions:
///     identical / nonce→callId / callId→nonce / either→either via reverse map.
///   - 60s TTL Timer per entry — covers the ringing window. Calls > 60s drop
///     the alias but at that point the call is already accepted and `state.callId`
///     identifies the call; alias is no longer needed.
///   - `clear()` on cleanup paths (idle / ended) — wipes all entries.
class _NonceAliasMap {
  final Map<String, String> _nonceToCallId = {};
  final Map<String, String> _callIdToNonce = {};
  final Map<String, Timer> _ttlTimers = {};

  /// Register a bidirectional alias between [pushKitNonce] and [envelopeCallId].
  /// Idempotent — re-registration with the same pair refreshes the TTL.
  /// If [envelopeCallId] is null, registers a self-mapping (nonce → nonce);
  /// later when the real callId is known, register again.
  void register(String pushKitNonce, String? envelopeCallId) {
    final callId = envelopeCallId ?? pushKitNonce;
    _nonceToCallId[pushKitNonce] = callId;
    _callIdToNonce[callId] = pushKitNonce;

    _ttlTimers[pushKitNonce]?.cancel();
    _ttlTimers[pushKitNonce] = Timer(const Duration(seconds: 60), () {
      _nonceToCallId.remove(pushKitNonce);
      _callIdToNonce.remove(callId);
      _ttlTimers.remove(pushKitNonce);
    });
  }

  /// Check whether [eventId] and [stateId] refer to the same call via any
  /// alias direction. Used by the stale-event guard in `_onCallKitEvent`.
  bool isAliasMatch(String eventId, String? stateId) {
    if (stateId == null) return false;
    if (eventId == stateId) return true;
    if (_nonceToCallId[eventId] == stateId) return true;
    if (_callIdToNonce[eventId] == stateId) return true;
    if (_nonceToCallId[stateId] == eventId) return true;
    if (_callIdToNonce[stateId] == eventId) return true;
    return false;
  }

  /// Look up the PushKit nonce associated with the given internal callId.
  /// Used for `endCall(nonce)` to dismiss CallKit windows raised via push.
  String? nonceForCallId(String? callId) {
    if (callId == null) return null;
    return _callIdToNonce[callId];
  }

  /// Z-5 defense-in-depth (2026-05-05) — return every UUID that Telecom may
  /// have registered a Connection for via either side of an alias pair.
  /// Used by the endCall path to broadcast dismissal to all known ids so a
  /// pre-Z-fix server (still allocating distinct nonce vs envelope callId)
  /// or a cold-launch race (alias not yet bound when one path fired) can't
  /// leave a zombie Connection in Telecom (Galaxy 21:04:47 TC@222 case).
  Set<String> allKnownIds() {
    final ids = <String>{};
    ids.addAll(_nonceToCallId.keys);
    ids.addAll(_callIdToNonce.keys);
    return ids;
  }

  /// Drop every alias that involves [id] (a window the app closed).
  void remove(String id) {
    final callId = _nonceToCallId.remove(id);
    if (callId != null && _callIdToNonce[callId] == id) _callIdToNonce.remove(callId);
    final nonce = _callIdToNonce.remove(id);
    if (nonce != null && _nonceToCallId[nonce] == id) _nonceToCallId.remove(nonce);
    _ttlTimers.remove(id)?.cancel();
    if (nonce != null) _ttlTimers.remove(nonce)?.cancel();
  }

  /// Wipe all entries. Called on cleanup paths.
  void clear() {
    _nonceToCallId.clear();
    _callIdToNonce.clear();
    for (final t in _ttlTimers.values) {
      t.cancel();
    }
    _ttlTimers.clear();
  }
}

/// Call status that the UI will display.
enum CallStatus {
  idle,
  outgoing,
  incoming,
  connecting,
  active,
  ended, // returns to idle within 2-3s after UI display (§3.5)
}

/// Call state snapshot. Fields are only filled during an active call.
/// All null on termination — terminated-call metadata must not be retained
/// (§23.4.5).
///
/// **elapsed field removed (2026-04-19)** — per-second state changes fired
/// every callProvider listener every second, putting load on the Riverpod
/// scheduler and accumulating ActiveCallScreen widget rebuilds every
/// second. Elapsed time is now computed from [callStartedAt] by a local
/// Timer + setState inside ActiveCallScreen.
/// What a call that lost its path shows (design 2026-12-17 §6.5): the call
/// screen in place of the time, the iOS CallKit line in front of the safety
/// number.
const String kReconnectingCallMark = 'Reconnecting…';

class CallState {
  const CallState({
    this.status = CallStatus.idle,
    this.callId,
    this.remoteSnowchatId,
    this.remoteDisplayName,
    this.callStartedAt,
    this.isMuted = false,
    this.isSpeakerOn = false,
    this.alwaysRelay = false,
    this.sas,
    this.endedReason,
    this.inAppIncoming = false,
    this.reconnecting = false,
  });

  const CallState.idle() : this();

  final CallStatus status;
  final String? callId;
  final String? remoteSnowchatId;
  final String? remoteDisplayName;

  /// Time of `active` entry (set only once). UI computes elapsed via its
  /// own Timer. Null on termination. Doesn't change every second so does
  /// not trigger callProvider firings.
  final DateTime? callStartedAt;

  final bool isMuted;
  final bool isSpeakerOn;
  final bool alwaysRelay;

  /// 4-digit Safety Number (computed and injected in Phase G).
  final String? sas;

  /// Set only in `ended` state: `ended` | `declined` | `busy` | `timeout` | `failed` | `permission_denied` | `offline`.
  final String? endedReason;

  /// iOS, `incoming` only: no CallKit window came up for this call while the
  /// app is in the foreground (the VoIP push did not arrive), so the in-app
  /// IncomingCallScreen is the incoming UI. Cleared when a late CallKit window
  /// takes over. Never set together with a CallKit window (no dual UI, v211).
  final bool inAppIncoming;

  /// The call was connected and lost its path (CallService.reconnectingEvents,
  /// design 2026-12-17 §6.5): the call screen shows [kReconnectingCallMark]
  /// where the time goes, the iOS CallKit line puts it in front. The status
  /// stays what it was.
  final bool reconnecting;

  CallState copyWith({
    CallStatus? status,
    String? callId,
    String? remoteSnowchatId,
    String? remoteDisplayName,
    DateTime? callStartedAt,
    bool? isMuted,
    bool? isSpeakerOn,
    bool? alwaysRelay,
    String? sas,
    String? endedReason,
    bool? inAppIncoming,
    bool? reconnecting,
  }) {
    return CallState(
      status: status ?? this.status,
      callId: callId ?? this.callId,
      remoteSnowchatId: remoteSnowchatId ?? this.remoteSnowchatId,
      remoteDisplayName: remoteDisplayName ?? this.remoteDisplayName,
      callStartedAt: callStartedAt ?? this.callStartedAt,
      isMuted: isMuted ?? this.isMuted,
      isSpeakerOn: isSpeakerOn ?? this.isSpeakerOn,
      alwaysRelay: alwaysRelay ?? this.alwaysRelay,
      sas: sas ?? this.sas,
      endedReason: endedReason ?? this.endedReason,
      inAppIncoming: inAppIncoming ?? this.inAppIncoming,
      reconnecting: reconnecting ?? this.reconnecting,
    );
  }
}

/// The time a missed-call row shows, in local time: when the server took the
/// call_end in ([queuedAt], a signal that waited in the 1:1 queue — e.g.
/// through a wait before the first unlock), else [now]. A server time ahead
/// of this device's clock shows [now] — never a time still to come. The
/// sender's own timestamp is never used (its clock).
DateTime missedCallTime({DateTime? queuedAt, required DateTime now}) {
  if (queuedAt == null || queuedAt.isAfter(now)) return now;
  return queuedAt.toLocal();
}

/// The words a call button shows when [error] kept a call from starting (it
/// never reached the call screen — a failure after that shows there, ended
/// 'failed' / 'permission_denied'). Never the exception's own text.
String callStartFailureText(Object error) =>
    error is StateError ? "You're already in a call." : 'Could not start the call.';

/// features/call/CLAUDE.md §3.5: why a call ended, shown for the few seconds
/// of `ended` before idle — never a duration. [displayName]: the peer.
/// (QA-12: the ended state is drawn by the active call screen too; the words
/// lived only in the outgoing screen, which an ended call never reached.)
String callEndedText(String? endedReason, String displayName) => switch (endedReason) {
      'busy' => '$displayName is on another call',
      'declined' => '$displayName declined the call',
      'timeout' || 'no_answer' => 'No answer',
      'failed' => 'Call failed',
      'permission_denied' => 'Microphone permission denied',
      'offline' => '$displayName is offline',
      _ => 'Call ended',
    };

const _months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];

/// How a missed-call row shows [at] (F-25, R-08): "14:05" today, else with
/// its date — "Dec 8, 14:05", and the year when it is not this one — so a
/// call that waited in the queue overnight is not read as today's.
String missedCallLabel(DateTime at, DateTime now) {
  final hm = '${at.hour.toString().padLeft(2, '0')}:${at.minute.toString().padLeft(2, '0')}';
  if (at.year == now.year && at.month == now.month && at.day == now.day) return hm;
  final date = '${_months[at.month - 1]} ${at.day}';
  return at.year == now.year ? '$date, $hm' : '$date ${at.year}, $hm';
}

/// SC-37 ("Require PIN for calls"): whether an accept of a system call window
/// must wait for the app lock to open, and that wait. Every accept of a system
/// call window goes through it (CallNotifier._acceptWhenUnlocked).
abstract class CallAcceptGate {
  /// True when the setting is on and the app lock is up, or would come up if
  /// the app resumed now (the lock is decided at resume, so before it the
  /// state still says open).
  Future<bool> mustWaitForUnlock();

  /// Run [onOpen] once, the next time the app lock opens. Returns a function
  /// that cancels the wait (DR-1: a wait never outlives the window it was
  /// for); calling it after [onOpen] ran, or twice, does nothing.
  void Function() whenUnlocked(void Function() onOpen);
}

/// The app's gate: the stored setting (awaited; unreadable = on) and the app
/// lock (AppLockController.wouldLockIfResumedNow, appLockProvider).
class AppLockCallAcceptGate implements CallAcceptGate {
  AppLockCallAcceptGate(this._ref);

  final Ref _ref;

  @override
  Future<bool> mustWaitForUnlock() async {
    final requirePin =
        await _ref.read(settingsProvider.notifier).callRequirePinForCall();
    if (!requirePin) return false;
    return _ref.read(appLockProvider.notifier).wouldLockIfResumedNow(
          delay: Duration(seconds: _ref.read(settingsProvider).autoLockSeconds),
        );
  }

  @override
  void Function() whenUnlocked(void Function() onOpen) {
    var done = false;
    late final ProviderSubscription<bool> waiting;
    waiting = _ref.listen<bool>(
      appLockProvider.select((s) => s.locked),
      (prev, next) {
        if (done || prev != true || next) return;
        done = true;
        waiting.close();
        onOpen();
      },
    );
    return () {
      if (done) return;
      done = true;
      waiting.close();
    };
  }
}

/// DR-1: an accept waiting for the passcode — the window it was given for
/// (lower case), how to cancel the wait, and its expiry.
class _DeferredAccept {
  _DeferredAccept(this.windowKey);

  final String windowKey;
  void Function()? cancelWait;
  Timer? expiry;
}

/// What the one fetch + read of a system window's pending invite came to (I-1).
enum _TakeOutcome {
  /// The invite was read and a call rings here ([_Take.callId]).
  bound,

  /// The invite is gone (expired or already taken, HTTP 410), the list was
  /// empty, or it was taken but could not be read — nothing to fetch again.
  gone,

  /// The fetch failed before an answer (network, signaling not ready): the
  /// server may still hold the invite, so the next trigger asks again.
  failed,
}

class _Take {
  const _Take(this.outcome, [this.callId]);

  final _TakeOutcome outcome;

  /// The call bound by the read ([_TakeOutcome.bound] only).
  final String? callId;
}

class CallNotifier extends StateNotifier<CallState> with WidgetsBindingObserver {
  /// Phase I (§25): in the app-killed → FCM Voice Push → CallKit Accept →
  /// MainActivity wake flow, when an Accept event arrives before
  /// SealedSender is initialized (PIN not unlocked, _IdleCallNotifier is
  /// active), stash the nonce here. After user unlocks PIN → SealedSender
  /// init → callProvider rebuild, the real CallNotifier constructor reads
  /// this value and auto-resumes. At most 1 entry per app lifetime. The
  /// 60s TTL is enforced by server Redis (on expiry /calls/pending/:nonce
  /// returns 410).
  static String? _pendingVoipNonce;

  /// Called from `_IdleCallNotifier._onCallKitEvent`. The CallKit UI is
  /// kept (not dismissed) — once the rebuilt CallNotifier resumes after
  /// PIN unlock, the call transitions normally, and CallKit is cleaned up
  /// when the user later declines/ends.
  static void rememberPendingNonce(String nonce) {
    _pendingVoipNonce = nonce;
  }

  CallNotifier({
    required CallService callService,
    CallKitManager? callKitManager,
    Ref? ref,
    Future<bool> Function()? showCallerNameOnSystemUi,
    Future<bool> Function(String snowId)? orgUnconfirmed,
    CallAcceptGate? acceptGate,
    Stream<bool>? socketConnection,
    bool Function()? socketConnected,
    Future<List<String>?> Function(String windowId)? takePendingEnvelopes,
    CallSignaling? Function()? pendingSignaling,
  })  : _callService = callService,
        _callKitManager = callKitManager,
        _ref = ref,
        _showCallerNameOnSystemUi = showCallerNameOnSystemUi,
        _orgUnconfirmed = orgUnconfirmed,
        _acceptGate = acceptGate ?? (ref == null ? null : AppLockCallAcceptGate(ref)),
        _socketConnected = socketConnected,
        _takePendingEnvelopes = takePendingEnvelopes,
        _pendingSignaling = pendingSignaling,
        super(const CallState.idle()) {
    // I-1: the socket coming up is when a window that rings unread can have
    // its invite fetched — the later signals of the call then come over it.
    _socketSub = socketConnection?.listen((up) {
      if (up) unawaited(_prefetchRingingWindows());
    });
    _serviceSub = _callService.events.listen(_onServiceEvent);
    _sasSub = _callService.sasEvents.listen(_onSasEvent);
    _reconnectingSub = _callService.reconnectingEvents.listen(_onReconnecting);
    _unboundEndSub = _callService.unboundEnds.listen(_onUnboundEnd);
    // Phase E-1: bind system call UI events (CallKit / ConnectionService).
    final ckm = _callKitManager;
    if (ckm != null) {
      _callKitSub = ckm.events.listen(_onCallKitEvent);
      // Phase 8.2 v2.2 — bridge CallKit's audio session activation into
      // CallService. CallKitManager owns the plugin EventChannel exclusively;
      // we forward the broadcast so CallService's Completer fires.
      _audioActivatedSub = ckm.audioSessionActivated.listen((_) {
        _callService.notifyAudioSessionActivatedFromCallKit();
      });
      // Phase 8.2 v2.4 — register alias when actionCallIncoming arrives AFTER
      // _onServiceEvent(incoming). PushKit ordering: envelope decrypt path can
      // beat the plugin's UI dispatch, so the synchronous lookup at incoming-
      // state time misses it. This listener catches the late notification.
      // Idempotent vs the synchronous path in `_onServiceEvent(incoming)`.
      _incomingShownSub =
          ckm.incomingShown.listen((id) => unawaited(_onWindowShown(id)));
      // Phase 8.2 v2.2 — recover any ACCEPT / ACTIVATED events that the plugin
      // tried to send while the FlutterEngine isolate was paused or before this
      // listener attached. Plugin caches them for 5s; idempotent if there was
      // nothing to replay. Fire-and-forget.
      unawaited(ckm.replayPendingFromBackground());
    }

    // Phase I (§25): pending nonce resume — two paths.
    //
    // (A) in-memory pending: CallKit Accept event arrived at the
    //     _IdleCallNotifier stage and was stashed via `rememberPendingNonce`.
    //     Main isolate already alive — short window between Accept and
    //     provider rebuild.
    //
    // (B) CallKit's own storage lookup (cold-start recovery): if the app
    //     was killed → CallKit Accept → MainActivity launch → and the
    //     event was emitted before Flutter engine boot completed, it never
    //     reached the in-memory store. In that case flutter_callkit_incoming
    //     keeps `accepted: true` in its internal persistent storage, so we
    //     recover via `activeCalls()`.
    //
    // Only the first one found is processed. Duplicate resume is guarded
    // by the server's one-shot semantics (410).
    final pending = _pendingVoipNonce;
    if (pending != null && ref != null) {
      _pendingVoipNonce = null;
      _scheduleVoipResume(ref, pending);
    } else if (ref != null) {
      // Defer via micro-task — async activeCalls() lookup outside ctor. I-1:
      // then a window that only rings (an iOS PushKit cold launch drops its
      // incoming event) gets its invite fetched.
      Future.microtask(() async {
        await _recoverAcceptedCallFromCallKit(ref);
        await _prefetchRingingWindows();
      });
    }

    // [2026-05-05] Cold-launch DECLINE recovery — Android only.
    //
    // The fork-patched flutter_callkit_incoming (CallkitConnection.markDeclined,
    // the user's own Decline only — a window the app closes is ENDED, SC-36)
    // persists the declined nonce in SharedPreferences and launches
    // MainActivity when CallKit was raised by a BG FCM handler. Without this consumer, the cold-launch DECLINE
    // path drops the event (no Dart onEvent listener on BG engine, MAIN
    // engine never started by the original plugin behavior). Caller stays
    // in outgoing 30s. With this consumer, declinePendingVoipCall fires
    // within ~1s of MainActivity boot → call_end reaches caller via
    // sealed_call_signaling.
    if (ref != null) {
      Future.microtask(() => _consumePendingVoipDecline());
    }

    // Phase E-2 #4 (2026-04-30): wake-from-suspended recovery.
    //
    // PushKit fires while app is suspended → CallKit shown on lock screen
    // → user accepts → plugin sends ACTION_CALL_ACCEPT to EventChannel.
    // Flutter engine is paused at that instant, so the broadcast event
    // never reaches our CallKitManager listener — even though both ends
    // exist. By the time the engine resumes, the event is gone.
    //
    // The plugin's persistent activeCalls() still contains the entry
    // with isAccepted=true. Re-run the same cold-start recovery on
    // every resume so the next /calls/pending fetch picks it up.
    //
    // Only registers when ref != null (real CallNotifier — _IdleCallNotifier
    // has no ref to drive acceptPendingVoipCall anyway).
    if (ref != null) {
      WidgetsBinding.instance.addObserver(this);
      // D15: MainActivity keeps the call window over the keyguard only while
      // a call is under way (outgoing / connecting / active).
      addListener((_) => _syncCallOverKeyguard(), fireImmediately: false);
    }
  }

  /// What MainActivity was last told (null: nothing yet).
  bool? _callOverKeyguardSent;

  /// D15 (SC-37): tell MainActivity whether a call is under way. True on
  /// outgoing / connecting / active (never for a call that only rings);
  /// false once the call is over — and when an accept came to nothing
  /// ([force]: an accept's result, sent even when nothing changed here, so a
  /// proven accept that led nowhere does not leave the app over the
  /// keyguard).
  void _syncCallOverKeyguard({bool force = false}) {
    final status = state.status;
    final bool? allowed = switch (status) {
      CallStatus.outgoing || CallStatus.connecting || CallStatus.active => true,
      CallStatus.idle || CallStatus.ended => false,
      CallStatus.incoming => null,
    };
    if (allowed == null) return;
    if (!force && allowed == _callOverKeyguardSent) return;
    _callOverKeyguardSent = allowed;
    unawaited(KeyguardOverlayChannel.setCallOverKeyguard(allowed));
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState lifecycle) {
    if (lifecycle != AppLifecycleState.resumed) return;
    // V3: a call that started ringing while the app was in the background
    // (no push, so no CallKit) gets the in-app screen once the app is open.
    final ringing = state.callId;
    if (state.status == CallStatus.incoming &&
        !state.inAppIncoming &&
        ringing != null) {
      _armInAppIncoming(ringing);
    }
    final ref = _ref;
    if (ref == null) return;
    // Phase 8.2 v2.2 — every BG→FG resume, ask the plugin to replay any
    // ACCEPT / ACTIVATED events whose sendEvent silently dropped because the
    // sink was nil at fire time. 5s window inside the plugin; older entries
    // are cleared. Idempotent if there's nothing to replay.
    final ckm = _callKitManager;
    if (ckm != null) {
      unawaited(ckm.replayPendingFromBackground());
    }
    // Skip when already in a call — we'd already have routed via the
    // socket / state path. Recovery is for the silent-event-loss case.
    if (state.status != CallStatus.idle) return;
    Future.microtask(() async {
      await _recoverAcceptedCallFromCallKit(ref);
      await _prefetchRingingWindows();
    });
  }

  /// Phase I (§25) cold-start recovery: query the active-calls list that
  /// flutter_callkit_incoming keeps, find an entry with `accepted=true`
  /// matching the nonce pattern, and resume. Recovers the case where the
  /// Accept event was emitted before Flutter engine boot and never reached
  /// the in-memory listener.
  Future<void> _recoverAcceptedCallFromCallKit(Ref ref) async {
    try {
      final result = await FlutterCallkitIncoming.activeCalls();
      if (result is! List || result.isEmpty) return;
      final matches = <String>[];
      for (final entry in result) {
        if (entry is! Map) continue;
        final id = entry['id'];
        // Plugin reports two distinct accept-state flags:
        //   - `accepted`  = Call.hasConnected (only flips after we ourselves
        //                   call reportConnectedCall — so it's false for an
        //                   incoming call the user just answered via CallKit;
        //                   the very state we're trying to recover here).
        //   - `isAccepted` = Data.isAccepted, set to true inside the plugin's
        //                   CXAnswerCallAction handler the moment the user
        //                   slides accept on the lock-screen UI.
        // We need either: hasConnected fires for a hot-restart that already
        // wired the call through; isAccepted fires for the cold-launch path
        // where this whole recovery exists.
        final accepted = entry['accepted'] == true;
        final isAccepted = entry['isAccepted'] == true;
        if (id is String &&
            (accepted || isAccepted) &&
            _voipNoncePattern.hasMatch(id) &&
            !_isAppClosed(id)) {
          matches.add(id);
        }
      }

      if (matches.isEmpty) {
        // An accept MainActivity was shown for led to no call here.
        _syncCallOverKeyguard(force: true);
        return;
      }
      debugPrint('[CallNotifier] cold recovery — ${matches.length} accepted window(s)');

      // Only resume the most recently Accepted nonce — activeCalls()
      // ordering depends on the package internal impl, but if it fails
      // the server returns 410 and the window is closed. The leftover stale
      // accepted entries are closed now.
      final primary = matches.last;
      for (final id in matches) {
        if (id == primary) continue;
        _closeSystemWindow(id);
      }
      _scheduleVoipResume(ref, primary);
    } catch (e) {
      debugPrint('[CallNotifier] cold recovery: activeCalls failed (${e.runtimeType})');
    }
  }

  /// [2026-05-05] Cold-launch DECLINE consumer (Android-only).
  ///
  /// The fork-patched `flutter_callkit_incoming` writes the declined nonce
  /// into Android SharedPreferences and starts MainActivity when the BG
  /// FCM isolate raised CallKit and there is no MAIN engine listener for
  /// the broadcast `sendEventFlutter(ACTION_CALL_DECLINE)` — only for the
  /// user's own Decline (a window the app closes ends as ENDED, SC-36). This
  /// consumer runs once on CallNotifier construction (cold launch path),
  /// reads the nonce via `snowchat/voip_decline_recovery::consumePending`,
  /// and fires `declinePendingVoipCall` so call_end reaches the caller via
  /// the sealed_call_signaling socket. iOS is no-op.
  Future<void> _consumePendingVoipDecline() async {
    if (!Platform.isAndroid) return;
    const channel = MethodChannel('snowchat/voip_decline_recovery');
    try {
      final pendingNonce = await channel.invokeMethod<String?>('consumePending');
      if (pendingNonce == null || pendingNonce.isEmpty) return;
      if (!_voipNoncePattern.hasMatch(pendingNonce)) return;
      if (_isAppClosed(pendingNonce)) return;
      await declinePendingVoipCall(nonce: pendingNonce, reason: 'declined');
    } catch (e) {
      debugPrint('[CallNotifier] decline recovery: channel error (${e.runtimeType})');
    }
  }

  /// Phase I (§25): schedule pending nonce resume — runs immediately or, with
  /// "Require PIN for calls" on and the app lock up (or coming up at resume),
  /// once the lock opens (SC-37, [_acceptWhenUnlocked]). Deferred via
  /// micro-task: it runs outside the ctor, once providers like
  /// callSignalingProvider are ready.
  void _scheduleVoipResume(Ref ref, String nonce) {
    unawaited(_acceptWhenUnlocked(nonce, () {
      // A newer accept stashed by the idle notifier meanwhile is the
      // rebuilt notifier's to resume.
      if (_pendingVoipNonce != null) return;
      Future.microtask(() => _doVoipResume(ref, nonce));
    }));
  }

  /// SC-37: run [accept] now, or — "Require PIN for calls" on and the app lock
  /// up, or coming up at resume — once the lock opens (the passcode can be
  /// entered over the keyguard). A window closed meanwhile (the caller gave
  /// up — SC-36) is not accepted; [accept] checks its own call. Every accept
  /// of a system call window comes here (I-1 §3.4): before, only a resumed
  /// accept did, so an accept of a window whose invite was already read went
  /// straight through.
  Future<void> _acceptWhenUnlocked(String windowId, void Function() accept) async {
    final gate = _acceptGate;
    if (gate == null) {
      accept();
      return;
    }
    bool wait;
    try {
      wait = await gate.mustWaitForUnlock();
    } catch (e) {
      debugPrint('[CallNotifier] accept gate unreadable (${e.runtimeType}) — waits for the passcode');
      wait = true;
    }
    if (!mounted) return;
    if (!wait) {
      accept();
      return;
    }
    debugPrint('[CallNotifier] accept waits for the passcode');
    // DR-1: one accept waits at a time — a newer accept (another window, or
    // the same one again) replaces it. The wait is bound to its window: it is
    // cancelled when the app closes that window, when the window is declined
    // or ends, and after the longest a call can ring here.
    _cancelDeferredAccept();
    final deferred = _DeferredAccept(windowId.toLowerCase());
    _deferredAccept = deferred;
    deferred.expiry = Timer(deferredAcceptLimit, () {
      if (!identical(_deferredAccept, deferred)) return;
      debugPrint('[CallNotifier] accept that waited for the passcode expired');
      _cancelDeferredAccept();
    });
    deferred.cancelWait = gate.whenUnlocked(() {
      if (!identical(_deferredAccept, deferred)) return;
      _deferredAccept = null;
      deferred.expiry?.cancel();
      unawaited(_runDeferredAccept(deferred.windowKey, accept));
    });
  }

  /// DR-1: the longest an accept waits for the passcode — the longest a call
  /// rings here (CallService's own ring backstop, past the system ringer).
  static const Duration deferredAcceptLimit = CallService.incomingRingTimeout;

  /// DR-1: the lock opened for the accept of [windowKey]. It answers only when
  /// the plugin still lists that window as accepted by the user — a window
  /// that ended, was declined or was replaced by a new ring under the same id
  /// (not accepted) answers nothing. No Android id fallback here
  /// ([_windowCallId] answers for a window that is gone).
  Future<void> _runDeferredAccept(String windowKey, void Function() accept) async {
    if (!mounted || _isAppClosed(windowKey)) return;
    final held = await _windowStillAccepted(windowKey);
    if (!mounted || _isAppClosed(windowKey)) return;
    if (!held) {
      debugPrint('[CallNotifier] accept that waited for the passcode: its window is gone — not answered');
      _syncCallOverKeyguard(force: true);
      return;
    }
    accept();
  }

  /// Whether the plugin lists the system call window [windowKey] now, accepted
  /// by the user. Unreadable or no plugin: false.
  Future<bool> _windowStillAccepted(String windowKey) async {
    final ckm = _callKitManager;
    if (ckm == null) return false;
    try {
      for (final w in await ckm.systemCallWindows()) {
        if (w.windowId.toLowerCase() == windowKey) return w.accepted;
      }
    } catch (e) {
      debugPrint('[CallNotifier] system call windows unreadable (${e.runtimeType})');
    }
    return false;
  }

  /// DR-1: drop the accept waiting for the passcode, if any.
  void _cancelDeferredAccept() {
    final d = _deferredAccept;
    if (d == null) return;
    _deferredAccept = null;
    d.expiry?.cancel();
    d.cancelWait?.call();
  }

  /// DR-1: drop the accept waiting for the passcode when it is for [windowId].
  void _cancelDeferredAcceptOf(String windowId) {
    if (_deferredAccept?.windowKey == windowId.toLowerCase()) {
      _cancelDeferredAccept();
    }
  }

  Future<void> _doVoipResume(Ref ref, String nonce) async {
    // SC-36: the caller gave up while the accept waited (PIN, cold start):
    // the window is closed and its call is over.
    if (_isAppClosed(nonce)) {
      if (mounted) _syncCallOverKeyguard(force: true);
      return;
    }
    try {
      final relay = ref.read(settingsProvider).callAlwaysRelay;
      await acceptPendingVoipCall(
        nonce: nonce,
        localAlwaysRelay: relay,
      );
    } catch (e) {
      debugPrint('[CallNotifier] resumed accept failed (${e.runtimeType})');
    }
    // D15: every result of an accept is reported — a call that started set
    // it already; one that failed or was gone (410) must not leave the app
    // over the keyguard.
    if (mounted) _syncCallOverKeyguard(force: true);
  }

  final CallService _callService;
  final CallKitManager? _callKitManager;

  /// SC-37 for every accept of a system call window (null: none — tests, the
  /// idle placeholder notifier).
  final CallAcceptGate? _acceptGate;

  /// DR-1: the one accept waiting for the passcode (null: none).
  _DeferredAccept? _deferredAccept;

  /// DR-8: system call windows the user accepted here (lower case), until
  /// they end — an ENDED event for one is the user's end, not a cancel.
  final Set<String> _acceptedWindows = <String>{};

  /// I-1: whether the socket is connected now (null: never — no prefetch).
  final bool Function()? _socketConnected;
  StreamSubscription<bool>? _socketSub;

  /// I-1: the pending invite fetch (GET /calls/pending/:id) — the envelopes,
  /// or null when the server answered 410 (expired or taken). Null: the
  /// app's own (through [_ref]). Tests give their own.
  final Future<List<String>?> Function(String windowId)? _takePendingEnvelopes;

  /// I-1: the signaling a pending invite is read with — null while this
  /// isolate's sealed sender is not ready. Null: callSignalingProvider.
  final CallSignaling? Function()? _pendingSignaling;

  /// "Show caller name on calls" (SettingsNotifier.callShowCallerNameForCall),
  /// read per call. Null (the idle placeholder notifier): never a name.
  /// Stage 4 (§6.4): true when the caller is not confirmed as one of the
  /// organisation's accounts under ORG_UNPROVEN_POLICY warn — the system call
  /// line carries [kUnconfirmedCallMark]. Null: never (a public build).
  final Future<bool> Function(String snowId)? _orgUnconfirmed;

  final Future<bool> Function()? _showCallerNameOnSystemUi;

  /// System call UI ids (PushKit nonce, FCM / socket call id, the iOS outgoing
  /// window) of the current call → the label [_labelSystemCallWindow] last sent
  /// to each. A window not in the map shows what it was raised with
  /// ([kAnonymousCallName]); a label is sent only when it changes. Cleared when
  /// a call starts ringing and when it ends.
  final Map<String, String> _systemWindowLabels = {};
  /// V1.0.1: Riverpod ref for dao access (missed call system message insert).
  /// nullable — for _IdleCallNotifier compatibility (idle dummy is created
  /// without a ref).
  final Ref? _ref;
  late final StreamSubscription<CallServiceEvent> _serviceSub;
  late final StreamSubscription<CallSasEvent> _sasSub;
  late final StreamSubscription<bool> _reconnectingSub;
  StreamSubscription<CallKitEvent>? _callKitSub;
  StreamSubscription<void>? _audioActivatedSub;
  StreamSubscription<String>? _incomingShownSub;
  late final StreamSubscription<UnboundCallEnd> _unboundEndSub;

  /// SC-36 / SC-43: system call windows this app closed (lower case) — the
  /// plugin reports such a close like a user's end / decline (iOS ENDED or
  /// DECLINE, Android ENDED); those events are dropped so an app-closed
  /// window never sends call_end(declined) and never resumes an accept.
  /// Kept [_appClosedTtl], long past the event a close fires.
  final Set<String> _appClosedWindowIds = {};
  final Map<String, Timer> _appClosedExpiry = {};
  static const Duration _appClosedTtl = Duration(minutes: 2);

  /// SC-48: VoIP accepts in progress, per window id (lower case). A second
  /// accept of the same window while one runs is a no-op; a 410 then means
  /// the envelopes were taken by the accept that is running.
  final Set<String> _voipResumeNonces = {};

  /// I-1: the one fetch + read of each system window's pending invite (lower
  /// case window id) — the ring-time prefetch, the accept and the decline all
  /// await the same one; the server hands the list out once. A take that
  /// failed before an answer is forgotten (the next trigger asks again); the
  /// others are forgotten when their call ends or after [_windowTakeTtl] (the
  /// server's pending lifetime). Memory only — no call record (§23).
  final Map<String, Future<_Take>> _windowTakes = {};
  final Map<String, Timer> _windowTakeExpiry = {};
  static const Duration _windowTakeTtl = Duration(seconds: 60);

  /// I-1: a ring-time prefetch is running (one at a time — a second call's
  /// invite read beside it would be answered busy).
  bool _prefetching = false;

  /// I-1: the call a take bound — its incoming UI is a system window, so the
  /// V3 in-app screen never comes up for it.
  String? _takeBoundCallId;

  // V3 (2026-11-21) — iOS in-app incoming screen when no CallKit window came
  // up (VoIP push not delivered). Design:
  // Documentation/TO-DO/2026-11-21-voip-ring-end-design.md §3 V3.
  /// How long a ringing call waits for a CallKit window before the in-app
  /// screen is shown.
  static const Duration inAppIncomingGrace = Duration(seconds: 3);

  /// A CallKit window shown this long before the call reached `incoming`
  /// still counts as its window: the PushKit path can raise CallKit before
  /// the socket invite is decrypted.
  static const Duration _callKitShownLead = Duration(seconds: 10);

  Timer? _inAppIncomingTimer;
  DateTime? _incomingStartedAt;

  /// The call whose incoming UI is the in-app screen (until idle). A CallKit
  /// window that shows up for it after it left `incoming` is stray.
  String? _inAppCallId;

  /// CallKit window ids closed as stray; their events are ignored.
  final Set<String> _strayCallKitIds = {};

  // defaultTargetPlatform (not dart:io Platform) so tests can run the iOS
  // branch; in an app build it is the real platform.
  bool get _isIOS => !kIsWeb && defaultTargetPlatform == TargetPlatform.iOS;
  bool get _isAndroid =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  /// Whether this call's system UI may show the caller's name. A reader that
  /// fails counts as no: the UI stays [kAnonymousCallName].
  Future<bool> _systemUiShowsName() async {
    final read = _showCallerNameOnSystemUi;
    if (read == null) return false;
    try {
      return await read();
    } catch (_) {
      return false;
    }
  }

  /// The name the in-app call screens show for a peer: the name this device
  /// knows ([displayName] — contact, then name certificate; never one the
  /// peer sent), else the short snowId. Null when neither is known.
  static String? deviceCallerName(String? displayName, String? snowId) {
    if (displayName != null && displayName.isNotEmpty) return displayName;
    if (snowId == null || snowId.isEmpty) return null;
    return snowId.length > 12 ? snowId.substring(0, 12) : snowId;
  }

  /// The line a system call UI shows (owner decision A, 2026-12-06): the
  /// name when the setting lets it ([name], else [kAnonymousCallName]), and the
  /// safety number in front once it is known — "4781 · Alice", or
  /// "SnowChat Call · 4781" without a name. The safety number names nobody (it
  /// is read aloud to compare), so it does not depend on the name setting.
  ///
  /// [unconfirmed] (design 2026-12-08 §6.4, organisation builds under
  /// ORG_UNPROVEN_POLICY warn): the caller is not confirmed as one of the
  /// organisation's accounts — [kUnconfirmedCallMark] goes in front of the
  /// name, from the ring on ("⚠ Unconfirmed · Alice", "4781 · ⚠ Unconfirmed ·
  /// Alice", "SnowChat Call · ⚠ Unconfirmed", "SnowChat Call · 4781 · ⚠
  /// Unconfirmed"). Like the safety number it names nobody, so it does not
  /// depend on the name setting.
  ///
  /// [reconnecting] (design 2026-12-17 §6.5): the call lost its path —
  /// [kReconnectingCallMark] goes in front of the safety number
  /// ("Reconnecting… · 4781 · Alice", "SnowChat Call · Reconnecting… · 4781").
  static String systemCallLabel({
    String? name,
    String? sas,
    bool unconfirmed = false,
    bool reconnecting = false,
  }) {
    final hasName = name != null && name.isNotEmpty;
    final hasSas = sas != null && sas.isNotEmpty;
    if (hasName) {
      final named = unconfirmed ? '$kUnconfirmedCallMark · $name' : name;
      return [if (reconnecting) kReconnectingCallMark, if (hasSas) sas, named].join(' · ');
    }
    return [
      kAnonymousCallName,
      if (reconnecting) kReconnectingCallMark,
      if (hasSas) sas,
      if (unconfirmed) kUnconfirmedCallMark,
    ].join(' · ');
  }

  /// Label the system call UI [windowId] of the current call — iOS CallKit
  /// (PushKit nonce, the outgoing window) or Android Telecom / notification
  /// (FCM or socket call id) — with [systemCallLabel]. Every window is raised
  /// anonymous; this runs once the invite is decrypted on this isolate (the
  /// name is the device's, [deviceCallerName], and only with the setting on)
  /// and again when the safety number arrives. The safety number goes on iOS
  /// windows only: a locked iPhone shows nothing but CallKit's screen, while
  /// Android shows the app's call screen (with the number) over the keyguard.
  /// Sent only when the label changes; a call that ended meanwhile is left
  /// alone. Nothing is logged.
  Future<void> _labelSystemCallWindow(String windowId) async {
    final ckm = _callKitManager;
    final callId = state.callId;
    if (ckm == null || callId == null || windowId.isEmpty) return;
    if (_strayCallKitIds.contains(windowId)) return;
    final showName = await _systemUiShowsName();
    if (!mounted || state.callId != callId) return;
    final status = state.status;
    if (status != CallStatus.incoming &&
        status != CallStatus.connecting &&
        status != CallStatus.active) {
      return;
    }
    final peer = state.remoteSnowchatId;
    final unconfirmed = peer != null && (await _orgUnconfirmed?.call(peer) ?? false);
    if (!mounted || state.callId != callId) return;
    final label = systemCallLabel(
      name: showName ? deviceCallerName(state.remoteDisplayName, state.remoteSnowchatId) : null,
      sas: _isIOS ? state.sas : null,
      unconfirmed: unconfirmed,
      reconnecting: _isIOS && state.reconnecting,
    );
    if ((_systemWindowLabels[windowId] ?? kAnonymousCallName) == label) return;
    _systemWindowLabels[windowId] = label;
    try {
      await ckm.updateCallerName(callId: windowId, callerName: label);
    } catch (e) {
      debugPrint('[CallNotifier] caller name update failed (${e.runtimeType})');
    }
  }

  /// Start the grace timer for [callId] (iOS, app in the foreground). When it
  /// ends with the call still ringing and no CallKit window shown for it, the
  /// in-app screen becomes the incoming UI.
  void _armInAppIncoming(String callId) {
    if (!_isIOS) return;
    if (WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
      return;
    }
    _inAppIncomingTimer?.cancel();
    _inAppIncomingTimer = Timer(inAppIncomingGrace, () {
      _inAppIncomingTimer = null;
      if (!mounted) return;
      if (state.status != CallStatus.incoming || state.callId != callId) return;
      if (state.inAppIncoming) return;
      // I-1: the call was read from a system window's pending invite — that
      // window is its incoming UI.
      if (callId == _takeBoundCallId) return;
      final started = _incomingStartedAt;
      final shownAt = _callKitManager?.lastShownIncomingAt;
      if (started != null &&
          shownAt != null &&
          !shownAt.isBefore(started.subtract(_callKitShownLead))) {
        return; // CallKit owns this call's incoming UI
      }
      _inAppCallId = callId;
      state = state.copyWith(inAppIncoming: true);
      debugPrint('[CallNotifier] no CallKit window — in-app incoming screen');
    });
  }

  /// Mark [windowId] as closed by the app (see [_appClosedWindowIds]).
  void _markAppClosed(String windowId) {
    final key = windowId.toLowerCase();
    _cancelDeferredAcceptOf(key);
    _acceptedWindows.remove(key);
    _appClosedWindowIds.add(key);
    _appClosedExpiry.remove(key)?.cancel();
    _appClosedExpiry[key] = Timer(_appClosedTtl, () {
      _appClosedWindowIds.remove(key);
      _appClosedExpiry.remove(key);
    });
  }

  bool _isAppClosed(String windowId) =>
      _appClosedWindowIds.contains(windowId.toLowerCase());

  /// Close the system call window [windowId], marked first so the end /
  /// decline event the plugin fires for it is dropped (SC-36: an app-closed
  /// window is not a user's decline).
  void _closeSystemWindow(String windowId) {
    final ckm = _callKitManager;
    if (ckm == null || windowId.isEmpty) return;
    _markAppClosed(windowId);
    unawaited(() async {
      try {
        await ckm.endCall(windowId);
      } catch (_) {
        // The plugin no-ops unknown ids; nothing else to do.
      }
    }());
  }

  /// The call id of the system call window [windowId], read from the plugin
  /// now (CallKitManager.systemCallWindows) — null when unknown. On Android a
  /// window's id is its call id, so a window already gone still answers.
  Future<String?> _windowCallId(String windowId) async {
    final ckm = _callKitManager;
    if (ckm == null) return null;
    final key = windowId.toLowerCase();
    try {
      for (final w in await ckm.systemCallWindows()) {
        if (w.windowId.toLowerCase() == key) return w.callId;
      }
    } catch (e) {
      debugPrint('[CallNotifier] system call windows unreadable (${e.runtimeType})');
    }
    return _isAndroid ? key : null;
  }

  /// SC-36: alias and name the windows the plugin holds for the call [callId]
  /// that rings here (an iOS PushKit window raised under its nonce before the
  /// invite was read). Only windows whose call id is [callId] — never "the
  /// last window shown".
  Future<void> _bindSystemWindowsOf(String callId) async {
    final ckm = _callKitManager;
    if (ckm == null) return;
    List<SystemCallWindow> windows;
    try {
      windows = await ckm.systemCallWindows();
    } catch (e) {
      debugPrint('[CallNotifier] system call windows unreadable (${e.runtimeType})');
      return;
    }
    if (!mounted || state.callId != callId) return;
    final target = callId.toLowerCase();
    for (final w in windows) {
      if (w.callId != target) continue;
      if (_isAppClosed(w.windowId) || _strayCallKitIds.contains(w.windowId)) continue;
      if (w.windowId.toLowerCase() != target &&
          !_aliasMap.isAliasMatch(w.windowId, callId)) {
        _aliasMap.register(w.windowId, callId);
      }
      unawaited(_labelSystemCallWindow(w.windowId));
    }
  }

  /// A CallKit incoming window came up (iOS; the event may arrive before or
  /// after the invite is read). It is this call's only when its call id is.
  Future<void> _onWindowShown(String windowId) async {
    final ckm = _callKitManager;
    final cid = state.callId;
    if (ckm == null) return;
    // 2026-12-15: a call window is up — connect now. A push that woke the
    // app found its socket dead and scheduled the reconnect; the seconds
    // until the user answers go to the connection instead.
    try {
      _ref?.read(socketManagerProvider).connectNow('call window');
    } catch (_) {
      // No socket manager in this container (tests): nothing to connect.
    }
    if (cid == null) {
      // I-1: nothing rings here yet — fetch this window's invite now, so the
      // window is named while it rings.
      unawaited(_maybePrefetch(windowId));
      return;
    }
    final windowCallId = await _windowCallId(windowId);
    if (!mounted || state.callId != cid || windowCallId != cid.toLowerCase()) {
      return; // another call's window, or nothing rings here any more
    }
    // V3: a CallKit window that came up after this call was already
    // answered (or ended) on the in-app screen belongs to nothing. It is
    // closed and its events are ignored — binding it as an alias would
    // let its "ended" event end the live call.
    if (cid == _inAppCallId && state.status != CallStatus.incoming) {
      _strayCallKitIds.add(windowId);
      debugPrint('[CallNotifier] stray CallKit window closed');
      unawaited(ckm.endCall(windowId));
      return;
    }
    if (windowId.toLowerCase() != cid.toLowerCase() &&
        !_aliasMap.isAliasMatch(windowId, cid)) {
      _aliasMap.register(windowId, cid);
    }
    // The window came up after the invite was decrypted: name it now.
    unawaited(_labelSystemCallWindow(windowId));
    // V3: a late CallKit window for a call still ringing on the in-app
    // screen takes over — the in-app screen closes (_CallRouteHost).
    _inAppIncomingTimer?.cancel();
    _inAppIncomingTimer = null;
    if (state.status == CallStatus.incoming && state.inAppIncoming) {
      _inAppCallId = null;
      state = state.copyWith(inAppIncoming: false);
      debugPrint('[CallNotifier] in-app incoming handed over to a late CallKit window');
    }
  }

  /// SC-36 narrowed Fix B: a call_end with no bound call. Only the windows
  /// of its call id are closed (marked app-closed first); a resume waiting
  /// for one of them is cancelled; the cached last-shown window is cleared
  /// when it is one of them (else the next call within 60 s would be read as
  /// having a window up); their aliases go. The missed-call row is added when
  /// CallService says so. Nothing else changes.
  void _onUnboundEnd(UnboundCallEnd end) {
    final ckm = _callKitManager;
    for (final id in end.windowIds) {
      final pending = _pendingVoipNonce;
      if (pending != null && pending.toLowerCase() == id.toLowerCase()) {
        _pendingVoipNonce = null;
      }
      final lastShown = ckm?.lastShownIncomingId;
      if (lastShown != null && lastShown.toLowerCase() == id.toLowerCase()) {
        ckm?.clearLastShownIncomingId();
      }
      _aliasMap.remove(id);
      _closeSystemWindow(id);
    }
    if (end.missedCall) {
      _maybeInsertMissedCallMessage(end.senderSnowchatId, end.senderDisplayName,
          queuedAt: end.queuedAt);
    }
  }

  /// After a call ended: close the windows the plugin still holds for its
  /// call id [callId] that [closed] did not name (e.g. a PushKit window whose
  /// alias was never bound).
  Future<void> _closeRemainingWindowsOf(String callId, Set<String> closed) async {
    final ckm = _callKitManager;
    if (ckm == null) return;
    final done = {for (final id in closed) id.toLowerCase()};
    try {
      for (final w in await ckm.systemCallWindows()) {
        if (w.callId == callId.toLowerCase() &&
            !done.contains(w.windowId.toLowerCase())) {
          _closeSystemWindow(w.windowId);
        }
      }
    } catch (e) {
      debugPrint('[CallNotifier] system call windows unreadable (${e.runtimeType})');
    }
  }

  /// SC-36: the user accepted window [windowId], which is not aliased to the
  /// call ringing here. It answers that call only when the plugin says the
  /// window is that call's; another call's window goes to its own invite
  /// path (acceptPendingVoipCall) — it never accepts the bound call.
  Future<void> _acceptOtherWindow(String windowId) async {
    final ringing = state.callId;
    // Created before any await: CallKit's didActivate follows the accept
    // within ~150 ms (an unused awaiter is replaced by the next accept).
    _callService.prepareAudioSessionAwaiter();
    final windowCallId = await _windowCallId(windowId);
    if (!mounted) return;
    if (ringing != null &&
        windowCallId == ringing.toLowerCase() &&
        state.callId == ringing &&
        state.status == CallStatus.incoming) {
      _aliasMap.register(windowId, ringing);
      unawaited(_labelSystemCallWindow(windowId));
      final ringingPeer = state.remoteSnowchatId;
      unawaited(_acceptWhenUnlocked(windowId, () {
        // DR-1: the call this accept was given for — its id and its caller.
        if (!mounted ||
            state.status != CallStatus.incoming ||
            state.callId != ringing ||
            state.remoteSnowchatId != ringingPeer) {
          return;
        }
        unawaited(acceptCall(localAlwaysRelay: state.alwaysRelay));
      }));
      return;
    }
    if (!_canTake || !_voipNoncePattern.hasMatch(windowId)) {
      _closeSystemWindow(windowId);
      return;
    }
    final relay = _ref?.read(settingsProvider).callAlwaysRelay ?? false;
    unawaited(_acceptWhenUnlocked(windowId, () {
      unawaited(acceptPendingVoipCall(nonce: windowId, localAlwaysRelay: relay));
    }));
  }
  // _elapsedTimer / _activeSince removed (2026-04-19) — replaced by callStartedAt.

  /// V1.0.1: per-peer 60s rate limit on missed-call system messages
  /// (in-memory only, no persistence — per call/CLAUDE.md §2.2 policy).
  final Map<String, DateTime> _lastMissedByPeer = <String, DateTime>{};

  /// CallKit's transient ID for the active push-path call (= server-issued
  /// nonce). Differs from `state.callId`, which is the internal hash from the
  /// decrypted call_invite envelope. CallKit raises events with the nonce as
  /// the id, so on local End the event arrives with `event.callId == nonce`,
  /// NOT `state.callId`. Tracking this lets the stale-event guard treat the
  /// Phase 8.2 v2.1 (v204) — Bidirectional nonce alias map.
  /// Replaces the v198 single `_activeCallKitNonce` field. See `_NonceAliasMap`
  /// docstring for the rationale (slow-APNs race A residual coverage).
  /// Outgoing / foreground-socket-path calls do not register entries (their
  /// CallKit id IS the internal callId, no aliasing needed).
  final _NonceAliasMap _aliasMap = _NonceAliasMap();

  void _onSasEvent(CallSasEvent event) {
    state = state.copyWith(sas: event.sas);
    // Owner decision A (2026-12-06): the safety number on the iOS CallKit
    // screen too — a locked iPhone shows only that screen.
    _relabelSystemCallWindows();
  }

  /// CallService.reconnectingEvents (design 2026-12-17 §6.5): a connecting or
  /// active call lost its path, or got it back. The call screen reads the
  /// state; a locked iPhone sees it on the CallKit line.
  void _onReconnecting(bool reconnecting) {
    if (state.reconnecting == reconnecting) return;
    final status = state.status;
    if (reconnecting && status != CallStatus.connecting && status != CallStatus.active) return;
    state = state.copyWith(reconnecting: reconnecting);
    _relabelSystemCallWindows();
  }

  /// iOS: label every CallKit window of this call again — the ones labelled
  /// already, the call id (the outgoing window), the PushKit nonce aliased to
  /// it.
  void _relabelSystemCallWindows() {
    if (!_isIOS) return;
    final callId = state.callId;
    if (callId == null) return;
    final ids = <String>{
      ..._systemWindowLabels.keys,
      callId,
      if (_aliasMap.nonceForCallId(callId) case final nonce?) nonce,
    };
    for (final id in ids) {
      unawaited(_labelSystemCallWindow(id));
    }
  }

  /// Start a new call. Only allowed in `idle` state.
  ///
  /// [remoteDisplayName]: peer nickname — for caller UI display
  Future<void> startCall({
    required String recipientSnowchatId,
    required bool alwaysRelay,
    String? remoteDisplayName,
  }) async {
    if (state.status != CallStatus.idle) {
      throw StateError('Already in a call');
    }
    // Optimistic UI — status transitions immediately; callId is created by CallService
    state = CallState(
      status: CallStatus.outgoing,
      remoteSnowchatId: recipientSnowchatId,
      remoteDisplayName: remoteDisplayName,
      alwaysRelay: alwaysRelay,
    );
    try {
      // The iOS CallKit outbound window shows the callee's name only when the
      // user lets system call screens show names.
      final systemCallName = await _systemUiShowsName()
          ? (deviceCallerName(remoteDisplayName, recipientSnowchatId) ??
              kAnonymousCallName)
          : kAnonymousCallName;
      await _callService.startCall(
        recipientSnowchatId: recipientSnowchatId,
        alwaysRelay: alwaysRelay,
        remoteDisplayName: remoteDisplayName,
        systemCallName: systemCallName,
      );
    } catch (_) {
      // Rollback state on failure — so next attempt isn't stuck on
      // 'Bad state: already in a call'. If CallService later emits idle
      // via event, that path takes precedence (race-safe).
      if (state.status == CallStatus.outgoing) {
        state = const CallState.idle();
      }
      rethrow;
    }
  }

  /// Accept incoming call. `localAlwaysRelay` is the user setting.
  Future<void> acceptCall({required bool localAlwaysRelay}) async {
    // Read CallService.status (synchronous). state.status is stream-delivered
    // so when this is invoked immediately after injectEnvelope, the listener
    // microtask hasn't fired yet and state.status still reads idle even though
    // _callService._status is already incoming. (v195+ race fix.)
    if (_callService.status != CallServiceStatus.incoming) return;
    try {
      await _callService.acceptCall(localAlwaysRelay: localAlwaysRelay);
    } catch (_) {
      // Rollback to idle on accept failure (prevents getting stuck in incoming).
      if (state.status == CallStatus.incoming) {
        state = const CallState.idle();
      }
      rethrow;
    }
  }

  /// DR-3: Accept on the app's own incoming screen (V3). With "Require PIN for
  /// calls" on and the app lock up nothing is answered — the screen is not
  /// drawn over the lock then (app_lock_gate.dart), and a tap that raced the
  /// lock is dropped: the user answers on the same screen after the passcode.
  /// No wait is kept (DR-1: a wait outlives what it was for).
  Future<void> acceptInAppCall({required bool localAlwaysRelay}) async {
    final gate = _acceptGate;
    if (gate != null) {
      bool wait;
      try {
        wait = await gate.mustWaitForUnlock();
      } catch (e) {
        debugPrint('[CallNotifier] accept gate unreadable (${e.runtimeType}) — waits for the passcode');
        wait = true;
      }
      if (!mounted) return;
      if (wait) {
        debugPrint('[CallNotifier] in-app accept dropped: the passcode comes first');
        return;
      }
    }
    await acceptCall(localAlwaysRelay: localAlwaysRelay);
  }

  Future<void> declineCall({String reason = 'declined'}) async {
    if (state.status != CallStatus.incoming) return;
    await _callService.declineCall(reason: reason);
  }

  Future<void> endCall() async {
    debugPrint('[CallNotifier] endCall ENTER status=${state.status}');
    if (state.status == CallStatus.idle) {
      debugPrint('[CallNotifier] endCall — already idle, ignored');
      return;
    }
    final sw = Stopwatch()..start();
    await _callService.endCall();
    debugPrint('[CallNotifier] endCall EXIT ${sw.elapsedMilliseconds}ms');
  }

  void toggleMute() {
    debugPrint('[CallNotifier] toggleMute ENTER currentMuted=${state.isMuted}');
    _callService.toggleMute();
    state = state.copyWith(isMuted: _callService.isMuted);
    debugPrint('[CallNotifier] toggleMute EXIT newMuted=${state.isMuted}');
  }

  Future<void> toggleSpeaker() async {
    debugPrint('[CallNotifier] toggleSpeaker ENTER currentSpeaker=${state.isSpeakerOn}');
    await _callService.toggleSpeaker();
    state = state.copyWith(isSpeakerOn: _callService.isSpeakerOn);
    debugPrint('[CallNotifier] toggleSpeaker EXIT newSpeaker=${state.isSpeakerOn}');
  }

  // ---------------------------------------------------------------------------
  // Service event → state reflection
  // ---------------------------------------------------------------------------

  void _onServiceEvent(CallServiceEvent event) {
    // V3: the grace timer belongs to a ringing call only.
    if (event.status != CallServiceStatus.incoming) {
      _inAppIncomingTimer?.cancel();
      _inAppIncomingTimer = null;
    }
    debugPrint('[CallNotifier] service ${event.status} (was ${state.status})');
    switch (event.status) {
      case CallServiceStatus.idle:
        // Defense in depth: CallService currently never _emit(idle) — the
        // terminal emit is `ended`, after which `_status` is reassigned to
        // idle internally. If that ever changes, wipe the alias map here too.
        _aliasMap.clear();
        state = const CallState.idle();
        break;

      case CallServiceStatus.outgoing:
        state = state.copyWith(
          status: CallStatus.outgoing,
          callId: event.callId,
          remoteSnowchatId: event.remoteSnowchatId,
        );
        break;

      case CallServiceStatus.incoming:
        state = CallState(
          status: CallStatus.incoming,
          callId: event.callId,
          remoteSnowchatId: event.remoteSnowchatId,
          // The name this device knows for the caller (CallService.peerName),
          // passed via event.remoteDisplayName; null → the UI's short snowId.
          remoteDisplayName: event.remoteDisplayName,
        );
        // V3: wait briefly for a CallKit window; without one the in-app
        // screen is the incoming UI (iOS, foreground).
        _incomingStartedAt = DateTime.now();
        _inAppCallId = null;
        _strayCallKitIds.clear();
        _systemWindowLabels.clear();
        final ringingId = event.callId;
        if (ringingId != null) _armInAppIncoming(ringingId);
        // Phase 8.2 v2.3, SC-36 — alias the windows the native PushKit path
        // already raised for THIS call. PushKit shows CallKit with id=nonce;
        // the envelope-decrypted callId is different. Without the mapping the
        // stale-event guard rejects the user's first ACCEPT tap. The windows
        // are read from the plugin with their call ids (never "the last
        // window shown", which may be another account's call).
        if (event.callId != null) unawaited(_bindSystemWindowsOf(event.callId!));
        // Show the system incoming UI on Android via CallKitManager
        // (which wraps ConnectionService Self-Managed). On iOS the native
        // PushKit path (SwiftFlutterCallkitIncomingPlugin) already raised
        // the CallKit window before this Dart event landed, so we skip
        // the Dart-side showIncoming entirely on iOS — calling it would
        // either duplicate the window or trip iOS 14.5+ "PushKit payload
        // not fulfilled" throttling (field-observed 2026-04-29 revert
        // attempt).
        //
        // Phase I (§25): if FCM pending resume is in progress, the
        // "SnowChat Call" CallKit (nonce id) is already alive in the
        // user-Accepted state. If the socket path raises a new CallKit
        // simultaneously we get duplicate UI and OS re-launch, causing
        // the "back to lockscreen" symptom (Image 8/9). Skip socket-path
        // CallKit while resume is in progress.
        //
        // 2026-11-23: raised anonymous like every other path, then named
        // (setting on) — the plugin stores the raise parameters on disk, the
        // name it only keeps in memory. With the same id as an FCM window
        // (Z-fix), the raise is skipped by the plugin and the name reaches
        // that window.
        final cm = _callKitManager;
        final cid = event.callId;
        if (cid != null &&
            !_voipResumeNonces.contains(cid.toLowerCase()) &&
            cm != null &&
            event.remoteSnowchatId != null &&
            _isAndroid) {
          unawaited(cm.showIncoming(callId: cid));
          unawaited(_labelSystemCallWindow(cid));
        }
        break;

      case CallServiceStatus.connecting:
        state = state.copyWith(
          status: CallStatus.connecting,
          callId: event.callId,
          remoteSnowchatId: event.remoteSnowchatId,
        );
        break;

      case CallServiceStatus.active:
        state = state.copyWith(
          status: CallStatus.active,
          // The first time the call came up: ICE reports connected, then
          // completed (and connected again after a recovery) — each is an
          // `active`, and each restarted the call's clock at 00:00.
          callStartedAt: state.callStartedAt ?? DateTime.now(),
        );
        break;

      case CallServiceStatus.ended:
        // V1.0.1: missed-call system message (callee side only, timeout limited).
        // Capture prev before state is .copyWith'd to .ended.
        final prevStatus = state.status;
        final prevPeer = state.remoteSnowchatId;
        final prevPeerName = state.remoteDisplayName;
        // Phase E-1 / Z-5 (2026-05-05) / SC-36: close every system window of
        // THIS call — the ids bound to it (alias map: PushKit nonce, FCM /
        // socket call id), the call id itself, and whatever window the plugin
        // still holds for the call id. Never "the last window shown" (it may
        // be another account's ringing call); the fork's iOS endCall now ends
        // only the id it is given, so the nonce must be named. Each close is
        // marked app-closed: its end / decline event is not a user's decline.
        final endingIds = <String>{..._aliasMap.allKnownIds()};
        if (state.callId != null && state.callId!.isNotEmpty) {
          endingIds.add(state.callId!);
        }
        if (event.callId != null && event.callId!.isNotEmpty) {
          endingIds.add(event.callId!);
        }
        // Wipe the alias map before the dismiss so a late CallKit event after
        // this point sees the stale guard correctly.
        _aliasMap.clear();
        _systemWindowLabels.clear();
        // I-1: the takes of this call's windows are done with.
        for (final id in endingIds) {
          _forgetTake(id.toLowerCase());
        }
        _takeBoundCallId = null;
        // v214 (2026-05-03): the cached last-shown window goes too — else the
        // next call within its 60 s TTL reads a CallKit window as up (V3).
        _callKitManager?.clearLastShownIncomingId();
        for (final id in endingIds) {
          _closeSystemWindow(id);
        }
        final endedCallId = event.callId ?? state.callId;
        if (endedCallId != null) {
          unawaited(_closeRemainingWindowsOf(endedCallId, endingIds));
        }
        // V1.0.1: trigger missed-call system message.
        // Condition: callee was in incoming state and call ended for any
        // reason other than self-decline (declined) = a missed call.
        //  - timeout: ConnectionService 60s ringer auto-terminate
        //  - ended:   caller hung up within 60s (most common in practice)
        //  - busy/failed/offline: system reasons preventing pickup
        //  - declined: user pressed decline → already aware, no message
        // (A call_end with no bound call — the narrowed Fix B — adds its row
        // through _onUnboundEnd.)
        if (prevStatus == CallStatus.incoming &&
            event.endedReason != 'declined' &&
            prevPeer != null) {
          _maybeInsertMissedCallMessage(prevPeer, prevPeerName);
        }
        // Phase I follow-up (2026-04-21) — caller-side busy/offline system message.
        // UX observation: users hold the phone to their ear during outgoing
        // calls and can't see the screen. Record busy/offline results in
        // the chat so they can be checked later.
        // (other reasons — ended/declined/timeout/failed — are excluded
        // to avoid chat clutter. busy/offline carry the highest info value.)
        if ((prevStatus == CallStatus.outgoing ||
                prevStatus == CallStatus.connecting) &&
            (event.endedReason == 'busy' ||
                event.endedReason == 'offline') &&
            prevPeer != null) {
          _maybeInsertOutgoingCallResultMessage(
            prevPeer,
            prevPeerName,
            event.endedReason!,
          );
        }
        // Briefly publish ended state (2-3s for UI toast)
        state = state.copyWith(
          status: CallStatus.ended,
          endedReason: event.endedReason,
        );
        debugPrint('[CallNotifier] ended state set');
        // Return to idle — terminated-call metadata must not be persisted (§23.4.5)
        Future.delayed(const Duration(seconds: 3), () {
          if (!mounted) return;
          if (state.status == CallStatus.ended) {
            state = const CallState.idle();
          }
        });
        break;
    }
  }

  /// A VoIP nonce / call id: a UUID (36 chars with hyphens), the only form the
  /// server makes and accepts (routes/calls.ts) since 2026-11-30 — the 43-char
  /// base64url form of the generator before 2026-04-29 is gone. CallKit's id IS
  /// the nonce on an iOS PushKit cold launch, so `_recoverAcceptedCallFromCallKit`
  /// must match it (Phase 8.2 §27 rounds 12/13).
  static final _voipNoncePattern = RegExp(
    r'^[a-f0-9]{8}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{12}$',
  );

  /// Phase E-1: handle user actions from system UI (lockscreen / notification panel).
  /// Routes accept/decline/timeout/callback raised by CallKit into the
  /// main state machine. By policy, localAlwaysRelay must be read from
  /// settings at the call site, so the default here is false — system
  /// UI accept is an emergency fast-path, which is acceptable. If the
  /// user has always-relay turned on in settings, the main acceptCall
  /// preserves it via OR.
  void _onCallKitEvent(CallKitEvent event) {
    // V3: events of a stray CallKit window (see _onWindowShown) — closing
    // it fires its own end event — never touch the current call.
    if (_strayCallKitIds.contains(event.callId)) {
      debugPrint('[CallNotifier] stray CallKit event ignored');
      return;
    }
    // SC-36 / SC-43: the app closed this window (narrowed Fix B, a caller's
    // cancel, a ring timeout, the end of its call). The plugin reports that
    // close like a user's end / decline — it is neither: no call_end
    // (declined) goes out, no accept resumes.
    if (_isAppClosed(event.callId)) {
      debugPrint('[CallNotifier] event of an app-closed window ignored');
      return;
    }
    // DR-8: whether the user answered this window here (an accept event came
    // for it — its accept may still wait for the passcode). An ENDED window
    // the user answered is the user's end; one that only rang was ended by
    // something else (the background isolate's cancel push) — never a decline.
    final windowKey = event.callId.toLowerCase();
    if (event.action == CallKitAction.accept) _acceptedWindows.add(windowKey);
    final answeredHere = _acceptedWindows.contains(windowKey);
    // DR-1: a window declined or ended (by the user or the system ringer)
    // takes its waiting accept with it.
    if (event.action == CallKitAction.decline ||
        event.action == CallKitAction.timeout ||
        event.action == CallKitAction.ended) {
      _cancelDeferredAcceptOf(event.callId);
      _acceptedWindows.remove(windowKey);
    }
    debugPrint('[CallNotifier] CallKit ${event.action} (state ${state.status})');

    // Phase I (§25): FCM pending path — state is idle and callId matches
    // the nonce pattern.
    // Background isolate → CallKit shown → user Accept → MainActivity
    // wake → Flutter main isolate resume → `FlutterCallkitIncoming.onEvent`
    // emit → CallKitManager → this handler. App state is idle here (just
    // restarted).
    if (state.status == CallStatus.idle &&
        _voipNoncePattern.hasMatch(event.callId)) {
      final ref = _ref;
      // Check whether SealedSender/CallSignaling is initialized — in PIN
      // locked state callSignalingProvider is null so decrypt fails.
      final signaling = _readySignaling();

      switch (event.action) {
        case CallKitAction.accept:
          if (!_canTake || signaling == null) {
            // _IdleCallNotifier or SealedSender not initialized (PIN locked).
            // Stash nonce in static + keep CallKit UI (no dismiss).
            // User unlocks PIN → SealedSender init → callProvider rebuild →
            // real CallNotifier ctor resumes the pending nonce (see ctor).
            CallNotifier.rememberPendingNonce(event.callId);
            return;
          }
          final relay = ref?.read(settingsProvider).callAlwaysRelay ?? false;
          final windowId = event.callId;
          // SC-37: with "Require PIN for calls" on and the app locked, the
          // accept goes on once the lock opens.
          unawaited(_acceptWhenUnlocked(windowId, () {
            unawaited(acceptPendingVoipCall(
              nonce: windowId,
              localAlwaysRelay: relay,
            ));
          }));
          return;
        case CallKitAction.decline:
        case CallKitAction.timeout:
          // 2026-05-04: the user's decline is answered — the envelope is
          // fetched and decrypted to learn the caller, who gets call_end
          // (declined) at once instead of ringing until its timeout. A ring
          // timeout (no user action) is answered only to a vouched caller
          // (SC-43). A window the app closed never gets here (above).
          if (!_canTake || signaling == null) {
            // _IdleCallNotifier or SealedSender not ready — close only.
            _closeSystemWindow(event.callId);
            CallNotifier._pendingVoipNonce = null;
            return;
          }
          unawaited(declinePendingVoipCall(
            nonce: event.callId,
            reason: event.action == CallKitAction.timeout
                ? 'timeout'
                : 'declined',
          ));
          return;
        case CallKitAction.ended:
          // DR-8: the window is gone without the user's decline. An accept
          // stashed for it does not resume; only a window the user answered
          // and then ended tells its caller (as a decline did before).
          if (CallNotifier._pendingVoipNonce == event.callId) {
            CallNotifier._pendingVoipNonce = null;
          }
          if (answeredHere && _canTake && signaling != null) {
            unawaited(declinePendingVoipCall(nonce: event.callId, reason: 'declined'));
          }
          return;
        case CallKitAction.callback:
          return; // app foreground only, no extra action
      }
    }

    // The push path issues a CallKit UI keyed by the server nonce, but
    // CallService's internal callId is the one from the decrypted envelope.
    // The alias map (bound only for windows whose call id is this call's —
    // _bindSystemWindowsOf, _onWindowShown) lets the nonce reach the action
    // switch. SC-36: an accept on a window that is not aliased is checked
    // against the plugin's window list — it answers the ringing call only
    // when the window is that call's; another call's window takes its own
    // invite path and never accepts the bound call.
    if (!_aliasMap.isAliasMatch(event.callId, state.callId)) {
      if (event.action == CallKitAction.accept &&
          state.status == CallStatus.incoming &&
          state.callId != null) {
        unawaited(_acceptOtherWindow(event.callId));
        return;
      }
      // The user declined another call's window while this call is up: that
      // window's own caller is told (its pending invite path), not this call.
      if (event.action == CallKitAction.decline &&
          _voipNoncePattern.hasMatch(event.callId)) {
        unawaited(declinePendingVoipCall(nonce: event.callId, reason: 'declined'));
        return;
      }
      debugPrint('[CallNotifier] stale CallKit event ignored');
      return;
    }
    switch (event.action) {
      case CallKitAction.accept:
        if (state.status == CallStatus.incoming) {
          // Phase 8.2 v2.1 — Create the audio-session-activated Completer
          // BEFORE calling acceptCall, so CallService's await catches the
          // CallKit didActivate event that fires within ~150ms of fulfill().
          // If we waited until acceptCall enters, the event could arrive in
          // between and be lost (broadcast EventChannel has no buffering).
          _callService.prepareAudioSessionAwaiter();
          // SC-37 (I-1 §3.4): this call's invite was read before the answer
          // (ring-time prefetch, or the socket) — the accept still waits for
          // the passcode when the setting asks for it.
          final ringing = state.callId;
          final ringingPeer = state.remoteSnowchatId;
          unawaited(_acceptWhenUnlocked(event.callId, () {
            // DR-1: the call this accept was given for — its id and its caller.
            if (!mounted ||
                state.status != CallStatus.incoming ||
                state.callId != ringing ||
                state.remoteSnowchatId != ringingPeer) {
              return;
            }
            unawaited(acceptCall(localAlwaysRelay: state.alwaysRelay));
          }));
        }
        break;
      case CallKitAction.decline:
        if (state.status == CallStatus.incoming) {
          unawaited(declineCall());
        } else if (state.status != CallStatus.idle) {
          unawaited(endCall());
        }
        break;
      case CallKitAction.ended:
        if (state.status == CallStatus.incoming) {
          // DR-8: a ringing window ended by something else (the background
          // isolate's cancel push) is not a decline — the caller's own end
          // comes over the socket and adds the missed-call row. A window the
          // user answered (its accept may wait for the passcode) and then
          // ended is the user's end.
          if (answeredHere) unawaited(declineCall());
        } else if (state.status != CallStatus.idle) {
          unawaited(endCall());
        }
        break;
      case CallKitAction.timeout:
        if (state.status == CallStatus.incoming) {
          // V1.0.1: declineCall with reason='timeout' → CallNotifier's
          // ended case triggers missed-call system message insert
          // (callee side, 5min TTL).
          unawaited(declineCall(reason: 'timeout'));
        }
        break;
      case CallKitAction.callback:
        // User came back to app via system notification tap — UI auto-
        // navigates to /call route, no extra action needed.
        break;
    }
  }

  /// Phase I (Phase 8.2 §25): accept the pending path of a system call
  /// window [nonce] whose invite this isolate has not read — an Android
  /// window the FCM background isolate raised (id = the call id), or an iOS
  /// PushKit window (id = the server nonce; its call id is the push's, held
  /// natively).
  ///
  /// Order:
  ///  1. `/api/v2/calls/pending/:nonce` GET — one-shot fetch of the sealed
  ///     envelopes (a second fetch returns 410).
  ///  2. `CallSignaling.injectEnvelope(envelope)` — the same unseal + DR
  ///     decrypt + dispatch as the socket path; the invite binds the call
  ///     (CallService.remoteEventsSettled waits for the dispatch).
  ///     Steps 1-2 are the window's one take ([_take], I-1): when the
  ///     ring-time prefetch already did them, the accept reuses its result.
  ///  3. Accept — only when the call bound now is the window's own call
  ///     (SC-36: its call id, from the plugin's window list). Anything else
  ///     closes the window.
  ///
  /// SC-48: there is no native fetch any more (CallAcceptCoordinator only
  /// fulfils the CallKit action), so a 410 means the envelopes expired or
  /// were already taken. Accepts in progress are kept per nonce: a second
  /// accept of the same window while one runs returns at once; on a 410 a
  /// call that already runs here wins; otherwise the window is closed — an
  /// accepted window must not stay up with no call behind it.
  Future<void> acceptPendingVoipCall({
    required String nonce,
    required bool localAlwaysRelay,
  }) async {
    if (!_canTake) {
      // _IdleCallNotifier — unreachable on the normal path (provider not ready).
      _closeSystemWindow(nonce);
      return;
    }
    if (_isAppClosed(nonce)) return;
    final key = nonce.toLowerCase();
    if (!_voipResumeNonces.add(key)) {
      debugPrint('[CallNotifier] accept of this window already in progress');
      return;
    }
    try {
      // The window's call id — read before the fetch, while the window is
      // certainly still listed.
      final windowCallId = await _windowCallId(nonce);
      // Steps 1-2: the window's one take (I-1) — the fetch of the pending
      // list (one-shot on the server) and the read of its envelopes in order
      // (call_invite → incoming, then the rtc_offer to the bound caller's
      // offer slot). A ring-time prefetch may have done it already, or be
      // doing it now: this awaits the same one.
      final take = await _take(nonce);
      switch (take.outcome) {
        case _TakeOutcome.failed:
          debugPrint('[CallNotifier] accepted window: fetch failed — closed');
          _closeSystemWindow(nonce);
          if (_callService.status == CallServiceStatus.idle &&
              state.status != CallStatus.idle) {
            state = const CallState.idle();
          }
          return;
        case _TakeOutcome.gone:
          // Expired (past the 60 s pending TTL — a slow cold start, a late
          // passcode), taken, empty or unreadable. A call running here owns
          // the window; otherwise nothing will ever answer it — close it
          // (iOS: the CallKit call, Android: the ACTIVE Telecom connection
          // and its ongoing notification would stay until the user ended them).
          if (_callService.status != CallServiceStatus.idle) return;
          debugPrint('[CallNotifier] accepted window: invite gone — closed');
          _closeSystemWindow(nonce);
          if (state.status != CallStatus.idle) state = const CallState.idle();
          return;
        case _TakeOutcome.bound:
          break;
      }

      // Step 3: the call bound now must be this window's call.
      final bound = _callService.callId;
      if (_callService.status != CallServiceStatus.incoming ||
          bound == null ||
          windowCallId == null ||
          bound.toLowerCase() != windowCallId) {
        debugPrint('[CallNotifier] accepted window: its call is not the one '
            'ringing here — closed');
        _closeSystemWindow(nonce);
        if (_callService.status == CallServiceStatus.idle &&
            state.status != CallStatus.idle) {
          state = const CallState.idle();
        }
        return;
      }
      if (bound.toLowerCase() != key) _aliasMap.register(nonce, bound);
      // The push-raised window (id = nonce) is anonymous; name it now that
      // the invite is decrypted.
      unawaited(_labelSystemCallWindow(nonce));
      await acceptCall(localAlwaysRelay: localAlwaysRelay);
    } catch (e) {
      // Call metadata is never logged (§23.4.3) — the error type only.
      debugPrint('[CallNotifier] accepted window: failed (${e.runtimeType}) — closed');
      _closeSystemWindow(nonce);
      if (_callService.status == CallServiceStatus.idle &&
          state.status != CallStatus.idle) {
        state = const CallState.idle();
      }
    } finally {
      _voipResumeNonces.remove(key);
    }
  }

  /// I-1: whether this notifier can fetch pending invites (the real one, or a
  /// test's own fetch) — the idle placeholder cannot.
  bool get _canTake => _takePendingEnvelopes != null || _ref != null;

  /// I-1: the signaling a pending invite is read with — null while this
  /// isolate's sealed sender is not ready (app passcode not entered, BFU).
  CallSignaling? _readySignaling() {
    final given = _pendingSignaling;
    if (given != null) return given();
    return _ref?.read(callSignalingProvider);
  }

  /// I-1: GET /calls/pending/:id — the envelopes in send order, or null when
  /// the server answered 410 (expired or already taken). Other failures throw.
  Future<List<String>?> _fetchPendingEnvelopes(String windowId) async {
    final given = _takePendingEnvelopes;
    if (given != null) return given(windowId);
    final ref = _ref;
    if (ref == null) throw StateError('no pending invite source');
    try {
      final ApiClient apiClient = ref.read(apiClientProvider);
      final response = await apiClient.dio.get<Map<String, dynamic>>(
        '/calls/pending/$windowId',
      );
      final raw = response.data?['envelopes'];
      return raw is List
          ? raw.whereType<String>().where((e) => e.isNotEmpty).toList()
          : <String>[];
    } on DioException catch (e) {
      if (e.response?.statusCode == 410) return null;
      rethrow;
    }
  }

  /// I-1: the one take of [windowId]'s pending invite — started now, or the
  /// one already running or done (see [_windowTakes]).
  Future<_Take> _take(String windowId) {
    final key = windowId.toLowerCase();
    final known = _windowTakes[key];
    if (known != null) return known;
    final run = _runTake(key);
    _windowTakes[key] = run;
    _windowTakeExpiry.remove(key)?.cancel();
    _windowTakeExpiry[key] = Timer(_windowTakeTtl, () => _forgetTake(key));
    unawaited(run.then((take) {
      // A fetch that failed before an answer may never have reached the
      // server: the next trigger (or the accept) asks again.
      if (take.outcome == _TakeOutcome.failed &&
          identical(_windowTakes[key], run)) {
        _forgetTake(key);
      }
    }));
    return run;
  }

  void _forgetTake(String key) {
    _windowTakes.remove(key);
    _windowTakeExpiry.remove(key)?.cancel();
  }

  /// I-1: fetch [key]'s pending list and read it in order, the same way as
  /// the socket path (unseal + DR decrypt + dispatch). Never throws.
  Future<_Take> _runTake(String key) async {
    final signaling = _readySignaling();
    if (signaling == null) return const _Take(_TakeOutcome.failed);
    final List<String>? envelopes;
    try {
      envelopes = await _fetchPendingEnvelopes(key);
    } on DioException catch (e) {
      debugPrint('[CallNotifier] pending invite fetch failed (${e.response?.statusCode})');
      return const _Take(_TakeOutcome.failed);
    } catch (e) {
      debugPrint('[CallNotifier] pending invite fetch failed (${e.runtimeType})');
      return const _Take(_TakeOutcome.failed);
    }
    if (envelopes == null || envelopes.isEmpty) {
      return const _Take(_TakeOutcome.gone);
    }
    try {
      for (final envelope in envelopes) {
        await signaling.injectEnvelope(envelope);
      }
      await _callService.remoteEventsSettled();
    } catch (e) {
      // Taken on the server, so there is nothing to fetch again.
      debugPrint('[CallNotifier] pending invite unreadable (${e.runtimeType})');
      return const _Take(_TakeOutcome.gone);
    }
    final bound = _callService.status == CallServiceStatus.incoming
        ? _callService.callId
        : null;
    if (bound == null) return const _Take(_TakeOutcome.gone);
    _takeBoundCallId = bound;
    return _Take(_TakeOutcome.bound, bound);
  }

  /// I-1 (design 2026-12-13-i1-ringing-caller-name §3.1): a system call
  /// window that rings unread gets its invite fetched and read now, before
  /// the user answers — the call goes `incoming` and the existing naming
  /// (_bindSystemWindowsOf → _labelSystemCallWindow) names the window while
  /// it rings; the accept then answers the call already read. Only when:
  /// the window is listed, ringing (not accepted) and not one the app closed;
  /// nothing else rings or runs here (a second invite read now would be
  /// answered busy); this isolate's sealed sender is ready; the socket is
  /// connected (the call's later signals come over it once the server's list
  /// is taken). One prefetch at a time.
  Future<void> _maybePrefetch(String windowId) async {
    final ckm = _callKitManager;
    if (ckm == null || !_canTake) return;
    final key = windowId.toLowerCase();
    if (!_voipNoncePattern.hasMatch(key)) return;
    if (_prefetching ||
        _windowTakes.containsKey(key) ||
        _voipResumeNonces.contains(key) ||
        !_prefetchAllowedNow(windowId)) {
      return;
    }
    _prefetching = true;
    try {
      List<SystemCallWindow> windows;
      try {
        windows = await ckm.systemCallWindows();
      } catch (e) {
        debugPrint('[CallNotifier] system call windows unreadable (${e.runtimeType})');
        return;
      }
      SystemCallWindow? window;
      for (final w in windows) {
        if (w.windowId.toLowerCase() == key) window = w;
      }
      if (window == null || window.accepted) return;
      if (_windowTakes.containsKey(key) ||
          _voipResumeNonces.contains(key) ||
          !_prefetchAllowedNow(windowId)) {
        return;
      }
      debugPrint('[CallNotifier] ringing window: invite read before the answer');
      await _take(windowId);
    } finally {
      _prefetching = false;
    }
  }

  bool _prefetchAllowedNow(String windowId) =>
      mounted &&
      !_isAppClosed(windowId) &&
      !_strayCallKitIds.contains(windowId) &&
      _callService.status == CallServiceStatus.idle &&
      state.status == CallStatus.idle &&
      (_socketConnected?.call() ?? false) &&
      _readySignaling() != null;

  /// I-1: look for a window that rings unread and prefetch it (socket up,
  /// notifier built, app resumed). Not beside an accepted window — that one
  /// is the accept path's (cold recovery). The first that qualifies only.
  Future<void> _prefetchRingingWindows() async {
    final ckm = _callKitManager;
    if (ckm == null || !_canTake || state.status != CallStatus.idle) return;
    List<SystemCallWindow> windows;
    try {
      windows = await ckm.systemCallWindows();
    } catch (e) {
      debugPrint('[CallNotifier] system call windows unreadable (${e.runtimeType})');
      return;
    }
    if (windows.any((w) => w.accepted)) return;
    for (final w in windows) {
      if (!mounted || state.status != CallStatus.idle) return;
      await _maybePrefetch(w.windowId);
    }
  }

  /// 2026-05-04 — the user declined a system call window whose invite this
  /// isolate has not read (or its ring timed out): the pending envelopes
  /// are fetched and decrypted, and the invite's caller gets call_end
  /// [reason]. SC-43: only the invite's own caller, with its own call id — a
  /// window whose invite cannot be opened is only closed (the any-sender
  /// fallback is gone: it had neither caller nor call id and answered the
  /// sender of any envelope with the nonce); a ring timeout (no user
  /// action) is answered only to a caller this user vouched for. A window
  /// the app closed never comes here (_onCallKitEvent drops its events).
  Future<void> declinePendingVoipCall({
    required String nonce,
    required String reason,
  }) async {
    if (!_canTake) {
      _closeSystemWindow(nonce);
      return;
    }
    // I-1: marked closed before anything else, so a ring-time prefetch does
    // not start on this window now (it checks before its take, which starts
    // in the same turn); the window is closed at the end in every case.
    _markAppClosed(nonce);
    // I-1: the window's invite was (or is being) read by its take — the
    // ring-time prefetch or an accept. When that bound this window's call, it
    // is declined as the call it is (CallService.declineCall: the timeout
    // answers a vouched caller only, D-3); a take that came to nothing only
    // closes the window. A take that failed before an answer was forgotten:
    // the fetch below asks again.
    final taking = _windowTakes[nonce.toLowerCase()];
    if (taking != null) {
      final windowCallId = await _windowCallId(nonce);
      final take = await taking;
      if (!mounted) return;
      final bound = _callService.callId;
      if (take.outcome == _TakeOutcome.bound &&
          _callService.status == CallServiceStatus.incoming &&
          bound != null &&
          windowCallId == bound.toLowerCase()) {
        if (bound.toLowerCase() != nonce.toLowerCase()) {
          _aliasMap.register(nonce, bound);
        }
        await _callService.declineCall(reason: reason);
        return;
      }
      if (take.outcome != _TakeOutcome.failed) {
        _closeSystemWindow(nonce);
        return;
      }
    }
    try {
      final envelopes = await _fetchPendingEnvelopes(nonce.toLowerCase());
      final signaling = _readySignaling();
      if (envelopes == null || envelopes.isEmpty || signaling == null) {
        _closeSystemWindow(nonce);
        return;
      }
      // parseEnvelope decrypts without dispatching — injectEnvelope would
      // run handleIncomingInvite and raise the system UI again (+233).
      CallSignalingEvent? invite;
      for (final envelope in envelopes) {
        final parsed = await signaling.parseEnvelope(envelope);
        if (parsed != null && parsed.type == 'call_invite') {
          invite = parsed;
          break;
        }
      }
      final callId = invite?.data['callId'];
      if (invite == null || callId is! String || callId.isEmpty) {
        debugPrint('[CallNotifier] declined window: no readable invite — closed only');
        _closeSystemWindow(nonce);
        return;
      }
      final caller = invite.senderSnowchatId;
      final answer = reason != 'timeout' ||
          await signaling.sessionManager.signal.isVouched(caller);
      if (answer) {
        // Not awaited (2026-12-15): with no connection the call_end waits for
        // one, and the window closes now.
        unawaited(signaling
            .sendSealedSignaling(
              recipientSnowchatId: caller,
              eventType: 'call_end',
              innerPayload: {'callId': callId, 'reason': reason},
            )
            .then<void>((_) {}, onError: (Object e) {
          debugPrint('[CallNotifier] declined window: call_end failed (${e.runtimeType})');
        }));
      }
      _closeSystemWindow(nonce);
    } catch (e) {
      // 410 (expired / taken) or anything else: the window goes.
      debugPrint('[CallNotifier] declined window: ${e.runtimeType} — closed');
      _closeSystemWindow(nonce);
    }
  }

  /// V1.0.1: callee-side missed-call system message insert.
  ///
  /// call/CLAUDE.md §2.2 limited-notification policy:
  ///  - 5min forced TTL (ignores conversation disappearing setting)
  ///  - 60s per-peer rate limit (in-memory map, no persistence)
  ///  - skip if no existing 1:1 conversation (V1.x may add auto-create)
  ///  - reuses the existing system_message_bubble infrastructure
  ///
  /// [queuedAt]: the server's time of a call_end that waited in the 1:1
  /// queue — the time shown (missedCallTime). The 5 min lifetime still
  /// starts now.
  void _maybeInsertMissedCallMessage(String peerSnowId, String? peerName,
      {DateTime? queuedAt}) {
    final ref = _ref;
    if (ref == null) return; // _IdleCallNotifier — no dao access
    final now = DateTime.now();
    final last = _lastMissedByPeer[peerSnowId];
    if (last != null &&
        now.difference(last) < const Duration(seconds: 60)) {
      debugPrint('[CallNotifier] missed call dedupe — peer=${logRef(peerSnowId)} within 60s');
      return;
    }
    _lastMissedByPeer[peerSnowId] = now;

    unawaited(() async {
      try {
        final convDao = ref.read(conversationDaoProvider);
        final conv = await convDao.findDirectByParticipant(peerSnowId);
        if (conv == null) {
          debugPrint('[CallNotifier] no 1:1 conversation with ${logRef(peerSnowId)} — skip missed call message (V1.0.1)');
          return;
        }
        final caller = (peerName != null && peerName.isNotEmpty)
            ? peerName
            : (peerSnowId.length > 12
                ? peerSnowId.substring(0, 12)
                : peerSnowId);
        final at = missedCallTime(queuedAt: queuedAt, now: now);
        final text = 'Missed voice call from $caller · ${missedCallLabel(at, now)}';

        await ref.read(messageDaoProvider).insertLocalSystemMessage(
              conversationId: conv.id,
              text: text,
              eventType: 'missed_voice_call',
              metadata: {
                'callerSnowchatId': peerSnowId,
                // Store insert time for UI countdown (Auto-deletes in mm:ss).
                // 5min from now = insertedAtMs + 300_000.
                'insertedAtMs': now.millisecondsSinceEpoch,
              },
              expiresInSeconds: 300, // 5min forced TTL
            );
        debugPrint('[CallNotifier] inserted missed call system message '
            'conv=${logRef(conv.id)}');
      } catch (e) {
        debugPrint('[CallNotifier] missed call insert failed: $e');
      }
    }());
  }

  /// Phase I follow-up (2026-04-21): caller-side busy/offline result system message.
  ///
  /// Users often hold the phone to their ear during outgoing calls and
  /// can't see the screen — augment with audio feedback (busy tone) +
  /// chat record. Mirror structure of `_maybeInsertMissedCallMessage` —
  /// reuses the existing missed-call infra / dedup map / bubble widget.
  ///
  /// Policy:
  ///  - 5min forced TTL (same)
  ///  - 60s per-peer dedup (same map, distinguished by `"outgoing_"` prefix key)
  ///  - skip if no 1:1 conversation
  ///  - reason is only 'busy' or 'offline' — caller pre-filters
  void _maybeInsertOutgoingCallResultMessage(
    String peerSnowId,
    String? peerName,
    String reason,
  ) {
    final ref = _ref;
    if (ref == null) return;
    final now = DateTime.now();
    final dedupKey = 'outgoing_$peerSnowId';
    final last = _lastMissedByPeer[dedupKey];
    if (last != null &&
        now.difference(last) < const Duration(seconds: 60)) {
      debugPrint(
          '[CallNotifier] outgoing call result dedupe — peer=${logRef(peerSnowId)} within 60s');
      return;
    }
    _lastMissedByPeer[dedupKey] = now;

    unawaited(() async {
      try {
        final convDao = ref.read(conversationDaoProvider);
        final conv = await convDao.findDirectByParticipant(peerSnowId);
        if (conv == null) return;
        final peer = (peerName != null && peerName.isNotEmpty)
            ? peerName
            : (peerSnowId.length > 12
                ? peerSnowId.substring(0, 12)
                : peerSnowId);
        final time =
            '${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}';

        final text = switch (reason) {
          'busy' =>
            'Voice call to $peer — they were on another call · $time',
          'offline' => 'Voice call to $peer — they are offline · $time',
          _ => 'Voice call to $peer · $time',
        };

        await ref.read(messageDaoProvider).insertLocalSystemMessage(
              conversationId: conv.id,
              text: text,
              eventType: 'outgoing_voice_call_$reason',
              metadata: {
                'peerSnowchatId': peerSnowId,
                'reason': reason,
                // Reuse system_message_bubble's countdown ("Auto-deletes
                // in mm:ss") — same metadata key as existing _MissedCallBubble.
                'insertedAtMs': now.millisecondsSinceEpoch,
              },
              expiresInSeconds: 300,
            );
        debugPrint('[CallNotifier] inserted outgoing call $reason message '
            'conv=${logRef(conv.id)}');
      } catch (e) {
        debugPrint('[CallNotifier] outgoing call result insert failed: $e');
      }
    }());
  }

  @override
  void dispose() {
    _serviceSub.cancel();
    _sasSub.cancel();
    _reconnectingSub.cancel();
    _callKitSub?.cancel();
    _audioActivatedSub?.cancel();
    _incomingShownSub?.cancel();
    _unboundEndSub.cancel();
    for (final t in _appClosedExpiry.values) {
      t.cancel();
    }
    _appClosedExpiry.clear();
    _inAppIncomingTimer?.cancel();
    _cancelDeferredAccept();
    _acceptedWindows.clear();
    _socketSub?.cancel();
    for (final t in _windowTakeExpiry.values) {
      t.cancel();
    }
    _windowTakeExpiry.clear();
    _windowTakes.clear();
    if (_ref != null) {
      WidgetsBinding.instance.removeObserver(this);
    }
    super.dispose();
  }
}
