/// @file        call_service.dart
/// @description WebRTC P2P PeerConnection management + CallSignaling integration (Phase 8.2 §3.3)
///              DTLS-SRTP voice call + Sealed Sender signaling + Always Relay option.
///              Zero-Trace §23: explicit wipe of all fields on termination.
///              Phase J (§26): caller-side ringback and busy tone, played by the plugin on the system call.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-04-17
/// @lastUpdated 2026-12-30 (F-36: one end for a set-up that failed, caller and callee; F-37: connectDeadline; a set-up that outlives its call never touches the next one). Earlier 2026-12-22 (an unbound call_end is remembered for five minutes: its invite, opened later, does not ring). Earlier 2026-12-19 (device test P4, background end: every call_end in flight is held by the facade under its
///              call id until it settled — CallKitManager.holdEnd, registered before the call's record ends; every
///              acknowledgement of that record's end waits for it, the cleanup still does not (review round 3: the
///              registry moved from here — endSendSettled — to the facade, the one place that acknowledges ends).
///              Earlier: the system call through flutter_native_callkit
///              — design
///              Documentation/TO-DO/2026-12-18-native-callkit-design.md §8, §8.1: no audio_session or audioplayers
///              any more — iOS never activates the audio session itself (the fallback, the ringtone, the ringback's and
///              the cleanup's setActive are gone, D-2 / D-3), the ringback and the busy tone are the plugin's
///              (CallKitManager.playTone; D-25: the busy tone plays on the live record, which ends after it —
///              CallServiceEvent.systemEndDelay); no Helper.setSpeakerphoneOn and no speaker state here (the route is
///              the system call's — CallNotifier.toggleSpeaker); Android: flutter_webrtc's audioswitch is told to leave
///              mode / focus / route to Telecom at start and before each getUserMedia (configureCallAudio), the
///              outgoing call starts its system call before the microphone (both platforms; a refusal folds the
///              call, D-17); reportConnecting / reportConnected; the answer is acknowledged at acceptCall; the
///              iOS audio-activation wait is per call id (CallKitManager.audioSessionActivated); every end carries
///              its system end cause (CallServiceEvent.endCause, §8.1 table); incomingRingTimeout 65 → 40 s (the
///              plugin rings 35 s); the Android call foreground service hooks and wireNativeBridge are gone (the
///              plugin's call service and events replace them). P4 review: declineCall answers the automatic
///              reasons (timeout, busy) only to a vouched caller (isAutomaticEndReason — CallNotifier's pending
///              path uses the same rule and the same vouch reader, isVouchedPeer); a busy decline (the plugin holds
///              another call, M-1) ends quietly; endCall(reason) — D-22: a reset of a call under way tells the peer
///              'failed'; the busy tone's live record of the call before (D-25) is ended before a new outgoing call
///              starts (L-4, _endBusyTone); the per-activation timers are kept and cancelled in dispose (L-5).
///              P4 review round 2: every call this device ended is remembered as recently ended here
///              (_cleanup — the caller's own outgoing id too, R2-4): a late call_end for it adds no missed-call row
///              (_handleUnboundEnd) and a late copy of its invite does not ring; rememberEndedElsewhere — the pending
///              path's end of a call it never bound, whose late invite is dropped without a second call_end.
///              Earlier 2026-12-18 (a new call starts unmuted on its default route — _openCallScope resets the mute and
///              speaker a tap on the ended screen of the call before could leave, audit F5-01, design
///              Documentation/TO-DO/2026-12-18-native-callkit-design.md §8. Also setMuted: the mute the call should have, kept with no microphone yet and put on the
///              track when the microphone opens — CallNotifier sets it from the iOS CallKit mute, the source of truth
///              on a call with a CallKit window (design Documentation/TO-DO/2026-12-18-ios-callkit-mute-sync-design.md);
///              toggleMute is setMuted(!isMuted)). Earlier 2026-12-17 (Android: the call's foreground service — phoneCall + microphone, core/call/call_foreground.dart —
///              is asked for once the call has opened the microphone and let go in _cleanup; without it Android
///              silenced the call's microphone a few seconds after the user left the app and the peer heard nothing
///              (design Documentation/TO-DO/2026-12-17-android-call-mic-background-design.md). getUserMedia is
///              injectable for tests. Earlier the same day: diagnostics, debug/profile only: a media watch every 2 s — audio packets in and out, the
///              received audio's energy, the selected pair's bytes and its changes — for one-way audio with ICE
///              connected. Earlier the same day: §6.4a also when ICE connects while a restart attempt runs: the attempt decides when it
///              ends — its offer stays open, or with none the recovery ends. Earlier the same day: an unanswered
///              restart offer stays open until its answer — design 2026-12-17 §6.4a, device
///              test: a restart offer relayed to the peer's dead socket was lost, ICE came back on the old credentials,
///              and after the next network change the audio went one way until the deadline. The offer is sent again
///              as it is, never replaced, also on a connected call (no deadline then); an answer applies only while an
///              offer waits and never one with the current remote credentials to a restart; the answerer answers the
///              same restart offer again with the same answer. Diagnostics, debug/profile only: ICE diag lines at
///              connected / disconnected / failed with the recovery flags, and at the restart's steps).
///              Earlier the same day (a call that loses its network comes back — design 2026-12-17-call-reconnect-design:
///              continual gathering, and the candidates found mid-call sent to the peer in sealed ice_candidate
///              signals when both sides say so (iceTrickle in rtc_offer / rtc_answer; applied with addCandidate,
///              bound call only); restartIce() before every restart offer (the iceRestart constraint never
///              reached WebRTC), a restart offer that kept its ICE credentials is not sent; restart attempts only
///              with a signaling connection, one at once, a new one as soon as the connection comes back, unsent
///              ones not counted, the end 75 s after the break on both sides (iceRecoveryDeadline); a restart
///              offer with a newer one queued behind it is skipped; reconnectingEvents and the reconnect cue).
///              Earlier the same day (ICE restart diagnostics, debug/profile output only: at each step of an offer/answer
///              exchange the native signaling, gathering and connection states, whether the SDP's ICE credentials
///              changed from that side's previous SDP (never the value) and the kinds of candidates it carries; the
///              selected candidate pair's kinds when ICE connects — never an address). Earlier 2026-12-15 (call signals on a dropped socket — design
///              Documentation/TO-DO/2026-12-15-call-signal-offline-send-design.md §5: every call has a gone signal
///              (_callGone, completed by _cleanup) and a 20 s signal window (callSignalWindow, from the accept or the
///              invite); a signal waits for the connection within them and a send whose call is gone stops
///              (SendResult.gone). acceptCall goes connecting before it sends anything and runs once (_accepting);
///              its call_answer does not end the call, the first rtc_answer that cannot be sent does (call_end
///              failed); a restart answer never ends it. The rtc_answer and a retry receipt's resend do not hold the
///              remote event queue. A decline does not wait for its call_end. An invite that never left (no
///              connection, server refusal) is followed by no call_end; one with no ack is. Every step after a send
///              checks the call is still the same). Earlier 2026-12-14 (an SDP no longer waits for the whole ICE gathering: once a relay candidate is in and no new
///              candidate has come for iceGatherSettle (500 ms), the round is done — a TURN UDP allocation that gets no
///              answer kept every round open until the 5 s iceGatherTimeout, and every offer and answer waited the full 5 s;
///              diagnostics of each ICE gathering round: every candidate's kind and transport with
///              the time since the round was armed, the gathering state changes, and at the end of the round the
///              local candidates of getStats (kind, transport, relay transport, server URL) — never an address;
///              debug output only). Earlier 2026-12-13 (I-1 D-3, design 2026-12-13-i1-ringing-caller-name §3.3: a ring timeout answers call_end only to
///              a caller this user vouched for (SC-43) — the same rule as a timed-out window whose invite was never read; a
///              user's decline is answered as before). Earlier 2026-12-11 (QA-12: the caller stays outgoing until the answer — connecting is emitted in _handleRemoteAnswer, not right after its own offer; R-03, F-27: an invite the organisation's block policy refused closes the system windows of
///              its call id, silently — _closeRefusedInvite). Earlier 2026-12-09 (a start that fails once outgoing — no relay credentials, no microphone, a failed send — ends
///              the call: cleanup with ended failed / permission_denied, a call_end only after the invite left).
///              Earlier 2026-12-09 (a call_invite carries the organisation proof on an organisation build — design
///              2026-12-08 §6.4). Earlier 2026-12-06 (UnboundCallEnd.queuedAt — the server's time of a call_end that waited in the
///              1:1 queue, for the missed-call row; §3.5-1 of the 1130 fixes design). Earlier 2026-12-06
///              (emitSasForTest — the safety number as _maybeEmitSas sends it, for the system call UI
///              label tests). Earlier 2026-12-01 (comments translated to English). Earlier 2026-12-01 (SC-36 / SC-51 / SC-43: a call signal counts only from the call's peer —
///              once bound (_remoteSnowchatId), any other sender's signal is dropped (an invite
///              gets the busy path); the offerer applies no offer; before an invite binds the
///              call, rtc_offers wait in a per-sender buffer (4 senders, the latest each, 60 s;
///              unvouched senders evicted first); an unbound call_end only closes the system
///              call windows of that call id (narrowed Fix B — UnboundCallEnd, no _cleanup),
///              decided from CallKitManager.systemCallWindows; remote events are handled one at
///              a time (remoteEventsSettled); the fingerprint key is the bound peer's, pinned at
///              the first check; the answer goes to the bound peer; busy and recently-ended
///              replies only to a known peer; ice_candidate handling removed; no full call id in
///              a log line). Earlier 2026-11-30 (comment: the call id matches the UUID-only nonce form). Earlier 2026-11-30 (ICE restart that can reconnect: only the offerer restarts (both sides
///              used to, and the two offers collided); a restart SDP is sent after its candidates
///              are gathered (trickle is off — the restart offer used to carry none, and the
///              answer returned before gathering); each restart SDP is made with freshly issued
///              TURN credentials (TurnCredentialManager.invalidate + setConfiguration), so a
///              rotated or revoked TURN secret does not keep a call down; the answerer waits
///              iceRecoveryAnswererDeadline for the offerer's restart; running out ends the call
///              with call_end reason failed to the peer — it used to end silently. Design:
///              Documentation/TO-DO/2026-11-30-turn-refresh-ice-restart-design.md). Earlier 2026-11-23 (startCall takes systemCallName — the name the iOS CallKit
///              outgoing window shows, decided by CallNotifier from "Show caller name on
///              calls" (the callee's name or "SnowChat Call"); the window's handle is empty, no
///              snowId). Earlier 2026-11-22 (an SDP is never sent unsigned: when this device cannot sign its DTLS
///              fingerprint (no signing key, no fingerprint) the call ends as failed here, with a log
///              line, instead of sending an SDP the peer must refuse). Earlier 2026-11-22 (friend graph off the server: an incoming call's name is never the
///              caller-supplied one — peerName (this device: contact name, then the name certificate
///              that titles the 1:1 room) or, with none, the UI's short snowId; call_invite carries
///              no senderDisplayName; Part 3 E: an SDP without a fingerprint signature ends the call
///              as `failed`). Earlier 2026-11-22 (accepting a call whose microphone cannot be opened ends it at once with `call_end` — reason `permission_denied` when the permission is not granted, `failed` otherwise; before, the caller rang until its timeout and the answering side stayed "incoming". SC-10: every SDP sent — offer, answer, ICE-restart offer — carries
///              fpSig, its DTLS fingerprint signed for the call with the Signal-layer Ed25519 key;
///              a received fpSig must verify under the peer's account-bound key or the call ends
///              (failed). An SDP without fpSig is a build-1000 peer: accepted, the SAS stays).
///              Earlier 2026-11-21 (ring ends on both sides without a system UI: the caller's 30 s
///              outgoing timeout now sends call_end (reason timeout) before cleaning up — the
///              callee rang on after the caller gave up; the callee has its own ring timeout
///              (incomingRingTimeout, 65 s, a backstop past the 60 s system ringer) that
///              declines with reason timeout — an invite with no CallKit window (VoIP push not
///              delivered) rang the in-app ringtone forever. endCall shares
///              _sendCallEndUnawaited). Earlier 2026-11-11 (_emit is a no-op once dispose() has closed the
///              event controller — dispose() closes the controllers before its
///              final _cleanup(), whose terminal emit used to throw an unhandled
///              StateError on every Reset App / Delete Account). Earlier
///              2026-05-06 (Fix B revised — _handleRemoteEnd no longer silently
///              returns when _callId == null. cold-start path: callee main
///              isolate decrypts call_end successfully (after long-idle ratchet
///              desync was self-healed by retry_receipt) but invite envelope
///              was already permanently lost (call_invite is excluded from
///              _sentCache to break the +233 retry storm), so _callId never
///              got populated by handleIncomingInvite. Instead of silent return
///              we populate _callId/_remoteSnowchatId from the event, mark the
///              callId in _recentlyEndedCallIds (60s anti-replay set consulted
///              by handleIncomingInvite + every callId-mismatch guard), and
///              run _cleanup with a new endedReason='cold_fallback' that
///              CallNotifier interprets to insert the missed-call message
///              bypassing the prevStatus==incoming gate. _emit accepts
///              override params so the terminal CallServiceEvent carries the
///              correct callId/remoteSnowchatId even though _cleanup wipes the
///              fields beforehand. Solves user-reported "Galaxy keeps ringing
///              after iPhone cancels + missed-call message: 0" matrix that
///              only reproduces on lock / swipe-dismiss). Earlier 2026-05-03 (v213: explicit audio_session setup in _startRingtone
///              (Playback category + setActive(true)). The part missed in v212 —
///              a regression where audioplayers played silently on the default
///              category (SoloAmbient) (CLAUDE.md §2.7). User matrix
///              "after the v212 build, screen OK, ring 0" — log analysis confirmed the ringing phase
///              had 0 audio assertions. Earlier v212: re-add iOS FG-only
///              in-app ringtone fallback.
///              v207 strip-all-ringtone was correct for BG/Lock (cold-launch
///              audio priority race) but the iOS FG PushKit CallKit banner
///              does not reliably play the system ringtone (user matrix:
///              "FG incoming screen OK but no ring"). lifecycle.resumed +
///              Platform.isIOS gate avoids the BG/Lock race. Earlier v207:
///              handleIncomingInvite removes our-side iOS
///              ringtone (_configureAudioSessionForRingtone + _startRingtone).
///              Phase E-2 v3.1 PushKit/CallKit owns the system ringtone now —
///              our Dart-side path was temporary code and triggered OSStatus
///              560557684 (insufficient priority) when audio_session.setActive
///              fired before CallKit accept granted ownership in BG cold-launch
///              window. Throw cascaded to cleanup(ended) and the call died
///              before user could see CallKit UI (matrix "BG: does not show after 3 s").
///              v206 server iOS-always-push made this race observable. v205:
///              pre-warm RTCAudioSession singleton before
///              CallKit fires didActivate by acquiring the local stream first
///              on iOS outbound. v204 wired CallKit correctly, but the fake
///              AVAudioSessionInterruptionNotification posted by
///              SwiftFlutterCallkitIncomingPlugin's didActivate handler had
///              no observer because flutter_webrtc lazy-initializes the
///              singleton inside getUserMedia → AURemoteIO never constructed
///              and both directions were silent. v205 reorders so getUserMedia
///              runs BEFORE startOutgoing. Earlier v204: startCall on iOS
///              goes through
///              CallKitManager.startOutgoing → CXStartCallAction →
///              provider:didActivate:audioSession:, mirroring the acceptCall
///              completer-await pattern. Pre-v204 outbound bypassed CallKit and
///              called _configureAudioSession+setActive(true) directly. iOS
///              granted the AVAudioSession technically, but without
///              ClientPriority=PhoneCall the AURemoteIO recording/output
///              routing failed silently — user heard nothing in either
///              direction even though WebRTC reported Connected. Caller side
///              now blocks on the same Completer<void> until CallKit fires
///              didActivate (or 2s timeout → v200 swallow fallback).
///              v203: handleIncomingInvite now uses
///              _configureAudioSessionForRingtone (Playback + defaultMode +
///              speaker) instead of _configureAudioSession (PlayAndRecord +
///              VoiceChat). VoiceChat routes ringtone to earpiece + applies
///              voice processing → user perceives ringtone as silent because
///              phone is on table/in pocket (regression found in matrix test 2).
///              acceptCall continues with playAndRecord+voiceChat for WebRTC.
///              Trade-off: Playback honors iOS Silent Switch (intended OS
///              behavior). Earlier v202: _generateCallId switched from raw
///              32-hex to RFC 4122 v4 UUID(8-4-4-4-12) so caller-side callId
///              can flow through CallKit without the v201 UUID-format guard
///              rejecting it. Pairs with fork commit 81e5dfd (force-unwrap →
///              guard let) for defense in depth. Earlier v200:
///              _configureAudioSession swallows the iOS
///              "Insufficient priority" (-12983) thrown by setActive(true)
///              during the CallKit accept handoff window. Ringtone session
///              held by callservicesd hadn't fully released → our setActive
///              lost the priority contest → exception bubbled up to
///              acceptPendingVoipCallWithEnvelopes' catch → endCall(nonce) →
///              CallKit dismissed → user perceived the chronic
///              "swiped to answer and it died" pattern (~50% intermittent).
///              CallKit activates the session for us via
///              provider:didActivateAudioSession: once the Ringtone tears
///              down, so swallowing here is safe. Earlier v199:
///              _handleRemoteOffer buffers rtc_offer when _callId is null;
///              v197: sync broadcast streams; Phase E-2 §26.5/§28.3:
///              configure audio session before iOS receiver ringtone;
///              §28.5(a): clear signaling envelope dedup on cleanup.)
///
/// @functions
///  - CallService.startCall(): start outgoing call (call_invite + rtc_offer)
///  - CallService.handleIncomingInvite(): prepare to accept incoming invite
///  - CallService.acceptCall(): accept (call_answer) — rtc_answer is automatic after offer received
///  - CallService._endFailedSetup(): the one end of a set-up that failed, caller and callee (F-36)
///  - CallService._startConnectDeadline(): an answered call that never connects ends after connectDeadline (F-37)
///  - CallService.endCall(reason): terminate + cleanup ('ended'; 'failed' after a system reset, D-22)
///  - CallService.declineCall(reason) / isAutomaticEndReason(reason) / isVouchedPeer(snowId): decline a ringing call
///    (one call_end per call); an automatic reason (timeout, busy) tells only a vouched caller (SC-43)
///  - CallService.rememberEndedElsewhere(callId): a call whose end the pending path handled — its late invite is dropped
///  - CallService._endBusyTone(): end the busy tone's live record of the call before (D-25) ahead of a new call (L-4)
///  - CallService._sendCallEndUnawaited(): call_end without waiting for the ack, held by the facade until it settled
///  - CallService._sendCallSignal(peer, callId, type, payload, setup): a signal of one call — waits for the
///    connection within the call's signal window, stops when the call is gone
///  - CallService._sendAnswer(...): the rtc_answer, outside the remote event queue; the first one that cannot be
///    sent ends the call
///  - CallService._isCurrent(pc): after an await on a connection, whether it is still the current call's
///  - CallService._openCallScope() (also resets mute and speaker — F5-01) / _startSignalWindow() / _goneFor(callId) / _ensureSameCall(callId): the
///    current call's gone signal and signal window
///  - CallService._scheduleIncomingTimeout() / _cancelIncomingTimeout(): callee ring timeout
///  - CallService.setMuted(muted): the call's mute — every local audio track, and the microphone opened later
///  - CallService.toggleMute()
///  - CallService._enqueueRemoteEvent() / remoteEventsSettled(): one remote event at a time
///  - CallService._dispatchRemoteEvent(): the binding rules (bound peer / unbound) — SC-36
///  - CallService._bufferOffer() / _takeOfferSlot(): per-sender offer buffer before the invite binds
///  - CallService._handleUnboundEnd(): narrowed Fix B — closes only the windows of that call id
///  - CallService.isCallPeer(snowId): the bound peer of an outgoing / connecting / active call
///  - CallService.handleRemote*(): dispatch CallSignaling incoming events
///  - CallService._fingerprintSignatureField(sdp): fpSig of an SDP this device sends, or null (SC-10)
///  - CallService._endOnLocalSigningFailed(callId): end the call when this device cannot sign
///  - CallService._remoteFingerprintAccepted(event, sdp): check a received SDP's fpSig against the peer's bound Ed25519 key (SC-10)
///  - CallService._endOnFingerprintRejected(callId): end the call when a signature is refused (fail closed)
///  - CallService._onIceTrouble() / _endIceRecovery(): ICE recovery — offerer restarts, answerer waits
///  - CallService._onIceConnectedAgain(): ICE back — the recovery ends unless a restart offer is unanswered
///  - CallService._resendRestartOffer(): the unanswered restart offer again (same credentials, signed again)
///  - CallService._answerAgain(callId): answerer — the same restart offer again gets the same answer again
///  - CallService._startIceRecoveryDeadline(): the end of a recovery, iceRecoveryDeadline after the break (both sides)
///  - CallService._kickIceRestart() / _attemptIceRestart() / _restartIce(): the offerer's restart attempts — only with
///    a signaling connection, one at once; each a restartIce(), gathered, signed offer
///  - CallService._onSignalingConnection(up): the signaling connection came back — restart now, send held candidates
///  - CallService._onLocalCandidate(c) / _flushTrickle(): candidates found after an SDP went out, sent in ice_candidate
///  - CallService._handleRemoteCandidates(event): the bound peer's ice_candidate, applied with addCandidate
///  - CallService._setReconnecting(on) / reconnectingEvents: a connected call lost its path / got it back; the cue
///  - CallService._refreshIceServers(callId): new TURN credentials into the live connection (setConfiguration)
///  - CallService._endOnIceRecoveryExhausted(): end the call and tell the peer (call_end failed)
///  - CallService._armIceGather() / _waitForIceGatherAndGetLocalSdp(): one gathering round per SDP sent
///  - CallService._restartIceSettle(): ends the round iceGatherSettle after the last candidate once a relay one is in
///  - CallService._candidateKind() / _logGatheredCandidates(): gathering diagnostics (kind, transport, server URL — no address)
///  - CallService._androidCallAudio() / _applyCallAudio(): Android — audioswitch leaves mode, focus and route to Telecom
///  - CallService._awaitAudioActivation(callId) / _onAudioSessionActivated(callId): iOS — CallKit's activation of that call
///  - CallService._startMediaDiag() / _readMediaDiag(): debug/profile — audio packets, energy and selected pair every 2 s
///  - CallService._iceDiag() / _logSelectedPair(): offer/answer step and selected-pair diagnostics (states, ICE credential
///    change, candidate kinds — no address, no credential value)
///  - CallService.attachCallForTest(): test seam — a call on a peer connection from peerConnectionFactory
///  - CallService.bufferedOfferOf(sender): test seam — the offer buffered for a sender
///  - CallService._cleanup(): memory wipe (§23.4.5) + assert verification
///  - CallService._startRingback() / _stopRingback(): the plugin's ringback (Phase J §26, D-2); the busy tone in _handleRemoteEnd (D-25)

import 'dart:async';
import 'dart:collection' show Queue;
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';

import '../permissions/microphone_permission.dart' show microphoneGranted;
import 'call_signaling.dart';
import 'call_verification.dart';
import 'callkit_manager.dart';
import 'turn_credential_manager.dart';

/// Makes a peer connection (flutter_webrtc's createPeerConnection signature).
typedef PeerConnectionFactory = Future<RTCPeerConnection> Function(
  Map<String, dynamic> configuration,
  Map<String, dynamic> constraints,
);

/// CallService internal state transitions.
enum CallServiceStatus { idle, outgoing, incoming, connecting, active, ended }

/// Change events published from CallService → CallNotifier.
class CallServiceEvent {
  const CallServiceEvent({
    required this.status,
    this.callId,
    this.remoteSnowchatId,
    this.remoteDisplayName,
    this.endedReason,
    this.error,
    this.endCause = CallEndCause.endedByApp,
    this.systemEndDelay = Duration.zero,
  });

  final CallServiceStatus status;
  final String? callId;
  final String? remoteSnowchatId;

  /// The remote peer's displayName (nickname). Caller side sets it externally via
  /// startCall(remoteDisplayName). Callee side: the name this device knows
  /// for the caller (peerName), never one the caller sent.
  final String? remoteDisplayName;

  /// End reason on `ended`: `ended` | `declined` | `busy` | `timeout` | `failed` | `permission_denied` | `offline`
  final String? endedReason;
  final String? error;

  /// On `ended`: why the call's system record ends (design 2026-12-18 §8.1
  /// cause table) — CallNotifier ends the call's windows with it.
  final CallEndCause endCause;

  /// On `ended`: how long the call's system record stays up after the app's
  /// call is over — the busy tone plays on the live record first (D-25).
  final Duration systemEndDelay;
}

/// SAS (Short Authentication String) computation-complete event.
/// CallNotifier subscribes and injects into CallState.sas → displayed in ActiveCallScreen.
class CallSasEvent {
  const CallSasEvent({required this.sas});
  final String sas;
}

/// SC-36 narrowed Fix B: a call_end arrived while no call is bound here.
/// CallNotifier closes [windowIds] — the system call windows of [callId]
/// that no bound call owns (ringing, or accepted with the invite not yet
/// read) — and inserts the missed-call row when [missedCall] (a window
/// matched, or the sender is an account this user vouched for). Nothing else
/// of the app's state changes.
class UnboundCallEnd {
  const UnboundCallEnd({
    required this.callId,
    required this.senderSnowchatId,
    required this.windowIds,
    required this.missedCall,
    this.senderDisplayName,
    this.queuedAt,
  });

  final String callId;
  final String senderSnowchatId;

  /// When the server took this call_end in, if it waited in the 1:1 queue
  /// (CallSignalingEvent.queuedAt); null for a live one.
  final DateTime? queuedAt;

  /// The name this device knows for the sender (never one it sent).
  final String? senderDisplayName;
  final List<String> windowIds;
  final bool missedCall;
}

/// A buffered rtc_offer of one sender (see CallService._bufferOffer).
class _BufferedOffer {
  _BufferedOffer(this.event, this.known, this.expiry);
  final CallSignalingEvent event;

  /// The sender is an account this user vouched for: evicted last.
  final bool known;
  final Timer expiry;
}

/// WebRTC P2P voice call manager.
///
/// Owned by CallNotifier; state transitions happen only in CallNotifier.
/// CallService wraps the WebRTC API and CallSignaling and only emits state events.
class CallService {
  /// Stage 4 (§6.4): this account's organisation proof (base64) for a
  /// call_invite, or null.
  final Future<String?> Function()? _ownOrgProof;

  CallService({
    required CallSignaling signaling,
    required TurnCredentialManager turnManager,
    CallKitManager? callKit,
    bool Function()? signalingConnected,
    Stream<bool>? signalingConnectionChanges,
    Future<void> Function()? playReconnectCue,
    Uint8List? Function()? fingerprintSigningSeed,
    Future<Uint8List?> Function(String snowId)? peerFingerprintKey,
    String? Function(String snowId)? peerName,
    PeerConnectionFactory? peerConnectionFactory,
    Future<bool> Function(String snowId)? isVouched,
    Future<List<SystemCallWindow>> Function()? systemCallWindows,
    Future<String?> Function()? ownOrgProof,
    Future<MediaStream> Function(Map<String, dynamic> constraints)? getUserMedia,
    Future<void> Function()? configureCallAudio,
  })  : _peerName = peerName,
        _getUserMedia = getUserMedia ?? navigator.mediaDevices.getUserMedia,
        _configureCallAudio = configureCallAudio ?? _androidCallAudio,
        _ownOrgProof = ownOrgProof,
        _signalingConnected = signalingConnected,
        _playReconnectCue = playReconnectCue,
        _isVouched = isVouched,
        _systemCallWindows = systemCallWindows ?? callKit?.systemCallWindows,
        _peerConnectionFactory = peerConnectionFactory ?? createPeerConnection,
        _signaling = signaling,
        _turnManager = turnManager,
        _callKit = callKit,
        _fingerprintSigningSeed = fingerprintSigningSeed,
        _peerFingerprintKey = peerFingerprintKey {
    _signalingSub = _signaling.onSignalingEvent.listen(_enqueueRemoteEvent);
    _signalingConnectionSub = signalingConnectionChanges?.listen(_onSignalingConnection);
    // iOS: CallKit activated a call's audio session (the plugin's
    // AudioActivated, through CallKitManager — its only listener).
    _audioActivatedSub = callKit?.audioSessionActivated.listen(_onAudioSessionActivated);
    // Android (design §7.5): flutter_webrtc's audioswitch leaves the mode,
    // the focus and the route to Telecom — once per engine at start, and again
    // before each getUserMedia.
    unawaited(_applyCallAudio());
  }

  final CallSignaling _signaling;
  final TurnCredentialManager _turnManager;

  /// Whether the signaling socket is connected now (SocketManager.isConnected).
  /// Null (tests): always. An ICE restart is attempted only with one — an
  /// attempt without it cannot send its offer (design 2026-12-17 §6.4).
  final bool Function()? _signalingConnected;

  /// SocketManager.onConnectionChange: a reconnect starts the next ICE restart
  /// at once and sends the candidates held back meanwhile.
  StreamSubscription<bool>? _signalingConnectionSub;

  /// Plays the reconnect cue once (core/call/call_cue.dart — a native tone that
  /// leaves the call's audio session alone). Null (tests): no cue.
  final Future<void> Function()? _playReconnectCue;

  /// Opens the microphone: flutter_webrtc's getUserMedia, or a fake in tests.
  final Future<MediaStream> Function(Map<String, dynamic> constraints) _getUserMedia;

  /// Android: hands the call's audio mode, focus and route to Telecom
  /// ([_androidCallAudio]); a fake in tests.
  final Future<void> Function() _configureCallAudio;

  // defaultTargetPlatform (not dart:io Platform) so tests can run either
  // branch; in an app build it is the real platform.
  static bool get _isIOS => !kIsWeb && defaultTargetPlatform == TargetPlatform.iOS;
  static bool get _isAndroid => !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  /// Design §7.5 (P5-01, F5-09): flutter_webrtc's audioswitch picks no route
  /// in NORMAL mode and with manageAudioFocus false touches neither the mode
  /// nor the focus — Telecom is then the only owner of the mode and the route
  /// on every Android version. The media opens only inside a Telecom call.
  static Future<void> _androidCallAudio() async {
    if (!_isAndroid) return;
    await Helper.setAndroidAudioConfiguration(AndroidAudioConfiguration(
      manageAudioFocus: false,
      androidAudioMode: AndroidAudioMode.normal,
      forceHandleAudioRouting: false,
    ));
  }

  Future<void> _applyCallAudio() async {
    try {
      await _configureCallAudio();
    } catch (e) {
      debugPrint('[CallService] call audio configuration failed (${e.runtimeType})');
    }
  }

  bool get _signalingUp => _signalingConnected?.call() ?? true;

  /// Makes the peer connection: flutter_webrtc's createPeerConnection, or a
  /// fake in tests.
  final PeerConnectionFactory _peerConnectionFactory;

  /// SC-10 (2026-11-10 report): this device's Signal-layer Ed25519 seed
  /// (SignalProtocolService.signingKeySeed), read at each use — it signs the
  /// DTLS fingerprint of every SDP sent (fpSig). Null, or no seed: no SDP
  /// can be sent — a call that reaches its SDP ends as failed.
  final Uint8List? Function()? _fingerprintSigningSeed;

  /// SC-10: the peer's Signal-layer Ed25519 key, bound to its account
  /// (SignalSessionManager.getPeerEd25519PublicKey) — checks the fpSig of
  /// every SDP received. Null, or no key for the peer: a signed SDP cannot be
  /// checked and the call ends.
  final Future<Uint8List?> Function(String snowId)? _peerFingerprintKey;

  /// The name this device knows for an account (contact row, then its name
  /// certificate — NameCertService.cachedName), read synchronously when an
  /// invite arrives (the incoming state must be set before the signaling
  /// event returns). Null: the UI shows the short snowId. The name a caller
  /// puts in its invite is never used.
  final String? Function(String snowId)? _peerName;

  /// SC-43 §2.5-1: whether this user vouched for an account
  /// (SignalProtocolService.isVouched). Null, or a failed read: not vouched.
  final Future<bool> Function(String snowId)? _isVouched;

  /// SC-36: the system call windows on screen, read from the plugin each time
  /// (CallKitManager.systemCallWindows). Null (tests without CallKit): none.
  final Future<List<SystemCallWindow>> Function()? _systemCallWindows;

  /// The system call of each call (flutter_native_callkit through
  /// CallKitManager): the outgoing report, the progress, the tones. Null in
  /// tests that do not look at it.
  final CallKitManager? _callKit;

  /// iOS (Apple's CallKit pattern): the app never activates the audio session
  /// itself — CallKit does, the plugin reports it (AudioActivated, per call
  /// id) and the Runner hands it to WebRTC (design §6.3). The call's setup
  /// waits up to [audioActivationWait] for its own call's activation
  /// ([_awaitAudioActivation]); an activation that came first is kept here.
  /// Call ids of the calls this process knows, memory only; one goes when
  /// its call is cleaned up.
  final Set<String> _audioActivatedIds = <String>{};
  final Map<String, Timer> _audioActivatedExpiry = {};
  final Map<String, Completer<void>> _audioActivationWaiters = {};
  StreamSubscription<String>? _audioActivatedSub;

  /// iOS: the longest a call's setup waits for CallKit's audio activation.
  static const Duration audioActivationWait = Duration(seconds: 2);

  late final StreamSubscription<CallSignalingEvent> _signalingSub;
  // sync: true — see CallSignaling._eventController. Mirroring on this side so
  // CallNotifier._onServiceEvent runs synchronously inside _emit. Otherwise
  // state.status update lags one microtask behind _callService._status, and any
  // downstream code reading state.status after _emit can race.
  final _eventController = StreamController<CallServiceEvent>.broadcast(sync: true);
  final _sasController = StreamController<CallSasEvent>.broadcast(sync: true);
  final _unboundEndController =
      StreamController<UnboundCallEnd>.broadcast(sync: true);
  final _reconnectingController = StreamController<bool>.broadcast(sync: true);

  /// True when a call that was connected loses its path (ICE Disconnected or
  /// Failed — at once, not after the 10 s timer), false when ICE connects
  /// again or the call ends. The call screens show "Reconnecting…" meanwhile
  /// (design 2026-12-17 §6.5).
  Stream<bool> get reconnectingEvents => _reconnectingController.stream;

  Stream<CallServiceEvent> get events => _eventController.stream;

  /// SC-36 narrowed Fix B — see [UnboundCallEnd].
  Stream<UnboundCallEnd> get unboundEnds => _unboundEndController.stream;

  /// Emitted when Safety Number computation finishes — right after both rtc_offer/answer SDPs are obtained.
  Stream<CallSasEvent> get sasEvents => _sasController.stream;

  /// Fingerprint parsed from local SDP (set after setLocalDescription).
  String? _localFingerprint;

  // Active call state — all fields MUST be nulled in _cleanup() (§23.4.5)
  RTCPeerConnection? _pc;
  MediaStream? _localStream;
  CallServiceStatus _status = CallServiceStatus.idle;
  String? _callId;
  String? _remoteSnowchatId;
  String? _remoteDisplayName;
  bool _alwaysRelay = false;
  bool _muted = false;
  // [Trickle ICE off] Created in _createPeerConnection and awaited by _waitForIceGather().
  // Nulled in _cleanup(). Concurrent calls are blocked by policy (§9.3), so no race.
  Completer<void>? _iceGatheringCompleter;
  // [Trickle ICE off] Diagnostics of the current gathering round: when it was armed and
  // which candidates it found (kind and transport only, never an address). Debug output only.
  final Stopwatch _iceGatherClock = Stopwatch();
  final List<String> _iceGatherSeen = <String>[];
  // [Trickle ICE off] The round's settle rule ([iceGatherSettle]): set once a relay
  // candidate is in; the timer restarts on every candidate after that.
  bool _iceGatherHasRelay = false;
  Timer? _iceSettleTimer;
  // [ICE restart diagnostics — 2026-12-17] The ICE credentials (ufrag) of the last local
  // and remote SDP, only to log whether the next one changed them; never logged, wiped in
  // _cleanup. Set in debug/profile builds only.
  String? _diagLocalUfrag;
  String? _diagRemoteUfrag;

  // [Call reconnect — 2026-12-17] The ICE credentials (ufrag) of the current
  // local and remote description: a restart offer that kept the local one is
  // not sent (no restart happened), and a mid-call candidate is sent or applied
  // only for the credentials in force. Never logged; wiped in _cleanup.
  String? _localIceUfrag;
  String? _remoteIceUfrag;

  // [Call reconnect — 2026-12-17, §6.3] Mid-call candidates. The peer said in
  // its SDP that it takes ice_candidate signals ([_peerTrickles]); the
  // candidates of a gathering round go in its SDP, the ones found after it
  // (continual gathering: a network that came or changed) wait in
  // [_pendingTrickle] until the round's SDP has been handed to the send line
  // ([_trickleHeld]), then go out in batches.
  bool _peerTrickles = false;
  bool _trickleHeld = false;
  bool _trickleInFlight = false;
  final List<RTCIceCandidate> _pendingTrickle = <RTCIceCandidate>[];
  Timer? _trickleTimer;

  // [Call reconnect — 2026-12-17, §6.5] A connected call that lost its path.
  bool _everConnected = false;
  bool _reconnecting = false;
  Timer? _reconnectCueTimer;

  // [ICE restart retry — 2026-04-21, reworked 2026-11-30]
  // International call testing observed disconnects from NAT rebinding (A7 ~3 min) /
  // TURN allocation expiry (S23 ~20 min). With no retry on a single restart failure, recovery failed.
  // Only the offerer (the side that made the first offer, [_isOfferer]) restarts — up to
  // [iceRestartWaits].length attempts; the answerer waits [iceRecoveryAnswererDeadline] for
  // those restart offers. Counter and flags reset when Connected resumes.
  int _iceRestartAttempts = 0;
  Timer? _disconnectedTimer;

  /// Whether this device made the call's first offer (startCall). Only the
  /// offerer sends ICE-restart offers: with both sides restarting, each got
  /// the other's offer in have-local-offer and both restarts failed.
  bool _isOfferer = false;

  /// An ICE recovery is running: the offerer's restart attempts, or the
  /// answerer's wait for them. Cleared when ICE connects again.
  bool _iceRecovering = false;

  /// The end of the recovery ([iceRecoveryDeadline] after the break), both sides.
  Timer? _iceRecoveryTimer;

  /// Offerer: when the next restart attempt is due.
  Timer? _iceRetryTimer;

  /// Offerer: an attempt is running ([_attemptIceRestart]) — attempts never
  /// overlap; a reconnect meanwhile asks for one more ([_restartAgain]),
  /// started when the running one did not get its offer out.
  bool _restartInFlight = false;
  bool _restartAgain = false;

  /// Offerer: the last restart offer reached the server and its answer has
  /// not come — a reconnect then does not replace it (a late answer to the
  /// replaced offer would be applied to the new one); the candidates found
  /// meanwhile follow it in ice_candidate signals.
  bool _restartOfferPending = false;

  /// Offerer: the local description is a restart offer whose answer has not
  /// been applied (design 2026-12-17 §6.4a). It may never have reached the
  /// peer — the server relays to a socket it still thinks is up for up to
  /// 55 s (ping 25 s + timeout 30 s), and that copy is lost. Until its answer
  /// comes the offer is sent again as it is, never replaced: a new offer
  /// would take other credentials, and an answer to the old one would then be
  /// applied to it. ICE coming back on the old credentials does not end it —
  /// this side holds credentials the peer does not know, so the paths found
  /// later reach the peer one way only (device test 2026-12-17: one-way audio
  /// after the next network change, the peer waiting out the deadline).
  bool _restartOfferOutstanding = false;

  /// [Diagnostics, debug/profile only] The media watch ([_startMediaDiag]):
  /// its timer, the selected pair last logged and the counters last read.
  Timer? _mediaDiagTimer;
  String? _mediaDiagPair;
  final Map<String, num> _mediaDiagLast = {};

  /// Whether the peer connection was made relay-only — kept so a
  /// setConfiguration before an ICE restart keeps the same policy.
  bool _pcRelay = false;

  /// How long the offerer waits after a restart offer went out before the
  /// next attempt: the first, the second, then the last one again until the
  /// deadline. Long enough for the answerer's TURN refresh
  /// ([turnRefreshTimeout]), candidate gathering ([iceGatherTimeout]) and the
  /// signaling round trip. An attempt whose offer did not go out does not
  /// count: with the signaling connection up the next one comes after the
  /// first wait, without it as soon as the connection is back.
  static const List<Duration> iceRestartWaits = [
    Duration(seconds: 10),
    Duration(seconds: 12),
    Duration(seconds: 15),
  ];

  /// How long a recovery may take, from the first sign of a broken connection
  /// (ICE Disconnected or Failed), on both sides (owner decision O-1,
  /// 2026-12-17): then the call ends as failed and the peer is told. An
  /// offerer on an older build gives up after 3 attempts (about 61 s).
  static const Duration iceRecoveryDeadline = Duration(seconds: 75);

  /// The reconnect cue: first played this long into a broken spell (a blip
  /// that heals at once stays silent), then every [reconnectCueInterval].
  static const Duration reconnectCueDelay = Duration(seconds: 1);
  static const Duration reconnectCueInterval = Duration(seconds: 5);

  /// Mid-call candidates: how long the first one waits for others to share
  /// its ice_candidate signal, the most one signal carries (a larger one is
  /// refused by the receiver), and the most held while none can go out (the
  /// oldest dropped first).
  static const Duration trickleBatchDelay = Duration(milliseconds: 200);
  static const int trickleBatchMax = 20;
  static const int tricklePendingMax = 40;

  /// A received candidate line longer than this is refused.
  static const int trickleCandidateMaxLength = 512;

  /// Limit on applying one received candidate (a native call).
  static const Duration addCandidateTimeout = Duration(seconds: 2);

  /// Limit on fetching new TURN credentials before an ICE restart; past it
  /// the restart goes on with the servers the connection already has.
  static const Duration turnRefreshTimeout = Duration(seconds: 3);

  /// Limit on waiting for ICE candidate gathering before an SDP is sent.
  static const Duration iceGatherTimeout = Duration(seconds: 5);

  /// Once the round holds a relay candidate, how long without a new candidate
  /// before the SDP is sent without waiting for the gathering to complete.
  /// "Complete" comes only when every server has answered or given up: a TURN
  /// server that does not answer over UDP holds the round open for libwebrtc's
  /// whole STUN retransmission (about 40 s), so without this every SDP waited
  /// the full [iceGatherTimeout] (measured 2026-12-14: every useful candidate
  /// in by 0.4 s, the UDP allocations to the TURN server never answered).
  static const Duration iceGatherSettle = Duration(milliseconds: 500);

  /// 2026-05-04 fix: caller outgoing answer timeout (RFC 3261 Timer B = 32s).
  /// 30s timer at startCall. Cancelled when the real recipient answer (call_answer / rtc_answer)
  /// arrives. On expiry, automatic _cleanup(reason='timeout') → blocks the caller's endless
  /// ring.
  ///
  /// NOTE: the first v229 fix cancelled right after startCall's offer send (line ~437)
  /// — that was wrong: that point is right after the caller sent its own
  /// SDP offer, before the recipient answered (optimistic connecting transition), so the timer
  /// never fired. The root cause of the user report (Galaxy → 5554 decline, then 45s+ ring).
  /// Moved to the point the real answer arrives (`_handleRemoteAnswer`).
  Timer? _outgoingTimer;
  bool _answerReceived = false;

  /// Callee side: how long an incoming call may ring before this device gives
  /// up on its own (declineCall reason 'timeout' — the caller is told, and the
  /// missed-call message is inserted). The plugin ends a ringing system call
  /// after its ring time (35 s, design D-4 — CallKitAction.timeout), but only
  /// a call it holds: an invite with no system record (the report refused)
  /// would ring forever, and so would one whose caller's call_end never
  /// arrived. This timer ends the ring either way. It is a backstop, 5 s past
  /// the plugin's ring time, so that the plugin's end comes first and the two
  /// never decline the same call at once.
  static const Duration incomingRingTimeout = Duration(seconds: 40);

  /// How long the signals that set a call up (invite, offer, answer) may
  /// wait for a connection, counted once per call from the accept (callee) or
  /// the invite (caller) — not per signal: the caller gives up 30 s after its
  /// invite, and call_answer then rtc_answer each waiting their own 10 s would
  /// run past it. A normal reconnect takes 0.2 s.
  static const Duration callSignalWindow = Duration(seconds: 20);

  /// How long a later signal (an ICE-restart offer or answer, a call_end)
  /// may wait for a connection.
  static const Duration lateSignalWait = Duration(seconds: 10);

  /// Completes when the current call is cleaned up: a signal of that call
  /// still waiting for a connection stops (CallSignaling, SendResult.gone).
  Completer<void>? _callGone;

  /// The current call's [callSignalWindow].
  Completer<void>? _signalWindow;
  Timer? _signalWindowTimer;

  /// The call whose accept is running — a second accept of it (a plugin replay
  /// on resume, a second tap) is dropped.
  String? _accepting;

  /// A call was bound (`_callId` set): its gone signal starts.
  void _openCallScope() {
    // A Mute tapped on the ended screen of the call before (the call screen
    // stays ~3 s on `ended`, after _cleanup) must not carry into this call:
    // its microphone would open muted while the button shows Mute off (audit
    // 2026-12-18 F5-01). Every call starts unmuted; its route is the system
    // call's (the plugin record starts on the default route).
    _muted = false;
    _everConnected = false;
    final previous = _callGone;
    if (previous != null && !previous.isCompleted) previous.complete();
    _callGone = Completer<void>();
  }

  /// The setup signals of this call may wait [callSignalWindow] from now.
  void _startSignalWindow() {
    _signalWindowTimer?.cancel();
    final window = Completer<void>();
    _signalWindow = window;
    _signalWindowTimer = Timer(callSignalWindow, () {
      if (!window.isCompleted) window.complete();
    });
  }

  /// Completes when [callId] is not the current call any more (at once when
  /// it is not now).
  Future<void> _goneFor(String callId) {
    final gone = _callGone;
    if (_callId != callId || gone == null) return Future<void>.value();
    return gone.future;
  }

  /// A signal of call [callId] to [peer]: it waits for a connection within
  /// the call's signal window ([setup]) or [lateSignalWait], and stops when
  /// the call is gone.
  Future<SendResult> _sendCallSignal(
    String peer,
    String callId,
    String eventType,
    Map<String, dynamic> payload, {
    bool setup = true,
  }) {
    return _signaling.sendSealedSignaling(
      recipientSnowchatId: peer,
      eventType: eventType,
      innerPayload: payload,
      cancel: _goneFor(callId),
      waitUntil: setup ? _signalWindow?.future : null,
      connectWait: setup ? callSignalWindow : lateSignalWait,
    );
  }

  /// Throws [_CallCancelledException] when [callId] is not the current call
  /// any more — every step after an await of the setup checks it, so an
  /// ended call's next step never runs on the next call.
  void _ensureSameCall(String callId, String where) {
    if (_callId != callId) throw _CallCancelledException('call ended during $where');
  }

  /// The same question for work on a connection: whether [pc] is the current
  /// call's. Whoever awaits on a connection holds it in a variable and asks
  /// this afterwards — `_pc` may be the next call's by then.
  bool _isCurrent(RTCPeerConnection pc) => identical(_pc, pc);

  Timer? _incomingTimer;

  // Anti-replay set (Fix B 2026-05-06, narrowed 2026-12-01 — SC-36).
  //
  // Every call id that ended here — a bound call's end, or the narrowed Fix B
  // closing the windows of an unbound call id — is recorded. handleIncomingInvite
  // and the offer / answer paths consult this set up front: a hit means the
  // call is over, so any late-arriving invite / offer / answer for the same
  // call id is rejected (not turned into a fresh CallKit raise / late state
  // mutation — e.g. a resumed accept injecting the invite of a window the
  // narrowed Fix B just closed).
  //
  // Necessary because the retry_receipt mechanism (call_signaling.dart catch
  // path) can, in principle, deliver an invite for the same call AFTER call_end
  // has already been processed if we ever loosen the call_invite cache
  // exclusion (defense-in-depth — Fix A is currently dropped, but the guard
  // costs nothing and protects against future architectural drift).
  //
  // 60s TTL — matches Redis voip:active_push:<userId> TTL on the server.
  // Beyond 60s the server has already let the active_push key expire, so any
  // re-fired invite is treated as a brand-new call (different nonce + callId).
  // 32 cap — call_id is a 36-char UUID; 32 entries ≈ 1.2KB. Set is keyed by
  // callId string. Cleared on dispose.
  final Set<String> _recentlyEndedCallIds = <String>{};
  static const Duration _recentlyEndedTtl = Duration(seconds: 60);
  static const int _recentlyEndedCap = 256;
  Timer? _recentlyEndedSweepTimer;
  // Same-key TTL tracking — paired with _recentlyEndedCallIds; entry is
  // removed when the per-key Timer fires. We don't bother with a heap-based
  // structure because cap is 32; a per-entry Timer is fine.
  final Map<String, Timer> _recentlyEndedExpirers = <String, Timer>{};

  // P4 review round 2: the recently ended calls whose end the peer has had
  // already — sent from here (call_end), received from it, or decided under
  // the vouch rule (nothing goes to an unvouched caller). A late copy of
  // such a call's invite is dropped without the anti-replay reply: one
  // call_end per call. Same lifetime as [_recentlyEndedCallIds].
  final Set<String> _recentlyEndedTold = <String>{};

  // P4 review round 2 (R2-4): the recently ended calls this service held and
  // ended (_cleanup) — incoming, and the caller's own outgoing call. A late
  // call_end for one of them adds no missed-call row: the end was handled
  // here. Same lifetime as [_recentlyEndedCallIds].
  final Set<String> _recentlyEndedHere = <String>{};

  void _markRecentlyEnded(String callId, {bool told = false, bool here = false, Duration ttl = _recentlyEndedTtl}) {
    if (callId.isEmpty) return;
    if (_recentlyEndedExpirers.length >= _recentlyEndedCap && !_recentlyEndedExpirers.containsKey(callId)) {
      final oldest = _recentlyEndedExpirers.keys.first;
      _recentlyEndedExpirers.remove(oldest)?.cancel();
      _recentlyEndedCallIds.remove(oldest);
      _recentlyEndedTold.remove(oldest);
      _recentlyEndedHere.remove(oldest);
    }
    _recentlyEndedCallIds.add(callId);
    if (told) _recentlyEndedTold.add(callId);
    if (here) _recentlyEndedHere.add(callId);
    _recentlyEndedExpirers[callId]?.cancel();
    _recentlyEndedExpirers[callId] = Timer(ttl, () {
      _recentlyEndedCallIds.remove(callId);
      _recentlyEndedTold.remove(callId);
      _recentlyEndedHere.remove(callId);
      _recentlyEndedExpirers.remove(callId);
    });
  }

  /// P4 review round 2 (N-2): CallNotifier's pending path ended the call
  /// [callId] it never bound (a system window declined, timed out or reset
  /// before its invite was read here) and answered its caller under the
  /// rules — a copy of its invite that comes later (the socket, the 1:1
  /// queue) does not ring and gets no second call_end.
  void rememberEndedElsewhere(String callId) => _markRecentlyEnded(callId, told: true);

  bool _isRecentlyEnded(String? callId) {
    if (callId == null || callId.isEmpty) return false;
    return _recentlyEndedCallIds.contains(callId);
  }

  // [Pre-accept offer buffer — 2026-04-19, per sender since 2026-12-01 (SC-36)]
  // The caller's startCall sends an rtc_offer right after the invite. On the receiver side _pc
  // isn't created until the user accepts (acceptCall → _createPeerConnection), so silently
  // dropping an offer that arrives in between means setRemoteDescription is never called and
  // ICE never starts. Buffer the offer and process it at the end of acceptCall.
  // An offer can also come before its invite (push cold start + socket reconnect). One slot
  // per sender (the latest offer), at most [offerBufferSenders] senders, each slot
  // [offerBufferTtl]; when full, a sender this user did not vouch for loses its slot first,
  // the oldest first. When an invite binds the call, only its sender's slot is kept; accept
  // replays only the bound peer's slot. Any other account's offer can never reach the call.
  static const int offerBufferSenders = 4;
  static const Duration offerBufferTtl = Duration(seconds: 60);
  final Map<String, _BufferedOffer> _offerBuffer = {};

  // SC-36: remote events are handled one at a time, in arrival order — the
  // narrowed Fix B awaits the system window list, and a later event must not
  // overtake it. When nothing is queued an event runs at once (synchronously
  // up to its first await), so an injected invite still sets the incoming
  // state before injectEnvelope returns.
  final Queue<CallSignalingEvent> _remoteQueue = Queue<CallSignalingEvent>();
  bool _draining = false;
  Completer<void>? _drained;

  // SC-36: the bound peer's Ed25519 key for the fingerprint check, looked up
  // at the first check and kept for the call (cleared in _cleanup). Not at
  // binding time: a pre-warm / ensureSession may still update the peer's
  // bound record (a reinstall) before the first SDP arrives.
  Future<Uint8List?>? _peerKey;

  // Phase J (Phase 8.2 §26), D-2 / D-25 (design 2026-12-18): the caller's
  // ringback and busy tone are the plugin's (CallKitManager.playTone) — it
  // plays them on the live system call without touching the audio session.
  /// The call whose ringback the plugin was asked to play (null: none).
  String? _ringbackCallId;

  /// D-25: how long the busy tone plays on the live call before its system
  /// record ends (the app's call is over at once).
  static const Duration busyToneDuration = Duration(seconds: 3);

  /// D-25 / L-4: the call whose system record is kept up for its busy tone
  /// (the app's call is over), until [busyToneDuration] passed — a new
  /// outgoing call ends that record first, or the plugin (one call at a time)
  /// would refuse the new one as busy. Memory only, never past the tone.
  String? _busyToneCallId;
  Timer? _busyToneTimer;

  CallServiceStatus get status => _status;
  String? get callId => _callId;
  String? get remoteSnowchatId => _remoteSnowchatId;
  String? get remoteDisplayName => _remoteDisplayName;
  bool get isMuted => _muted;

  /// SC-43 §2.5-1: [snowId] is the bound peer of the call this device is in
  /// (outgoing, connecting or active — a call that only rings does not
  /// count). CallSignaling asks it before an automatic recovery.
  bool isCallPeer(String snowId) {
    if (_remoteSnowchatId != snowId) return false;
    return _status == CallServiceStatus.outgoing ||
        _status == CallServiceStatus.connecting ||
        _status == CallServiceStatus.active;
  }

  // ---------------------------------------------------------------------------
  // Caller side
  // ---------------------------------------------------------------------------

  /// Start outgoing call. Sends `call_invite` then `rtc_offer` in sequence.
  ///
  /// [alwaysRelay]: user option. ORed with the recipient's preference for the final decision (§8.3).
  /// [remoteDisplayName]: peer name for the in-app call screens.
  /// [systemCallName]: what the iOS CallKit outgoing window shows (§7.1
  ///   includesCallsInRecents=false → not exposed to system Phone app) —
  ///   CallNotifier passes the callee's name when the user lets system call
  ///   screens show names, else [kAnonymousCallName].
  Future<void> startCall({
    required String recipientSnowchatId,
    required bool alwaysRelay,
    String? remoteDisplayName,
    String systemCallName = kAnonymousCallName,
  }) async {
    if (_status != CallServiceStatus.idle) {
      throw StateError('Call already in progress');
    }
    final callId = _generateCallId();
    try {
      await _startCallImpl(
        callId: callId,
        recipientSnowchatId: recipientSnowchatId,
        alwaysRelay: alwaysRelay,
        remoteDisplayName: remoteDisplayName,
        systemCallName: systemCallName,
      );
    } on _CallCancelledException catch (e) {
      // 2026-05-04 fix: state race audit. The case where _cleanup fired in the middle of
      // setup — the orphan resources (mic stream / PC) are already cleaned up.
      // Handled silently for the caller.
      debugPrint('[CallService] startCall cancelled mid-setup: ${e.reason}');
    } catch (e) {
      // 2026-12-09: a start that fails once the call is outgoing — no call relay
      // credentials (GET /turn/credentials refused), no microphone, a signal that
      // cannot be sent — ends the call here: microphone released, timers
      // cancelled, the caller shown why (ended: 'failed' / 'permission_denied',
      // OutgoingCallScreen). Before, the service stayed "outgoing" with the
      // microphone on until its 30 s timeout while the screen went back to idle
      // without a word, and a second call meanwhile was refused as "already in
      // progress". The callee is told only when the invite had left.
      await _endFailedSetup(callId, e, tellPeer: _startInviteSent);
    }
  }

  /// The set-up of call [callId] failed, on either side: the microphone is
  /// released, the screens and the system call end with the reason, and the
  /// peer is told when it knows of the call ([tellPeer]). A call that is over
  /// already is left alone — another may be bound by now.
  Future<void> _endFailedSetup(String callId, Object error, {required bool tellPeer}) async {
    // D-17: a system call that could not start is a failed call, whatever
    // the microphone's permission.
    final reason = error is _SystemCallRefused || await microphoneGranted()
        ? 'failed'
        : 'permission_denied';
    debugPrint('[CallService] call set-up failed (${error.runtimeType}) — ending ($reason)');
    if (_callId != callId) return;
    if (tellPeer) _sendCallEndUnawaited(reason);
    await _cleanup(endedReason: reason, cause: CallEndCause.failed);
  }

  /// F-37: how long an answered call may take to connect for the first time,
  /// from the answer (callee: the accept, caller: the rtc_answer). Nothing
  /// else ends a call whose peer went silent after the answer — ICE that never
  /// starts reports no failure — and its microphone is open meanwhile. A
  /// connected call that breaks has [iceRecoveryDeadline].
  static const Duration connectDeadline = Duration(seconds: 45);
  Timer? _connectTimer;

  void _startConnectDeadline(String callId) {
    if (_everConnected || _connectTimer != null) return;
    _connectTimer = Timer(connectDeadline, () {
      _connectTimer = null;
      if (_callId != callId || _everConnected) return;
      debugPrint('[CallService] not connected ${connectDeadline.inSeconds}s after the answer — ending');
      _sendCallEndUnawaited('failed');
      unawaited(_cleanup(endedReason: 'failed', cause: CallEndCause.failed));
    });
  }

  /// The current outgoing call's invite has been sent (a failed start then
  /// tells the callee; before it, there is nobody to tell).
  bool _startInviteSent = false;

  Future<void> _startCallImpl({
    required String callId,
    required String recipientSnowchatId,
    required bool alwaysRelay,
    String? remoteDisplayName,
    required String systemCallName,
  }) async {
    _startInviteSent = false;

    _callId = callId;
    _openCallScope();
    _remoteSnowchatId = recipientSnowchatId;
    _remoteDisplayName = remoteDisplayName;
    _alwaysRelay = alwaysRelay;
    _isOfferer = true;
    // The offerer applies no offer (SC-36): nothing buffered is of use.
    _clearOfferBuffer();
    _emit(CallServiceStatus.outgoing);

    // 2026-05-04 — Pre-warm Signal Double Ratchet for long-idle peers.
    // User report (first call after both devices were idle 10min+): the recipient's stale
    // ratchet fails to decrypt the invite envelope → CallKit not shown +
    // caller rings forever (earlier the 30s timeout fix). The right way: if idle 1h+,
    // force archive_reset on the sender side → the next invite is sent as a prekey-message
    // (X3DH bootstrap) → the recipient ignores the stale session and does a
    // fresh bootstrap → decrypts fine from the very first attempt.
    //
    // Cost: prekey bundle fetch + X3DH ~ 1-2s. Zero impact with activity under 1h
    // (lastEncryptTimestamp is recent). Within the 5min cooldown even force is cooldown-
    // skipped, but startCall's 1h threshold controls it automatically.
    final lastSent =
        _signaling.sessionManager.lastEncryptTimestamp(recipientSnowchatId);
    final idleAge = lastSent == null
        ? const Duration(days: 365)
        : DateTime.now().difference(lastSent);
    if (idleAge > const Duration(hours: 1)) {
      debugPrint('[CallService] startCall — peer idle ${idleAge.inMinutes}min '
          '> 1h → pre-warm via archive_reset (force) for fresh X3DH');
      try {
        await _signaling.sessionManager
            .archiveAndResetSession(recipientSnowchatId, force: true);
      } catch (e) {
        debugPrint('[CallService] startCall pre-warm failed (non-fatal): '
            '${e.runtimeType}');
      }
    }

    // The user may have ended the call during the pre-warm: the timer below
    // would end the next one.
    _ensureSameCall(callId, 'pre-warm');

    // 2026-05-04 fix: outgoing answer timeout (RFC 3261 Timer B = 32s).
    // User report — even when the recipient declined/accepted, in the race where sealed_call_signaling
    // never reaches the server (first attempt after long idle, socket
    // disconnect, encryption fail, etc.) the caller rings forever. As a safety net,
    // auto-ended if no answer comes within 30s. Timer cancelled at _emit(connecting/active)
    // — zero impact on the normal path.
    _scheduleOutgoingTimeout();

    // Design 2026-12-18 §6.4 / §7.5 (D-17): the system call first, then the
    // microphone. On Android the media opens only inside a Telecom call (the
    // call's mode and route are Telecom's); on iOS CallKit activates the audio
    // session (CXStartCallAction → didActivate) and the app never does. A
    // system call that cannot start folds the call: the old fallback (the app
    // activating the session itself, v204) left both sides silent — no
    // PhoneCall priority without CallKit.
    final ckm = _callKit;
    if (ckm != null) {
      // L-4: the call before may still hold the plugin's one record for its
      // busy tone (D-25) — it is over: its tone stops and its record ends now,
      // or this start would be refused as busy and fold as "Call failed".
      await _endBusyTone();
      _ensureSameCall(callId, 'busy tone end');
      if (!await ckm.startOutgoing(callId: callId, calleeName: systemCallName)) {
        throw const _SystemCallRefused();
      }
      _ensureSameCall(callId, 'system call start');
      await _awaitAudioActivation(callId);
      _ensureSameCall(callId, 'audio activation');
    }
    await _acquireLocalStream(callId);

    final iceServers = await _turnManager.getIceServers();
    await _createPeerConnection(callId: callId, iceServers: iceServers, relay: alwaysRelay);

    // Send call_invite (meta only — actual SDP follows as rtc_offer). It
    // carries no name: the receiver names the caller from what it knows.
    // Stage 4 (design 2026-12-08 §6.4): on an organisation build it carries
    // this account's organisation proof — the callee's policy decides on it.
    final orgProof = await _ownOrgProof?.call();
    _ensureSameCall(callId, 'start');
    _startSignalWindow();
    final invite = await _sendCallSignal(recipientSnowchatId, callId, 'call_invite', {
      'callId': callId,
      'alwaysRelay': alwaysRelay,
      'mediaType': 'audio',
      'orgProof': ?orgProof,
    });
    if (invite.isGone) throw const _CallCancelledException('call ended while the invite waited');
    _ensureSameCall(callId, 'invite');
    // An invite with no ack may have reached the server (the callee may ring):
    // a failed start tells the callee. One the server refused, or that never
    // left (no connection), rang nowhere — no call_end follows it (it would
    // leave a missed-call row for a call that never rang).
    if (!invite.isError || invite.errorCode == CallSignaling.ackTimeoutCode) {
      _startInviteSent = true;
    }
    if (invite.isError) throw _SignalNotSent('call_invite', invite.errorCode);

    // Create + send SDP offer. No constraints: flutter_webrtc reads only
    // 'mandatory' / 'optional' from them (the offerToReceive* keys it was
    // given were never applied — the audio transceiver comes from addTrack).
    final pc = _pc!;
    final offer = await pc.createOffer();
    _ensureSameCall(callId, 'offer');
    _armIceGather();
    await pc.setLocalDescription(offer);
    _ensureSameCall(callId, 'offer set');
    _localIceUfrag = _sdpUfrag(offer.sdp ?? '');
    _iceDiag('offer set', localSdp: offer.sdp);

    // Phase G: Extract local DTLS fingerprint for SAS computation.
    // Envelope (Sealed Sender + DR) already authenticates SDP content end-to-end;
    // SAS provides a second user-audible layer of MITM defense.
    // The a=fingerprint line is identical even after ICE candidates are inlined, so it is
    // safe to extract from the SDP right after createOffer.
    _localFingerprint = _safeParseFingerprint(offer.sdp);

    // [Trickle ICE off] Wait until gather completes, then extract the candidate-inlined
    // SDP from _pc.localDescription.
    final finalSdp = await _waitForIceGatherAndGetLocalSdp(fallback: offer.sdp);
    _ensureSameCall(callId, 'offer gathering');
    _iceDiag('offer out', localSdp: finalSdp);

    final fpSig = _fingerprintSignatureField(finalSdp);
    if (fpSig == null) {
      await _endOnLocalSigningFailed(_callId);
      return;
    }
    final sendingOffer = _sendCallSignal(recipientSnowchatId, callId, 'rtc_offer', {
      'callId': callId,
      'sdp': finalSdp,
      'iceTrickle': 1,
      ...fpSig,
    });
    // The offer is in the send line: candidates found from now on follow it.
    _releaseTrickle();
    final sentOffer = await sendingOffer;
    if (sentOffer.isGone) throw const _CallCancelledException('call ended while the offer waited');
    _ensureSameCall(callId, 'offer');
    // Without the offer the callee can never answer: end now (failed, the
    // callee told) instead of ringing back for 30 s.
    if (sentOffer.isError) throw _SignalNotSent('rtc_offer', sentOffer.errorCode);

    // QA-12: the caller stays `outgoing` (its screen "Calling…", the ringback) until the
    // recipient answers — _handleRemoteAnswer moves it to `connecting` (features/call/CLAUDE.md
    // §2.2: outgoing → connecting on the answer). It used to go `connecting` here, right after
    // its own offer, and the screen showed a call under way while the other phone still rang.

    // Phase J (§26): ringback — the caller hears it until the callee answers and the
    // media connects. The plugin plays it on the live system call (iOS: once CallKit
    // activated the session); the callee's ring is the system's.
    _startRingback();
  }

  /// [Trickle ICE off] Start waiting for a new round of candidate gathering —
  /// called right before every setLocalDescription that starts one (the first
  /// offer, every answer, every ICE-restart offer). The completer, not the
  /// connection's cached gathering state, says when the round is done: after
  /// a restart the cached state still reads Complete from the round before.
  void _armIceGather() {
    final previous = _iceGatheringCompleter;
    if (previous != null && !previous.isCompleted) previous.complete();
    _iceGatheringCompleter = Completer<void>();
    _iceSettleTimer?.cancel();
    _iceSettleTimer = null;
    _iceGatherHasRelay = false;
    // Mid-call candidates wait until this round's SDP is in the send line.
    _trickleHeld = true;
    _iceGatherSeen.clear();
    _iceGatherClock
      ..reset()
      ..start();
  }

  /// [Trickle ICE off] A candidate came in a round that already holds a relay
  /// candidate: (re)start the settle timer. When [iceGatherSettle] passes with no
  /// new candidate, the round is done — the SDP then carries every candidate
  /// gathered so far, a relay one among them.
  void _restartIceSettle() {
    final round = _iceGatheringCompleter;
    if (round == null || round.isCompleted) return;
    _iceSettleTimer?.cancel();
    _iceSettleTimer = Timer(iceGatherSettle, () {
      if (!identical(round, _iceGatheringCompleter) || round.isCompleted) return;
      debugPrint('[CallService] ICE gather settled — sending SDP '
          '(after ${_iceGatherClock.elapsedMilliseconds}ms, found: ${_iceGatherSeen.join(' ')})');
      round.complete();
    });
  }

  /// [Trickle ICE off] Wait for the gathering round started by [_armIceGather]
  /// — until it completes, settles ([_restartIceSettle]) or reaches
  /// [iceGatherTimeout] — then return the SDP from _pc.localDescription.
  /// On timeout, the current local SDP (or [fallback]) — relay-only calls
  /// gather ICE quickly so connectivity impact is minimal.
  Future<String?> _waitForIceGatherAndGetLocalSdp({String? fallback}) async {
    if (_pc == null) return fallback;
    final c = _iceGatheringCompleter;
    if (c != null && !c.isCompleted) {
      try {
        await c.future.timeout(iceGatherTimeout);
      } on TimeoutException {
        debugPrint('[CallService] ICE gather timeout — sending current SDP '
            '(after ${_iceGatherClock.elapsedMilliseconds}ms, found: ${_iceGatherSeen.join(' ')})');
      }
    }
    if (kDebugMode || kProfileMode) unawaited(_logGatheredCandidates());
    return (await _pc?.getLocalDescription())?.sdp ?? fallback;
  }

  /// [Trickle ICE off] The kind of one gathered candidate for the gathering
  /// diagnostics: `type/protocol` plus the TCP type when there is one (for
  /// example `relay/udp`, `host/tcp/passive`). Never the address. Null when
  /// the line does not parse.
  static String? _candidateKind(String? line) {
    if (line == null) return null;
    final parts = line.trim().split(RegExp(r'\s+'));
    final typIndex = parts.indexOf('typ');
    if (parts.length < 3 || typIndex < 0 || typIndex + 1 >= parts.length) return null;
    final tcpIndex = parts.indexOf('tcptype');
    final tcpType =
        tcpIndex >= 0 && tcpIndex + 1 < parts.length ? '/${parts[tcpIndex + 1]}' : '';
    return '${parts[typIndex + 1]}/${parts[2].toLowerCase()}$tcpType';
  }

  /// [Trickle ICE off] Debug output at the end of a gathering round: the local
  /// candidates the connection holds, from getStats — kind, transport, the
  /// transport to the relay server and that server's URL. A relay server with
  /// no candidate here is one that did not answer in time. Never an address.
  Future<void> _logGatheredCandidates() async {
    final pc = _pc;
    if (pc == null) return;
    try {
      final reports = await pc.getStats();
      final lines = <String>[];
      for (final r in reports) {
        if (r.type != 'local-candidate') continue;
        final v = r.values;
        lines.add([
          v['candidateType'],
          v['protocol'],
          if (v['relayProtocol'] != null) 'via=${v['relayProtocol']}',
          if (v['url'] != null) 'url=${v['url']}',
          if (v['networkType'] != null) 'net=${v['networkType']}',
        ].join(' '));
      }
      debugPrint('[CallService] ICE local candidates (${lines.length}): ${lines.join(' | ')}');
    } catch (e) {
      debugPrint('[CallService] ICE local candidates unavailable: ${e.runtimeType}');
    }
  }

  /// [ICE restart diagnostics — 2026-12-17] Debug/profile output at one step of
  /// an offer/answer exchange, to tell why a restart answer once gathered
  /// nothing (Galaxy Wi-Fi off/on test, 2026-12-17): the native signaling,
  /// gathering and connection states, whether the SDP's ICE credentials changed
  /// from the previous SDP of that side (changed / same / first — never the
  /// value) and the kinds of the candidates it carries (never an address).
  /// Runs unawaited: the native state queries are sent before the next call on
  /// the connection, so they read the state at this step.
  void _iceDiag(String stage, {String? remoteSdp, String? localSdp}) {
    if (!(kDebugMode || kProfileMode)) return;
    final pc = _pc;
    if (pc == null) return;
    final parts = <String>[];
    if (remoteSdp != null) {
      final ufrag = _sdpUfrag(remoteSdp);
      parts.add('remoteUfrag=${_ufragChange(_diagRemoteUfrag, ufrag)} '
          'remoteCands=${_sdpCandidateKinds(remoteSdp)}');
      _diagRemoteUfrag = ufrag;
    }
    if (localSdp != null) {
      final ufrag = _sdpUfrag(localSdp);
      parts.add('localUfrag=${_ufragChange(_diagLocalUfrag, ufrag)} '
          'localCands=${_sdpCandidateKinds(localSdp)}');
      _diagLocalUfrag = ufrag;
    }
    unawaited(() async {
      String signaling = '?', gathering = '?', connection = '?';
      try {
        final states = await Future.wait<Object?>([
          pc.getSignalingState(),
          pc.getIceGatheringState(),
          pc.getIceConnectionState(),
        ]);
        signaling = '${states[0]}'.split('.').last;
        gathering = '${states[1]}'.split('.').last;
        connection = '${states[2]}'.split('.').last;
      } catch (_) {/* test fakes and closed connections: states stay unknown */}
      debugPrint('[CallService] ICE diag $stage: signaling=$signaling gathering=$gathering '
          'connection=$connection ${parts.join(' ')}');
    }());
  }

  /// [ICE restart diagnostics] The first a=ice-ufrag value of an SDP — kept in
  /// memory only to compare with the next SDP; never logged.
  static String? _sdpUfrag(String sdp) =>
      RegExp(r'^a=ice-ufrag:(\S+)', multiLine: true).firstMatch(sdp)?.group(1);

  static String _ufragChange(String? previous, String? current) {
    if (current == null) return 'none';
    if (previous == null) return 'first';
    return previous == current ? 'same' : 'changed';
  }

  /// [ICE restart diagnostics] The candidates an SDP carries, counted by kind
  /// ([_candidateKind]) — for example `host/udp×2 relay/udp×1`, or `none`.
  static String _sdpCandidateKinds(String sdp) {
    final counts = <String, int>{};
    for (final m in RegExp(r'^a=(candidate:.*)$', multiLine: true).allMatches(sdp)) {
      final kind = _candidateKind(m.group(1)) ?? 'unparsed';
      counts[kind] = (counts[kind] ?? 0) + 1;
    }
    if (counts.isEmpty) return 'none';
    return counts.entries.map((e) => '${e.key}×${e.value}').join(' ');
  }

  /// [ICE restart diagnostics] Debug/profile output when ICE connects: the kinds
  /// of the selected candidate pair (local and remote candidate type, transport,
  /// relay transport, network type) from getStats — never an address.
  Future<void> _logSelectedPair() async {
    if (!(kDebugMode || kProfileMode)) return;
    final pc = _pc;
    if (pc == null) return;
    try {
      final reports = await pc.getStats();
      final byId = <String, Map<dynamic, dynamic>>{
        for (final r in reports) r.id: r.values,
      };
      String? pairId;
      for (final r in reports) {
        if (r.type == 'transport' && r.values['selectedCandidatePairId'] != null) {
          pairId = '${r.values['selectedCandidatePairId']}';
          break;
        }
      }
      if (pairId == null) {
        for (final r in reports) {
          if (r.type == 'candidate-pair' &&
              r.values['state'] == 'succeeded' &&
              r.values['nominated'] == true) {
            pairId = r.id;
            break;
          }
        }
      }
      final pair = pairId == null ? null : byId[pairId];
      if (pair == null) {
        debugPrint('[CallService] ICE selected pair: none in stats');
        return;
      }
      String side(Object? id) {
        final c = byId['$id'];
        if (c == null) return '?';
        return [
          c['candidateType'],
          c['protocol'],
          if (c['relayProtocol'] != null) 'via=${c['relayProtocol']}',
          if (c['networkType'] != null) 'net=${c['networkType']}',
        ].join(' ');
      }
      debugPrint('[CallService] ICE selected pair: local=${side(pair['localCandidateId'])} '
          'remote=${side(pair['remoteCandidateId'])}');
    } catch (e) {
      debugPrint('[CallService] ICE selected pair unavailable: ${e.runtimeType}');
    }
  }

  /// [Diagnostics, debug/profile only — 2026-12-17] Every 2 s while the call
  /// lasts: the audio packets received and sent since the last read, the
  /// received audio's energy, the selected pair's bytes, and the selected pair
  /// whenever it changes (kinds and networks only, never addresses). For the
  /// one-way audio of the hotspot test, where ICE stayed connected on both
  /// sides. Started at the first Connected; [_cleanup] stops it.
  void _startMediaDiag() {
    if (!(kDebugMode || kProfileMode) || _mediaDiagTimer != null || _pc == null) return;
    _mediaDiagTimer = Timer.periodic(const Duration(seconds: 2), (_) => unawaited(_readMediaDiag()));
  }

  Future<void> _readMediaDiag() async {
    final pc = _pc;
    if (pc == null) return;
    try {
      final reports = await pc.getStats();
      if (!identical(pc, _pc)) return;
      final byId = <String, Map<dynamic, dynamic>>{for (final r in reports) r.id: r.values};
      num? inPkts, outPkts, inEnergy, pairIn, pairOut;
      String? pairId;
      for (final r in reports) {
        final v = r.values;
        if (r.type == 'inbound-rtp' && (v['kind'] ?? v['mediaType']) == 'audio') {
          inPkts = v['packetsReceived'] as num?;
          inEnergy = v['totalAudioEnergy'] as num?;
        } else if (r.type == 'outbound-rtp' && (v['kind'] ?? v['mediaType']) == 'audio') {
          outPkts = v['packetsSent'] as num?;
        } else if (r.type == 'transport' && v['selectedCandidatePairId'] != null) {
          pairId = '${v['selectedCandidatePairId']}';
        }
      }
      final pair = pairId == null ? null : byId[pairId];
      if (pair != null) {
        pairIn = pair['bytesReceived'] as num?;
        pairOut = pair['bytesSent'] as num?;
      }
      String side(Object? id) {
        final c = byId['$id'];
        if (c == null) return '?';
        return [
          c['candidateType'],
          c['protocol'],
          if (c['relayProtocol'] != null) 'via=${c['relayProtocol']}',
          if (c['networkType'] != null) 'net=${c['networkType']}',
        ].join(' ');
      }
      final pairText = pair == null
          ? 'none'
          : 'local=${side(pair['localCandidateId'])} remote=${side(pair['remoteCandidateId'])}';
      if (pairText != _mediaDiagPair) {
        debugPrint('[CallService] media diag pair: $pairText');
        _mediaDiagPair = pairText;
        // Another pair counts its own bytes: its first reading is shown whole.
        _mediaDiagLast.remove('pairIn');
        _mediaDiagLast.remove('pairOut');
      }
      String delta(String key, num? now) {
        if (now == null) return '?';
        final before = _mediaDiagLast[key];
        _mediaDiagLast[key] = now;
        if (before == null) return '$now';
        final d = now - before;
        return d is double ? d.toStringAsFixed(4) : '+$d';
      }
      debugPrint('[CallService] media diag: audio in ${delta('in', inPkts)} pkts, '
          'out ${delta('out', outPkts)} pkts, in energy ${delta('energy', inEnergy)}, '
          'pair bytes in ${delta('pairIn', pairIn)} out ${delta('pairOut', pairOut)}');
    } catch (e) {
      debugPrint('[CallService] media diag unavailable: ${e.runtimeType}');
    }
  }

  // ---------------------------------------------------------------------------
  // Callee side
  // ---------------------------------------------------------------------------

  /// On remote invite receipt, only transitions internal state outgoing→incoming.
  /// CallNotifier calls this method to display the incoming UI.
  void handleIncomingInvite({
    required String callId,
    required String callerSnowchatId,
    required bool remoteWantsRelay,
    String? callerDisplayName,
  }) {
    // Fix B revised (2026-05-06) — anti-replay guard.
    //
    // If we recently fell back to ended for this same callId, a late-arriving
    // invite (caller retry after we already gave up + cleaned up) MUST NOT
    // raise a fresh CallKit. Send call_end back so caller stops ringing too,
    // and abort. 60s window matches server-side voip:active_push TTL.
    // SC-43 §2.5-6: the reply goes only to an account this user vouched for
    // (the call's peer is already wiped — core/call/CLAUDE.md §5.2).
    if (_isRecentlyEnded(callId)) {
      debugPrint('[CallService] invite for a call that already ended — rejected');
      // Round 2: the peer has had this call's end already — no second one.
      if (_recentlyEndedTold.contains(callId)) return;
      unawaited(_replyEndIfKnown(
        callerSnowchatId,
        callId,
        reason: 'ended',
        boundPeerCounts: false,
      ));
      return;
    }

    // Phase 8.2 §25 — Dual-delivery dedup (PushKit + socket).
    // The same call_invite envelope arrives twice for iOS recipients (push
    // path + socket relay). The second arrival must NOT fall through to the
    // `_status != idle` busy branch — that would teardown the in-flight call.
    if (_status == CallServiceStatus.incoming && _callId == callId) {
      debugPrint('[CallService] invite dedup — the same call already rings');
      return;
    }
    if (_status != CallServiceStatus.idle) {
      // Busy (§9.3) — told only to a known peer (SC-43 §2.5-6): the call's
      // own peer or an account this user vouched for. Any other account's
      // invite is dropped without a word ("in a call" is a presence signal).
      unawaited(_replyEndIfKnown(
        callerSnowchatId,
        callId,
        reason: 'busy',
        boundPeerCounts: true,
      ));
      return;
    }
    _callId = callId;
    _openCallScope();
    _remoteSnowchatId = callerSnowchatId;
    _remoteDisplayName = callerDisplayName;
    _alwaysRelay = remoteWantsRelay;
    // SC-36: the call is bound to its caller — only its buffered offer stays.
    _keepOfferSlotOnly(callerSnowchatId);
    _emit(CallServiceStatus.incoming);
    _scheduleIncomingTimeout(callId);
    // The callee's ring is the system's (the plugin's CallKit / Telecom call —
    // design 2026-12-18 D-3): the app plays no ringtone of its own.
  }

  /// Invoked when the user taps accept. Prepares PeerConnection and sends rtc_answer.
  Future<void> acceptCall({required bool localAlwaysRelay}) async {
    // One accept at a time: a second one while the first waits (a plugin
    // replay on resume, a second tap) would set the call up twice.
    final callId = _callId;
    if (_status != CallServiceStatus.incoming || callId == null) {
      throw StateError('No incoming call to accept');
    }
    if (_accepting == callId) {
      debugPrint('[CallService] acceptCall — an accept is already running, dropped');
      return;
    }
    _accepting = callId;
    try {
      await _acceptCallImpl(callId, localAlwaysRelay: localAlwaysRelay);
    } on _CallCancelledException catch (e) {
      // 2026-05-04 fix: state race audit. cleanup fires in the middle of accept →
      // orphan resources cleaned up → silent return.
      debugPrint('[CallService] acceptCall cancelled mid-setup: ${e.reason}');
    } catch (e) {
      // F-36: no relay credentials, no microphone, an offer that cannot be
      // applied — the call ends here as a failed start does, and the caller is
      // told why. Before, only a missing microphone did: any other failure
      // left the microphone open on a call that showed nothing.
      await _endFailedSetup(callId, e, tellPeer: true);
    } finally {
      if (_accepting == callId) _accepting = null;
    }
  }

  Future<void> _acceptCallImpl(String callId, {required bool localAlwaysRelay}) async {
    final sw = Stopwatch()..start();
    debugPrint('[CallService] acceptCall ENTER');
    _cancelIncomingTimeout();
    _startConnectDeadline(callId);
    _alwaysRelay = _alwaysRelay || localAlwaysRelay;
    // Design §8.1: the app took the call's answer — the plugin stops
    // replaying it to a new engine.
    unawaited(_callKit?.acknowledgeAnswered(callId));
    // iOS: CallKit activates the call's audio session after the answer
    // (the system UI's, or CallKitManager.answer from the app's screen); the
    // media waits for it (design §6.3), at most [audioActivationWait].
    await _awaitAudioActivation(callId);
    _ensureSameCall(callId, 'audio activation');
    debugPrint('[CallService] acceptCall audioSession ${sw.elapsedMilliseconds}ms');
    // The permission itself is asked on the first run
    // (core/permissions/microphone_permission.dart).
    await _acquireLocalStream(callId);
    debugPrint('[CallService] acceptCall localStream ${sw.elapsedMilliseconds}ms');

    final iceServers = await _turnManager.getIceServers();
    debugPrint('[CallService] acceptCall iceServers ${sw.elapsedMilliseconds}ms');
    await _createPeerConnection(callId: callId, iceServers: iceServers, relay: _alwaysRelay);
    debugPrint('[CallService] acceptCall peerConn ${sw.elapsedMilliseconds}ms');
    _ensureSameCall(callId, 'set-up');
    final peer = _remoteSnowchatId!;

    // Connecting BEFORE anything is sent (2026-12-15): the sends below may
    // wait for the connection, and an `incoming` status meanwhile let a
    // second accept or a decline through (both guard on incoming).
    _emit(CallServiceStatus.connecting);
    _startSignalWindow();

    // call_answer: its failure does not end the call — the caller ignores it
    // and waits for the rtc_answer, which decides. Not awaited: the answer to
    // the offer is made meanwhile; one send line per peer keeps the order.
    unawaited(_sendCallSignal(peer, callId, 'call_answer', {'callId': callId}).then(
      (r) {
        if (r.isError && !r.isGone) {
          debugPrint('[CallService] call_answer not sent (${r.errorCode}) — the rtc_answer decides');
        }
      },
      onError: (Object e) => debugPrint('[CallService] call_answer failed (${e.runtimeType})'),
    ));
    debugPrint('[CallService] acceptCall EXIT ${sw.elapsedMilliseconds}ms');

    // [Pre-accept offer buffer] Process the bound peer's rtc_offer that arrived before _pc was
    // created (SC-36: only that peer's slot). Usually the caller sends invite + offer together,
    // so this is almost always populated.
    final pending = _takeOfferSlot(peer);
    if (pending != null) {
      debugPrint('[CallService] processing the buffered rtc_offer');
      await _handleRemoteOffer(pending);
    }
  }

  /// User decline. [reason] default 'declined' — for the CallKit ringer timeout case it is
  /// called with 'timeout' to trigger the missed call system message (V1.0.1 §2.2).
  ///
  /// I-1 D-3 (SC-43 §2.5-6): a ring timeout is no user action, and its call_end
  /// tells the caller this device got the call — it goes only to a caller this
  /// user vouched for, as for a timed-out window whose invite was never read
  /// (CallNotifier.declinePendingVoipCall). The caller gives up on its own
  /// after 30 s anyway. A user's decline is always answered.
  ///
  /// P4 review M-1: 'busy' — the plugin holds another call and made no record
  /// for this one: the caller hears busy under the rule of an invite that
  /// arrives during a call (a vouched caller only — the call holding the
  /// plugin is not this one) and nothing else is kept (no record, no
  /// missed-call row — CallNotifier).
  ///
  /// One decline per call: of two declines of the same call (two end paths
  /// of one ringing call — P4 review round 2, N-2) the second finds the call
  /// ended after its vouch read and sends nothing (_cleanup wipes the call id
  /// before its first await).
  ///
  /// The call_end is not awaited; it is held by the facade
  /// (CallKitManager.holdEnd) before the cleanup ends the call's record, so
  /// the record's end is acknowledged only once it settled (device test P4).
  Future<void> declineCall({String reason = 'declined'}) async {
    final peer = _remoteSnowchatId;
    final callId = _callId;
    if (peer == null || callId == null) return;
    final answer = !isAutomaticEndReason(reason) || await _vouched(peer);
    // The vouch read awaited: the call may have ended meanwhile.
    if (_callId != callId) return;
    // Not awaited (2026-12-15): with no connection the call_end may wait,
    // and the call must not stay "incoming" meanwhile (a new call would get
    // busy).
    if (answer) _sendCallEndUnawaited(reason);
    await _cleanup(endedReason: reason, cause: switch (reason) {
      'declined' => CallEndCause.declinedByUser,
      'timeout' => CallEndCause.unanswered,
      // No record of this call in the plugin: nothing to end.
      'busy' => CallEndCause.endedByApp,
      _ => CallEndCause.failed,
    });
  }

  /// SC-43 §2.5-6: an end no user asked for here — the ring ran out
  /// ('timeout', also a system reset of a call that only rang, D-22) or the
  /// device holds another call ('busy'). Its call_end tells the caller this
  /// device got the call, so it goes only to a caller this user vouched for.
  /// Every other reason (the user's decline, a failure of an answered call)
  /// is always told.
  static bool isAutomaticEndReason(String reason) => reason == 'timeout' || reason == 'busy';

  /// SC-43: whether this user vouched for [snowId] — the reader every
  /// automatic call_end goes through (a failed read is no).
  Future<bool> isVouchedPeer(String snowId) => _vouched(snowId);

  // ---------------------------------------------------------------------------
  // Mid-call controls
  // ---------------------------------------------------------------------------

  /// End call (user pressed the end button: [reason] 'ended'). D-22: the
  /// system's call service reset the call's record — the call cannot go on
  /// and the peer is told 'failed'. The call_end is held by the facade before
  /// the cleanup ends the call's record (CallKitManager.holdEnd).
  Future<void> endCall({String reason = 'ended'}) async {
    debugPrint('[CallService] endCall ENTER status=$_status');
    // Fire-and-forget signaling — so _cleanup isn't tied to socket ack timeout.
    // If the peer is offline / socket asleep, ack may not arrive for up to 30s, forcing
    // the user to wait 30s for the 'ended → idle' transition. Ignore end-signal failures —
    // the peer self-terminates on ICE timeout.
    _sendCallEndUnawaited(reason);
    final sw = Stopwatch()..start();
    await _cleanup(
      endedReason: reason,
      cause: reason == 'failed' ? CallEndCause.failed : CallEndCause.endedByApp,
    );
    debugPrint('[CallService] endCall cleanup ${sw.elapsedMilliseconds}ms');
  }

  /// The call's mute: every local audio track now, and the microphone when it
  /// opens later (_acquireLocalStream) — an iOS CallKit mute can come before
  /// the accepted call has its microphone. Reset by _cleanup.
  void setMuted(bool muted) {
    _muted = muted;
    final tracks = _localStream?.getAudioTracks() ?? const <MediaStreamTrack>[];
    for (final track in tracks) {
      track.enabled = !muted;
    }
    debugPrint('[CallService] mute=$muted tracks=${tracks.length}');
  }

  void toggleMute() => setMuted(!_muted);

  // ---------------------------------------------------------------------------
  // Remote signaling event dispatch
  // ---------------------------------------------------------------------------

  /// Queue a remote event (SC-36: one at a time, in arrival order). When
  /// nothing is being handled it runs at once.
  void _enqueueRemoteEvent(CallSignalingEvent event) {
    _remoteQueue.add(event);
    if (!_draining) unawaited(_drainRemoteEvents());
  }

  Future<void> _drainRemoteEvents() async {
    _draining = true;
    try {
      while (_remoteQueue.isNotEmpty) {
        await _dispatchRemoteEvent(_remoteQueue.removeFirst());
      }
    } finally {
      _draining = false;
      final drained = _drained;
      _drained = null;
      drained?.complete();
    }
  }

  /// Completes once every remote event received so far has been handled —
  /// an accept that injected envelopes reads the call state after it.
  Future<void> remoteEventsSettled() {
    if (!_draining) return Future<void>.value();
    return (_drained ??= Completer<void>()).future;
  }

  /// SC-36 / SC-51 dispatch rules (design 2026-11-30-audit-1130-fixes §1.1):
  ///  - retry_receipt: always (CallSignaling resends only to the account the
  ///    original envelope went to).
  ///  - bound (a peer is set): only the peer's signals count; any other
  ///    sender's are dropped — its call_invite gets the busy path.
  ///  - unbound: call_invite binds the call to its sender; rtc_offer waits in
  ///    the per-sender buffer; call_end is the narrowed Fix B; anything else
  ///    is dropped.
  Future<void> _dispatchRemoteEvent(CallSignalingEvent event) async {
    try {
      if (event.type == 'retry_receipt') {
        // 2026-05-04 Signal Retry Receipt — the recipient could not decrypt
        // an envelope we sent and asks for it again: looked up by hash in the
        // sent cache, re-encrypted on a fresh session and resent.
        final hash = event.data['envelopeHash'] as String?;
        if (hash == null || hash.isEmpty) return;
        // Not awaited: the resend may wait for the connection, and the queue
        // must go on (a call_end behind it ends the call at once).
        unawaited(_signaling.handleRetryReceipt(hash, event.senderSnowchatId));
        return;
      }
      if (event.orgRefused) {
        await _closeRefusedInvite(event);
        return;
      }
      final peer = _remoteSnowchatId;
      if (peer != null) {
        await _dispatchBound(event, peer);
      } else {
        await _dispatchUnbound(event);
      }
    } catch (e) {
      debugPrint('[CallService] dispatch error: ${e.runtimeType}');
    }
  }

  /// R-03 (F-27): an invite the organisation's block policy refused (CallSignaling). A push may have raised its
  /// system window before the invite was read: the windows of its call id are closed through the narrowed Fix B
  /// path — no missed-call row, nothing sent, no state change. Never the window of the call bound here.
  Future<void> _closeRefusedInvite(CallSignalingEvent event) async {
    final callId = event.data['callId'];
    if (callId is! String || callId.isEmpty) return;
    final read = _systemCallWindows;
    if (read == null) return;
    var windows = const <SystemCallWindow>[];
    try {
      windows = await read();
    } catch (e) {
      debugPrint('[CallService] system call windows unreadable: ${e.runtimeType}');
      return;
    }
    final bound = _callId;
    if (bound != null && bound.toLowerCase() == callId.toLowerCase()) return;
    final target = callId.toLowerCase();
    final matched = <String>[
      for (final w in windows)
        if (w.callId != null && w.callId!.toLowerCase() == target) w.windowId,
    ];
    if (matched.isEmpty) return;
    _markRecentlyEnded(callId);
    debugPrint('[CallService] refused invite — ${matched.length} window(s) of that call closed');
    _unboundEndController.add(UnboundCallEnd(
      callId: callId,
      senderSnowchatId: event.senderSnowchatId,
      windowIds: matched,
      missedCall: false,
    ));
  }

  /// A call is bound to [peer].
  Future<void> _dispatchBound(CallSignalingEvent event, String peer) async {
    if (event.senderSnowchatId != peer) {
      // Another account: no state change, no end, no reply — except its own
      // invite, which takes the busy path (told only to a known peer).
      if (event.type == 'call_invite') _onRemoteInvite(event);
      return;
    }
    switch (event.type) {
      case 'call_invite':
        _onRemoteInvite(event);
        return;
      case 'call_answer':
        // Callee accepted — its rtc_answer follows (our offer went in startCall).
        return;
      case 'rtc_offer':
        // The offerer never applies an offer, restart or not: only it
        // restarts ICE, and the first offer is its own.
        if (_isOfferer) return;
        await _handleRemoteOffer(event);
        return;
      case 'rtc_answer':
        await _handleRemoteAnswer(event);
        return;
      case 'ice_candidate':
        await _handleRemoteCandidates(event);
        return;
      case 'call_end':
        await _handleRemoteEnd(event);
        return;
    }
  }

  /// No call is bound.
  Future<void> _dispatchUnbound(CallSignalingEvent event) async {
    switch (event.type) {
      case 'call_invite':
        _onRemoteInvite(event);
        return;
      case 'rtc_offer':
        await _bufferOffer(event);
        return;
      case 'call_end':
        await _handleUnboundEnd(event);
        return;
    }
  }

  void _onRemoteInvite(CallSignalingEvent event) {
    final callId = event.data['callId'] as String?;
    final wantsRelay = event.data['alwaysRelay'] as bool? ?? false;
    if (callId == null) return;
    handleIncomingInvite(
      callId: callId,
      callerSnowchatId: event.senderSnowchatId,
      remoteWantsRelay: wantsRelay,
      // This device's name for the caller — never the invite's.
      callerDisplayName: _peerName?.call(event.senderSnowchatId),
    );
  }

  /// Whether this user vouched for [snowId]; a failed read is no.
  Future<bool> _vouched(String snowId) async {
    final read = _isVouched;
    if (read == null) return false;
    try {
      return await read(snowId);
    } catch (_) {
      return false;
    }
  }

  /// SC-43 §2.5-6: an automatic call_end ([reason] busy / ended) goes only to
  /// a known peer — one this user vouched for, or (when [boundPeerCounts])
  /// the peer of the call bound now. Anyone else is not answered.
  Future<void> _replyEndIfKnown(
    String caller,
    String callId, {
    required String reason,
    required bool boundPeerCounts,
  }) async {
    final known = (boundPeerCounts && caller == _remoteSnowchatId) ||
        await _vouched(caller);
    if (!known) return;
    try {
      await _signaling.sendSealedSignaling(
        recipientSnowchatId: caller,
        eventType: 'call_end',
        innerPayload: {'callId': callId, 'reason': reason},
      );
    } catch (_) {
      // Best effort, like every call_end.
    }
  }

  /// SC-36: an rtc_offer while no call is bound waits in its sender's slot.
  Future<void> _bufferOffer(CallSignalingEvent event) async {
    if (_isRecentlyEnded(event.data['callId'] as String?)) return;
    final sender = event.senderSnowchatId;
    final known = await _vouched(sender);
    // The vouch read awaited: a call bound meanwhile takes the bound rules.
    final peer = _remoteSnowchatId;
    if (peer != null) {
      await _dispatchBound(event, peer);
      return;
    }
    _storeOfferSlot(event, known: known);
  }

  /// Put [event] in its sender's slot (the latest offer replaces the one
  /// before), evicting when [offerBufferSenders] senders are held: a sender
  /// this user did not vouch for first, the oldest first.
  void _storeOfferSlot(CallSignalingEvent event, {required bool known}) {
    final sender = event.senderSnowchatId;
    _offerBuffer.remove(sender)?.expiry.cancel();
    while (_offerBuffer.length >= offerBufferSenders) {
      final evict = _offerBuffer.entries
          .firstWhere((e) => !e.value.known, orElse: () => _offerBuffer.entries.first)
          .key;
      _offerBuffer.remove(evict)?.expiry.cancel();
    }
    late final _BufferedOffer slot;
    slot = _BufferedOffer(
      event,
      known,
      Timer(offerBufferTtl, () {
        if (identical(_offerBuffer[sender], slot)) _offerBuffer.remove(sender);
      }),
    );
    _offerBuffer[sender] = slot;
  }

  /// The buffered offer of [sender], taken out of the buffer (null: none, or
  /// its slot expired).
  CallSignalingEvent? _takeOfferSlot(String sender) {
    final slot = _offerBuffer.remove(sender);
    if (slot == null) return null;
    slot.expiry.cancel();
    return slot.event;
  }

  /// Test seam: the offer buffered for [sender], if any (not taken out).
  @visibleForTesting
  CallSignalingEvent? bufferedOfferOf(String sender) => _offerBuffer[sender]?.event;

  /// A safety number for the current call, as [_maybeEmitSas] sends it (tests).
  @visibleForTesting
  void emitSasForTest(String sas) => _sasController.add(CallSasEvent(sas: sas));

  /// The call is bound to [sender]: every other sender's slot goes.
  void _keepOfferSlotOnly(String sender) {
    final others = _offerBuffer.keys.where((k) => k != sender).toList();
    for (final k in others) {
      _offerBuffer.remove(k)?.expiry.cancel();
    }
  }

  void _clearOfferBuffer() {
    for (final slot in _offerBuffer.values) {
      slot.expiry.cancel();
    }
    _offerBuffer.clear();
  }

  /// SC-36 narrowed Fix B. A call_end while no call is bound closes only the
  /// system call windows of its call id — the ringing window, or an accepted
  /// one whose invite is not read yet (an iOS cold start reads the invite
  /// only on accept, and has no cancel push: this is the only way its ring
  /// stops when the caller gives up). The window list is the plugin's, read
  /// now (CallKitManager.systemCallWindows) — never the memory of events
  /// Dart happened to receive. No _cleanup, no state change, no buffer or
  /// envelope-cache wipe: an end some other account queued for this device
  /// cannot touch the next call.
  Future<void> _handleUnboundEnd(CallSignalingEvent event) async {
    final callId = event.data['callId'];
    if (callId is! String || callId.isEmpty) return;
    final sender = event.senderSnowchatId;
    var windows = const <SystemCallWindow>[];
    final read = _systemCallWindows;
    if (read != null) {
      try {
        windows = await read();
      } catch (e) {
        debugPrint('[CallService] system call windows unreadable: ${e.runtimeType}');
      }
    }
    final target = callId.toLowerCase();
    final matched = <String>[
      for (final w in windows)
        if (w.callId != null && w.callId!.toLowerCase() == target) w.windowId,
    ];
    // The missed-call row is separate from the window match: a window the
    // caller's cancel push already closed still gets its row when the
    // sender is someone this user vouched for. P4 review round 2 (R2-4): not
    // for a call this device ended already — its end was handled here (the
    // caller's own outgoing call, whose callee's late automatic call_end is
    // no missed call; an incoming call declined or missed here, whose row is
    // there already or was never wanted). Its windows still close.
    final endedHere = _recentlyEndedHere.contains(callId);
    final missed = !endedHere && (matched.isNotEmpty || await _vouched(sender));
    // Both reads awaited: a call bound meanwhile takes the bound rules.
    final peer = _remoteSnowchatId;
    if (peer != null) {
      await _dispatchBound(event, peer);
      return;
    }
    // This call's invite must not ring when it comes after its end: a resumed
    // accept injects it after the window closed, and one this device could not
    // open is tried again for five minutes (CallSignaling.deviceRetryWindow).
    _markRecentlyEnded(callId, here: endedHere, ttl: CallSignaling.deviceRetryWindow);
    if (matched.isEmpty && !missed) return;
    debugPrint('[CallService] call_end with no bound call — '
        '${matched.length} window(s) of that call closed');
    _unboundEndController.add(UnboundCallEnd(
      callId: callId,
      senderSnowchatId: sender,
      senderDisplayName: _peerName?.call(sender),
      windowIds: matched,
      missedCall: missed,
      queuedAt: event.queuedAt,
    ));
  }

  Future<void> _handleRemoteOffer(CallSignalingEvent event) async {
    // [callId guard — 2026-04-21] Even with the concurrent-call block policy, if a 3rd party
    // starts a call while one is already active, the rtc_offer following that invite was being
    // injected into the current peer connection, breaking the audio route. Reject only when
    // _callId is set AND mismatches — a null _callId means the call_invite hasn't arrived
    // yet (push cold-launch + socket reconnect race fires rtc_offer first), in which case
    // we still want to buffer it; the buffer replay in acceptCall re-runs this guard once
    // _callId is set, so a genuinely 3rd-party offer is dropped at replay time. Field-confirmed
    // via TestFlight v198: rtc_offer arrived 4s before user Accept, was discarded here, and
    // the call connected media-less because no remote SDP ever reached the peer connection.
    final eventCallId = event.data['callId'] as String?;
    // Anti-replay: a late offer for an already-ended call must not reach the
    // offer buffer or the active peer connection.
    if (_isRecentlyEnded(eventCallId)) {
      debugPrint('[CallService] rtc_offer ignored — that call already ended');
      return;
    }
    if (_callId != null && eventCallId != _callId) {
      debugPrint('[CallService] rtc_offer ignored — another call id');
      return;
    }
    if (_pc == null) {
      // _pc does not exist yet = the user hasn't pressed accept. Buffered in the
      // peer's slot (SC-36) and processed at the end of acceptCall.
      debugPrint('[CallService] rtc_offer arrived before the peer connection — buffered');
      _storeOfferSlot(event, known: true);
      return;
    }
    final sdp = event.data['sdp'] as String?;
    if (sdp == null) return;

    // SC-10: a signed fingerprint must be the peer's — else the call ends.
    if (!await _remoteFingerprintAccepted(event, sdp)) {
      await _endOnFingerprintRejected(eventCallId);
      return;
    }
    // The check awaited: the call may have ended or changed meanwhile (the
    // same guard as above).
    final pc = _pc;
    if (pc == null || (_callId != null && eventCallId != _callId)) return;

    // The peer takes mid-call candidates (§6.3) — sticky for the call.
    if (event.data['iceTrickle'] == 1) _peerTrickles = true;

    // A restart offer with a newer offer of the same call queued behind it is
    // stale (it was sent before the offerer's network changed again): only the
    // newest one is answered (design 2026-12-17 §6.4).
    if (event.data['restart'] == true && _newerOfferQueued(event)) {
      debugPrint('[CallService] restart offer skipped — a newer one is queued');
      return;
    }

    // §6.4a: the offerer sends a restart offer again until its answer comes.
    // One already applied (the same ICE credentials) gets this side's answer
    // again — never a new negotiation, which could bring credentials the
    // offerer, its offer answered, would not apply.
    if (event.data['restart'] == true &&
        eventCallId != null &&
        _remoteIceUfrag != null &&
        _sdpUfrag(sdp) == _remoteIceUfrag) {
      await _answerAgain(eventCallId);
      return;
    }

    // The offerer's ICE restart: answer with freshly issued TURN credentials
    // too — this side's relay candidates come from them.
    if (event.data['restart'] == true && eventCallId != null) {
      await _refreshIceServers(eventCallId);
      if (!_isCurrent(pc)) return;
    }

    final restartTag = event.data['restart'] == true ? 'restart ' : '';
    _iceDiag('${restartTag}offer in', remoteSdp: sdp);
    await pc.setRemoteDescription(RTCSessionDescription(sdp, 'offer'));
    if (!_isCurrent(pc)) return;
    _remoteIceUfrag = _sdpUfrag(sdp);

    // The answer's round holds back mid-call candidates until the answer is
    // in the send line — released on every way out, a throw included.
    try {
      final answer = await pc.createAnswer();
      if (!_isCurrent(pc)) return;
      _armIceGather();
      await pc.setLocalDescription(answer);
      if (!_isCurrent(pc)) return;
      _localIceUfrag = _sdpUfrag(answer.sdp ?? '');
      _iceDiag('${restartTag}answer set', localSdp: answer.sdp);

      _localFingerprint = _safeParseFingerprint(answer.sdp);
      _maybeEmitSas(remoteSdp: sdp);

      // [Trickle ICE off] Send the final SDP after waiting for inline ICE candidates.
      final finalAnswer =
          await _waitForIceGatherAndGetLocalSdp(fallback: answer.sdp);
      if (!_isCurrent(pc)) return;
      _iceDiag('${restartTag}answer out', localSdp: finalAnswer);

      final fpSig = _fingerprintSignatureField(finalAnswer);
      if (fpSig == null) {
        await _endOnLocalSigningFailed(_callId);
        return;
      }
      // SC-36: the answer goes to the bound peer — never to whoever sent the
      // offer (the dispatcher only lets the peer's offers through anyway).
      final peer = _remoteSnowchatId;
      if (peer == null || eventCallId == null || _callId != eventCallId) return;
      // Not awaited: this runs in the remote event queue, and the send may wait
      // for the connection — the peer's call_end must be handled meanwhile.
      // _sendAnswer hands the answer to the send line before its first await.
      unawaited(_sendAnswer(
        peer,
        eventCallId,
        finalAnswer,
        fpSig,
        restart: event.data['restart'] == true,
      ));
    } finally {
      if (_isCurrent(pc)) _releaseTrickle();
    }
  }

  /// Whether the remote event queue holds an rtc_offer of the same call from
  /// the same sender behind [event] (the queue holds only events not yet
  /// handled).
  bool _newerOfferQueued(CallSignalingEvent event) => _remoteQueue.any((e) =>
      e.type == 'rtc_offer' &&
      e.senderSnowchatId == event.senderSnowchatId &&
      e.data['callId'] == event.data['callId']);

  /// Answerer: a restart offer that was already applied came again (§6.4a) —
  /// the current answer (its credentials, every candidate gathered since) is
  /// signed and sent again; nothing is negotiated.
  Future<void> _answerAgain(String callId) async {
    final RTCSessionDescription? desc;
    try {
      desc = await _pc?.getLocalDescription();
    } catch (e) {
      debugPrint('[CallService] answer not readable: ${e.runtimeType}');
      return;
    }
    final sdp = desc?.sdp;
    final peer = _remoteSnowchatId;
    if (_pc == null || _callId != callId || peer == null) return;
    if (desc?.type != 'answer' || sdp == null) return;
    debugPrint('[CallService] the same restart offer again — the same answer again');
    final fpSig = _fingerprintSignatureField(sdp);
    if (fpSig == null) {
      await _endOnLocalSigningFailed(callId);
      return;
    }
    unawaited(_sendAnswer(peer, callId, sdp, fpSig, restart: true));
  }

  /// Send the rtc_answer of call [callId]. The first answer is what the
  /// caller waits for: when it cannot be sent the call ends here as failed
  /// (the caller told) — before, it was dropped and the caller rang 30 s. A
  /// restart answer that cannot be sent leaves the call to the ICE recovery
  /// deadline (§9.5).
  Future<void> _sendAnswer(
    String peer,
    String callId,
    String? sdp,
    Map<String, String> fpSig, {
    required bool restart,
  }) async {
    SendResult result;
    try {
      result = await _sendCallSignal(
        peer,
        callId,
        'rtc_answer',
        {'callId': callId, 'sdp': sdp, 'iceTrickle': 1, ...fpSig},
        setup: !restart,
      );
    } catch (e) {
      result = SendResult.error(code: 'SEAL_FAILED', message: e.runtimeType.toString());
    }
    if (!result.isError || result.isGone || restart) return;
    if (_callId != callId) return;
    debugPrint('[CallService] rtc_answer not sent (${result.errorCode}) — ending the call');
    _sendCallEndUnawaited('failed');
    await _cleanup(endedReason: 'failed', cause: CallEndCause.failed);
  }

  Future<void> _handleRemoteAnswer(CallSignalingEvent event) async {
    // [callId guard — 2026-04-21] Prevent audio breakage from renegotiation when another
    // call's answer would be injected into the current pc.
    final eventCallId = event.data['callId'] as String?;
    if (_isRecentlyEnded(eventCallId)) {
      debugPrint('[CallService] rtc_answer ignored — that call already ended');
      return;
    }
    if (_callId == null || eventCallId != _callId) {
      debugPrint('[CallService] rtc_answer ignored — another call id');
      return;
    }
    if (_pc == null) return;
    final sdp = event.data['sdp'] as String?;
    if (sdp == null) return;
    // 2026-05-04 fix: the real recipient answer arrived — outgoing timeout cancel.
    // This point means receiving the RFC 3261 200 OK + ACK. After this, during ICE negotiation
    // (connecting → active) — no timeout needed any more.
    // SC-10: a signed fingerprint must be the peer's — else the call ends.
    if (!await _remoteFingerprintAccepted(event, sdp)) {
      await _endOnFingerprintRejected(eventCallId);
      return;
    }
    if (_pc == null || _callId != eventCallId) return;
    // §6.4a: an answer applies only to an offer that waits for one. The
    // offerer sends an unanswered restart offer again until its answer comes,
    // so the answerer may answer it twice; and an answer to an earlier offer
    // must never be applied to a newer one — a restart answer always carries
    // new ICE credentials (RFC 8839), so one with the current remote
    // credentials answers an offer already answered.
    RTCSignalingState? signalingState;
    try {
      signalingState = await _pc!.getSignalingState();
    } catch (_) {/* unknown: the answer is applied as before */}
    if (_pc == null || _callId != eventCallId) return;
    if (signalingState != null &&
        signalingState != RTCSignalingState.RTCSignalingStateHaveLocalOffer) {
      debugPrint('[CallService] rtc_answer ignored — no offer waits for one');
      return;
    }
    if (_restartOfferOutstanding &&
        _remoteIceUfrag != null &&
        _sdpUfrag(sdp) == _remoteIceUfrag) {
      debugPrint('[CallService] rtc_answer ignored — it answers an earlier offer');
      return;
    }
    _cancelOutgoingTimeout();
    _startConnectDeadline(eventCallId!);
    // QA-12: the recipient answered — the caller is connecting now (it stayed
    // outgoing while the other phone rang). iOS: CallKit's outgoing call
    // starts connecting too (the plugin ignores it on Android).
    if (_status == CallServiceStatus.outgoing) {
      _emit(CallServiceStatus.connecting);
      final connectingId = _callId;
      if (connectingId != null) unawaited(_callKit?.reportConnecting(connectingId));
    }
    _iceDiag('answer in', remoteSdp: sdp);
    final pc = _pc!;
    await pc.setRemoteDescription(RTCSessionDescription(sdp, 'answer'));
    if (!_isCurrent(pc)) return;
    _remoteIceUfrag = _sdpUfrag(sdp);
    _restartOfferPending = false;
    if (_restartOfferOutstanding) {
      _restartOfferOutstanding = false;
      if (_iceConnectedNow) {
        // Connected on the old credentials meanwhile: now both sides agree.
        _endIceRecovery();
      } else if (_iceRecovering && _iceRetryTimer != null) {
        // Still broken: the new credentials get a full wait before another
        // restart replaces them.
        _iceRetryTimer!.cancel();
        _iceRetryTimer = Timer(iceRestartWaits.first, _kickIceRestart);
      }
    }
    _maybeEmitSas(remoteSdp: sdp);
    // The peer takes mid-call candidates (§6.3): the ones held since the
    // offer go now.
    if (event.data['iceTrickle'] == 1) _peerTrickles = true;
    _scheduleTrickleFlush();
  }

  /// SC-10: the `fpSig` field for an SDP this device sends
  /// (CallVerification.signatureField), or null when it cannot be signed —
  /// the caller ends the call ([_endOnLocalSigningFailed]); an unsigned SDP
  /// is never sent (the peer refuses it). The signature is not logged.
  Map<String, String>? _fingerprintSignatureField(String? sdp) {
    try {
      return CallVerification.signatureField(
        callId: _callId,
        sdp: sdp,
        signingKeySeed: _fingerprintSigningSeed?.call(),
      );
    } catch (e) {
      debugPrint('[CallService] DTLS fingerprint cannot be signed '
          '(${e is CallVerificationException ? e.message : e.runtimeType}) '
          '— the call ends as failed');
      return null;
    }
  }

  /// This device could not sign the DTLS fingerprint of an SDP it was about
  /// to send: the call ends as `failed` here (and the peer is told), never
  /// with an unsigned SDP.
  Future<void> _endOnLocalSigningFailed(String? callId) async {
    if (callId == null || _callId != callId) return;
    _sendCallEndUnawaited('failed');
    await _cleanup(endedReason: 'failed', cause: CallEndCause.failed);
  }

  /// SC-10: whether the DTLS fingerprint of a received [sdp] may be used —
  /// only when its signature (mandatory, strict Ed25519 — SC-51) verifies
  /// under the account-bound key of the call's BOUND peer (SC-36: not of
  /// whoever sent the event); an SDP without one ends the call as `failed`.
  /// The key is looked up at the first check and pinned for the call: only a
  /// newer binding the peer's account key signed could change the record.
  Future<bool> _remoteFingerprintAccepted(
    CallSignalingEvent event,
    String sdp,
  ) async {
    final keyOf = _peerFingerprintKey;
    final peer = _remoteSnowchatId;
    final check = await CallVerification.checkRemote(
      fpSig: event.data['fpSig'],
      callId: event.data['callId'],
      sdp: sdp,
      peerKey: () {
        if (keyOf == null || peer == null) return Future<Uint8List?>.value();
        return _peerKey ??= Future<Uint8List?>.sync(() => keyOf(peer))
            .catchError((Object _) => null);
      },
    );
    return check == RemoteFingerprintCheck.verified;
  }

  /// A received SDP's fingerprint signature was refused: end the call here
  /// and tell the peer (fail closed — the media would go to whoever made the
  /// SDP). Only when [callId] is still the current call.
  Future<void> _endOnFingerprintRejected(String? callId) async {
    if (callId == null || _callId != callId) return;
    debugPrint('[CallService] DTLS fingerprint signature refused — ending call');
    _sendCallEndUnawaited('failed');
    await _cleanup(endedReason: 'failed', cause: CallEndCause.failed);
  }

  /// Once both local/remote fingerprints are obtained, compute the 4-digit SAS and emit on stream.
  /// Computation failure is ignored (the call is already protected by Envelope-level E2EE).
  void _maybeEmitSas({required String remoteSdp}) {
    final local = _localFingerprint;
    if (local == null) return;
    try {
      final remote = CallVerification.parseFingerprint(remoteSdp);
      final sas = CallVerification.computeSas(
        localFingerprint: local,
        remoteFingerprint: remote,
      );
      _sasController.add(CallSasEvent(sas: sas));
    } catch (_) {
      // SDP parse failure is ignored — UI doesn't show SAS
    }
  }

  String? _safeParseFingerprint(String? sdp) {
    if (sdp == null) return null;
    try {
      return CallVerification.parseFingerprint(sdp);
    } catch (_) {
      return null;
    }
  }

  /// call_end from the bound peer (the dispatcher drops everyone else's).
  Future<void> _handleRemoteEnd(CallSignalingEvent event) async {
    // [callId guard — 2026-04-21] An end for another call id of the same
    // peer does not end this one.
    final eventCallId = event.data['callId'] as String?;
    final reason = event.data['reason'] as String? ?? 'ended';
    final current = _callId;
    if (current == null || eventCallId != current) {
      debugPrint('[CallService] call_end ignored — another call id');
      return;
    }
    // Record the call id before cleanup wipes it so the anti-replay set
    // covers a late resend of the same call's signals.
    _markRecentlyEnded(current);
    if (reason == 'busy') {
      // D-25: the busy tone plays on the live system call — the plugin plays
      // tones only for a live record — and the record ends once it has played
      // (CallServiceEvent.systemEndDelay). The app's call ends now: the
      // microphone and the connection go at once.
      final ckm = _callKit;
      if (ckm != null) {
        _stopRingback();
        unawaited(ckm.playTone(current, CallKitTone.busy));
        // L-4: the record is live for the tone — a new outgoing call meanwhile
        // ends it first (_endBusyTone).
        _busyToneTimer?.cancel();
        _busyToneCallId = current.toLowerCase();
        _busyToneTimer = Timer(busyToneDuration, () {
          _busyToneTimer = null;
          _busyToneCallId = null;
        });
      }
      await _cleanup(
        endedReason: reason,
        cause: CallEndCause.remoteEnded,
        systemEndDelay: ckm == null ? Duration.zero : busyToneDuration,
      );
      return;
    }
    await _cleanup(endedReason: reason, cause: CallEndCause.remoteEnded);
  }

  // ---------------------------------------------------------------------------
  // WebRTC setup
  // ---------------------------------------------------------------------------

  /// The peer connection's configuration. A setConfiguration before an ICE
  /// restart passes the same map with new [iceServers]: bundle, rtcp-mux and
  /// SDP semantics cannot change on a live connection.
  static Map<String, dynamic> _peerConnectionConfig(
    List<Map<String, dynamic>> iceServers, {
    required bool relay,
  }) =>
      <String, dynamic>{
        'iceServers': iceServers,
        if (relay) 'iceTransportPolicy': 'relay',
        'bundlePolicy': 'max-bundle',
        'rtcpMuxPolicy': 'require',
        'sdpSemantics': 'unified-plan',
        // [Call reconnect — 2026-12-17, §6.3] Keep gathering for the whole
        // call: a network that comes back or changes mid-call gives new
        // candidates at once (measured: Android 0.04 s after Wi-Fi returned,
        // iOS 1.7 s after Wi-Fi went off — its cellular ones), sent to the
        // peer in ice_candidate signals. Signal (RingRTC) and Telegram
        // (tgcalls) do the same. A gathering round then never reaches
        // Complete: it ends at the settle or the timeout (§9.6).
        'continualGatheringPolicy': 'gather_continually',
      };

  Future<void> _createPeerConnection({
    required String callId,
    required List<Map<String, dynamic>> iceServers,
    required bool relay,
  }) async {
    // The relay credentials were awaited: they and the setting are this call's.
    _ensureSameCall(callId, 'relay credentials');
    final config = _peerConnectionConfig(iceServers, relay: relay);
    final pc = await _peerConnectionFactory(config, {
      'mandatory': {},
      'optional': [
        {'DtlsSrtpKeyAgreement': true},
      ],
    });
    // 2026-05-04 fix: abort-check. If the call ended during the await,
    // the newly created PC is an orphan — without close() it keeps gathering ICE candidates +
    // network/memory leak. fire-and-forget close (same as the cleanup pattern).
    if (_callId != callId) {
      debugPrint('[CallService] _createPeerConnection — call cancelled mid-await, '
          'closing orphan PC');
      unawaited(() async {
        try {
          await pc.close().timeout(const Duration(seconds: 2));
        } catch (_) {}
      }());
      throw const _CallCancelledException('peer connection created after cleanup');
    }
    _pc = pc;
    _pcRelay = relay;
    // A connection is closed beside the cleanup, and what it still reports
    // then belongs to a call that ended: every handler asks _isCurrent first.

    // [Trickle ICE disabled — 2026-04-19]
    // Default trickle emits each discovered candidate as a separate sealed_call_signaling,
    // and the receiver runs sealed unseal + Double Ratchet decrypt (~200ms) per candidate
    // serially on the main thread. iPhone offer ~14 + ICE ~14 → the batch hogs the main
    // thread for 5s → blocks the CallKit accept touch event → 60s ringer timeout.
    //
    // Fix: inline the candidates inside the SDP. After createOffer/createAnswer, wait for
    // ICE gathering complete, extract the final SDP from _pc.localDescription, and send a
    // single rtc_offer/rtc_answer. The separate ICE candidate type emission is dropped.
    //
    // No security impact: the candidates were already inside a sealed envelope before
    // (now they're inlined in the SDP instead). DTLS fingerprint / SAS / Sealed Sender all unchanged.
    // Trade-off: the SDP waits for the gathering round — until it completes, or settles
    // once a relay candidate is in (iceGatherSettle), at most iceGatherTimeout.
    pc.onIceCandidate = (candidate) {
      if (!_isCurrent(pc)) return;
      final kind = _candidateKind(candidate.candidate);
      if (kind == null) return;
      final round = _iceGatheringCompleter;
      if (round == null || round.isCompleted) {
        // After the round: not in any SDP sent — the peer learns it from an
        // ice_candidate signal (§6.3).
        _onLocalCandidate(candidate, kind);
        return;
      }
      _iceGatherSeen.add(kind);
      debugPrint('[CallService] ICE candidate +${_iceGatherClock.elapsedMilliseconds}ms $kind');
      if (kind.startsWith('relay/')) _iceGatherHasRelay = true;
      if (_iceGatherHasRelay) _restartIceSettle();
    };

    // [Trickle ICE off] Completes the gathering round armed by _armIceGather
    // (awaited by _waitForIceGatherAndGetLocalSdp).
    pc.onIceGatheringState = (state) {
      if (!_isCurrent(pc)) return;
      debugPrint('[CallService] iceGatheringState=$state +${_iceGatherClock.elapsedMilliseconds}ms');
      if (state == RTCIceGatheringState.RTCIceGatheringStateComplete) {
        _iceSettleTimer?.cancel();
        if (_iceGatheringCompleter != null &&
            !_iceGatheringCompleter!.isCompleted) {
          _iceGatheringCompleter!.complete();
        }
      }
    };

    pc.onIceConnectionState = (state) {
      if (!_isCurrent(pc)) return;
      debugPrint('[CallService] iceConnectionState=$state');
      if (state == RTCIceConnectionState.RTCIceConnectionStateConnected ||
          state == RTCIceConnectionState.RTCIceConnectionStateCompleted) {
        // Phase J (§26): WebRTC starts bidirectional voice streaming — the ringback stops.
        _stopRingback();
        // The media is connected: the system call becomes active (iOS
        // connectedAt, Android setActive — design §5), once per call: a
        // reconnect is not reported again. The route stays the system call's
        // (the earpiece by default, S-5 ④): the app no longer forces it
        // (flutter_webrtc's own speakerphone switch is not Telecom's).
        final connectedId = _callId;
        if (connectedId != null && !_everConnected) {
          unawaited(_callKit?.reportConnected(connectedId));
        }
        // ICE reconnection succeeded — reset restart counter / preemptive timer.
        _disconnectedTimer?.cancel();
        _disconnectedTimer = null;
        _iceDiag('connected (restart offer pending: $_restartOfferPending, '
            'outstanding: $_restartOfferOutstanding, in flight: $_restartInFlight)');
        _onIceConnectedAgain();
        unawaited(_logSelectedPair());
        _startMediaDiag();
        _everConnected = true;
        _connectTimer?.cancel();
        _connectTimer = null;
        _setReconnecting(false);
        _emit(CallServiceStatus.active);
      } else if (state == RTCIceConnectionState.RTCIceConnectionStateFailed) {
        // Recover now (offerer: restart; answerer: wait for it).
        _disconnectedTimer?.cancel();
        _disconnectedTimer = null;
        _iceDiag('failed (recovering: $_iceRecovering, offer pending: $_restartOfferPending, '
            'outstanding: $_restartOfferOutstanding, in flight: $_restartInFlight)');
        _startIceRecoveryDeadline();
        if (_everConnected) _setReconnecting(true);
        _onIceTrouble();
      } else if (state ==
          RTCIceConnectionState.RTCIceConnectionStateDisconnected) {
        // The path is gone: said at once (§6.5), and the recovery's end
        // counts from here. Continual gathering and the mid-call candidates
        // may bring it back before the 10 s below.
        _iceDiag('disconnected (recovering: $_iceRecovering, offer pending: $_restartOfferPending, '
            'outstanding: $_restartOfferOutstanding, in flight: $_restartInFlight)');
        _startIceRecoveryDeadline();
        if (_everConnected) _setReconnecting(true);
        // WebRTC native transitions to Failed after ~15s. Preemptively wait only 10s and,
        // if still Disconnected, kick off the ICE restart first. Goal is to shorten the
        // recovery time for international call NAT rebinding.
        _disconnectedTimer?.cancel();
        _disconnectedTimer = Timer(const Duration(seconds: 10), () {
          if (!_isCurrent(pc)) return;
          final now = pc.iceConnectionState;
          if (now ==
                  RTCIceConnectionState.RTCIceConnectionStateDisconnected ||
              now == RTCIceConnectionState.RTCIceConnectionStateFailed) {
            _onIceTrouble();
          }
        });
      }
    };

    pc.onConnectionState = (state) {
      debugPrint('[CallService] connectionState=$state');
    };

    // Remote track — WebRTC auto-plays audio
    pc.onTrack = (event) {
      debugPrint('[CallService] onTrack kind=${event.track.kind}');
    };

    // Add local audio track
    final stream = _localStream;
    if (stream != null) {
      for (final track in stream.getAudioTracks()) {
        await pc.addTrack(track, stream);
      }
    }
  }

  void _scheduleOutgoingTimeout() {
    _outgoingTimer?.cancel();
    _answerReceived = false;
    _outgoingTimer = Timer(const Duration(seconds: 30), () {
      // The real recipient answer did not arrive + call in progress (not ended/idle) →
      // signaling-leak scenario. Ends the caller side via cleanup.
      // No _status == outgoing check — the caller transitions to optimistic
      // connecting as soon as it sends the offer, but may not have received the
      // actual answer yet. Judged by the _answerReceived flag.
      if (!_answerReceived &&
          _status != CallServiceStatus.idle &&
          _status != CallServiceStatus.ended) {
        debugPrint('[CallService] outgoing timeout 30s — no answer received '
            '(status=$_status) → auto-cleanup');
        // Tell the callee before cleaning up: without a call_end its ring
        // (CallKit, ConnectionService or the in-app ringtone) went on after
        // this side had given up.
        _sendCallEndUnawaited('timeout');
        unawaited(_cleanup(endedReason: 'timeout', cause: CallEndCause.unanswered));
      }
    });
  }

  void _cancelOutgoingTimeout() {
    _outgoingTimer?.cancel();
    _outgoingTimer = null;
    _answerReceived = true;
  }

  /// Send call_end for the current call without waiting for the ack, so the
  /// local teardown is never tied to the socket (an asleep peer's ack can take
  /// up to 30 s). A failed send is ignored: the peer's own ring timeout
  /// ([incomingRingTimeout]) or ICE timeout ends its side.
  ///
  /// The send is held by the facade under its call id until it settled (sent,
  /// refused, failed, or its connection wait — CallSignaling.defaultConnectWait,
  /// not tied to the call's scope, §3.3.2 — gave up): CallKitManager.holdEnd,
  /// registered here, synchronously, before the caller's cleanup ends the
  /// call's record — every acknowledgement of that record's end waits for it
  /// (device test P4: an acknowledged end lets iOS suspend a backgrounded app
  /// before the call_end left). The ids are read now, before the cleanup
  /// wipes them.
  void _sendCallEndUnawaited(String reason) {
    final cid = _callId;
    final peer = _remoteSnowchatId;
    if (cid == null || peer == null) return;
    final send = () async {
      try {
        await _signaling.sendSealedSignaling(
          recipientSnowchatId: peer,
          eventType: 'call_end',
          innerPayload: {'callId': cid, 'reason': reason},
        );
      } catch (_) {
        // ignore — see the doc comment
      }
    }();
    _callKit?.holdEnd(cid, send);
  }

  /// Start the callee-side ring timeout for [callId] (see
  /// [incomingRingTimeout]). It fires only while that same call is still
  /// ringing here.
  void _scheduleIncomingTimeout(String callId) {
    _incomingTimer?.cancel();
    _incomingTimer = Timer(incomingRingTimeout, () {
      _incomingTimer = null;
      if (_status != CallServiceStatus.incoming || _callId != callId) return;
      debugPrint('[CallService] incoming ring timeout '
          '${incomingRingTimeout.inSeconds}s → decline(timeout)');
      unawaited(declineCall(reason: 'timeout'));
    });
  }

  void _cancelIncomingTimeout() {
    _incomingTimer?.cancel();
    _incomingTimer = null;
  }

  Future<void> _acquireLocalStream(String callId) async {
    // Design §7.5: right before getUserMedia, so audioswitch is in NORMAL /
    // no-focus mode whatever ran since the engine started.
    await _applyCallAudio();
    final stream = await _getUserMedia({
      'audio': true,
      'video': false,
    });
    // 2026-05-04 fix: abort-check. If the call ended during the await (another
    // may be bound by now), the newly acquired stream is an orphan — if not cleaned up, the mic
    // LED indicator stays hot (privacy + battery leak). Stop immediately.
    if (_callId != callId) {
      debugPrint('[CallService] _acquireLocalStream — call cancelled mid-await, '
          'stopping orphan stream');
      try {
        for (final t in stream.getTracks()) {
          try { t.stop(); } catch (_) {}
        }
      } catch (_) {}
      throw const _CallCancelledException('local stream acquired after cleanup');
    }
    _localStream = stream;
    // A mute set before the microphone opened (setMuted) holds for it too.
    if (_muted) {
      for (final track in stream.getAudioTracks()) {
        track.enabled = false;
      }
    }
  }

  /// The connection broke (ICE Failed, or Disconnected for 10 s). The offerer
  /// starts its restart attempts; the answerer waits for them (and for the
  /// offerer's mid-call candidates) until the deadline. Once per broken spell:
  /// Failed and the Disconnected timer both lead here, and a restart passes
  /// through those states again.
  void _onIceTrouble() {
    final callId = _callId;
    if (_pc == null || callId == null || _iceRecovering) return;
    _iceRecovering = true;
    _startIceRecoveryDeadline();
    if (_isOfferer) {
      _kickIceRestart();
      return;
    }
    debugPrint('[CallService] ICE broken — waiting for the offerer\'s restart');
  }

  /// Start the recovery's end, [iceRecoveryDeadline] from the first sign of
  /// the break (both sides, O-1). Nothing when it already runs; ICE
  /// connecting again cancels it ([_endIceRecovery]).
  void _startIceRecoveryDeadline() {
    final callId = _callId;
    if (_pc == null || callId == null || _iceRecoveryTimer != null) return;
    _iceRecoveryTimer = Timer(iceRecoveryDeadline, () {
      _iceRecoveryTimer = null;
      if (_pc == null || _callId != callId) return;
      unawaited(_endOnIceRecoveryExhausted());
    });
  }

  /// The recovery (if any) is over: ICE connected with no restart offer
  /// waiting for its answer, a restart answer applied on a connected call, or
  /// the call's cleanup.
  void _endIceRecovery() {
    _iceRecoveryTimer?.cancel();
    _iceRecoveryTimer = null;
    _iceRetryTimer?.cancel();
    _iceRetryTimer = null;
    _iceRecovering = false;
    _iceRestartAttempts = 0;
    _restartAgain = false;
    _restartOfferPending = false;
    _restartOfferOutstanding = false;
  }

  /// ICE connected again. With no restart offer waiting the recovery is
  /// over. With one waiting (the offerer's, §6.4a) the call works but on the
  /// old credentials: the deadline stops (nothing is broken), and the offer
  /// keeps being sent again on its schedule until its answer comes
  /// ([_handleRemoteAnswer] ends the recovery then).
  void _onIceConnectedAgain() {
    // An attempt still running may set and send an offer after this point:
    // it decides when it ends ([_attemptIceRestart]).
    if (!(_isOfferer && (_restartOfferOutstanding || _restartInFlight))) {
      _endIceRecovery();
      return;
    }
    _iceRecoveryTimer?.cancel();
    _iceRecoveryTimer = null;
    debugPrint('[CallService] ICE connected with a restart offer unanswered — sending it again until answered');
  }

  /// Offerer: run a restart attempt now — unless one is running, which then
  /// asks for one more ([_restartAgain]).
  void _kickIceRestart() {
    if (!_iceRecovering || !_isOfferer || _pc == null) return;
    _iceRetryTimer?.cancel();
    _iceRetryTimer = null;
    if (_restartInFlight) {
      _restartAgain = true;
      return;
    }
    unawaited(_attemptIceRestart());
  }

  /// The signaling socket connected (again) — design 2026-12-17 §6.4: the
  /// offerer's recovery tries at once instead of waiting out its timer
  /// (unless a restart offer already reached the server and waits for its
  /// answer); the mid-call candidates held while there was no connection go.
  void _onSignalingConnection(bool up) {
    if (!up || _callId == null || _pc == null) return;
    if (_iceRecovering && _isOfferer && !_restartOfferPending) {
      debugPrint('[CallService] signaling connected — ICE restart now');
      _kickIceRestart();
    }
    _scheduleTrickleFlush(now: true);
  }

  /// One restart attempt of the offerer (2026-04-21 international call
  /// disconnect fix, reworked 2026-12-17): only with a signaling connection
  /// (without one the reconnect starts it), one at a time. An offer that went
  /// out counts, and the next attempt comes after [iceRestartWaits]; one that
  /// did not go out does not count. The deadline ends the call.
  Future<void> _attemptIceRestart() async {
    final callId = _callId;
    if (_pc == null || callId == null || !_iceRecovering) return;
    if (!_signalingUp) {
      debugPrint('[CallService] ICE restart waits for the signaling connection');
      return;
    }
    _restartInFlight = true;
    _restartAgain = false;
    _restartOfferPending = false;
    var sent = false;
    try {
      if (_restartOfferOutstanding) {
        debugPrint('[CallService] ICE restart attempt ${_iceRestartAttempts + 1} — the unanswered offer again');
        sent = await _resendRestartOffer();
      } else {
        debugPrint('[CallService] ICE restart attempt ${_iceRestartAttempts + 1}');
        sent = await _restartIce();
      }
    } finally {
      if (_callId == callId) _restartInFlight = false;
    }
    if (_pc == null || _callId != callId || !_iceRecovering) return;
    // ICE connected while this attempt ran ([_onIceConnectedAgain] left the
    // decision here): with no offer left open the recovery is over; with one
    // open it is sent again on the schedule below until its answer comes.
    if (!_restartOfferOutstanding && _iceConnectedNow) {
      _endIceRecovery();
      return;
    }
    final again = _restartAgain;
    _restartAgain = false;
    if (sent) {
      _restartOfferPending = true;
      final wait = iceRestartWaits[min(_iceRestartAttempts, iceRestartWaits.length - 1)];
      _iceRestartAttempts++;
      _iceRetryTimer = Timer(wait, _kickIceRestart);
      return;
    }
    if (again) {
      // The connection came back while this attempt could not send.
      _kickIceRestart();
    } else if (_signalingUp) {
      _iceRetryTimer = Timer(iceRestartWaits.first, _kickIceRestart);
    }
    // No connection: _onSignalingConnection starts the next attempt.
  }

  /// One ICE-restart offer (handles network switching, §18.3): new TURN
  /// credentials, restartIce() — flutter_webrtc never passed the iceRestart
  /// constraint on, so only new servers in setConfiguration ever restarted
  /// ICE, and an offline attempt (no new servers) offered the old credentials
  /// (design 2026-12-17 §3.3) — a new gathering round, and the offer sent once
  /// its candidates are in it. True when the offer reached the server; an
  /// offer that kept the ICE credentials is not sent (nothing would restart).
  Future<bool> _restartIce() async {
    final callId = _callId;
    final remote = _remoteSnowchatId;
    final pc = _pc;
    if (pc == null || remote == null || callId == null) return false;
    try {
      await _refreshIceServers(callId);
      if (!_isCurrent(pc)) return false;
      _iceDiag('restart: TURN refreshed');
      await pc.restartIce();
      final offer = await pc.createOffer();
      if (!_isCurrent(pc)) return false;
      _iceDiag('restart: offer created', localSdp: offer.sdp);
      final ufrag = _sdpUfrag(offer.sdp ?? '');
      if (ufrag != null && ufrag == _localIceUfrag) {
        debugPrint('[CallService] ICE restart offer kept its credentials — not sent');
        return false;
      }
      _armIceGather();
      await pc.setLocalDescription(offer);
      if (!_isCurrent(pc)) return false;
      _localIceUfrag = ufrag;
      _restartOfferOutstanding = true;
      _iceDiag('restart offer set', localSdp: offer.sdp);
      final finalSdp = await _waitForIceGatherAndGetLocalSdp(fallback: offer.sdp);
      if (!_isCurrent(pc)) return false;
      _iceDiag('restart offer out', localSdp: finalSdp);
      final fpSig = _fingerprintSignatureField(finalSdp);
      if (fpSig == null) {
        await _endOnLocalSigningFailed(callId);
        return false;
      }
      final sending = _sendCallSignal(
        remote,
        callId,
        'rtc_offer',
        {
          'callId': callId,
          'sdp': finalSdp,
          'restart': true,
          'iceTrickle': 1,
          ...fpSig,
        },
        setup: false,
      );
      _releaseTrickle();
      final result = await sending;
      if (result.isError) {
        debugPrint('[CallService] ICE restart offer not sent (${result.errorCode})');
        return false;
      }
      return true;
    } catch (e) {
      debugPrint('[CallService] ICE restart failed: ${e.runtimeType}');
      return false;
    } finally {
      // A restart that threw after its round began must not hold the
      // mid-call candidates for the rest of the call.
      if (_isCurrent(pc)) _releaseTrickle();
    }
  }

  /// Whether ICE is connected right now (the cached state).
  bool get _iceConnectedNow {
    final ice = _pc?.iceConnectionState;
    return ice == RTCIceConnectionState.RTCIceConnectionStateConnected ||
        ice == RTCIceConnectionState.RTCIceConnectionStateCompleted;
  }

  /// The unanswered restart offer once more (§6.4a): the current local
  /// description — the same ICE credentials, with every candidate gathered
  /// since — signed again and sent. True when it reached the server. When
  /// the local description is no longer that offer (answered meanwhile) the
  /// mark goes and nothing is sent.
  Future<bool> _resendRestartOffer() async {
    final callId = _callId;
    final remote = _remoteSnowchatId;
    if (_pc == null || remote == null || callId == null) return false;
    try {
      final desc = await _pc!.getLocalDescription();
      if (_pc == null || _callId != callId) return false;
      final sdp = desc?.sdp;
      if (desc?.type != 'offer' || sdp == null || _sdpUfrag(sdp) != _localIceUfrag) {
        _restartOfferOutstanding = false;
        return false;
      }
      _iceDiag('restart offer again', localSdp: sdp);
      final fpSig = _fingerprintSignatureField(sdp);
      if (fpSig == null) {
        await _endOnLocalSigningFailed(callId);
        return false;
      }
      final result = await _sendCallSignal(
        remote,
        callId,
        'rtc_offer',
        {
          'callId': callId,
          'sdp': sdp,
          'restart': true,
          'iceTrickle': 1,
          ...fpSig,
        },
        setup: false,
      );
      if (result.isError) {
        debugPrint('[CallService] ICE restart offer not sent again (${result.errorCode})');
        return false;
      }
      return true;
    } catch (e) {
      debugPrint('[CallService] ICE restart offer not sent again: ${e.runtimeType}');
      return false;
    }
  }

  // ---------------------------------------------------------------------------
  // Mid-call candidates (design 2026-12-17 §6.3)
  // ---------------------------------------------------------------------------

  /// A local candidate found after its gathering round ended (continual
  /// gathering: a network came back or changed). Held, then sent to the peer
  /// in an ice_candidate signal — only when the peer said it takes them.
  void _onLocalCandidate(RTCIceCandidate candidate, String kind) {
    if (_callId == null || _pc == null) return;
    debugPrint('[CallService] ICE candidate after the round: $kind');
    _pendingTrickle.add(candidate);
    while (_pendingTrickle.length > tricklePendingMax) {
      _pendingTrickle.removeAt(0);
    }
    _scheduleTrickleFlush();
  }

  /// The SDP of the round is in the send line: candidates found from now on
  /// follow it (the send line keeps the order per recipient).
  void _releaseTrickle() {
    _trickleHeld = false;
    _scheduleTrickleFlush();
  }

  /// Send the held candidates after [trickleBatchDelay] (so those found
  /// together share a signal), or at once ([now]: the connection is back).
  void _scheduleTrickleFlush({bool now = false}) {
    if (_pendingTrickle.isEmpty || _trickleHeld || !_peerTrickles) return;
    if (now) {
      _trickleTimer?.cancel();
      _trickleTimer = null;
      unawaited(_flushTrickle());
      return;
    }
    _trickleTimer ??= Timer(trickleBatchDelay, () {
      _trickleTimer = null;
      unawaited(_flushTrickle());
    });
  }

  /// Send up to [trickleBatchMax] held candidates of the current ICE
  /// credentials (older ones are of no use to the peer) to the bound peer, one
  /// signal at a time. A batch that cannot go out is held again: the
  /// reconnect sends it ([_onSignalingConnection]).
  Future<void> _flushTrickle() async {
    final callId = _callId;
    final peer = _remoteSnowchatId;
    if (callId == null || peer == null || _pc == null) return;
    if (_trickleInFlight || _trickleHeld || !_peerTrickles || _pendingTrickle.isEmpty) return;
    final ufrag = _localIceUfrag;
    _pendingTrickle.removeWhere((c) {
      final u = _candidateUfrag(c.candidate);
      return u != null && ufrag != null && u != ufrag;
    });
    if (_pendingTrickle.isEmpty) return;
    final batch = _pendingTrickle.take(trickleBatchMax).toList();
    _pendingTrickle.removeRange(0, batch.length);
    _trickleInFlight = true;
    SendResult result;
    try {
      result = await _sendCallSignal(
        peer,
        callId,
        'ice_candidate',
        {
          'callId': callId,
          'candidates': [
            for (final c in batch)
              {
                'candidate': c.candidate,
                'sdpMid': c.sdpMid,
                'sdpMLineIndex': c.sdpMLineIndex,
              },
          ],
        },
        setup: false,
      );
    } catch (e) {
      result = SendResult.error(code: 'SEAL_FAILED', message: e.runtimeType.toString());
    } finally {
      _trickleInFlight = false;
    }
    if (_callId != callId) return;
    if (result.isError && !result.isGone) {
      debugPrint('[CallService] ICE candidates not sent (${result.errorCode}) — held');
      _pendingTrickle.insertAll(0, batch);
      while (_pendingTrickle.length > tricklePendingMax) {
        _pendingTrickle.removeAt(0);
      }
      return;
    }
    debugPrint('[CallService] ICE candidates sent: ${batch.length} '
        '(${batch.map((c) => _candidateKind(c.candidate) ?? '?').join(' ')})');
    _scheduleTrickleFlush();
  }

  /// The bound peer's ice_candidate (the dispatcher drops any other sender's,
  /// and every one while no call is bound): its candidates go into the
  /// connection when they are of this call, the remote description is set and
  /// they carry its ICE credentials. A malformed signal is dropped whole.
  Future<void> _handleRemoteCandidates(CallSignalingEvent event) async {
    final callId = _callId;
    final pc = _pc;
    if (callId == null || pc == null || event.data['callId'] != callId) return;
    if (_remoteIceUfrag == null) return;
    final list = event.data['candidates'];
    if (list is! List || list.isEmpty || list.length > trickleBatchMax) return;
    final candidates = <RTCIceCandidate>[];
    for (final item in list) {
      final c = _parseRemoteCandidate(item);
      if (c == null) return;
      candidates.add(c);
    }
    var applied = 0;
    var dropped = 0;
    for (final c in candidates) {
      final u = _candidateUfrag(c.candidate);
      if (u != null && u != _remoteIceUfrag) {
        dropped++;
        continue;
      }
      try {
        await pc.addCandidate(c).timeout(addCandidateTimeout);
        applied++;
      } catch (_) {
        dropped++;
      }
      if (!identical(_pc, pc) || _callId != callId) return;
    }
    debugPrint('[CallService] ICE candidates received: $applied applied, $dropped dropped '
        '(${candidates.map((c) => _candidateKind(c.candidate) ?? '?').join(' ')})');
  }

  /// One received candidate, or null when it is not well formed: a
  /// `candidate:` line of at most [trickleCandidateMaxLength] characters on one
  /// line, an m-line id and / or index.
  static RTCIceCandidate? _parseRemoteCandidate(Object? item) {
    if (item is! Map) return null;
    final line = item['candidate'];
    final mid = item['sdpMid'];
    final index = item['sdpMLineIndex'];
    if (line is! String ||
        !line.startsWith('candidate:') ||
        line.length > trickleCandidateMaxLength ||
        line.contains('\r') ||
        line.contains('\n')) {
      return null;
    }
    if (mid != null && (mid is! String || mid.length > 32)) return null;
    if (index != null && (index is! int || index < 0 || index > 63)) return null;
    if (mid == null && index == null) return null;
    return RTCIceCandidate(line, mid as String?, index as int?);
  }

  /// The ICE username fragment a candidate line names (`ufrag <value>`), or
  /// null when it names none. Never logged.
  static String? _candidateUfrag(String? line) {
    if (line == null) return null;
    final parts = line.trim().split(RegExp(r'\s+'));
    final i = parts.indexOf('ufrag');
    return i >= 0 && i + 1 < parts.length ? parts[i + 1] : null;
  }

  // ---------------------------------------------------------------------------
  // Reconnecting (design 2026-12-17 §6.5)
  // ---------------------------------------------------------------------------

  /// A connected call lost its path ([on]) or got it back: told to the UI
  /// ([reconnectingEvents]); while it lasts the reconnect cue plays after
  /// [reconnectCueDelay], then every [reconnectCueInterval].
  void _setReconnecting(bool on) {
    if (_reconnecting == on) return;
    _reconnecting = on;
    _reconnectCueTimer?.cancel();
    _reconnectCueTimer = null;
    if (on) {
      debugPrint('[CallService] reconnecting');
      _reconnectCueTimer = Timer(reconnectCueDelay, () {
        _playCue();
        _reconnectCueTimer = Timer.periodic(reconnectCueInterval, (_) => _playCue());
      });
    } else {
      debugPrint('[CallService] reconnected or ended');
    }
    if (!_reconnectingController.isClosed) _reconnectingController.add(on);
  }

  void _playCue() {
    final play = _playReconnectCue;
    if (play == null || !_reconnecting || _callId == null) return;
    unawaited(play().then((_) {}, onError: (Object e) {
      debugPrint('[CallService] reconnect cue failed (${e.runtimeType})');
    }));
  }

  /// Fresh TURN credentials into the live connection before a restart SDP is
  /// made (either side): the cached ones may be from a TURN secret that was
  /// rotated or revoked since. When they cannot be fetched in
  /// [turnRefreshTimeout], the restart goes on with the current servers
  /// (TurnCredentialManager keeps the previous list as its fallback).
  Future<void> _refreshIceServers(String callId) async {
    _turnManager.invalidate();
    try {
      final servers =
          await _turnManager.getIceServers().timeout(turnRefreshTimeout);
      if (_pc == null || _callId != callId) return;
      await _pc!.setConfiguration(_peerConnectionConfig(servers, relay: _pcRelay));
    } catch (e) {
      debugPrint('[CallService] TURN refresh before ICE restart failed '
          '(${e.runtimeType}) — restarting with the current servers');
    }
  }

  /// The connection did not come back: end the call here and tell the peer
  /// (it used to end silently, and the peer stayed until its own limit).
  Future<void> _endOnIceRecoveryExhausted() async {
    if (_callId == null) return;
    debugPrint('[CallService] ICE recovery exhausted — ending call');
    _sendCallEndUnawaited('failed');
    await _cleanup(endedReason: 'failed', cause: CallEndCause.failed);
  }

  /// Test seam: a call in progress on a peer connection from
  /// [peerConnectionFactory], without audio, CallKit or the first signaling —
  /// for the ICE recovery tests.
  @visibleForTesting
  Future<void> attachCallForTest({
    required String callId,
    required String remoteSnowchatId,
    required bool offerer,
    bool relay = false,
  }) async {
    _callId = callId;
    _openCallScope();
    _remoteSnowchatId = remoteSnowchatId;
    _isOfferer = offerer;
    _alwaysRelay = relay;
    final servers = await _turnManager.getIceServers();
    await _createPeerConnection(callId: callId, iceServers: servers, relay: relay);
    _emit(CallServiceStatus.connecting);
  }

  // ---------------------------------------------------------------------------
  // Cleanup + memory wipe (§23.4.5)
  // ---------------------------------------------------------------------------

  Future<void> _cleanup({
    String? endedReason,
    CallEndCause cause = CallEndCause.endedByApp,
    Duration systemEndDelay = Duration.zero,
  }) async {
    debugPrint('[CallService] _cleanup ENTER reason=$endedReason');
    final sw = Stopwatch()..start();

    // Capture for the terminal _emit before the wipe (2026-05-06): CallNotifier's
    // ended branch needs callId / remoteSnowchatId to end the right system call
    // windows and to address the missed-call message. For the normal paths the
    // values are already in `state.*` from earlier emits; passing them again is
    // a no-op there.
    final capturedCallId = _callId;
    final capturedRemoteSnow = _remoteSnowchatId;
    final capturedRemoteName = _remoteDisplayName;

    // P4 review round 2 (R2-4): the call is remembered as ended here —
    // incoming and the caller's own outgoing call alike. A late call_end for
    // it (the callee's automatic timeout after this caller gave up) adds no
    // missed-call row, and a late copy of its invite does not ring again (the
    // anti-replay rule of handleIncomingInvite answers it).
    if (capturedCallId != null) _markRecentlyEnded(capturedCallId, here: true);

    // Phase J (§26): the ringback stops now. A busy end (D-25) asked the plugin
    // for the busy tone before this; it plays until the record ends.
    _stopRingback();
    if (capturedCallId != null) {
      _audioActivatedIds.remove(capturedCallId);
      final waiter = _audioActivationWaiters.remove(capturedCallId);
      if (waiter != null && !waiter.isCompleted) waiter.complete();
    }

    _mediaDiagTimer?.cancel();
    _mediaDiagTimer = null;
    _mediaDiagPair = null;
    _mediaDiagLast.clear();
    // Cleanup ICE restart retry timer + reset counter (2026-04-21).
    _disconnectedTimer?.cancel();
    _disconnectedTimer = null;
    _endIceRecovery();
    _isOfferer = false;
    _pcRelay = false;
    _restartInFlight = false;
    // The call screens leave "Reconnecting…" before the ended state; the cue stops.
    _setReconnecting(false);
    _everConnected = false;
    // Mid-call candidates (§6.3).
    _trickleTimer?.cancel();
    _trickleTimer = null;
    _pendingTrickle.clear();
    _peerTrickles = false;
    _trickleHeld = false;
    _trickleInFlight = false;
    // 2026-05-04 fix: cancel outgoing timeout (manual end before timeout).
    _cancelOutgoingTimeout();
    _cancelIncomingTimeout();
    _connectTimer?.cancel();
    _connectTimer = null;

    // [2026-04-19] track.stop() is a synchronous native call, but on iOS sync negotiation
    // with the audio engine can hold the main thread (observed: 30s freeze after pressing end).
    // Schedule on the next macrotask to free the main isolate immediately.
    final stream = _localStream;
    if (stream != null) {
      Future<void>(() {
        try {
          for (final t in stream.getTracks()) {
            try {
              t.stop();
            } catch (_) {}
          }
        } catch (_) {}
      });
    }
    debugPrint('[CallService] _cleanup tracksScheduled ${sw.elapsedMilliseconds}ms');

    // [2026-04-19] _pc.close() sometimes hangs on iOS at the native layer — main isolate's
    // await never resolves during ICE / DTLS teardown → end button has no UI response.
    // fire-and-forget + timeout frees the main isolate immediately while native cleanup
    // runs in the background. Memory wipe is immediate.
    final pcRef = _pc;
    if (pcRef != null) {
      unawaited(() async {
        try {
          await pcRef.close().timeout(const Duration(seconds: 2));
        } catch (_) {
          // close hang or throw — discard, native GC will clean up.
        }
      }());
    }

    // The call is gone: any of its signals still waiting for a connection
    // stops (2026-12-15).
    final gone = _callGone;
    _callGone = null;
    if (gone != null && !gone.isCompleted) gone.complete();
    _signalWindowTimer?.cancel();
    _signalWindowTimer = null;
    final window = _signalWindow;
    _signalWindow = null;
    if (window != null && !window.isCompleted) window.complete();

    // Explicit null assignment — Zero-Trace memory wipe (§23.4.5)
    _pc = null;
    _localStream = null;
    _callId = null;
    _remoteSnowchatId = null;
    _remoteDisplayName = null;
    _alwaysRelay = false;
    _muted = false;
    _localFingerprint = null;
    if (_iceGatheringCompleter != null &&
        !_iceGatheringCompleter!.isCompleted) {
      _iceGatheringCompleter!.complete();
    }
    _iceGatheringCompleter = null;
    _iceSettleTimer?.cancel();
    _iceSettleTimer = null;
    _iceGatherHasRelay = false;
    _diagLocalUfrag = null;
    _diagRemoteUfrag = null;
    _localIceUfrag = null;
    _remoteIceUfrag = null;
    _clearOfferBuffer();
    _peerKey = null;
    _ringbackCallId = null;
    debugPrint('[CallService] _cleanup wiped ${sw.elapsedMilliseconds}ms');
    // The audio session is the system call's: CallKit / Telecom release it
    // when CallNotifier ends the call's record after this (design §6.3) — the
    // app never deactivates it itself.

    // Phase 8.2 §28.5(a) — clear envelope dedup cache so the next call's first
    // envelope (theoretically same hash) is not silent-dropped.
    try {
      _signaling.clearProcessedEnvelopes();
    } catch (e) {
      debugPrint('[CallService] clearProcessedEnvelopes failed: ${e.runtimeType}');
    }

    _emit(
      CallServiceStatus.ended,
      endedReason: endedReason,
      endCause: cause,
      systemEndDelay: systemEndDelay,
      overrideCallId: capturedCallId,
      overrideRemoteSnowchatId: capturedRemoteSnow,
      overrideRemoteDisplayName: capturedRemoteName,
    );

    // Assert wipe — debug only
    assert(_pc == null);
    assert(_callId == null);
    assert(_remoteSnowchatId == null);
    // Phase J: no ringback outlives its call.
    assert(_ringbackCallId == null);

    _status = CallServiceStatus.idle;
    debugPrint('[CallService] _cleanup EXIT ${sw.elapsedMilliseconds}ms');
  }

  void _emit(
    CallServiceStatus status, {
    String? endedReason,
    CallEndCause endCause = CallEndCause.endedByApp,
    Duration systemEndDelay = Duration.zero,
    String? overrideCallId,
    String? overrideRemoteSnowchatId,
    String? overrideRemoteDisplayName,
  }) {
    // Disposed-service guard (2026-11-11). dispose() closes the controllers
    // BEFORE its final _cleanup() on purpose: listeners of a disposed service
    // (CallNotifier during Reset App / Delete Account, when the database is
    // already closed) must not receive that terminal event. Without this guard
    // the add() below threw "Cannot add new events after calling close" as an
    // unhandled async error on every dispose. A late emit from an in-flight
    // startCall/acceptCall continuation after dispose is dropped the same way.
    if (_eventController.isClosed) return;

    // Late-emit guard (2026-04-21 revision) — after _cleanup runs and `_callId=null`, a
    // late non-terminal emit (connecting/active) from startCall/acceptCall's async path
    // races and the UI flips from "call ended" back to "in call" — busy/offline-response
    // UX breaks.
    //
    // Criterion: `_callId == null` + non-terminal status → block.
    //   · startCall/handleIncomingInvite set _callId first, then call _emit
    //     → _callId != null, passes.
    //   · _cleanup wipes _callId=null then calls _emit(ended, ...) → status is terminal, passes.
    //   · Subsequent connecting/active emits with _callId=null are late emits → block.
    if (_callId == null &&
        status != CallServiceStatus.idle &&
        status != CallServiceStatus.ended) {
      debugPrint('[CallService] _emit $status suppressed — _callId null (late emit after cleanup)');
      return;
    }
    _status = status;
    _eventController.add(CallServiceEvent(
      status: status,
      // The terminal 'ended' emit carries the callId / remoteSnowchatId the
      // call WAS using (2026-05-06): _cleanup wipes the fields BEFORE calling
      // _emit, so the values come through the override parameters.
      callId: overrideCallId ?? _callId,
      remoteSnowchatId: overrideRemoteSnowchatId ?? _remoteSnowchatId,
      remoteDisplayName: overrideRemoteDisplayName ?? _remoteDisplayName,
      endedReason: endedReason,
      endCause: endCause,
      systemEndDelay: systemEndDelay,
    ));
  }

  /// RFC 4122 v4 UUID (8-4-4-4-12 hyphenated, 36 chars).
  ///
  /// v202 (2026-05-01): switched from raw 32-hex to UUID format so the same id
  /// can flow into the iOS CallKit / Android ConnectionService layers without
  /// hitting `UUID(uuidString:)` parse failures (the chronic
  /// "swiped to answer and it died" / "outgoing endCall → process dies" class). Server
  /// + signaling envelopes treat the field as opaque, so on-the-wire compat is
  /// preserved across v201↔v202 in-flight calls (32-hex and UUID both pass as
  /// strings; only the CallKit layer cares about the format and only ever sees
  /// fresh ids generated by this function).
  ///
  /// Same UUID form as the server's VoIP nonce (routes/calls.ts) and lets `CallKitManager.startOutgoing()` register caller-side calls via
  /// CallKit (currently no-op because the v201 UUID guard rejects 32-hex).
  String _generateCallId() {
    final rng = Random.secure();
    final bytes = List<int>.generate(16, (_) => rng.nextInt(256));
    // RFC 4122 v4: top 4 bits of byte 6 = 0100 (version), top 2 bits of byte 8
    // = 10 (variant). Without this, the bytes form a valid UUID string but not
    // a v4 — some strict parsers reject. Apple's UUID(uuidString:) is lenient,
    // but staying spec-correct avoids future surprises.
    bytes[6] = (bytes[6] & 0x0F) | 0x40;
    bytes[8] = (bytes[8] & 0x3F) | 0x80;
    final hex = bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
    return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-'
        '${hex.substring(12, 16)}-${hex.substring(16, 20)}-'
        '${hex.substring(20)}';
  }

  // ---------------------------------------------------------------------------
  // Phase J (Phase 8.2 §26): ringback — the plugin's tone (design 2026-12-18 D-2)
  // ---------------------------------------------------------------------------

  /// Caller-side ringback, played by the plugin on the live system call
  /// (CallKitManager.playTone — iOS: once CallKit activated the session; the
  /// app's own sound, D-23). Until the media connects or the call ends.
  void _startRingback() {
    final callId = _callId;
    final ckm = _callKit;
    // Late-call guard (2026-04-21): a start that fires after the cleanup plays nothing.
    if (callId == null || ckm == null || _ringbackCallId == callId) return;
    _ringbackCallId = callId;
    unawaited(ckm.playTone(callId, CallKitTone.ringback));
  }

  /// Stop the ringback (idempotent; an ended call is no error).
  void _stopRingback() {
    final callId = _ringbackCallId;
    _ringbackCallId = null;
    if (callId == null) return;
    unawaited(_callKit?.stopTone(callId));
  }

  /// L-4: end the busy tone's live record of the call before (D-25), if any:
  /// the tone stops and the record ends as the app's end — the call it
  /// belonged to is over already.
  Future<void> _endBusyTone() async {
    final id = _busyToneCallId;
    _busyToneCallId = null;
    _busyToneTimer?.cancel();
    _busyToneTimer = null;
    final ckm = _callKit;
    if (id == null || ckm == null) return;
    await ckm.stopTone(id);
    await ckm.endCall(id);
  }

  /// iOS: CallKit activated the audio session of [callId] (the plugin's
  /// AudioActivated). Only that call's setup goes on.
  void _onAudioSessionActivated(String callId) {
    if (!_isIOS) return;
    _audioActivatedIds.add(callId);
    // Kept for a call this process has not bound yet (an answer on a cold
    // start); one that never binds goes after the ring time. One timer per
    // id, cancelled in dispose (L-5).
    _audioActivatedExpiry.remove(callId)?.cancel();
    _audioActivatedExpiry[callId] = Timer(incomingRingTimeout, () {
      _audioActivatedExpiry.remove(callId);
      if (_callId != callId) _audioActivatedIds.remove(callId);
    });
    final waiter = _audioActivationWaiters.remove(callId);
    if (waiter != null && !waiter.isCompleted) waiter.complete();
  }

  /// iOS: wait for CallKit's audio activation of [callId] — at once when it
  /// came already, else at most [audioActivationWait] (the media then goes on;
  /// the Runner hands a later activation to WebRTC itself). Android: none.
  Future<void> _awaitAudioActivation(String callId) async {
    if (!_isIOS || _callKit == null) return;
    if (_audioActivatedIds.contains(callId)) return;
    final waiter = _audioActivationWaiters.putIfAbsent(callId, Completer<void>.new);
    try {
      await waiter.future.timeout(audioActivationWait);
    } on TimeoutException {
      debugPrint('[CallService] audio activation not seen within ${audioActivationWait.inSeconds}s — going on');
    } finally {
      if (identical(_audioActivationWaiters[callId], waiter)) _audioActivationWaiters.remove(callId);
    }
  }

  Future<void> dispose() async {
    _cancelIncomingTimeout();
    _outgoingTimer?.cancel();
    _outgoingTimer = null;
    await _signalingSub.cancel();
    await _signalingConnectionSub?.cancel();
    _signalingConnectionSub = null;
    await _audioActivatedSub?.cancel();
    _audioActivatedSub = null;
    // Fix B revised (2026-05-06) — release anti-replay timers.
    _recentlyEndedSweepTimer?.cancel();
    _recentlyEndedSweepTimer = null;
    for (final t in _recentlyEndedExpirers.values) {
      t.cancel();
    }
    _recentlyEndedExpirers.clear();
    _recentlyEndedCallIds.clear();
    _recentlyEndedTold.clear();
    _recentlyEndedHere.clear();
    _remoteQueue.clear();
    await _eventController.close();
    await _sasController.close();
    await _unboundEndController.close();
    await _reconnectingController.close();
    await _cleanup();
    for (final w in _audioActivationWaiters.values) {
      if (!w.isCompleted) w.complete();
    }
    _audioActivationWaiters.clear();
    _audioActivatedIds.clear();
    for (final t in _audioActivatedExpiry.values) {
      t.cancel();
    }
    _audioActivatedExpiry.clear();
    _busyToneTimer?.cancel();
    _busyToneTimer = null;
    _busyToneCallId = null;
  }
}

/// D-17: the plugin could not start the outgoing system call — the call is
/// folded (failed).
class _SystemCallRefused implements Exception {
  const _SystemCallRefused();

  @override
  String toString() => '_SystemCallRefused';
}

/// 2026-05-04 fix: state race audit. If, during the async chain of startCall / acceptCall
/// (_acquireLocalStream / _createPeerConnection etc.), _cleanup gets fired
/// from elsewhere (socket disconnect, decline, cleanup-by-end) and sets
/// `_callId = null`, the newly created mic stream / PeerConnection
/// leaks as an orphan. Throw this sentinel exception so the caller silently
/// catches + cleans up. The cleanup itself is done right before the throw (track.stop / pc.close).
/// A setup signal could not be sent (no connection, no ack, a server
/// refusal): the start ends as failed.
class _SignalNotSent implements Exception {
  const _SignalNotSent(this.eventType, this.code);
  final String eventType;
  final String? code;

  @override
  String toString() => '_SignalNotSent($eventType, $code)';
}

class _CallCancelledException implements Exception {
  const _CallCancelledException(this.reason);
  final String reason;
  @override
  String toString() => '_CallCancelledException($reason)';
}
