/// @file        call_provider.dart
/// @description CallNotifier state machine + Riverpod provider (Phase 8.2 §2, §5).
///              Wraps CallService and emits CallState for the UI to subscribe to.
///              Terminated-call metadata is not retained in state (§23 Zero-Trace).
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-04-17
/// @lastUpdated 2026-12-19 (device test P4, background end — review round 7: one invariant — one provider container
///              hosts one account for its whole life (CallSessionNow.hosted, the hostedAccount reader). Every call-path
///              account check compares the session's account (the access token's snowchatId) with the container's; when
///              either is unknown, or they differ, or the container is closed for an account change, the check fails
///              closed (_accountRefused): no fetch, vouch read, rememberEndedElsewhere or send — the window closes and
///              the end is acknowledged. A real notifier whose session is not the container's account closes every
///              record with nothing sent (CallKitManager.closeForAccountChange); an event deferred behind that close is
///              refused, closed and acknowledged (R7-3); a token whose account cannot be read fails closed (R7-4). The
///              per-window account bindings (noteAccount, bindAccount, PendingInvite.account, ParkedEnd.account) are
///              gone: the ledger lives in one container. A stashed accept carries the container's account. Review round
///              6: the pending end's state is bound to an account (R6-1). The account is the session's own (CallSessionNow.account — the snowchatId of its access
///              token), read with the signaling. A window's end state is bound to the account that took it, fetched or
///              read its invite, parked or released it; before every fetch, vouch read, rememberEndedElsewhere and send
///              the session's account must be that one — otherwise the facts are dropped, the window closes and the end
///              is acknowledged with nothing fetched, read or sent. The real notifier of another account than the one
///              the engine served closes the previous account's records first (CallKitManager.closeForAccountChange,
///              the fence its reads and events wait for); a stashed accept carries its account. A window take keeps
///              every invite it read (with account and session) for the window's TTL, so an end after a later rebuild
///              is answered with no refetch (dynamic R6-2). The L-2 path (an accept that waited too long for the
///              passcode) marks its window engine-wide, and an event of a window a pending path ends is dropped by
///              every notifier — one call_end (R6-3). Review round 5: a CallNotifier, its CallService and its
///              signaling are rebuilt together when the sign-in state flips (logout, refresh failure, re-auth), so the
///              round-4 premise "CallService and the signaling outlive the notifier" was false. The pending end's state
///              lives with the engine (CallKitManager.endLedger): the invite facts a window's take read before the
///              dispatch (kept when the session that read them is gone — R5-1: the take's invite went into a disposed
///              signaling and the decline was acknowledged with no call_end), the running marks (N-2, seen by every
///              notifier), the ends parked while no session can answer them (answered by the next real notifier).
///              Every step reads the current session (CallSessionNow from callSessionNowProvider) — the decline, the
///              vouch read and rememberEndedElsewhere go to the current CallService (R5-2: a disposed one kept the mark
///              and a copy of the invite rang again). An end that cannot be answered now is released when its invite
///              is unknown, parked when it is known — never acknowledged without its call_end or the SC-43 decision.
///              The Android cold decline's moveTaskToBack runs with the handling, past the notifier.
///              Review round 4, F-1: a taken end is its taker's until it is
///              acknowledged — the pending path no longer gives up on a notifier disposed while it awaited the window's
///              take (its later steps use only CallService, the signaling and the facade), so a rebuilt provider
///              still gets the call_end sent and the end acknowledged after it settled; a disposed notifier closes
///              the window without marking it (no listener of its own, no id kept in a dead notifier).
///              Earlier: an end is acknowledged only once the call's call_end in
///              flight settled — the facade decides (CallKitManager.acknowledgeEnded waits for every call_end held
///              with holdEnd); the pending path holds its call_end before it closes the window (review 3, R3-1); an
///              end is taken from the facade (takeEnd) instead of the per-notifier _endsInHand, so a notifier built
///              while the end waits for its send does not handle it again (R3-3); the pending path's hand-off runs once.
///              Earlier: the system call through flutter_native_callkit — design
///              Documentation/TO-DO/2026-12-18-native-callkit-design.md §8 / §8.1: the incoming call is reported on both
///              platforms (iOS: the socket invite reports the same call id a PushKit report merges with); V3 is decided
///              by the report's result — CallKit refused it, the plugin keeps the record with no system UI, and the
///              in-app screen is the only incoming UI (no 3 s timer, no last-shown time); the in-app Accept answers the
///              system call too (CallKitManager.answer); D-11 (Android): with the app visible a ringing call's incoming
///              screen is opened (showIncomingScreen — when it starts ringing and when the app is opened); mute on both
///              platforms through the record (requestMute; D-20: a refused mute still mutes the track, a refused unmute
///              changes nothing), applied in record-seq order, read again at connecting / active / resume; Speaker asks
///              the record's route (setSpeaker) and follows CallKitManager.routeEvents; every window closes with the
///              call's end cause (CallServiceEvent.endCause) and a busy end keeps it up while its tone plays (D-25);
///              ends are acknowledged once handled, the idle placeholder leaves them, and a new notifier reads the
///              unacknowledged ones (_consumeUnhandledEnds — the Android cold decline, §7.4, then moveTaskToBack while
///              unlocked); D-22: a provider reset ends the call here and tells the peer; the accept recovery reads the
///              records (no activeCalls()); _syncCallOverKeyguard, the decline-recovery channel, the replay request and
///              the audio-session awaiter are gone). P4 review fixes: a window's id is its call id on both platforms
///              — the fork-era nonce alias map and the iOS "window id unknown" branch are gone (_windowCallId, F-1);
///              DR-8 reads the record's answered flag carried by the end event (no per-notifier _acceptedWindows,
///              F-2); D-22 as one rule — a reset of an answered / active / outgoing call tells the peer 'failed', a
///              reset of a call that only rang is its ring timeout, read or not (F-3); D-20 forced mute — a refused
///              mute holds against the record's unmuted echo until the user unmutes (F-4); every result of the
///              incoming report ends or shows the call — busy, alreadyEnded, failed (M-1); an accept that waited
///              too long for the passcode ends its answered record unanswered under the ring-timeout rule (L-2); the
///              timed-out pending path uses CallService's vouch rule and reader, and takes no pending list it
///              cannot read. Review round 2: the in-app incoming screen is V3 only (noSystemUi) — a report with no
///              record (failed) ends under the ring-timeout rule like alreadyEnded, and an in-app Accept the plugin
///              refuses ends the call 'failed' (no call outside the system call, N-1 / R2-1); every plugin end of an
///              unanswered ringing record ends the call held here under the ring-timeout rule exactly once — no early
///              return (N-2 / R2-2), and a pending end that runs owns the call its invite binds meanwhile (N-2(b));
///              the I-1 read covers every live incoming record, the V3 ones too (liveIncomingRecords, N-3 / R2-3);
///              the V3 screen rings (InAppRinger — the app's ringback.wav and vibration, N-4); an incoming report
///              first ends the busy tone's record of the call before (N-5); an answered record ended as failed
///              tells 'failed' (N-6); an accept that waits for the passcode keeps its first deadline (dynamic N-1);
///              an accept on another call's window during the ended screen takes the pending path (dynamic N-2).
///              Earlier 2026-12-18 (Mute and Speaker act only on a call under way — not on the ended screen, whose tap
///              carried into the next call, audit F5-01; the mute read from CallKit as the call connects is applied
///              always. Also iOS: the mute of a call with a CallKit window follows CallKit — the Mute button asks
///              CallKit (CallKitManager.requestMute) and the track and isMuted follow CallKitManager.muteEvents of
///              this call's window only, and CallKit's state when the call connects; a lock-screen mute had muted
///              the audio input with the app's button showing unmuted and unable to undo it. Android and calls with
///              no CallKit window stay track-only. Design Documentation/TO-DO/2026-12-18-ios-callkit-mute-sync-design.md).
///              Earlier 2026-12-17 (CallState.reconnecting from CallService.reconnectingEvents — a connected call that lost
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
///  - CallNotifier.toggleMute() / toggleSpeaker(): through the call's record (D-20 for a refused request)
///  - CallNotifier._onSystemMute(event) / _syncMuteFromSystem(): the call follows its record's mute (seq order)
///  - CallNotifier._onSystemRoute(event) / _syncRouteFromSystem(): the Speaker button follows the record's route
///  - CallNotifier._currentCallWindow() / _isCurrentCallRecord(id): the record of the current call, read from the plugin now
///  - CallNotifier._raiseSystemIncoming(callId): report the ringing call; V3 on a CallKit refusal; D-11 screen
///  - CallNotifier._showRingingIncomingScreen(): D-11 — the incoming screen of a ringing call while the app is visible
///  - CallNotifier._consumeUnhandledEnds() / _ackEnd(id) / _afterColdDecline(id): §8.1 / §7.4 ends and their acks
///    (the facade's acknowledgement waits for the call's call_end in flight — device test P4)
///  - CallNotifier._onCallKitEvent(): Phase E-1 system UI action routing
///  - CallNotifier._maybeInsertMissedCallMessage(): V1.0.1 missed-call system message
///  - missedCallTime(queuedAt, now): the time a missed-call row shows (server time of a queued end)
///  - missedCallLabel(at, now): that time as shown — with its date when it is not today (F-25)
///  - callStartFailureText(error): the words for a call that could not start
///  - CallNotifier.acceptPendingVoipCall(): Phase I FCM Voice Push — nonce path accept
///  - CallNotifier._take(windowId) / _runTake(windowId): the one fetch + read of a window's pending invite (I-1); the
///    invite's facts kept before the dispatch, given to the engine's ledger when the session that read them is gone
///  - CallNotifier._declinePendingVoip(nonce, reason, end) / _runPendingEnd / _answerPendingInvite: the pending end —
///    handled, sent, released or parked; every step on the current session (review round 5)
///  - CallNotifier._resumeParkedEnds(): the ends parked while no session could answer them (review round 5)
///  - CallSessionNow / fetchPendingCallEnvelopes(apiClient, windowId): the current call session's readers (and the
///    container's account, review 7), the fetch
///  - actingCallAccount(session): review 7 — the account a call signal may be sent for now (CallSignaling)
///  - CallNotifier._accountRefused() / _refuseAfterAccountChange(event): review 7 — the one account check (fails
///    closed), and an event that reached a container closed for an account change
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
///  - CallNotifier._onUnboundEnd(end): narrowed Fix B — close that call id's windows (SC-36)
///  - CallNotifier._closeSystemWindow(id, cause, delay): close a window with the call's end cause, marked app-closed
///  - CallNotifier._labelWindowOf(callId): name the call's system window when the plugin lists it
///  - CallNotifier._raiseSystemIncoming(callId) results: shown / noSystemUi (V3) / busy / alreadyEnded / failed (M-1)
///  - CallNotifier._applySystemMute(muted) / _clearForcedMute(): D-20 forced mute — a refused mute holds until the user unmutes
///  - CallNotifier._expireDeferredAccept(windowKey): DR-1 / L-2 — the accept that waited too long ends its call unanswered
///  - CallNotifier._declinePendingEnd(windowKey, reason): a pending window's end — handled now, or left for the notifier that can
///  - CallNotifier._acceptOtherWindow(id): an accept on another call's window while a call rings
///  - CallNotifier._syncRinger() / _stopRingerNow(): the V3 in-app incoming screen rings (InAppRinger) while it is up
///  - CallNotifier._endBusyToneTails(): end the busy tone's delayed record (D-25) before a new incoming report
///  - CallNotifier._declineRinging(callId, reason): decline the call ringing here only when it is [callId]

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:dio/dio.dart' show DioException;

import '../../../app/providers.dart';
import '../../../core/audio/in_app_ringer.dart';
import '../../../core/call/call_service.dart';
import '../../../core/call/call_signaling.dart' show CallSignaling, CallSignalingEvent;
import '../../../core/call/callkit_manager.dart';
import '../../../core/network/api_client.dart';
import '../../../core/security/app_lock.dart';
import '../../../core/security/keyguard_overlay.dart';
import '../../settings/settings_provider.dart';
import '../../../core/diagnostics/log_ref.dart';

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
  const _Take(this.outcome, {this.callId, this.invite});

  final _TakeOutcome outcome;

  /// The call bound by the read ([_TakeOutcome.bound] only).
  final String? callId;

  /// Review round 5 (decision 3): what the invite read said — its caller and
  /// call id, kept as it was read, before its dispatch. Review round 6: with
  /// the session that read it ([PendingInvite.dispatchedInto]); kept in the engine's ledger for the
  /// window's lifetime — when that session is gone the dispatched call died
  /// with it and these facts are the only way to answer the window's end.
  /// Memory only, never logged.
  final PendingInvite? invite;
}

/// Review round 5: how the pending path left a window's end it holds.
enum _PendingExitKind {
  /// Handled: the call_end went out through the bound call's decline, or
  /// nothing is to be sent (SC-43, no readable invite) — acknowledged now.
  handled,

  /// Its call_end is on its way ([_PendingExit.sent]) — acknowledged once it
  /// settled.
  sent,

  /// Not answerable now and its invite unknown — given back (releaseEnd), so
  /// the next real notifier reads it.
  released,

  /// Not answerable now, its invite known — kept taken, parked in the
  /// engine's ledger until a session can answer it.
  parked,
}

class _PendingExit {
  const _PendingExit.handled() : kind = _PendingExitKind.handled, sent = null;
  const _PendingExit.sent(Future<void> this.sent) : kind = _PendingExitKind.sent;
  const _PendingExit.released() : kind = _PendingExitKind.released, sent = null;
  const _PendingExit.parked() : kind = _PendingExitKind.parked, sent = null;

  final _PendingExitKind kind;
  final Future<void>? sent;
}

/// The plugin's end of a window, taken from the facade, that a pending path
/// owns; [coldDecline]: a decline that started the app (Android, §7.4).
typedef _EndInHand = ({bool coldDecline});

/// Device test P4, review round 5: the call session of the current provider
/// build — the signaling, its CallService and the pending-invite fetch — read
/// at each step of the window take and the pending path. The provider gives a
/// reader that lives as long as the engine (callSessionNowProvider, which
/// watches nothing): a CallNotifier, its CallService and its signaling are
/// disposed together when the sign-in state flips, and a pending end that
/// outlives them must reach the session current then, never theirs.
///
/// Review round 6 (R6-1): also the account the session is signed in as — the
/// snowId the server knows the current session's requests and socket by
/// (read with the signaling, at the same moment). Review round 7: and the
/// account the provider container hosts ([hosted]) — one container hosts one
/// account for its whole life, and a session acts on the call path only when
/// its account is that one (CallNotifier._accountRefused, fails closed).
class CallSessionNow {
  const CallSessionNow({
    required this.signaling,
    required this.callService,
    required this.fetchPending,
    required this.account,
    required this.hosted,
  });

  /// The current CallSignaling — null while none is (signed out, sealed
  /// sender not ready).
  final CallSignaling? Function() signaling;

  /// The current CallService — null while none is.
  final CallService? Function() callService;

  /// GET /calls/pending/:id with the current account's client
  /// ([fetchPendingCallEnvelopes]).
  final Future<List<String>?> Function(String windowId) fetchPending;

  /// The snowId of the account the current session is signed in as — null
  /// while signed out, or when the access token names none.
  final String? Function() account;

  /// Review round 7: the snowId of the account the provider container hosts
  /// (fixed when it first learns one: the identity on the device at start-up,
  /// or the first sign-up / restore of a fresh install) — null while unknown.
  final String? Function() hosted;
}

/// Review round 7: the account a call signal may be sent for now — the
/// session's account when it is the container's, else null
/// (CallSignaling.actingAccount: a signal started with no account, or whose
/// account is not this one any more, does not go). Never throws: a reader of a
/// disposed container reads as none.
String? Function() actingCallAccount(CallSessionNow session) => () {
      try {
        final account = session.account();
        return account != null && account == session.hosted() ? account : null;
      } catch (_) {
        return null;
      }
    };

/// I-1: GET /calls/pending/:id — the envelopes in send order, or null when the
/// server answered 410 (expired or already taken). Other failures throw.
Future<List<String>?> fetchPendingCallEnvelopes(ApiClient apiClient, String windowId) async {
  try {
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

class CallNotifier extends StateNotifier<CallState> with WidgetsBindingObserver {
  /// Phase I (§25): in the app-killed → FCM Voice Push → CallKit Accept →
  /// MainActivity wake flow, when an Accept event arrives before
  /// SealedSender is initialized (PIN not unlocked, _IdleCallNotifier is
  /// active), stash the nonce here. After user unlocks PIN → SealedSender
  /// init → callProvider rebuild, the real CallNotifier constructor reads
  /// this value and auto-resumes. At most 1 entry per app lifetime. The
  /// 60s TTL is enforced by server Redis (on expiry /calls/pending/:nonce
  /// returns 410).
  ///
  /// Review round 6 (R6-1): with the account it was stashed for. Review round
  /// 7: the account the provider container hosted (null: unknown) — the stash
  /// is static and outlives a container restart, so it is resumed only by a
  /// container that hosts that same account; an unknown one is never resumed
  /// (fails closed). An account change also drops it (forgetPendingNonce).
  static ({String nonce, String? account})? _pendingVoip;

  /// Called from `_IdleCallNotifier._onCallKitEvent`. The CallKit UI is
  /// kept (not dismissed) — once the rebuilt CallNotifier resumes after
  /// PIN unlock, the call transitions normally, and CallKit is cleaned up
  /// when the user later declines/ends.
  static void rememberPendingNonce(String nonce, {String? account}) {
    _pendingVoip = (nonce: nonce, account: account);
  }

  /// Review round 6 (R6-1 (b)): another account signs in, or the app resets —
  /// an accept stashed for the previous account is never resumed.
  static void forgetPendingNonce() {
    _pendingVoip = null;
  }

  /// The window id of the stashed accept, if any.
  static String? get _pendingVoipNonce => _pendingVoip?.nonce;

  /// The stashed accept (window id, account), for tests.
  @visibleForTesting
  static ({String nonce, String? account})? get pendingVoipForTest => _pendingVoip;

  static void _dropPendingNonceOf(String windowKey) {
    if (_pendingVoip?.nonce.toLowerCase() == windowKey.toLowerCase()) _pendingVoip = null;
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
    CallService? Function()? pendingCallService,
    String? Function()? sessionAccount,
    String? Function()? hostedAccount,
    InAppRinger? inAppRinger,
    Future<bool> Function()? keyguardLocked,
    Future<bool> Function()? moveAppToBack,
  })  : _callService = callService,
        _callKitManager = callKitManager,
        _ref = ref,
        _showCallerNameOnSystemUi = showCallerNameOnSystemUi,
        _orgUnconfirmed = orgUnconfirmed,
        _acceptGate = acceptGate ?? (ref == null ? null : AppLockCallAcceptGate(ref)),
        _socketConnected = socketConnected,
        _takePendingEnvelopes = takePendingEnvelopes,
        _pendingSignaling = pendingSignaling,
        _pendingCallService = pendingCallService,
        _sessionAccount = sessionAccount,
        _hostedAccount = hostedAccount,
        _inAppRinger = inAppRinger,
        _keyguardLocked = keyguardLocked ?? KeyguardOverlayChannel.isKeyguardLocked,
        _moveAppToBack = moveAppToBack ?? KeyguardOverlayChannel.moveTaskToBack,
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
      // A window shown AFTER _onServiceEvent(incoming): the envelope decrypt
      // path can beat the plugin's UI dispatch, so the lookup at incoming-
      // state time misses it. This listener catches the late notification.
      // Idempotent vs the lookup in `_onServiceEvent(incoming)`.
      _incomingShownSub =
          ckm.incomingShown.listen((id) => unawaited(_onWindowShown(id)));
      // The call's mute and route are its system record's (design 2026-12-18
      // §6.4, §7.5): the system UI's Mute / Speaker and the app's requests all
      // come back as these events; the call follows its own record only.
      _muteSub = ckm.muteEvents.listen((e) => unawaited(_onSystemMute(e)));
      _routeSub = ckm.routeEvents.listen((e) => unawaited(_onSystemRoute(e)));
    }

    // Phase I (§25): pending nonce resume — two paths.
    //
    // (A) in-memory pending: CallKit Accept event arrived at the
    //     _IdleCallNotifier stage and was stashed via `rememberPendingNonce`.
    //     Main isolate already alive — short window between Accept and
    //     provider rebuild.
    //
    // (B) the plugin's records (cold-start recovery): an answer the idle
    //     placeholder heard (the plugin replays it to the engine, but only
    //     once) — the record stays answered and live, so we recover via
    //     CallKitManager.systemCallWindows().
    //
    // Only the first one found is processed. Duplicate resume is guarded
    // by the server's one-shot semantics (410).
    //
    // Review round 7 (the invariant): first, the account. One provider
    // container hosts one account for its whole life — another account signs
    // in only in a new container (onboarding restarts it first). A real
    // notifier whose session is not the container's account (or whose account
    // cannot be read, R7-4) can act for no record here: every record is closed
    // with nothing sent and the stashed accept dropped, before anything here
    // reads the records (the reads and the events wait for it —
    // CallEndLedger.accountFence — and then find the container closed).
    final engine = _callKitManager;
    if (engine != null && _canTake && !_endLedger.closedForAccountChange && _accountRefused()) {
      debugPrint('[CallNotifier] the session is not this container\'s account — every system call closed, nothing sent');
      forgetPendingNonce();
      unawaited(engine.closeForAccountChange());
    }
    final pending = _pendingVoip;
    if (pending != null && _stashedElsewhere(pending) && _canTake) {
      // Stashed for another container's account — never accepted here.
      forgetPendingNonce();
      _closeSystemWindow(pending.nonce);
    } else if (pending != null && ref != null) {
      forgetPendingNonce();
      _scheduleVoipResume(ref, pending.nonce);
    } else if (ref != null) {
      // Defer via micro-task — async record lookup outside ctor. I-1:
      // then a window that only rings (an iOS PushKit cold launch drops its
      // incoming event) gets its invite fetched.
      Future.microtask(() async {
        await _recoverAcceptedCallFromCallKit(ref);
        await _prefetchRingingWindows();
      });
    }

    // Design 2026-12-18 §7.4 / §8.1: the ends the plugin holds that no
    // listener handled — a decline made while no engine was attached (Android
    // cold decline: the plugin's decline activity started the app), or one an
    // earlier notifier of this engine could not answer (sealed sender not ready
    // yet). Each is handled like its event; an end another handler has in
    // hand is neither listed nor taken again (CallKitManager.takeEnd).
    if (ckm != null) {
      Future.microtask(_consumeUnhandledEnds);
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
      // The call over the keyguard is the plugin's grant now (design §7.3):
      // it follows the call by itself — nothing to tell MainActivity here.
      WidgetsBinding.instance.addObserver(this);
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState lifecycle) {
    // N-4: the V3 screen rings only while the app is in front.
    _syncRinger();
    if (lifecycle != AppLifecycleState.resumed) return;
    // Design §6.4: the mute and the route read again at resume — a change
    // made on the system UI while this engine did not listen.
    if (_muteFollowsSystem(state.status)) {
      unawaited(_syncMuteFromSystem());
      unawaited(_syncRouteFromSystem());
    }
    // D-11 (Android): the user opened the app while a call rings — its full
    // incoming screen comes up (the app being visible, the plugin showed only
    // a heads-up notification).
    unawaited(_showRingingIncomingScreen());
    final ref = _ref;
    if (ref == null) return;
    // Skip when already in a call — we'd already have routed via the
    // socket / state path. Recovery is for the silent-event-loss case.
    if (state.status != CallStatus.idle) return;
    Future.microtask(() async {
      await _recoverAcceptedCallFromCallKit(ref);
      await _prefetchRingingWindows();
    });
  }

  /// D-11 (Android, design 2026-12-18): with the app visible a ringing call
  /// shows only a heads-up notification — the plugin's incoming screen is
  /// opened for it, both when it starts ringing while the app is visible and
  /// when the user opens the app while it rings. The first ringing incoming
  /// record the app did not close.
  Future<void> _showRingingIncomingScreen() async {
    final ckm = _callKitManager;
    if (ckm == null || !_isAndroid || !_appVisible()) return;
    List<SystemCallWindow> windows;
    try {
      windows = await ckm.systemCallWindows();
    } catch (e) {
      debugPrint('[CallNotifier] system call windows unreadable (${e.runtimeType})');
      return;
    }
    for (final w in windows) {
      if (!w.incoming || !w.ringing || _isAppClosed(w.windowId)) continue;
      if (!mounted || !_appVisible()) return;
      await ckm.showIncomingScreen(w.windowId);
      return;
    }
  }

  /// Whether this app is in the foreground now.
  static bool _appVisible() =>
      WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;

  /// Phase I (§25) cold-start recovery: a system call the user answered while
  /// no listener got the answer (the event is replayed to a new engine, but
  /// the notifier that heard it may have been the idle placeholder). The
  /// plugin's records are read now (CallKitManager.systemCallWindows): an
  /// incoming call answered and still live is resumed.
  ///
  /// Review round 6: not a record a pending path ends now (the engine's marks —
  /// R6-3: an accept that waited too long for the passcode is ended by its
  /// pending path, a notifier built meanwhile must not accept it again).
  /// Review round 7: nothing when the session is not the container's account
  /// ([_accountRefused]).
  Future<void> _recoverAcceptedCallFromCallKit(Ref ref) async {
    final ckm = _callKitManager;
    if (ckm == null) return;
    final fence = _endLedger.accountFence;
    if (fence != null) {
      await fence;
      if (!mounted) return;
    }
    if (_accountRefused()) return;
    try {
      final matches = <String>[
        for (final w in await ckm.systemCallWindows())
          if (w.incoming &&
              w.accepted &&
              _voipNoncePattern.hasMatch(w.windowId) &&
              !_isAppClosed(w.windowId) &&
              !_endLedger.isAppClosed(w.windowId) &&
              !_endLedger.pendingRunning(w.windowId))
            w.windowId,
      ];
      if (matches.isEmpty) return;
      debugPrint('[CallNotifier] cold recovery — ${matches.length} accepted window(s)');
      // One call at a time (the plugin holds one live call): the last one is
      // resumed, any other closed — if it fails the server returns 410 and
      // the window is closed.
      final primary = matches.last;
      for (final id in matches) {
        if (id == primary) continue;
        _closeSystemWindow(id);
      }
      _scheduleVoipResume(ref, primary);
    } catch (e) {
      debugPrint('[CallNotifier] cold recovery: records unreadable (${e.runtimeType})');
    }
  }

  /// Design 2026-12-18 §7.4 / §8.1: handle the ends the plugin still holds
  /// unacknowledged — each like its event ([_onCallKitEvent], which drops the
  /// ones in hand already). Run once when this notifier is built. Review
  /// round 5: first the ends parked while no session could answer them
  /// ([_resumeParkedEnds]) — still taken, so the plugin's list skips them.
  Future<void> _consumeUnhandledEnds() async {
    final ckm = _callKitManager;
    if (ckm == null || !mounted) return;
    // Review round 7: after the closing of the container's records for an
    // account change — then the container is closed and nothing is listed.
    final fence = _endLedger.accountFence;
    if (fence != null) {
      await fence;
      if (!mounted) return;
    }
    if (_endLedger.closedForAccountChange) return;
    _resumeParkedEnds();
    List<CallKitEvent> ends;
    try {
      ends = await ckm.unacknowledgedEnds();
    } catch (e) {
      debugPrint('[CallNotifier] unhandled ends unreadable (${e.runtimeType})');
      return;
    }
    for (final end in ends) {
      if (!mounted) return;
      _onCallKitEvent(end);
    }
  }

  /// §8.1: the end of [callId] was handled — the plugin stops replaying it.
  ///
  /// Device test P4 (background end, design §8.1): the facade sends the
  /// acknowledgement only once every call_end of that call still in flight
  /// has settled (CallKitManager.holdEnd — CallService and the pending path
  /// hold each one before they end the call's record). On iOS the Runner holds
  /// a background task from the record's end to this acknowledgement
  /// (CallHostDelegate): before, the decline of a backgrounded app was
  /// acknowledged while its call_end still waited for a sender certificate,
  /// the app was suspended 165 ms after the end, and the caller rang to its
  /// timeout. An end that sent nothing is acknowledged at once. The cleanup
  /// and the UI never wait for this.
  void _ackEnd(String callId) {
    final ckm = _callKitManager;
    if (ckm == null) return;
    unawaited(ckm.acknowledgeEnded(callId));
  }

  /// §7.4 (Android): a decline made while no engine listened started the app
  /// (the plugin's decline activity launches it). Once its call_end went out,
  /// the app goes back behind what the user was doing — unless the screen is
  /// locked (then the app is not in front of anything) or a call runs here.
  ///
  /// Review round 5 (decision 5): it runs with the end's handling — also from a
  /// pending path that outlived this notifier (a sign-in state flip during the
  /// decline). Whether a call runs here is read from the current session's
  /// CallService ([_callRunsHere]), not from this notifier's state alone; the
  /// keyguard and the task are the engine's (KeyguardOverlayChannel).
  Future<void> _afterColdDecline(String callId) async {
    final ckm = _callKitManager;
    if (ckm == null || !_isAndroid) return;
    if (!await ckm.endedBeforeAttach(callId)) return;
    if (_callRunsHere()) return;
    if (await _keyguardLocked()) return;
    if (_callRunsHere()) return;
    await _moveAppToBack();
  }

  /// Review round 5: a call runs here — the current session's CallService is
  /// not idle, or (this notifier still mounted) its state is not idle.
  bool _callRunsHere() {
    final service = _sessionCallService();
    if (service != null && service.status != CallServiceStatus.idle) return true;
    return mounted && state.status != CallStatus.idle;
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
    final key = windowId.toLowerCase();
    final previous = _deferredAccept;
    if (previous != null && previous.windowKey == key) {
      // P4 review round 2 (dynamic N-1): the same window's accept again — a
      // resume reads the answered record and asks again — takes the place of
      // the waiting one but keeps its deadline: the limit counts from the first
      // wait, so opening and leaving the app cannot postpone the expiry.
      previous.cancelWait?.call();
      _waitForUnlock(gate, previous, accept);
      return;
    }
    _cancelDeferredAccept();
    final deferred = _DeferredAccept(key);
    _deferredAccept = deferred;
    deferred.expiry = Timer(deferredAcceptLimit, () {
      if (!identical(_deferredAccept, deferred)) return;
      debugPrint('[CallNotifier] accept that waited for the passcode expired — the call ends unanswered');
      _cancelDeferredAccept();
      _expireDeferredAccept(deferred.windowKey);
    });
    _waitForUnlock(gate, deferred, accept);
  }

  /// DR-1: [deferred] answers with [accept] once the app lock opens.
  void _waitForUnlock(CallAcceptGate gate, _DeferredAccept deferred, void Function() accept) {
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

  /// DR-1 / P4 review L-2: nobody entered the passcode in time. The user
  /// answered on the system UI, so the record is up and answered (iOS CallKit
  /// "connected", Android's ongoing call) with no call behind it — it ends
  /// now, as unanswered, under the ring timeout's rule: the call read here is
  /// declined 'timeout' (its window closes with it); a window whose invite is
  /// unread goes the timed-out pending path (the caller learns of it only when
  /// vouched, SC-43); anything else closes the window only.
  void _expireDeferredAccept(String windowKey) {
    if (!mounted || _isAppClosed(windowKey)) return;
    if (state.status == CallStatus.incoming && state.callId?.toLowerCase() == windowKey) {
      unawaited(declineCall(reason: 'timeout'));
      return;
    }
    if (state.status == CallStatus.idle &&
        _voipNoncePattern.hasMatch(windowKey) &&
        _canTake &&
        _readySignaling() != null) {
      unawaited(declinePendingVoipCall(nonce: windowKey, reason: 'timeout'));
      return;
    }
    _closeSystemWindow(windowKey, cause: CallEndCause.unanswered);
  }

  /// DR-1: the lock opened for the accept of [windowKey]. It answers only when
  /// the plugin still lists that window as accepted by the user — a window
  /// that ended, was declined or was replaced by a new ring under the same id
  /// (not accepted) answers nothing.
  Future<void> _runDeferredAccept(String windowKey, void Function() accept) async {
    if (!mounted || _isAppClosed(windowKey)) return;
    final held = await _windowStillAccepted(windowKey);
    if (!mounted || _isAppClosed(windowKey)) return;
    if (!held) {
      debugPrint('[CallNotifier] accept that waited for the passcode: its window is gone — not answered');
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
    if (_isAppClosed(nonce)) return;
    try {
      final relay = ref.read(settingsProvider).callAlwaysRelay;
      await acceptPendingVoipCall(
        nonce: nonce,
        localAlwaysRelay: relay,
      );
    } catch (e) {
      debugPrint('[CallNotifier] resumed accept failed (${e.runtimeType})');
    }
  }

  final CallService _callService;
  final CallKitManager? _callKitManager;

  /// SC-37 for every accept of a system call window (null: none — tests, the
  /// idle placeholder notifier).
  final CallAcceptGate? _acceptGate;

  /// DR-1: the one accept waiting for the passcode (null: none).
  _DeferredAccept? _deferredAccept;

  /// D-20 (P4 review F-4): the call whose mute the system refused while the
  /// app keeps its track and button muted ("forced mute") — until the user
  /// unmutes ([_forcedUnmuteAsked]: the unmute was asked of the record, whose
  /// MuteChanged(false) then clears it) or the system mutes the call itself.
  /// A MuteChanged(false) meanwhile (the plugin's echo of the refusal, X-06)
  /// does not unmute the track. Memory only, for the current call.
  String? _forcedMuteCallId;
  bool _forcedUnmuteAsked = false;

  /// I-1: whether the socket is connected now (null: never — no prefetch).
  final bool Function()? _socketConnected;
  StreamSubscription<bool>? _socketSub;

  /// I-1: the pending invite fetch (GET /calls/pending/:id) — the envelopes,
  /// or null when the server answered 410 (expired or taken). The provider
  /// gives the current session's (CallSessionNow.fetchPending); tests give
  /// their own. Null: the idle placeholder — no pending invite is taken.
  final Future<List<String>?> Function(String windowId)? _takePendingEnvelopes;

  /// I-1: the signaling a pending invite is read with — the current provider
  /// build's (CallSessionNow.signaling), null while this isolate's sealed
  /// sender is not ready. Review round 5: read at each step, also by a path
  /// that outlived this notifier.
  final CallSignaling? Function()? _pendingSignaling;

  /// Review round 5: the current provider build's CallService
  /// (CallSessionNow.callService) — the pending path's decline, vouch read
  /// and anti-replay mark go to it, never to this notifier's own [_callService]
  /// (disposed with it on a sign-in state flip). Null: tests that give none
  /// (then [_callService]).
  final CallService? Function()? _pendingCallService;

  /// Review round 6 (R6-1): the account the current session is signed in as
  /// (CallSessionNow.account), read with the signaling at each step. Null:
  /// tests that give none — no account check then (see [_accountRefused]).
  final String? Function()? _sessionAccount;

  /// Review round 7: the account the provider container hosts
  /// (CallSessionNow.hosted). Null: tests that give none.
  final String? Function()? _hostedAccount;

  /// §7.4 (Android cold decline): whether the device keyguard is locked, and
  /// sending the app behind what the user was doing — the engine's
  /// (KeyguardOverlayChannel) unless a test gives its own.
  final Future<bool> Function() _keyguardLocked;
  final Future<bool> Function() _moveAppToBack;

  /// Review round 5: the engine's end state (CallKitManager.endLedger) — the
  /// pending ends' invite facts, running marks and parked ends outlive this
  /// notifier. A notifier with no facade (tests only) keeps its own.
  late final CallEndLedger _endLedger = _callKitManager?.endLedger ?? CallEndLedger();

  /// "Show caller name on calls" (SettingsNotifier.callShowCallerNameForCall),
  /// read per call. Null (the idle placeholder notifier): never a name.
  /// Stage 4 (§6.4): true when the caller is not confirmed as one of the
  /// organisation's accounts under ORG_UNPROVEN_POLICY warn — the system call
  /// line carries [kUnconfirmedCallMark]. Null: never (a public build).
  final Future<bool> Function(String snowId)? _orgUnconfirmed;

  final Future<bool> Function()? _showCallerNameOnSystemUi;

  /// System call UI ids of the current call (each the call id, design §8) →
  /// the label [_labelSystemCallWindow] last sent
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
  StreamSubscription<String>? _incomingShownSub;
  StreamSubscription<CallKitMuteEvent>? _muteSub;
  StreamSubscription<CallKitRouteEvent>? _routeSub;

  /// §6.4 / F5-07: the highest record seq applied for the current call's mute
  /// and route ([_systemSeqCallId]); a value with a lower seq is older and is
  /// dropped. Reset when the call changes.
  String? _systemSeqCallId;
  int _muteSeq = -1;
  int _routeSeq = -1;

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

  // V3 (2026-11-21, design 2026-12-18 §6.1) — the in-app incoming screen for
  // a call no system UI shows: the plugin keeps a record CallKit refused,
  // whichever path reported first (CallKitManager.showIncoming →
  // SystemIncomingResult.noSystemUi — iOS only). The app's own screen is then
  // the call's only incoming UI. Decided by that result, no longer by a
  // timer. A report that kept no record (failed) is no call (D-17, §7.5 — P4
  // review round 2, N-1): it ends under the ring-timeout rule.

  /// The call whose incoming UI is the in-app screen (until idle). A CallKit
  /// window that shows up for it after it left `incoming` is stray.
  String? _inAppCallId;

  /// CallKit window ids closed as stray; their events are ignored.
  final Set<String> _strayCallKitIds = {};

  /// N-4 (round 2): rings the V3 in-app incoming screen — it has no system
  /// call and no CallKit session, so nothing else rings it. Null: no ring
  /// (tests, the idle placeholder).
  final InAppRinger? _inAppRinger;

  /// The ringer was asked to ring (and not yet to stop).
  bool _ringerOn = false;

  /// The call whose in-app Accept stopped the ring: it does not ring again
  /// while it is still "incoming" on its way to connecting.
  String? _ringerHeldFor;

  /// D-25 / N-5 (round 2): the records kept up for their busy tone after
  /// their call ended (lower case id → the close to run, its timer).
  final Map<String, (Timer, CallEndCause)> _delayedCloses = {};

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

  /// Label the system call UI [windowId] of the current call — iOS CallKit or
  /// Android Telecom / notification, its id the call id — with
  /// [systemCallLabel]. Every window is raised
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

  /// Report the ringing call [callId] to the plugin (both platforms; iOS: the
  /// socket path — a PushKit report of the same id merges with it). Always
  /// anonymous; named after ([_labelSystemCallWindow]). Android: with the app
  /// visible the plugin's incoming screen is opened (D-11).
  ///
  /// The result is the record the plugin holds (P4 review M-1) — no call
  /// stays "incoming" with nothing showing it:
  ///  - noSystemUi: CallKit refused a report of it (whichever path reported
  ///    first) and the plugin keeps the record — the in-app screen is the
  ///    call's incoming UI (V3, iOS).
  ///  - busy: the plugin holds another call (one at a time) and kept no record
  ///    — the invite is answered as one that arrives during a call
  ///    (CallService.declineCall('busy'): a vouched caller hears busy, no
  ///    missed-call row).
  ///  - alreadyEnded / failed: there is no system call for it — the plugin
  ///    ended this id already, or kept no record (Android Telecom refused it,
  ///    CallKit knew the UUID, any other error). No system call, no call (D-17,
  ///    §7.5 — round 2, N-1): it ends here under the ring-timeout rule
  ///    ('timeout': a vouched caller is told, the missed-call row), never on
  ///    the in-app screen. Round 2 (N-2): no early return on "another path
  ///    has its end in hand" — the plugin's own end of the record ends the
  ///    call too ([_onCallKitEvent]) and CallService declines a call once, so
  ///    whichever comes first ends it and the other finds nothing. Only a
  ///    pending end running for this id (CallEndLedger.pendingRunning — the
  ///    engine's, whichever notifier started it, review round 5) keeps it:
  ///    that path declines the call its invite bound, with its own reason.
  ///
  /// N-5 (round 2): a busy tone still playing on the record of the call before
  /// (D-25) is ended first — the plugin holds one call at a time and would
  /// answer this one busy.
  Future<void> _raiseSystemIncoming(String callId) async {
    final ckm = _callKitManager;
    if (ckm == null) return;
    await _endBusyToneTails();
    if (!mounted || state.status != CallStatus.incoming || state.callId != callId) return;
    final result = await ckm.showIncoming(callId: callId);
    if (!mounted || state.status != CallStatus.incoming || state.callId != callId) return;
    switch (result) {
      case SystemIncomingResult.shown:
        unawaited(_labelSystemCallWindow(callId));
        if (_isAndroid && _appVisible()) await ckm.showIncomingScreen(callId);
      case SystemIncomingResult.noSystemUi:
        _showInAppIncoming(callId);
      case SystemIncomingResult.busy:
        debugPrint('[CallNotifier] the system call holds another call — this one is answered busy');
        unawaited(_declineRinging(callId, 'busy'));
      case SystemIncomingResult.alreadyEnded:
      case SystemIncomingResult.failed:
        if (_endLedger.pendingRunning(callId)) return;
        debugPrint('[CallNotifier] no system call for the ringing call (${result.name}) — it ends unanswered');
        unawaited(_declineRinging(callId, 'timeout'));
    }
  }

  /// Decline the call ringing here with [reason] — only when it is [callId]
  /// (CallService.declineCall ends whatever call is bound).
  Future<void> _declineRinging(String callId, String reason) async {
    final bound = _callService.callId;
    if (_callService.status != CallServiceStatus.incoming ||
        bound == null ||
        bound.toLowerCase() != callId.toLowerCase()) {
      return;
    }
    await _callService.declineCall(reason: reason);
  }

  /// N-5 (round 2), like L-4 for an outgoing call: the records kept up for
  /// their busy tone (D-25) end now — the tone stops and the record ends as
  /// the app's end (the call it belonged to is over).
  Future<void> _endBusyToneTails() async {
    final ckm = _callKitManager;
    if (ckm == null || _delayedCloses.isEmpty) return;
    final ids = _delayedCloses.keys.toList();
    for (final id in ids) {
      _delayedCloses.remove(id)?.$1.cancel();
    }
    for (final id in ids) {
      try {
        await ckm.stopTone(id);
        await ckm.endCall(id);
      } catch (_) {
        // The plugin no-ops unknown ids; nothing else to do.
      }
    }
  }

  /// V3: the in-app incoming screen is [callId]'s incoming UI (it rings —
  /// [_syncRinger]).
  void _showInAppIncoming(String callId) {
    if (state.inAppIncoming) return;
    _inAppCallId = callId;
    state = state.copyWith(inAppIncoming: true);
    debugPrint('[CallNotifier] no system call window — in-app incoming screen');
  }

  /// Every state change keeps the V3 ring in step with the screen (N-4).
  @override
  set state(CallState value) {
    super.state = value;
    _syncRinger();
  }

  /// N-4 (round 2): the V3 in-app incoming screen rings while it is up and the
  /// app is in front — it has no system call, so nothing else rings it. It
  /// stops when the call is answered, declined or ends, when a late system
  /// window takes the call over, and when the app goes to the background.
  void _syncRinger() {
    final ringer = _inAppRinger;
    if (ringer == null) return;
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    final want = mounted &&
        state.status == CallStatus.incoming &&
        state.inAppIncoming &&
        state.callId != null &&
        state.callId != _ringerHeldFor &&
        (lifecycle == AppLifecycleState.resumed || lifecycle == AppLifecycleState.inactive);
    if (state.status == CallStatus.idle || state.status == CallStatus.ended) _ringerHeldFor = null;
    if (want == _ringerOn) return;
    _ringerOn = want;
    unawaited(want ? ringer.start() : ringer.stop());
  }

  /// The ring stops now, and stays off for the call that rang ([callId]) —
  /// the in-app Accept answers only once it is silent (iOS: the plugin then
  /// opens the call's audio session).
  Future<void> _stopRingerNow(String callId) async {
    _ringerHeldFor = callId;
    final ringer = _inAppRinger;
    if (ringer == null) return;
    _ringerOn = false;
    await ringer.stop();
  }

  /// Mark [windowId] as closed by the app (see [_appClosedWindowIds]).
  void _markAppClosed(String windowId) {
    final key = windowId.toLowerCase();
    _cancelDeferredAcceptOf(key);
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
  /// window is not a user's decline). [cause] is the record's end cause
  /// (design §8.1 table); [delay] keeps the record up a little longer — the
  /// busy tone plays on it (D-25).
  void _closeSystemWindow(
    String windowId, {
    CallEndCause cause = CallEndCause.endedByApp,
    Duration delay = Duration.zero,
  }) {
    final ckm = _callKitManager;
    if (ckm == null || windowId.isEmpty) return;
    // A disposed notifier (a pending end that outlived it — review round 4,
    // F-1) listens to nothing: the mark would only keep the id in a dead
    // notifier. The current notifier takes the record's end event, if any;
    // the facade's take keeps it from answering an end in hand.
    if (mounted) _markAppClosed(windowId);
    if (delay > Duration.zero) {
      // D-25: kept for its tone — a new incoming report ends it first
      // ([_endBusyToneTails], N-5).
      final key = windowId.toLowerCase();
      _delayedCloses.remove(key)?.$1.cancel();
      _delayedCloses[key] = (
        Timer(delay, () {
          _delayedCloses.remove(key);
          unawaited(_endRecord(ckm, windowId, cause));
        }),
        cause,
      );
      return;
    }
    unawaited(_endRecord(ckm, windowId, cause));
  }

  static Future<void> _endRecord(CallKitManager ckm, String windowId, CallEndCause cause) async {
    try {
      await ckm.endCall(windowId, cause: cause);
    } catch (_) {
      // The plugin no-ops unknown ids; nothing else to do.
    }
  }

  /// Name the system window of the call [callId] that rings here when the
  /// plugin lists one already (a push raised it before the invite was read).
  /// A window's id is its call id on both platforms (design §8, P4 review
  /// F-1) — no window of another id is ever this call's.
  Future<void> _labelWindowOf(String callId) async {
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
      if (w.windowId.toLowerCase() != target) continue;
      if (_isAppClosed(w.windowId) || _strayCallKitIds.contains(w.windowId)) continue;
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
    if (windowId.toLowerCase() != cid.toLowerCase()) {
      return; // another call's window
    }
    // V3: a CallKit window that came up after this call was already
    // answered (or ended) on the in-app screen belongs to nothing. It is
    // closed and its events are ignored — taking it as the call's window
    // would let its "ended" event end the live call.
    if (cid == _inAppCallId && state.status != CallStatus.incoming) {
      _strayCallKitIds.add(windowId);
      debugPrint('[CallNotifier] stray CallKit window closed');
      unawaited(ckm.endCall(windowId));
      return;
    }
    // The window came up after the invite was decrypted: name it now.
    unawaited(_labelSystemCallWindow(windowId));
    // V3: a late CallKit window for a call still ringing on the in-app
    // screen takes over — the in-app screen closes (_CallRouteHost).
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
  /// having a window up). The missed-call row is added when CallService says
  /// so. Nothing else changes.
  void _onUnboundEnd(UnboundCallEnd end) {
    final ckm = _callKitManager;
    for (final id in end.windowIds) {
      _dropPendingNonceOf(id);
      final lastShown = ckm?.lastShownIncomingId;
      if (lastShown != null && lastShown.toLowerCase() == id.toLowerCase()) {
        ckm?.clearLastShownIncomingId();
      }
      _closeSystemWindow(id, cause: CallEndCause.remoteEnded);
    }
    if (end.missedCall) {
      _maybeInsertMissedCallMessage(end.senderSnowchatId, end.senderDisplayName,
          queuedAt: end.queuedAt);
    }
  }

  /// After a call ended: close the windows the plugin still holds for its
  /// call id [callId] that [closed] did not name (e.g. a push-raised window of
  /// the call this isolate never labelled).
  Future<void> _closeRemainingWindowsOf(
    String callId,
    Set<String> closed, {
    CallEndCause cause = CallEndCause.endedByApp,
    Duration delay = Duration.zero,
  }) async {
    final ckm = _callKitManager;
    if (ckm == null) return;
    final done = {for (final id in closed) id.toLowerCase()};
    try {
      for (final w in await ckm.systemCallWindows()) {
        if (w.callId == callId.toLowerCase() &&
            !done.contains(w.windowId.toLowerCase())) {
          _closeSystemWindow(w.windowId, cause: cause, delay: delay);
        }
      }
    } catch (e) {
      debugPrint('[CallNotifier] system call windows unreadable (${e.runtimeType})');
    }
  }

  /// SC-36: the user accepted window [windowId] while another call rings
  /// here. A window's id is its call id (design §8), so it is another call's:
  /// it goes to its own invite path (acceptPendingVoipCall) — it never
  /// accepts the bound call.
  void _acceptOtherWindow(String windowId) {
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

  /// iOS: label this call's CallKit window again (its id is the call id) —
  /// the safety number and the reconnecting mark go on iOS lines only.
  void _relabelSystemCallWindows() {
    if (!_isIOS) return;
    final callId = state.callId;
    if (callId == null) return;
    unawaited(_labelSystemCallWindow(callId));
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
    // Design §6.1 (RA-05): the system call is answered with the app's — iOS
    // CallKit then activates the audio session (a record with no system UI:
    // the plugin opens it), Android Telecom sets the call active. The ring
    // of the in-app screen (N-4) stops first: the call's session opens only
    // once it is silent.
    final ckm = _callKitManager;
    final callId = state.callId;
    if (ckm != null && callId != null && state.status == CallStatus.incoming) {
      await _stopRingerNow(callId);
      if (!mounted || state.status != CallStatus.incoming || state.callId != callId) return;
      if (!await ckm.answer(callId)) {
        // P4 review round 2 (N-1 / R2-1): no system call took the answer —
        // the call cannot run (Android: no Telecom call — no microphone
        // service, no audio mode or route; iOS: no audio session). It ends
        // as failed, and the caller is told.
        debugPrint('[CallNotifier] the system call did not take the answer — the call fails');
        if (!mounted) return;
        await _declineRinging(callId, 'failed');
        return;
      }
      if (!mounted) return;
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

  /// The Mute button (design 2026-12-18 §6.4, D-20). A call with a live
  /// system record: the record holds the mute (iOS CallKit mutes the app's
  /// audio input itself, Android Telecom the microphone), so the button asks
  /// the plugin and the call follows the mute event that comes back
  /// ([_onSystemMute]). A refused mute is applied to the track and the button
  /// anyway (the user asked for silence) and held as a forced mute
  /// ([_forcedMuteCallId]) until the user unmutes; a refused unmute of a mute
  /// the system holds changes nothing (it cannot be undone from here — the
  /// button must not say otherwise). No record (gone): the track only.
  Future<void> toggleMute() async {
    // Only a call under way takes a mute: the call screen stays ~3 s on
    // `ended` with its buttons, and a tap there must not reach the next call
    // (audit 2026-12-18 F5-01).
    if (!_muteFollowsSystem(state.status)) return;
    final callId = state.callId;
    final want = !state.isMuted;
    final ckm = _callKitManager;
    if (ckm != null && callId != null) {
      final window = await _currentCallWindow();
      if (!mounted || state.callId != callId || !_muteFollowsSystem(state.status)) return;
      if (window != null) {
        // The user's unmute of a forced mute: the record's answer (its value
        // is unmuted already) clears it (_applySystemMute).
        if (!want && _forcedMuteHolds) _forcedUnmuteAsked = true;
        if (await ckm.requestMute(windowId: window, muted: want)) return;
        if (!mounted || state.callId != callId) return;
        if (!want) {
          if (_forcedMuteHolds) {
            // The system holds no mute (it refused the one asked): the mute
            // is the app's own, and the user lifts it.
            debugPrint('[CallNotifier] the system call refused the unmute of a forced mute — track unmuted');
            _clearForcedMute();
            _applyMute(false);
            return;
          }
          debugPrint('[CallNotifier] the system call refused the unmute — unchanged');
          return;
        }
        debugPrint('[CallNotifier] the system call refused the mute — forced mute on the track');
        _forcedMuteCallId = callId;
        _forcedUnmuteAsked = false;
        _applyMute(true);
        return;
      }
    }
    if (!want) _clearForcedMute();
    _applyMute(want);
  }

  /// D-20: a forced mute holds for the current call.
  bool get _forcedMuteHolds => _forcedMuteCallId != null && _forcedMuteCallId == state.callId;

  void _clearForcedMute() {
    _forcedMuteCallId = null;
    _forcedUnmuteAsked = false;
  }

  /// The record's mute value for the current call (an event, or read at
  /// connecting / active / resume). D-20 forced mute: an unmuted value does
  /// not unmute the track until the user asked for the unmute; a muted value
  /// clears it (the system holds the mute now).
  void _applySystemMute(bool muted) {
    if (_forcedMuteHolds) {
      if (!muted && !_forcedUnmuteAsked) {
        debugPrint('[CallNotifier] forced mute holds — the record\'s unmuted value is not applied');
        return;
      }
      _clearForcedMute();
    }
    _applyMute(muted);
  }

  void _applyMute(bool muted) {
    _callService.setMuted(muted);
    state = state.copyWith(isMuted: _callService.isMuted);
  }

  /// The mute applies to a call under way only — not to one ringing (CallKit
  /// shows no Mute there) or over.
  static bool _muteFollowsSystem(CallStatus status) =>
      status == CallStatus.outgoing ||
      status == CallStatus.connecting ||
      status == CallStatus.active;

  /// The system call record of the current call, read from the plugin now —
  /// its id is the call id on both platforms (design §8). Null with no live
  /// record (the call is over in the plugin), a window the app closed or a
  /// stray one.
  Future<String?> _currentCallWindow() async {
    final ckm = _callKitManager;
    final callId = state.callId;
    if (ckm == null || callId == null) return null;
    List<SystemCallWindow> windows;
    try {
      windows = await ckm.systemCallWindows();
    } catch (e) {
      debugPrint('[CallNotifier] system call windows unreadable (${e.runtimeType})');
      return null;
    }
    if (!mounted || state.callId != callId) return null;
    final target = callId.toLowerCase();
    for (final w in windows) {
      if (_isAppClosed(w.windowId) || _strayCallKitIds.contains(w.windowId)) continue;
      if (w.windowId.toLowerCase() == target) return w.windowId;
    }
    // A record with no system UI (iOS V3: CallKit refused the report) is not
    // listed as a window but still holds the call's mute and route.
    if (state.inAppIncoming || _inAppCallId == callId) return target;
    return null;
  }

  /// Whether [windowId] is the current call's record (its id is the call id).
  bool _isCurrentCallId(String windowId) {
    final callId = state.callId;
    if (callId == null) return false;
    return windowId.toLowerCase() == callId.toLowerCase();
  }

  /// F5-07: whether a value of the current call with record [seq] is not
  /// older than the last one applied ([mute] or route); taken as applied.
  bool _takeSeq(int seq, {required bool mute}) {
    final callId = state.callId;
    if (callId == null) return false;
    if (_systemSeqCallId != callId) {
      _systemSeqCallId = callId;
      _muteSeq = -1;
      _routeSeq = -1;
    }
    if (mute) {
      if (seq < _muteSeq) return false;
      _muteSeq = seq;
    } else {
      if (seq < _routeSeq) return false;
      _routeSeq = seq;
    }
    return true;
  }

  /// The system call muted or unmuted a record (its own UI, or the result of
  /// [toggleMute]). Only the current call's record moves the call's mute; a
  /// ringing call, a call over, any other record and an older value (seq)
  /// are ignored. Nothing about the record is logged.
  Future<void> _onSystemMute(CallKitMuteEvent event) async {
    if (!_muteFollowsSystem(state.status)) return;
    if (!await _isCurrentCallRecord(event.windowId)) {
      debugPrint('[CallNotifier] mute of another call ignored');
      return;
    }
    if (!_muteFollowsSystem(state.status) || !_takeSeq(event.seq, mute: true)) return;
    _applySystemMute(event.muted);
  }

  /// Whether [windowId] is the current call's record: its id, or the record
  /// the plugin lists for the call. Never one the app closed or a stray one.
  Future<bool> _isCurrentCallRecord(String windowId) async {
    if (_isAppClosed(windowId) || _strayCallKitIds.contains(windowId)) return false;
    if (_isCurrentCallId(windowId)) return true;
    final callId = state.callId;
    final window = await _currentCallWindow();
    return mounted &&
        state.callId == callId &&
        window != null &&
        window.toLowerCase() == windowId.toLowerCase();
  }

  /// Take the record's mute for the current call — a Mute pressed on the
  /// system UI while the call was not yet connecting (its event ignored then)
  /// still holds. Run as the call connects, comes up and at resume.
  Future<void> _syncMuteFromSystem() async {
    final ckm = _callKitManager;
    final callId = state.callId;
    if (ckm == null || callId == null) return;
    final window = await _currentCallWindow();
    if (window == null) return;
    final muted = await ckm.systemMuted(window);
    if (muted == null || !mounted || state.callId != callId || !_muteFollowsSystem(state.status)) return;
    // Applied always, not only when it differs: the service's mute and the
    // button are set from the record as the call connects (F5-01).
    if (!_takeSeq(muted.seq, mute: true)) return;
    _applySystemMute(muted.muted);
  }

  /// The Speaker button (design §7.5): the route is the system call's —
  /// asked of the plugin (iOS: the audio session's output, Android: the
  /// Telecom call's endpoint); the button follows the route event that comes
  /// back ([_onSystemRoute]). No record or refused: nothing changes.
  Future<void> toggleSpeaker() async {
    // As toggleMute: a tap on the ended screen does nothing (F5-01).
    if (!_muteFollowsSystem(state.status)) return;
    final ckm = _callKitManager;
    final callId = state.callId;
    if (ckm == null || callId == null) return;
    final window = await _currentCallWindow();
    if (!mounted || state.callId != callId || window == null) return;
    if (!await ckm.setSpeaker(windowId: window, on: !state.isSpeakerOn)) {
      debugPrint('[CallNotifier] the system call refused the speaker change');
    }
  }

  /// The record's route changed — the current call's only, never an older
  /// value (seq).
  Future<void> _onSystemRoute(CallKitRouteEvent event) async {
    if (!_muteFollowsSystem(state.status)) return;
    if (!await _isCurrentCallRecord(event.windowId)) return;
    if (!_muteFollowsSystem(state.status) || !_takeSeq(event.seq, mute: false)) return;
    if (state.isSpeakerOn != event.speakerOn) {
      state = state.copyWith(isSpeakerOn: event.speakerOn);
    }
  }

  /// Take the record's route for the current call (connecting, active,
  /// resume).
  Future<void> _syncRouteFromSystem() async {
    final ckm = _callKitManager;
    final callId = state.callId;
    if (ckm == null || callId == null) return;
    final window = await _currentCallWindow();
    if (window == null) return;
    final route = await ckm.systemRoute(window);
    if (route == null || !mounted || state.callId != callId || !_muteFollowsSystem(state.status)) return;
    if (!_takeSeq(route.seq, mute: false)) return;
    if (state.isSpeakerOn != route.speakerOn) {
      state = state.copyWith(isSpeakerOn: route.speakerOn);
    }
  }

  // ---------------------------------------------------------------------------
  // Service event → state reflection
  // ---------------------------------------------------------------------------

  void _onServiceEvent(CallServiceEvent event) {
    debugPrint('[CallNotifier] service ${event.status} (was ${state.status})');
    switch (event.status) {
      case CallServiceStatus.idle:
        // Defense in depth: CallService currently never _emit(idle) — the
        // terminal emit is `ended`, after which `_status` is reassigned to
        // idle internally.
        _clearForcedMute();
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
        _inAppCallId = null;
        _strayCallKitIds.clear();
        _systemWindowLabels.clear();
        // A window a push raised for THIS call before the invite was read is
        // named now (its id is the call id — never "the last window shown",
        // which may be another account's call).
        if (event.callId != null) unawaited(_labelWindowOf(event.callId!));
        // Design 2026-12-18 §6.1: the call is reported to the plugin on both
        // platforms. iOS: the socket invite reports the same call id a PushKit
        // report may have raised already — the plugin merges them (no second
        // window, no PushKit throttling); a CallKit refusal leaves the in-app
        // screen as the only incoming UI (V3, [_raiseSystemIncoming]).
        // Android: every path reports it; an FCM window of the same id is
        // the same record (Z-fix).
        //
        // Phase I (§25): an accept of this window's pending invite in progress
        // already holds the answered record — it is not reported again.
        //
        // 2026-11-23: raised anonymous like every other path, then named
        // (setting on) — the name lives in plugin memory only.
        final cm = _callKitManager;
        final cid = event.callId;
        if (cid != null &&
            !_voipResumeNonces.contains(cid.toLowerCase()) &&
            cm != null &&
            event.remoteSnowchatId != null) {
          unawaited(_raiseSystemIncoming(cid));
        }
        break;

      case CallServiceStatus.connecting:
        state = state.copyWith(
          status: CallStatus.connecting,
          callId: event.callId,
          remoteSnowchatId: event.remoteSnowchatId,
        );
        unawaited(_syncMuteFromSystem());
        unawaited(_syncRouteFromSystem());
        break;

      case CallServiceStatus.active:
        state = state.copyWith(
          status: CallStatus.active,
          // The first time the call came up: ICE reports connected, then
          // completed (and connected again after a recovery) — each is an
          // `active`, and each restarted the call's clock at 00:00.
          callStartedAt: state.callStartedAt ?? DateTime.now(),
        );
        unawaited(_syncMuteFromSystem());
        unawaited(_syncRouteFromSystem());
        break;

      case CallServiceStatus.ended:
        // V1.0.1: missed-call system message (callee side only, timeout limited).
        // Capture prev before state is .copyWith'd to .ended.
        final prevStatus = state.status;
        final prevPeer = state.remoteSnowchatId;
        final prevPeerName = state.remoteDisplayName;
        // Phase E-1 / SC-36: close the system window of THIS call — its id is
        // the call id (design §8) — and whatever window the plugin still holds
        // for that id. Never "the last window shown" (it may be another
        // account's ringing call). Each close is marked app-closed: its end /
        // decline event is not a user's decline.
        final endingIds = <String>{};
        if (state.callId != null && state.callId!.isNotEmpty) {
          endingIds.add(state.callId!);
        }
        if (event.callId != null && event.callId!.isNotEmpty) {
          endingIds.add(event.callId!);
        }
        _systemWindowLabels.clear();
        _clearForcedMute();
        // I-1: the takes of this call's windows are done with.
        for (final id in endingIds) {
          _forgetTake(id.toLowerCase());
        }
        // v214 (2026-05-03): the cached last-shown window goes too.
        _callKitManager?.clearLastShownIncomingId();
        // Design §8.1: each record ends with the call's cause (the plugin
        // shows it — declined, missed, failed); a busy end keeps the record
        // up while its tone plays (D-25, systemEndDelay).
        for (final id in endingIds) {
          _closeSystemWindow(id, cause: event.endCause, delay: event.systemEndDelay);
        }
        final endedCallId = event.callId ?? state.callId;
        if (endedCallId != null) {
          unawaited(_closeRemainingWindowsOf(endedCallId, endingIds,
              cause: event.endCause, delay: event.systemEndDelay));
        }
        // V1.0.1: trigger missed-call system message.
        // Condition: callee was in incoming state and call ended for any
        // reason other than self-decline (declined) = a missed call.
        //  - timeout: the ring ran out (the plugin's 35 s, the app's 40 s)
        //  - ended:   caller hung up while it rang (most common in practice)
        //  - failed/offline: system reasons preventing pickup
        //  - declined: user pressed decline → already aware, no message
        //  - busy (P4 review M-1): the plugin held another call and this one
        //    was answered busy — like an invite that arrives during a call,
        //    nothing is kept
        // (A call_end with no bound call — the narrowed Fix B — adds its row
        // through _onUnboundEnd.)
        if (prevStatus == CallStatus.incoming &&
            event.endedReason != 'declined' &&
            event.endedReason != 'busy' &&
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

  /// Phase E-1: handle user actions from system UI (lockscreen / notification
  /// panel) — the plugin's records, mapped by CallKitManager (design §8.1):
  /// accept / decline / ended / timeout / reset. By policy, localAlwaysRelay
  /// must be read from settings at the call site, so the default here is
  /// false — system UI accept is an emergency fast-path, which is acceptable.
  /// If the user has always-relay turned on in settings, the main acceptCall
  /// preserves it via OR.
  ///
  /// §8.1 acknowledge timing: an end is acknowledged once it was handled —
  /// dropped (an app-closed or stray window, another call's), or its call_end
  /// sent / its call ended here. A notifier that cannot handle it (the idle
  /// placeholder, the sealed sender not ready) leaves it unacknowledged: the
  /// plugin keeps the record, and the real notifier reads it when it is built
  /// ([_consumeUnhandledEnds]).
  void _onCallKitEvent(CallKitEvent event) {
    // Review round 7: the closing of the container's records for an account
    // change runs first; an event that comes meanwhile is handled after it —
    // and then refused, like every event after that close (R7-3: never
    // fetched, read or answered).
    final fence = _endLedger.accountFence;
    if (fence != null) {
      unawaited(fence.then((_) {
        if (mounted) _onCallKitEvent(event);
      }));
      return;
    }
    if (_endLedger.closedForAccountChange) {
      _refuseAfterAccountChange(event);
      return;
    }
    final isEnd = event.action != CallKitAction.accept;
    final windowKey = event.callId.toLowerCase();
    // A replayed end of one already in hand (the records read at construction
    // beside the live event, an event the facade replays after a drop) is not
    // handled twice — also not by a notifier built while this end's
    // acknowledgement waits for its call_end (device test P4 review 3, R3-3:
    // a second call_end, a second pending fetch). The facade keeps the ends
    // in hand, one per engine (CallKitManager.takeEnd).
    if (isEnd && !(_callKitManager?.takeEnd(windowKey) ?? true)) return;
    // V3: events of a stray CallKit window (see _onWindowShown) — closing
    // it fires its own end event — never touch the current call.
    if (_strayCallKitIds.contains(event.callId)) {
      debugPrint('[CallNotifier] stray CallKit event ignored');
      if (isEnd) _ackEnd(event.callId);
      return;
    }
    // SC-36 / SC-43: the app closed this window (narrowed Fix B, a caller's
    // cancel, a ring timeout, the end of its call). The plugin reports that
    // close with the app's cause — it is not the user's: no call_end
    // (declined) goes out, no accept resumes.
    if (_isAppClosed(event.callId)) {
      debugPrint('[CallNotifier] event of an app-closed window ignored');
      if (isEnd) _ackEnd(event.callId);
      return;
    }
    // Review round 6 (R6-3): the same, engine-wide — a record a pending path
    // ends itself (L-2: an accept that waited too long for the passcode; the
    // path sends its own call_end and closes the record), whichever notifier
    // started it: its end is that path's, not a second one to answer. The
    // acknowledgement waits for the path's held call_end (the facade's rule).
    if (_endLedger.isAppClosed(windowKey) || _endLedger.pendingRunning(windowKey)) {
      debugPrint('[CallNotifier] event of a window a pending path ends ignored');
      if (isEnd) _ackEnd(event.callId);
      return;
    }
    // DR-1: a window declined or ended (by the user or the system ringer)
    // takes its waiting accept with it.
    if (isEnd) _cancelDeferredAcceptOf(event.callId);
    // DR-8 (P4 review F-2): whether the user answered the record is the
    // plugin's own word (CallEnded.answered, kept with the record and its
    // tombstone) — not what this notifier happened to hear: an accept heard by
    // an earlier notifier (the idle placeholder, one before a rebuild) counts
    // the same. A record that only rang and was ended by something else is
    // never a decline; the plugin's end of an answered one is the user's end.
    final answered = event.answered;
    debugPrint('[CallNotifier] CallKit ${event.action} (state ${state.status})');

    // Phase I (§25): pending path — the call is not read here (state idle):
    // a window the FCM background isolate or PushKit raised, answered or
    // ended before this isolate read its invite (also an Android cold
    // decline: the record is a tombstone already, design §7.4). Round 2
    // (dynamic N-2): also while the call before shows its ended screen (~3 s,
    // CallService idle already) — another call's window answered then is
    // that call's accept, not a stale event: dropping it left the system
    // call answered with nothing behind it.
    final unreadHere = state.status == CallStatus.idle ||
        (state.status == CallStatus.ended &&
            _callService.status == CallServiceStatus.idle &&
            state.callId?.toLowerCase() != windowKey);
    if (unreadHere && _voipNoncePattern.hasMatch(windowKey)) {
      switch (event.action) {
        case CallKitAction.accept:
          final ref = _ref;
          // Check whether SealedSender/CallSignaling is initialized — in PIN
          // locked state callSignalingProvider is null so decrypt fails.
          if (!_canTake || _readySignaling() == null) {
            // _IdleCallNotifier or SealedSender not initialized (PIN locked).
            // Stash nonce in static + keep the system call up (no dismiss).
            // User unlocks PIN → SealedSender init → callProvider rebuild →
            // real CallNotifier ctor resumes the pending nonce (see ctor).
            CallNotifier.rememberPendingNonce(windowKey, account: _hostedAccount?.call());
            return;
          }
          final relay = ref?.read(settingsProvider).callAlwaysRelay ?? false;
          // SC-37: with "Require PIN for calls" on and the app locked, the
          // accept goes on once the lock opens.
          unawaited(_acceptWhenUnlocked(windowKey, () {
            unawaited(acceptPendingVoipCall(
              nonce: windowKey,
              localAlwaysRelay: relay,
            ));
          }));
          return;
        case CallKitAction.decline:
          // 2026-05-04: the user's decline is answered — the envelope is
          // fetched and decrypted to learn the caller, who gets call_end
          // (declined) at once instead of ringing until its timeout.
          _declinePendingEnd(windowKey, 'declined', coldDecline: true);
          return;
        case CallKitAction.timeout:
          // A ring timeout (no user action) is answered only to a vouched
          // caller (SC-43).
          _declinePendingEnd(windowKey, 'timeout');
          return;
        case CallKitAction.reset:
          // D-22 as one rule (P4 review F-3): a reset of an answered call is
          // its failure — the caller is told; one that only rang is its ring
          // timeout — the same path and peer rule as a timeout.
          _declinePendingEnd(windowKey, answered ? 'failed' : 'timeout');
          return;
        case CallKitAction.ended:
          // DR-8: the user ended a window they answered — its caller is told
          // (as a decline did before; N-6: the system call's failure of it is
          // told as 'failed'). A window that only rang was ended by something
          // else: nothing to send — an invite read later finds the record
          // ended and ends the call under the ring-timeout rule
          // (_raiseSystemIncoming).
          if (answered) {
            _declinePendingEnd(windowKey, event.cause == CallKitEndCause.failed ? 'failed' : 'declined');
            return;
          }
          _dropPendingNonceOf(windowKey);
          _ackEnd(windowKey);
          return;
      }
    }

    // A window's id is its call id (design §8, P4 review F-1): an event for
    // another id is another call's. SC-36: an accept on a window that is not
    // this call's takes that window's own invite path and never accepts the
    // bound call.
    final current = state.callId;
    if (current == null || current.toLowerCase() != windowKey) {
      if (event.action == CallKitAction.accept &&
          state.status == CallStatus.incoming &&
          current != null) {
        _acceptOtherWindow(event.callId);
        return;
      }
      // The user declined another call's window while this call is up: that
      // window's own caller is told (its pending invite path), not this call.
      if (event.action == CallKitAction.decline &&
          _voipNoncePattern.hasMatch(windowKey)) {
        unawaited(_declinePendingVoip(windowKey, 'declined', end: (coldDecline: false)));
        return;
      }
      debugPrint('[CallNotifier] stale CallKit event ignored');
      if (isEnd) _ackEnd(event.callId);
      return;
    }
    switch (event.action) {
      case CallKitAction.accept:
        if (state.status == CallStatus.incoming) {
          // SC-37 (I-1 §3.4): this call's invite was read before the answer
          // (ring-time prefetch, or the socket) — the accept still waits for
          // the passcode when the setting asks for it. iOS: CallService waits
          // for this call's audio activation by id (no awaiter to prepare).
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
        return;
      case CallKitAction.decline:
        if (state.status == CallStatus.incoming) {
          unawaited(declineCall().whenComplete(() => _ackEnd(event.callId)));
          return;
        } else if (state.status != CallStatus.idle) {
          unawaited(endCall().whenComplete(() => _ackEnd(event.callId)));
          return;
        }
      case CallKitAction.ended:
        // N-6 (round 2): the cause the plugin gives — a failure of the system
        // call is told as one, never as the user's decline or end.
        final failed = event.cause == CallKitEndCause.failed;
        if (state.status == CallStatus.incoming) {
          // DR-8: a record the user answered (its accept may wait for the
          // passcode) and then ended is the user's end ('declined'; 'failed'
          // when the system call failed it). Round 2 (N-2 / R2-2): a ringing
          // record ended by something else (the system call failed it — e.g.
          // CallKit refused the report as a known UUID) is not a decline, but
          // the call cannot ring without it: it ends here under the
          // ring-timeout rule — never left "incoming" with nothing showing it.
          final reason = answered ? (failed ? 'failed' : 'declined') : 'timeout';
          unawaited(_declineRinging(event.callId, reason).whenComplete(() => _ackEnd(event.callId)));
          return;
        } else if (state.status != CallStatus.idle) {
          final end = failed && state.status != CallStatus.ended
              ? _callService.endCall(reason: 'failed')
              : endCall();
          unawaited(end.whenComplete(() => _ackEnd(event.callId)));
          return;
        }
      case CallKitAction.timeout:
        if (state.status == CallStatus.incoming) {
          // V1.0.1: declineCall with reason='timeout' → CallNotifier's
          // ended case triggers missed-call system message insert
          // (callee side, 5min TTL).
          unawaited(declineCall(reason: 'timeout').whenComplete(() => _ackEnd(event.callId)));
          return;
        }
      case CallKitAction.reset:
        // D-22 as one rule (design 2026-12-18 §8.1, P4 review F-3): the
        // system's call service reset ended the record — the call cannot go on
        // without it and ends here too. An answered, active or outgoing call
        // is a failure the peer is told of (call_end failed); a call that only
        // rang is handled exactly as its ring timeout (told only to a vouched
        // caller, SC-43).
        if (state.status == CallStatus.incoming) {
          unawaited(declineCall(reason: answered ? 'failed' : 'timeout')
              .whenComplete(() => _ackEnd(event.callId)));
          return;
        } else if (state.status != CallStatus.idle && state.status != CallStatus.ended) {
          unawaited(_callService.endCall(reason: 'failed').whenComplete(() => _ackEnd(event.callId)));
          return;
        }
    }
    _ackEnd(event.callId);
  }

  /// The end of a window whose invite is unread here (state idle): answered
  /// to its caller with [reason] through the pending invite
  /// ([_declinePendingVoip] — 'timeout' only to a vouched caller), then
  /// acknowledged. A notifier that cannot read the invite (the idle
  /// placeholder, the sealed sender not ready) leaves the end unacknowledged:
  /// the plugin keeps the record — with its answered flag — and the notifier
  /// that can reads it ([_consumeUnhandledEnds]).
  void _declinePendingEnd(String windowKey, String reason, {bool coldDecline = false}) {
    _dropPendingNonceOf(windowKey);
    if (!_canTake || _readySignaling() == null) {
      // Given back for the next notifier of this container — of its account
      // only (review round 7: the container restarts for another account,
      // and a container closed for that acknowledges it instead).
      _callKitManager?.releaseEnd(windowKey);
      return;
    }
    unawaited(_declinePendingVoip(windowKey, reason, end: (coldDecline: coldDecline)));
  }

  /// A pending window's end was handled (its call_end sent, or nothing to
  /// send): acknowledged, and after a decline that started the app (Android
  /// cold decline) the app goes back (§7.4). Engine-safe (review round 5): it
  /// touches only the facade and the current session, so a path that
  /// outlived its notifier runs it too.
  void _afterPendingEnd(String windowKey, {bool coldDecline = false}) {
    _ackEnd(windowKey);
    if (coldDecline) unawaited(_afterColdDecline(windowKey));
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

      // Step 3: the call bound now must be this window's call (a window's id
      // is its call id, design §8).
      final bound = _callService.callId;
      if (_callService.status != CallServiceStatus.incoming ||
          bound == null ||
          bound.toLowerCase() != key) {
        debugPrint('[CallNotifier] accepted window: its call is not the one '
            'ringing here — closed');
        _closeSystemWindow(nonce);
        if (_callService.status == CallServiceStatus.idle &&
            state.status != CallStatus.idle) {
          state = const CallState.idle();
        }
        return;
      }
      // The push-raised window is anonymous; name it now that the invite is
      // decrypted.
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

  /// I-1: whether this notifier can fetch pending invites (the real one: the
  /// provider gives it the session readers; a test gives its own) — the idle
  /// placeholder cannot.
  bool get _canTake => _takePendingEnvelopes != null;

  /// I-1: the signaling a pending invite is read with — null while this
  /// isolate's sealed sender is not ready (app passcode not entered, BFU) or no
  /// account is signed in. Review round 5: always the CURRENT provider build's
  /// (callSessionNowProvider), also for a notifier disposed since — never one
  /// captured with it, which a sign-in state flip disposes together with it.
  CallSignaling? _readySignaling() => _pendingSignaling?.call();

  /// Review round 6 (R6-1): the account the current session is signed in as
  /// (CallSessionNow.account) — null while signed out, or with no reader.
  String? _currentAccount() => _sessionAccount?.call();

  /// Review round 7 — the one account check of the call path. One provider
  /// container hosts one account for its whole life, so everything this
  /// container's ledger and plugin records hold is that account's. A step may
  /// fetch, read a vouch, remember an end or send only with a session of that
  /// account. Refused (fails closed) when the container is closed for an
  /// account change, or when a session exists (a signaling, or a token) and
  /// its account is unknown (a token that names none — R7-4), or the
  /// container's account is unknown, or they differ. Not refused while signed
  /// out (no session: nothing can be fetched or sent — the step parks or
  /// releases). A notifier given neither reader (a test that models no
  /// account) checks only the closed container.
  bool _accountRefused() {
    if (_endLedger.closedForAccountChange) return true;
    if (_hostedAccount == null && _sessionAccount == null) return false;
    final session = _currentAccount();
    if (session == null && _readySignaling() == null) return false;
    final hosted = _hostedAccount?.call();
    return hosted == null || session == null || session != hosted;
  }

  /// Review round 7: whether a stashed accept was stashed for another
  /// container's account than this one's — or for an unknown one (fails
  /// closed). A notifier given no account reader (tests) resumes any.
  bool _stashedElsewhere(({String nonce, String? account}) pending) {
    if (_hostedAccount == null && _sessionAccount == null) return false;
    final hosted = _hostedAccount?.call();
    return hosted == null || pending.account != hosted;
  }

  /// Review round 7 (R7-3): [event] reached this notifier after the container
  /// was closed for an account change (an event deferred behind the close
  /// included) — refused: an accept closes its window, an end is taken and
  /// acknowledged, its facts dropped; nothing is fetched, read or sent.
  void _refuseAfterAccountChange(CallKitEvent event) {
    final key = event.callId.toLowerCase();
    debugPrint('[CallNotifier] event after the account change\'s close — closed and acknowledged, nothing sent');
    if (event.action == CallKitAction.accept) {
      _closeSystemWindow(event.callId);
      return;
    }
    if (_callKitManager?.takeEnd(key) ?? false) {
      _endLedger.forgetFacts(key);
      _ackEnd(event.callId);
    }
  }


  /// Review round 5: the CallService of the current provider build (null while
  /// none is) — what the pending path declines, checks and marks at each step.
  /// A test that gives no reader has only this notifier's own.
  CallService? _sessionCallService() {
    final current = _pendingCallService;
    return current != null ? current() : _callService;
  }

  /// I-1: GET /calls/pending/:id — the envelopes in send order, or null when
  /// the server answered 410 (expired or already taken). Other failures throw.
  Future<List<String>?> _fetchPendingEnvelopes(String windowId) {
    final given = _takePendingEnvelopes;
    if (given == null) throw StateError('no pending invite source');
    return given(windowId);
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
  ///
  /// Review round 5 (decision 3): the invite's caller and call id are kept by
  /// the take as they are read, before the dispatch ([_Take.invite]) — a
  /// signaling disposed meanwhile (the sign-in state flipped while the take
  /// ran) still hands them over; they go to the engine's ledger
  /// ([_keepTakeFacts]): the server's list is taken, and the window's end can
  /// still be answered from them by whichever notifier handles it.
  ///
  /// Review round 7: a session that is not the container's account fetches
  /// and reads nothing ([_accountRefused] — GET /calls/pending of the
  /// container's account's call with another account's token would tell the
  /// server they are one device), before the fetch and again before the read.
  /// Whatever invite the take read is kept in the engine's ledger with its
  /// session (dynamic R6-2): the window's end is answered from it once that
  /// session is gone.
  Future<_Take> _runTake(String key) async {
    final fence = _endLedger.accountFence;
    if (fence != null) await fence;
    final signaling = _readySignaling();
    if (signaling == null) return const _Take(_TakeOutcome.failed);
    if (_accountRefused()) {
      debugPrint('[CallNotifier] not this container\'s account — the window\'s invite is not fetched');
      return const _Take(_TakeOutcome.gone);
    }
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
    if (_accountRefused()) {
      debugPrint('[CallNotifier] not this container\'s account — the fetched invite is not read');
      return const _Take(_TakeOutcome.gone);
    }
    PendingInvite? invite;
    try {
      for (final envelope in envelopes) {
        await signaling.injectEnvelope(envelope, onRead: (event) {
          invite ??= _inviteFacts(event, session: signaling);
        });
      }
      await _callService.remoteEventsSettled();
    } catch (e) {
      // Taken on the server, so there is nothing to fetch again.
      debugPrint('[CallNotifier] pending invite unreadable (${e.runtimeType})');
      final take = _Take(_TakeOutcome.gone, invite: invite);
      _keepTakeFacts(key, take);
      return take;
    }
    final bound = _callService.status == CallServiceStatus.incoming
        ? _callService.callId
        : null;
    final take = bound == null
        ? _Take(_TakeOutcome.gone, invite: invite)
        : _Take(_TakeOutcome.bound, callId: bound, invite: invite);
    _keepTakeFacts(key, take);
    return take;
  }

  /// Review round 5: the caller and call id a read event of type call_invite
  /// carries, or null. Review round 6: for a take, with the [session] it was
  /// dispatched into.
  static PendingInvite? _inviteFacts(CallSignalingEvent event, {Object? session}) {
    if (event.type != 'call_invite') return null;
    final callId = event.data['callId'];
    if (callId is! String || callId.isEmpty) return null;
    return PendingInvite(caller: event.senderSnowchatId, callId: callId, session: session);
  }

  /// Review round 6 (dynamic R6-2): every invite a window's take read goes to
  /// the engine's ledger (memory only, CallEndLedger.inviteTtl, gone with the
  /// end's acknowledgement), whether or not its session is still current: the
  /// server's list is taken, and if the session is torn down before the user
  /// ends the window (a sign-in state flip after the take, not only during
  /// it) these facts are the only way to answer the end. While the session
  /// that read them is the current one, its CallService handled the invite by
  /// its own rules and the facts are not used ([PendingInvite.dispatchedInto]).
  void _keepTakeFacts(String key, _Take take) {
    final invite = take.invite;
    if (invite != null) _endLedger.rememberInvite(key, invite);
  }

  /// I-1 (design 2026-12-13-i1-ringing-caller-name §3.1): a system call
  /// window that rings unread gets its invite fetched and read now, before
  /// the user answers — the call goes `incoming` and the existing naming
  /// (_labelWindowOf → _labelSystemCallWindow) names the window while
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
      // Round 2 (N-3): every live incoming record — a V3 one (CallKit refused
      // the push's report; no CallShown, no window) is read the same way, so
      // the app can ring it on its own screen and end it under the
      // ring-timeout rule.
      List<SystemCallWindow> windows;
      try {
        windows = await ckm.liveIncomingRecords();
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
  /// Round 2 (N-3): every live incoming record, systemUi or not — a record the
  /// push reported and CallKit refused (V3) raises no CallShown and is no
  /// window, and these triggers are the only way its invite is read.
  Future<void> _prefetchRingingWindows() async {
    final ckm = _callKitManager;
    if (ckm == null || !_canTake || state.status != CallStatus.idle) return;
    final fence = _endLedger.accountFence;
    if (fence != null) {
      await fence;
      if (!mounted || state.status != CallStatus.idle) return;
    }
    if (_accountRefused()) return;
    List<SystemCallWindow> windows;
    try {
      windows = await ckm.liveIncomingRecords();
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
  ///
  /// This entry has no plugin end in hand (L-2: the accept that waited too
  /// long, whose record is still up) — the window is closed in every case.
  /// The ends taken from the facade go [_declinePendingVoip] with [_EndInHand].
  Future<void> declinePendingVoipCall({
    required String nonce,
    required String reason,
  }) =>
      _declinePendingVoip(nonce, reason);

  /// [declinePendingVoipCall]'s work; [end]: the plugin's end of the window,
  /// taken from the facade (CallKitManager.takeEnd) — this path then owns it
  /// until it is acknowledged ([_afterPendingEnd], once the call_end settled),
  /// released (its invite unknown and no session to read it with: the next
  /// real notifier handles it) or parked (its invite known, no session to
  /// answer with: the next real notifier answers it — [_resumeParkedEnds]).
  ///
  /// P4 review round 2 (N-2(b)): the invite of this window may bind here while
  /// this runs (the socket delivers it during the fetch). That call is this
  /// path's to end: the report of it leaves it alone (the engine's running
  /// mark, CallEndLedger.pendingRunning — review round 5: engine-wide, so a
  /// notifier built meanwhile sees it too), and after each await a call bound
  /// for the window is declined as the call it is (CallService.declineCall —
  /// the same reason and vouch rule) instead of answering the pending invite —
  /// one call_end, and the bound call does not stay "incoming". Once the
  /// pending invite was answered here, the current CallService remembers its
  /// call as ended (rememberEndedElsewhere): a copy of the invite that comes
  /// later does not ring or draw a second call_end.
  Future<void> _declinePendingVoip(String nonce, String reason, {_EndInHand? end}) async {
    final key = nonce.toLowerCase();
    if (!_canTake) {
      _closeSystemWindow(nonce);
      if (end != null) _afterPendingEnd(key, coldDecline: end.coldDecline);
      return;
    }
    // I-1: marked closed before anything else, so a ring-time prefetch does
    // not start on this window now (it checks before its take, which starts
    // in the same turn); the window is closed at the end in every case, with
    // the cause of [reason] (L-2: a live record — an accept that waited too
    // long — ends as unanswered).
    if (mounted) _markAppClosed(nonce);
    final ledger = _endLedger;
    // Review round 6 (R6-3): with no end in hand (L-2) this path ends a live
    // record itself — marked engine-wide like its running mark, so the
    // record's end event is dropped by whichever notifier hears it (a notifier
    // built during a sign-in state flip included): one call_end.
    if (end == null) ledger.markAppClosed(key);
    ledger.startPending(key);
    _PendingExit exit;
    try {
      exit = await _runPendingEnd(nonce, key, reason, end);
    } catch (e) {
      debugPrint('[CallNotifier] declined window: ${e.runtimeType} — closed');
      _closeSystemWindow(nonce, cause: _closeCauseOf(reason));
      exit = const _PendingExit.handled();
    } finally {
      ledger.finishPending(key);
    }
    if (end == null) return;
    switch (exit.kind) {
      case _PendingExitKind.handled:
        _afterPendingEnd(key, coldDecline: end.coldDecline);
      case _PendingExitKind.sent:
        // Not awaited (2026-12-15): with no connection the call_end waits for
        // one, and the window closed already. Acknowledged once it settled
        // (§8.1 — the facade waits for the held send too).
        unawaited(exit.sent!.whenComplete(() => _afterPendingEnd(key, coldDecline: end.coldDecline)));
      case _PendingExitKind.released:
        // Given back to this container's next notifier — of its account only
        // (review round 7; a closed container acknowledges it instead).
        _callKitManager?.releaseEnd(key);
      case _PendingExitKind.parked:
        ledger.park(key, (reason: reason, coldDecline: end.coldDecline));
    }
  }

  /// The plugin's end cause of a window closed by the pending path.
  static CallEndCause _closeCauseOf(String reason) => switch (reason) {
        'timeout' => CallEndCause.unanswered,
        'declined' => CallEndCause.declinedByUser,
        'failed' => CallEndCause.failed,
        _ => CallEndCause.endedByApp,
      };

  /// The pending path's steps. Review round 5 (decisions 1-3): every step
  /// reads the call session current then — the CallService and the signaling
  /// of the current provider build ([_sessionCallService], [_readySignaling]),
  /// never this notifier's own (a sign-in state flip disposes the notifier,
  /// its CallService and its signaling together, and this path goes on past
  /// it: it owns the end it took). What it needs across such a rebuild lives
  /// in the engine's ledger ([_endLedger]): the invite facts a take or this
  /// fetch read, the running mark, the parked end. Never acknowledged
  /// without having sent the call_end, or decided under the rules (SC-43) not
  /// to send one.
  ///
  /// Review round 7 (the invariant): the end, and every fact in the ledger, is
  /// the container's account's. Before every fetch, vouch read, anti-replay
  /// mark and send the session must be of that account ([_accountRefused],
  /// fails closed): otherwise the facts are dropped, the window closes and
  /// the end is acknowledged with nothing fetched, read or sent — answering it
  /// would tell the server (and the caller, through the sealed sender
  /// certificate) that the two accounts are one device. Dynamic R6-2: facts a
  /// take kept are used whenever the session they were dispatched into is
  /// gone, also when the take had finished before the session was torn down.
  Future<_PendingExit> _runPendingEnd(
    String nonce,
    String key,
    String reason,
    _EndInHand? end,
  ) async {
    final closeCause = _closeCauseOf(reason);
    final ledger = _endLedger;
    // The window's call bound now in the current session (by a take or by the
    // socket): it is declined as the call it is, its window closing with it.
    bool boundHere() {
      final service = _sessionCallService();
      final bound = service?.callId;
      return service != null &&
          service.status == CallServiceStatus.incoming &&
          bound != null &&
          bound.toLowerCase() == key;
    }

    // Each exit after an await: the bound call, or else the window only.
    Future<_PendingExit> closeOnly() async {
      final service = _sessionCallService();
      if (service != null && boundHere()) {
        await service.declineCall(reason: reason);
      } else {
        _closeSystemWindow(nonce, cause: closeCause);
      }
      return const _PendingExit.handled();
    }

    // No session to read or answer with now (signed out, sealed sender not
    // ready): the window closes; an end in hand is parked when its invite is
    // known (the next session answers it), else released (the next real
    // notifier reads it — the pending list is still on the server). With no
    // end in hand there is nothing to keep: the window only closes.
    _PendingExit noSession() {
      _closeSystemWindow(nonce, cause: closeCause);
      if (end == null) return const _PendingExit.handled();
      return ledger.inviteOf(key) != null ? const _PendingExit.parked() : const _PendingExit.released();
    }

    // Review round 7: the session now may not act for the container's account
    // — nothing fetched, read, remembered or sent; the facts go, the window
    // closes, the end is acknowledged (handled).
    _PendingExit refuse() {
      debugPrint('[CallNotifier] pending end refused (not this container\'s account) — closed and acknowledged, nothing fetched or sent');
      ledger.forgetFacts(key);
      _closeSystemWindow(nonce, cause: closeCause);
      return const _PendingExit.handled();
    }

    if (_accountRefused()) return refuse();

    // I-1: the window's invite was (or is being) read by its take — the
    // ring-time prefetch or an accept. When that bound this window's call in
    // the current session, it is declined as the call it is
    // (CallService.declineCall: the timeout answers a vouched caller only,
    // D-3). The invite a take read is in the ledger with its session: answered
    // below from those facts when that session is gone (review round 5, R5-1;
    // review round 6, dynamic R6-2); a take that came to nothing only closes
    // the window. A take that failed before an answer was forgotten: the fetch
    // below asks again.
    final taking = _windowTakes[key];
    _Take? take;
    if (taking != null) {
      take = await taking;
      if (_accountRefused()) return refuse();
      if (boundHere()) return await closeOnly();
    }
    final known = ledger.inviteOf(key);
    if (known != null) {
      if (_accountRefused()) return refuse();
      // Dispatched into the session current now: its CallService handled the
      // invite by its own rules (bound and ended, answered busy, dropped) —
      // the facts answer nothing.
      if (known.dispatchedInto(_readySignaling())) return await closeOnly();
    } else if (take != null && take.outcome != _TakeOutcome.failed) {
      return await closeOnly();
    }
    if (ledger.inviteOf(key) == null) {
      // The invite is read with the current session's sealed sender — without
      // it the one-shot pending list is not taken (nobody could read it).
      if (_readySignaling() == null) return noSession();
      if (_accountRefused()) return refuse();
      try {
        final envelopes = await _fetchPendingEnvelopes(key);
        // Taken for the container's account; a session of another reads nothing of it.
        if (_accountRefused()) return refuse();
        if (boundHere() || envelopes == null || envelopes.isEmpty) return await closeOnly();
        // parseEnvelope decrypts without dispatching — injectEnvelope would
        // run handleIncomingInvite and raise the system UI again (+233).
        final reader = _readySignaling();
        if (reader == null) {
          // Signed out during the fetch: the list is taken and cannot be read.
          debugPrint('[CallNotifier] declined window: session gone before the read — closed only');
          return await closeOnly();
        }
        PendingInvite? invite;
        for (final envelope in envelopes) {
          final parsed = await reader.parseEnvelope(envelope);
          if (parsed != null && parsed.type == 'call_invite') {
            invite = _inviteFacts(parsed);
            break;
          }
        }
        if (invite == null) {
          if (!boundHere()) debugPrint('[CallNotifier] declined window: no readable invite — closed only');
          return await closeOnly();
        }
        if (_accountRefused()) return refuse();
        // Kept with the engine: an answer that has to wait for a session
        // (parked) still knows whom to tell.
        ledger.rememberInvite(key, invite);
      } catch (e) {
        // 410 (expired / taken) or anything else: the window goes.
        debugPrint('[CallNotifier] declined window: ${e.runtimeType} — closed');
        return await closeOnly();
      }
    }
    final invite = ledger.inviteOf(key);
    if (invite == null) return await closeOnly();
    return _answerPendingInvite(nonce, key, reason, invite, boundHere, closeOnly, noSession, refuse);
  }

  /// The pending end's answer from what the invite says ([invite]): the
  /// call_end to its own caller with its own call id — SC-43: the rule and the
  /// vouch reader of the bound path (CallService.declineCall), one rule whether
  /// or not the invite was read before the end. Review round 7: the vouch
  /// read, the anti-replay mark and the send only with a session of the
  /// container's account ([_accountRefused] / [refuse]).
  Future<_PendingExit> _answerPendingInvite(
    String nonce,
    String key,
    String reason,
    PendingInvite invite,
    bool Function() boundHere,
    Future<_PendingExit> Function() closeOnly,
    _PendingExit Function() noSession,
    _PendingExit Function() refuse,
  ) async {
    try {
      final asked = _sessionCallService();
      if (asked == null || _readySignaling() == null) return noSession();
      // Never looked up in another account's vouch store.
      if (_accountRefused()) return refuse();
      final answer = !CallService.isAutomaticEndReason(reason) || await _vouchedCaller(asked, invite.caller);
      if (boundHere()) return await closeOnly();
      // The session current now (it may have changed during the vouch read).
      final service = _sessionCallService();
      final signaling = _readySignaling();
      if (service == null || signaling == null) return noSession();
      // The vouch read was an await — the account again, before the
      // anti-replay mark and the send.
      if (_accountRefused()) return refuse();
      // Synchronously with the send below: an invite read from here on is
      // dropped by the current CallService (anti-replay, its end told).
      service.rememberEndedElsewhere(invite.callId);
      final closeCause = _closeCauseOf(reason);
      if (!answer) {
        _closeSystemWindow(nonce, cause: closeCause);
        return const _PendingExit.handled();
      }
      // The end counts as handled once the call_end went (§8.1 — the pending
      // list is taken, so a second try could not read the invite again).
      final sent = signaling
          .sendSealedSignaling(
            recipientSnowchatId: invite.caller,
            eventType: 'call_end',
            innerPayload: {'callId': invite.callId, 'reason': reason},
          )
          .then<void>((_) {}, onError: (Object e) {
        debugPrint('[CallNotifier] declined window: call_end failed (${e.runtimeType})');
      });
      // Device test P4 review 3 (R3-1): held by the facade before the window
      // closes — a live record (an answer held for the passcode, L-2) raises
      // its own end on this close, and that end is acknowledged only once
      // this call_end settled, like every call_end CallService sends.
      _callKitManager?.holdEnd(key, sent);
      _closeSystemWindow(nonce, cause: closeCause);
      return _PendingExit.sent(sent);
    } catch (e) {
      debugPrint('[CallNotifier] declined window: ${e.runtimeType} — closed');
      return await closeOnly();
    }
  }

  /// Review round 5: the ends parked while no session could answer them
  /// ([_PendingExitKind.parked]) are this notifier's to answer — it is built
  /// because a session exists again (callProvider rebuilds with the
  /// CallService of a new signaling). They stay taken; each runs the pending
  /// path with its kept invite facts. Review round 7: only with a session of
  /// the container's account — otherwise a parked end is closed and
  /// acknowledged with nothing fetched, read or sent, its facts dropped.
  void _resumeParkedEnds() {
    if (!_canTake || _readySignaling() == null) return;
    final refused = _accountRefused();
    for (final (windowKey, parked) in _endLedger.takeParked()) {
      if (refused) {
        debugPrint('[CallNotifier] parked end refused (not this container\'s account) — closed and acknowledged, nothing sent');
        _endLedger.forgetFacts(windowKey);
        _closeSystemWindow(windowKey);
        _afterPendingEnd(windowKey);
        continue;
      }
      unawaited(_declinePendingVoip(windowKey, parked.reason, end: (coldDecline: parked.coldDecline)));
    }
  }

  /// SC-43: whether this user vouched for [caller] ([service]'s reader — the
  /// current session's); a failed read is no.
  Future<bool> _vouchedCaller(CallService service, String caller) async {
    try {
      return await service.isVouchedPeer(caller);
    } catch (e) {
      debugPrint('[CallNotifier] vouch unreadable (${e.runtimeType}) — not vouched');
      return false;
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
    _incomingShownSub?.cancel();
    _muteSub?.cancel();
    _routeSub?.cancel();
    _unboundEndSub.cancel();
    for (final t in _appClosedExpiry.values) {
      t.cancel();
    }
    _appClosedExpiry.clear();
    _cancelDeferredAccept();
    _socketSub?.cancel();
    for (final t in _windowTakeExpiry.values) {
      t.cancel();
    }
    _windowTakeExpiry.clear();
    _windowTakes.clear();
    // N-4: the V3 ring stops with its notifier. (A record kept up for its busy
    // tone still ends on its own timer — [_closeSystemWindow].)
    if (_ringerOn) {
      _ringerOn = false;
      unawaited(_inAppRinger?.stop());
    }
    if (_ref != null) {
      WidgetsBinding.instance.removeObserver(this);
    }
    super.dispose();
  }
}
