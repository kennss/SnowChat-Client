/// @file        call_service.dart
/// @description WebRTC P2P PeerConnection management + CallSignaling integration (Phase 8.2 §3.3)
///              DTLS-SRTP voice call + Sealed Sender signaling + Always Relay option.
///              Zero-Trace §23: explicit wipe of all fields on termination.
///              Phase J (§26): caller-side ringback tone + busy tone playback management.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-04-17
/// @lastUpdated 2026-12-15 (call signals on a dropped socket — design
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
///  - CallService.endCall(): terminate + cleanup
///  - CallService._sendCallEndUnawaited(): call_end without waiting for the ack
///  - CallService._sendCallSignal(peer, callId, type, payload, setup): a signal of one call — waits for the
///    connection within the call's signal window, stops when the call is gone
///  - CallService._sendAnswer(...): the rtc_answer, outside the remote event queue; the first one that cannot be
///    sent ends the call
///  - CallService._openCallScope() / _startSignalWindow() / _goneFor(callId) / _ensureSameCall(callId): the
///    current call's gone signal and signal window
///  - CallService._scheduleIncomingTimeout() / _cancelIncomingTimeout(): callee ring timeout
///  - CallService.toggleMute() / toggleSpeaker()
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
///  - CallService._attemptIceRestart() / _restartIce(): the offerer's restart attempts, each a gathered, signed offer
///  - CallService._refreshIceServers(callId): new TURN credentials into the live connection (setConfiguration)
///  - CallService._endOnIceRecoveryExhausted(): end the call and tell the peer (call_end failed)
///  - CallService._armIceGather() / _waitForIceGatherAndGetLocalSdp(): one gathering round per SDP sent
///  - CallService._restartIceSettle(): ends the round iceGatherSettle after the last candidate once a relay one is in
///  - CallService._candidateKind() / _logGatheredCandidates(): gathering diagnostics (kind, transport, server URL — no address)
///  - CallService.attachCallForTest(): test seam — a call on a peer connection from peerConnectionFactory
///  - CallService.bufferedOfferOf(sender): test seam — the offer buffered for a sender
///  - CallService._cleanup(): memory wipe (§23.4.5) + assert verification
///  - CallService._startRingback() / _stopRingback() / _playBusyTone() (Phase J §26)
///  - CallService._startRingtone() / _stopRingtone() (v212, iOS FG fallback)

import 'dart:async';
import 'dart:collection' show Queue;
import 'dart:io' show Platform;
import 'dart:math';

import 'package:audio_session/audio_session.dart';
// audioplayers conflicts with audio_session on the `AVAudioSessionCategory` name,
// so import only the needed symbols via `show` (Phase J §26).
import 'package:audioplayers/audioplayers.dart'
    show AudioPlayer, AssetSource, ReleaseMode;
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show WidgetsBinding, AppLifecycleState;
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
    Uint8List? Function()? fingerprintSigningSeed,
    Future<Uint8List?> Function(String snowId)? peerFingerprintKey,
    String? Function(String snowId)? peerName,
    PeerConnectionFactory? peerConnectionFactory,
    Future<bool> Function(String snowId)? isVouched,
    Future<List<SystemCallWindow>> Function()? systemCallWindows,
    Future<String?> Function()? ownOrgProof,
  })  : _peerName = peerName,
        _ownOrgProof = ownOrgProof,
        _isVouched = isVouched,
        _systemCallWindows = systemCallWindows ?? callKit?.systemCallWindows,
        _peerConnectionFactory = peerConnectionFactory ?? createPeerConnection,
        _signaling = signaling,
        _turnManager = turnManager,
        _callKit = callKit,
        _fingerprintSigningSeed = fingerprintSigningSeed,
        _peerFingerprintKey = peerFingerprintKey {
    _signalingSub = _signaling.onSignalingEvent.listen(_enqueueRemoteEvent);
    // v2.5 (2026-05-03): _subscribeToAudioSessionEvents removed. The previous
    // design registered a setMethodCallHandler on `snowchat/voip_native`,
    // colliding with VoipNativeBridge's handler — whichever provider
    // initialized last won, silently dropping the other side. Audio session
    // events now arrive via `wireNativeBridge`, called from
    // callServiceProvider with the bridge's broadcast streams.
  }

  final CallSignaling _signaling;
  final TurnCredentialManager _turnManager;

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
  // v204 (2026-05-03): outbound CallKit registration. Null on Android (uses
  // ConnectionService Self-Managed via the same plugin internally) and in
  // tests. When non-null, startCall on iOS triggers CXStartCallAction so
  // CallKit owns the audio session activation — same path as acceptCall.
  final CallKitManager? _callKit;

  // Phase 8.2 v2.2 — Audio session CallKit delegation (iOS only).
  //
  // Apple WWDC 2018 pattern: we never call AVAudioSession.setActive(true)
  // ourselves. CallKit grants ClientPriority=PhoneCall, calls setActive(true)
  // internally, then fires provider:didActivate:. Only after that callback do
  // we start the WebRTC peer connection.
  //
  // Two arrival paths to keep the Completer robust:
  //   primary — CallKitManager broadcasts audioSessionActivated after the
  //             plugin emits ACTION_CALL_TOGGLE_AUDIO_SESSION. CallNotifier
  //             forwards via notifyAudioSessionActivatedFromCallKit.
  //   backup  — AppDelegate.didActivateAudioSession → VoipNativeBridge →
  //             MethodChannel 'snowchat/voip_native' (audioSessionActivated).
  // Idempotent via Completer.isCompleted; whichever lands first wins.
  Completer<void>? _audioSessionActivatedCompleter;
  // v2.5: replaces _audioSessionListenerRegistered. Subscriptions to the
  // VoipNativeBridge broadcast streams are wired via wireNativeBridge from
  // callServiceProvider. Null when not yet wired or after dispose.
  StreamSubscription<void>? _bridgeAudioActivatedSub;
  StreamSubscription<void>? _bridgeAudioDeactivatedSub;
  StreamSubscription<void>? _bridgeSystemResetSub;

  // Monitoring metrics (24h rolling counter, daily report).
  // Pass criterion: all of them < 1% of total call accepts (§5 acceptance).
  int _diagAudioPriorityRaceCount = 0;        // v200 -12983 swallow trigger
  int _diagAudioSessionTimeoutCount = 0;      // 2s Completer timeout
  int _diagFailOpenAcceptCount = 0;           // Completer null (diagnosing a leftover race A)

  late final StreamSubscription<CallSignalingEvent> _signalingSub;
  // sync: true — see CallSignaling._eventController. Mirroring on this side so
  // CallNotifier._onServiceEvent runs synchronously inside _emit. Otherwise
  // state.status update lags one microtask behind _callService._status, and any
  // downstream code reading state.status after _emit can race.
  final _eventController = StreamController<CallServiceEvent>.broadcast(sync: true);
  final _sasController = StreamController<CallSasEvent>.broadcast(sync: true);
  final _unboundEndController =
      StreamController<UnboundCallEnd>.broadcast(sync: true);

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
  bool _speakerOn = false;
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

  /// Offerer: when the next restart attempt is due. Answerer: the deadline.
  Timer? _iceRecoveryTimer;

  /// Whether the peer connection was made relay-only — kept so a
  /// setConfiguration before an ICE restart keeps the same policy.
  bool _pcRelay = false;

  /// How long the offerer waits after sending each ICE-restart offer before
  /// the next attempt. Long enough for the answerer's TURN refresh
  /// ([turnRefreshTimeout]), candidate gathering ([iceGatherTimeout]) and the
  /// signaling round trip, so attempts do not overlap.
  static const List<Duration> iceRestartWaits = [
    Duration(seconds: 10),
    Duration(seconds: 12),
    Duration(seconds: 15),
  ];

  /// How long the answerer waits, from the first sign of a broken
  /// connection, for the offerer's restart to reconnect it. Above the
  /// offerer's whole sequence (3 × (refresh + gather) + the waits ≈ 61 s), so
  /// the offerer normally ends first and says so (call_end failed).
  static const Duration iceRecoveryAnswererDeadline = Duration(seconds: 75);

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
  /// missed-call message is inserted). The system UI has its own 60 s ringer
  /// timeout (CallKitManager.showIncoming, the iOS PushKit report), but it
  /// only exists when that UI was raised: an invite that came over the socket
  /// with no CallKit window (VoIP push not delivered) rang the in-app ringtone
  /// forever, and so did one whose caller's call_end never arrived. This timer
  /// ends the ring either way. It is a backstop, 5 s past the system timeout,
  /// so that when the system UI is up its own timeout ends the call first and
  /// the two never decline the same call at once.
  static const Duration incomingRingTimeout = Duration(seconds: 65);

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

  /// acceptCall is running — a second accept (a plugin replay on resume, a
  /// second tap) is dropped.
  bool _accepting = false;

  /// A call was bound (`_callId` set): its gone signal starts.
  void _openCallScope() {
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
  Timer? _recentlyEndedSweepTimer;
  // Same-key TTL tracking — paired with _recentlyEndedCallIds; entry is
  // removed when the per-key Timer fires. We don't bother with a heap-based
  // structure because cap is 32; a per-entry Timer is fine.
  final Map<String, Timer> _recentlyEndedExpirers = <String, Timer>{};

  void _markRecentlyEnded(String callId) {
    if (callId.isEmpty) return;
    _recentlyEndedCallIds.add(callId);
    _recentlyEndedExpirers[callId]?.cancel();
    _recentlyEndedExpirers[callId] = Timer(_recentlyEndedTtl, () {
      _recentlyEndedCallIds.remove(callId);
      _recentlyEndedExpirers.remove(callId);
    });
  }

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

  // Phase J (Phase 8.2 §26): caller-side ringback / busy tone playback management.
  // Ringback is caller side only — callee uses the CallKit system ring on Android.
  // Busy tone plays for 2s on end reason 'busy', then auto-dismisses.
  AudioPlayer? _ringbackPlayer;
  AudioPlayer? _busyPlayer;
  // v212 (2026-05-03): iOS FG-only in-app ringtone fallback. Constructed
  // only on handleIncomingInvite when lifecycle.resumed && Platform.isIOS;
  // disposed on acceptCall, ICE Connected, and _cleanup. BG/Lock leaves
  // ringtone responsibility to PushKit/CallKit (v207 unchanged).
  AudioPlayer? _ringtonePlayer;

  CallServiceStatus get status => _status;
  String? get callId => _callId;
  String? get remoteSnowchatId => _remoteSnowchatId;
  String? get remoteDisplayName => _remoteDisplayName;
  bool get isMuted => _muted;
  bool get isSpeakerOn => _speakerOn;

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
    try {
      await _startCallImpl(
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
      final reason = await microphoneGranted() ? 'failed' : 'permission_denied';
      debugPrint('[CallService] startCall failed (${e.runtimeType}) — ending ($reason)');
      if (_startInviteSent) _sendCallEndUnawaited(reason);
      await _cleanup(endedReason: reason);
    }
  }

  /// The current outgoing call's invite has been sent (a failed start then
  /// tells the callee; before it, there is nobody to tell).
  bool _startInviteSent = false;

  Future<void> _startCallImpl({
    required String recipientSnowchatId,
    required bool alwaysRelay,
    String? remoteDisplayName,
    required String systemCallName,
  }) async {
    _startInviteSent = false;

    _callId = _generateCallId();
    _openCallScope();
    final callId = _callId!;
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

    // 2026-05-04 fix: outgoing answer timeout (RFC 3261 Timer B = 32s).
    // User report — even when the recipient declined/accepted, in the race where sealed_call_signaling
    // never reaches the server (first attempt after long idle, socket
    // disconnect, encryption fail, etc.) the caller rings forever. As a safety net,
    // auto-ended if no answer comes within 30s. Timer cancelled at _emit(connecting/active)
    // — zero impact on the normal path.
    _scheduleOutgoingTimeout();

    // v205 (2026-05-03): pre-warm WebRTC + RTCAudioSession singleton BEFORE
    // CallKit fires didActivate. Acquiring the local stream first triggers
    // WebRTC.initialize → RTCPeerConnectionFactory → audioDeviceModule → which
    // creates [RTCAudioSession sharedInstance] and registers it as observer
    // for AVAudioSessionInterruptionNotification. After that, CallKit's
    // provider:didActivate posts the fake interruption notification (via
    // sendDefaultAudioInterruptionNotificationToStartAudioResource at
    // SwiftFlutterCallkitIncomingPlugin:952) and the singleton is in place
    // to react → AURemoteIO constructs → mic capture + output routing both
    // come up. Without this pre-warm the v204 outbound path consistently
    // ended with zero AURemoteIO traces in the system log even though
    // CallKit's didActivate fired and ClientPriority=PhoneCall was granted —
    // because the singleton wasn't created until _acquireLocalStream ran
    // ~100ms LATER, by which point the notification had already evaporated
    // with no observer.
    //
    // v204 (2026-05-03): outbound audio session via CallKit on iOS.
    // Pre-v204 path called _configureAudioSession() then setActive(true)
    // directly. AVAudioSession activated technically (no error), but iOS
    // didn't grant ClientPriority=PhoneCall to the session because CallKit
    // wasn't driving it. AURemoteIO ran in a degraded mode where mic capture
    // and output routing silently failed — caller and callee both heard zero
    // audio even though WebRTC reported Connected. Symptom matched the
    // user-reported "iPhone→Galaxy screens are in sync but silent both ways" pattern.
    //
    // Fix: CallKit.startOutgoing → CXStartCallAction →
    // provider:didActivate:audioSession: → ClientPriority=PhoneCall →
    // AURemoteIO gets full mic/output routing. Same Completer<void> pathway
    // as acceptCall (L398). On Android, _configureAudioSession is sufficient
    // (ConnectionService runs in Self-Managed mode and the plugin handles
    // the audio focus internally).
    if (Platform.isIOS && _callKit != null) {
      // v205: acquire mic FIRST so WebRTC's RTCAudioSession singleton exists
      // before CallKit's didActivate posts the fake interruption notification.
      // ensureAudioSession (called transitively from getUserMedia → getUserAudio)
      // sets the AVAudioSession category to playAndRecord but does NOT call
      // setActive — so the session is "ready, idle" until CallKit takes over.
      // Mic LED blips on briefly before the CallKit window appears, but the
      // user is the one initiating the call so the UX trade is acceptable.
      await _acquireLocalStream();
      prepareAudioSessionAwaiter();
      try {
        await _callKit.startOutgoing(
          callId: _callId!,
          calleeName: systemCallName,
        );
      } catch (e) {
        // CallKit start failure shouldn't block the call — fall back to
        // direct audio session config so the user still has a chance.
        debugPrint('[CallService] startOutgoing failed (${e.runtimeType}: $e) '
            '— falling back to manual audio session');
        await _configureAudioSession();
      }
      final completer = _audioSessionActivatedCompleter;
      if (completer != null && !completer.isCompleted) {
        try {
          await completer.future.timeout(const Duration(seconds: 2));
          debugPrint('[CallService] startCall audio session activated by CallKit');
        } on TimeoutException {
          _diagAudioSessionTimeoutCount++;
          debugPrint('[CallService] startCall audio session TIMEOUT — '
              'proceeding (v200 swallow protected)');
        }
      }
    } else {
      await _configureAudioSession();
      await _acquireLocalStream();
    }

    final iceServers = await _turnManager.getIceServers();
    await _createPeerConnection(iceServers: iceServers, relay: alwaysRelay);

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

    // Create + send SDP offer
    final offer = await _pc!.createOffer({
      'offerToReceiveAudio': true,
      'offerToReceiveVideo': false,
    });
    _armIceGather();
    await _pc!.setLocalDescription(offer);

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

    final fpSig = _fingerprintSignatureField(finalSdp);
    if (fpSig == null) {
      await _endOnLocalSigningFailed(_callId);
      return;
    }
    final sentOffer = await _sendCallSignal(recipientSnowchatId, callId, 'rtc_offer', {
      'callId': callId,
      'sdp': finalSdp,
      ...fpSig,
    });
    if (sentOffer.isGone) throw const _CallCancelledException('call ended while the offer waited');
    _ensureSameCall(callId, 'offer');
    // Without the offer the callee can never answer: end now (failed, the
    // callee told) instead of ringing back for 30 s.
    if (sentOffer.isError) throw _SignalNotSent('rtc_offer', sentOffer.errorCode);

    // QA-12: the caller stays `outgoing` (its screen "Calling…", the ringback) until the
    // recipient answers — _handleRemoteAnswer moves it to `connecting` (features/call/CLAUDE.md
    // §2.2: outgoing → connecting on the answer). It used to go `connecting` here, right after
    // its own offer, and the screen showed a call under way while the other phone still rang.

    // Phase J (§26): ringback — caller hears the "ring" tone until callee answers / ICE completes.
    // For the callee, CallKit owns the system ring → no overlap.
    unawaited(_startRingback());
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
    // v207 (2026-05-03) — receiver-side ringtone deleted on both platforms.
    // CallKit (iOS, via PushKit Phase E-2 v3.1) and ConnectionService Self-
    // Managed (Android) own the system ringtone now. Our Dart-side ringtone
    // was temporary code from before Phase E-2, and it did not pair with v206's iOS-always-push,
    // causing a regression: in a BG process cold-launched by PushKit,
    // _configureAudioSessionForRingtone → audio_session.setActive(true) was
    // called without ownership before CallKit accept → OSStatus 560557684
    // (insufficient priority) throw → unhandled inside unawaited block →
    // Dart isolate cascades cleanup(ended) → state=incoming → straight to ended →
    // CallKit UI disappears (user matrix: "BG, call after 3 s → does not show").
    //
    // The right way: remove our own ringtone call entirely. After Phase E-2 v3.1 verification (2026-
    // 05-02 memory project_voip_pushkit_blocked.md) every iOS user is
    // registered with a PushKit token, so zero regression risk. acceptCall's audio session
    // setup flow is unchanged (CallKit accept → didActivate → completer await).
    //
    // v212 (2026-05-03): ringtone revived for iOS FG only. The FG banner of PushKit CallKit
    // does not reliably play the system ringtone (user matrix: "FG
    // incoming screen OK but no ring"). The lifecycle.resumed gate avoids the BG cold-
    // launch OSStatus 560557684 race (FG, so audio session ownership is
    // possible). No explicit audio_session setup — as long as audioplayers' default category
    // (SoloAmbient/Ambient) only respects the silent switch, speaker output is fine.
    if (!kIsWeb && Platform.isIOS) {
      final lifecycle = WidgetsBinding.instance.lifecycleState;
      if (lifecycle == AppLifecycleState.resumed) {
        unawaited(_startRingtone());
      }
    }
  }

  /// Invoked when the user taps accept. Prepares PeerConnection and sends rtc_answer.
  Future<void> acceptCall({required bool localAlwaysRelay}) async {
    // One accept at a time: a second one while the first waits (a plugin
    // replay on resume, a second tap) would set the call up twice.
    if (_accepting) {
      debugPrint('[CallService] acceptCall — an accept is already running, dropped');
      return;
    }
    _accepting = true;
    try {
      await _acceptCallImpl(localAlwaysRelay: localAlwaysRelay);
    } on _CallCancelledException catch (e) {
      // 2026-05-04 fix: state race audit. cleanup fires in the middle of accept →
      // orphan resources cleaned up → silent return.
      debugPrint('[CallService] acceptCall cancelled mid-setup: ${e.reason}');
    } finally {
      _accepting = false;
    }
  }

  Future<void> _acceptCallImpl({required bool localAlwaysRelay}) async {
    final sw = Stopwatch()..start();
    debugPrint('[CallService] acceptCall ENTER');
    if (_status != CallServiceStatus.incoming) {
      throw StateError('No incoming call to accept');
    }
    // v212: stop in-app ringtone before audio session reconfig.
    unawaited(_stopRingtone());
    _cancelIncomingTimeout();
    _alwaysRelay = _alwaysRelay || localAlwaysRelay;

    // Phase 8.2 v2.1 — Audio session CallKit delegation.
    //
    // Before: await _configureAudioSession();
    //   → calls AVAudioSession.setActive(true) directly → CallKit ActivationContext has
    //     not granted PhoneCall priority yet → callservicesd refuses the Ringtone interrupt →
    //     -12983 → audio activate fail → first accept ignored ("tap twice" UX bug).
    //
    // After: AVAudioSession category/mode is set up 100% natively (CXProviderDelegate.
    //   provider:performAnswerCallAction:). We wait for CallKit's didActivate
    //   callback, then start the WebRTC peer connection.
    //
    // FAIL-OPEN PATH (intentional contract):
    //   _audioSessionActivatedCompleter == null happens in two cases:
    //   (a) Leftover race A (alias mismatch) — CallNotifier's stale guard
    //       blocked before prepareAudioSessionAwaiter() was called. Reached here through
    //       another path of the Dart state machine (e.g. a direct acceptCall call from
    //       the in-app IncomingCallScreen).
    //   (b) A caller-path variant of acceptCall (none today, but for future compat).
    //   → Both cases proceed immediately. When flutter_webrtc activates RTCAudioSession
    //     natively, the v200 swallow protects it by catching -12983. The call connects.
    //   → How often this path happens is monitored with the _diagFailOpenAcceptCount metric.
    if (Platform.isIOS) {
      final completer = _audioSessionActivatedCompleter;
      if (completer != null && !completer.isCompleted) {
        try {
          await completer.future.timeout(const Duration(seconds: 2));
          debugPrint('[CallService] audio session activated by CallKit '
              '(${sw.elapsedMilliseconds}ms)');
        } on TimeoutException {
          _diagAudioSessionTimeoutCount++;
          debugPrint('[CallService] audio session activate TIMEOUT — proceeding '
              '(v200 swallow protected)');
        }
      } else {
        _diagFailOpenAcceptCount++;
        debugPrint('[CallService] acceptCall fail-open (no completer) — '
            'relying on flutter_webrtc native + v200 swallow');
      }
    }
    debugPrint('[CallService] acceptCall audioSession ${sw.elapsedMilliseconds}ms');
    try {
      await _acquireLocalStream();
    } on _CallCancelledException {
      rethrow;
    } catch (e) {
      // No microphone: the call cannot connect. End it now instead of
      // leaving the caller ringing until its timeout (and this side in
      // "incoming") — the caller is told why. The permission itself is asked
      // on the first run (core/permissions/microphone_permission.dart).
      final reason =
          await microphoneGranted() ? 'failed' : 'permission_denied';
      debugPrint('[CallService] acceptCall: no microphone — ending ($reason)');
      await declineCall(reason: reason);
      return;
    }
    debugPrint('[CallService] acceptCall localStream ${sw.elapsedMilliseconds}ms');

    final iceServers = await _turnManager.getIceServers();
    debugPrint('[CallService] acceptCall iceServers ${sw.elapsedMilliseconds}ms');
    await _createPeerConnection(iceServers: iceServers, relay: _alwaysRelay);
    debugPrint('[CallService] acceptCall peerConn ${sw.elapsedMilliseconds}ms');
    final callId = _callId;
    final peer = _remoteSnowchatId;
    if (callId == null || peer == null) {
      throw const _CallCancelledException('call ended before the answer');
    }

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
  Future<void> declineCall({String reason = 'declined'}) async {
    final peer = _remoteSnowchatId;
    final callId = _callId;
    if (peer == null || callId == null) return;
    final answer = reason != 'timeout' || await _vouched(peer);
    // The vouch read awaited: the call may have ended meanwhile.
    if (_callId != callId) return;
    // Not awaited (2026-12-15): with no connection the call_end may wait,
    // and the call must not stay "incoming" meanwhile (a new call would get
    // busy).
    if (answer) _sendCallEndUnawaited(reason);
    await _cleanup(endedReason: reason);
  }

  // ---------------------------------------------------------------------------
  // Mid-call controls
  // ---------------------------------------------------------------------------

  /// End call (user pressed the end button).
  Future<void> endCall() async {
    debugPrint('[CallService] endCall ENTER status=$_status');
    // Fire-and-forget signaling — so _cleanup isn't tied to socket ack timeout.
    // If the peer is offline / socket asleep, ack may not arrive for up to 30s, forcing
    // the user to wait 30s for the 'ended → idle' transition. Ignore end-signal failures —
    // the peer self-terminates on ICE timeout.
    _sendCallEndUnawaited('ended');
    final sw = Stopwatch()..start();
    await _cleanup(endedReason: 'ended');
    debugPrint('[CallService] endCall cleanup ${sw.elapsedMilliseconds}ms');
  }

  void toggleMute() {
    final audioTrack = _localStream?.getAudioTracks().firstOrNull;
    debugPrint('[CallService] toggleMute audioTrack=${audioTrack != null} '
        'currentMuted=$_muted');
    if (audioTrack == null) return;
    _muted = !_muted;
    audioTrack.enabled = !_muted;
    debugPrint('[CallService] toggleMute applied newMuted=$_muted '
        'trackEnabled=${audioTrack.enabled}');
  }

  Future<void> toggleSpeaker() async {
    _speakerOn = !_speakerOn;
    final track = _localStream?.getAudioTracks().firstOrNull;
    // flutter_webrtc 1.x: Helper.setSpeakerphoneOn is deprecated — route is decided via audio_session
    if (track != null) {
      await Helper.setSpeakerphoneOn(_speakerOn);
    }
  }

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
    // sender is someone this user vouched for.
    final missed = matched.isNotEmpty || await _vouched(sender);
    // Both reads awaited: a call bound meanwhile takes the bound rules.
    final peer = _remoteSnowchatId;
    if (peer != null) {
      await _dispatchBound(event, peer);
      return;
    }
    if (matched.isEmpty && !missed) return;
    // A resumed accept that injects this call's invite after the window
    // closed must not bring it back as ringing.
    if (matched.isNotEmpty) _markRecentlyEnded(callId);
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
    if (_pc == null || (_callId != null && eventCallId != _callId)) return;

    // The offerer's ICE restart: answer with freshly issued TURN credentials
    // too — this side's relay candidates come from them.
    if (event.data['restart'] == true && eventCallId != null) {
      await _refreshIceServers(eventCallId);
      if (_pc == null || _callId != eventCallId) return;
    }

    await _pc!.setRemoteDescription(RTCSessionDescription(sdp, 'offer'));

    final answer = await _pc!.createAnswer({
      'offerToReceiveAudio': true,
      'offerToReceiveVideo': false,
    });
    _armIceGather();
    await _pc!.setLocalDescription(answer);

    _localFingerprint = _safeParseFingerprint(answer.sdp);
    _maybeEmitSas(remoteSdp: sdp);

    // [Trickle ICE off] Send the final SDP after waiting for inline ICE candidates.
    final finalAnswer =
        await _waitForIceGatherAndGetLocalSdp(fallback: answer.sdp);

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
    unawaited(_sendAnswer(
      peer,
      eventCallId,
      finalAnswer,
      fpSig,
      restart: event.data['restart'] == true,
    ));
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
        {'callId': callId, 'sdp': sdp, ...fpSig},
        setup: !restart,
      );
    } catch (e) {
      result = SendResult.error(code: 'SEAL_FAILED', message: e.runtimeType.toString());
    }
    if (!result.isError || result.isGone || restart) return;
    if (_callId != callId) return;
    debugPrint('[CallService] rtc_answer not sent (${result.errorCode}) — ending the call');
    _sendCallEndUnawaited('failed');
    await _cleanup(endedReason: 'failed');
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
    _cancelOutgoingTimeout();
    // QA-12: the recipient answered — the caller is connecting now (it stayed
    // outgoing while the other phone rang).
    if (_status == CallServiceStatus.outgoing) _emit(CallServiceStatus.connecting);
    await _pc!.setRemoteDescription(RTCSessionDescription(sdp, 'answer'));
    _maybeEmitSas(remoteSdp: sdp);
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
    await _cleanup(endedReason: 'failed');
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
    await _cleanup(endedReason: 'failed');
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
    await _cleanup(endedReason: reason);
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
      };

  Future<void> _createPeerConnection({
    required List<Map<String, dynamic>> iceServers,
    required bool relay,
  }) async {
    final config = _peerConnectionConfig(iceServers, relay: relay);
    final pc = await _peerConnectionFactory(config, {
      'mandatory': {},
      'optional': [
        {'DtlsSrtpKeyAgreement': true},
      ],
    });
    // 2026-05-04 fix: abort-check. If _cleanup fired during the await,
    // the newly created PC is an orphan — without close() it keeps gathering ICE candidates +
    // network/memory leak. fire-and-forget close (same as the cleanup pattern).
    if (_callId == null) {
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
    _pc!.onIceCandidate = (candidate) {
      final kind = _candidateKind(candidate.candidate);
      if (kind == null) return;
      _iceGatherSeen.add(kind);
      debugPrint('[CallService] ICE candidate +${_iceGatherClock.elapsedMilliseconds}ms $kind');
      if (kind.startsWith('relay/')) _iceGatherHasRelay = true;
      if (_iceGatherHasRelay) _restartIceSettle();
    };

    // [Trickle ICE off] Completes the gathering round armed by _armIceGather
    // (awaited by _waitForIceGatherAndGetLocalSdp).
    _pc!.onIceGatheringState = (state) {
      debugPrint('[CallService] iceGatheringState=$state +${_iceGatherClock.elapsedMilliseconds}ms');
      if (state == RTCIceGatheringState.RTCIceGatheringStateComplete) {
        _iceSettleTimer?.cancel();
        if (_iceGatheringCompleter != null &&
            !_iceGatheringCompleter!.isCompleted) {
          _iceGatheringCompleter!.complete();
        }
      }
    };

    _pc!.onIceConnectionState = (state) {
      debugPrint('[CallService] iceConnectionState=$state');
      if (state == RTCIceConnectionState.RTCIceConnectionStateConnected ||
          state == RTCIceConnectionState.RTCIceConnectionStateCompleted) {
        // Phase J (§26): WebRTC starts bidirectional voice streaming — stop ringback/ringtone immediately.
        unawaited(_stopRingback());
        unawaited(_stopRingtone());
        // [Android speaker default fix — 2026-04-21]
        unawaited(() async {
          if (!kIsWeb && Platform.isAndroid) {
            try {
              await Helper.setSpeakerphoneOn(false);
            } catch (_) {/* ignore fallback */}
          }
          _speakerOn = false;
        }());
        // ICE reconnection succeeded — reset restart counter / preemptive timer.
        _disconnectedTimer?.cancel();
        _disconnectedTimer = null;
        _endIceRecovery();
        _emit(CallServiceStatus.active);
      } else if (state == RTCIceConnectionState.RTCIceConnectionStateFailed) {
        // Recover now (offerer: restart; answerer: wait for it).
        _disconnectedTimer?.cancel();
        _disconnectedTimer = null;
        _onIceTrouble();
      } else if (state ==
          RTCIceConnectionState.RTCIceConnectionStateDisconnected) {
        // WebRTC native transitions to Failed after ~15s. Preemptively wait only 10s and,
        // if still Disconnected, kick off the ICE restart first. Goal is to shorten the
        // recovery time for international call NAT rebinding.
        _disconnectedTimer?.cancel();
        _disconnectedTimer = Timer(const Duration(seconds: 10), () {
          if (_pc == null) return;
          final now = _pc!.iceConnectionState;
          if (now ==
                  RTCIceConnectionState.RTCIceConnectionStateDisconnected ||
              now == RTCIceConnectionState.RTCIceConnectionStateFailed) {
            _onIceTrouble();
          }
        });
      }
    };

    _pc!.onConnectionState = (state) {
      debugPrint('[CallService] connectionState=$state');
    };

    // Remote track — WebRTC auto-plays audio
    _pc!.onTrack = (event) {
      debugPrint('[CallService] onTrack kind=${event.track.kind}');
    };

    // Add local audio track
    final stream = _localStream;
    if (stream != null) {
      for (final track in stream.getAudioTracks()) {
        await _pc!.addTrack(track, stream);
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
        unawaited(_cleanup(endedReason: 'timeout'));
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
  void _sendCallEndUnawaited(String reason) {
    final cid = _callId;
    final peer = _remoteSnowchatId;
    if (cid == null || peer == null) return;
    unawaited(() async {
      try {
        await _signaling.sendSealedSignaling(
          recipientSnowchatId: peer,
          eventType: 'call_end',
          innerPayload: {'callId': cid, 'reason': reason},
        );
      } catch (_) {
        // ignore — see the doc comment
      }
    }());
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

  Future<void> _acquireLocalStream() async {
    final stream = await navigator.mediaDevices.getUserMedia({
      'audio': true,
      'video': false,
    });
    // 2026-05-04 fix: abort-check. If _cleanup fired during the await (`_callId =
    // null`), the newly acquired stream is an orphan — if not cleaned up, the mic
    // LED indicator stays hot (privacy + battery leak). Stop immediately.
    if (_callId == null) {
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
  }

  Future<void> _configureAudioSession() async {
    final session = await AudioSession.instance;
    await session.configure(const AudioSessionConfiguration(
      avAudioSessionCategory: AVAudioSessionCategory.playAndRecord,
      avAudioSessionCategoryOptions:
          AVAudioSessionCategoryOptions.allowBluetooth,
      avAudioSessionMode: AVAudioSessionMode.voiceChat,
      androidAudioAttributes: AndroidAudioAttributes(
        contentType: AndroidAudioContentType.speech,
        usage: AndroidAudioUsage.voiceCommunication,
      ),
      androidAudioFocusGainType:
          AndroidAudioFocusGainType.gainTransientExclusive,
    ));
    // v200: setActive on iOS can throw "Insufficient priority" (-12983) during
    // the CallKit accept handoff window — callservicesd's Ringtone session
    // hasn't fully released and wins the priority contest. CallKit subsequently
    // activates the session for us via provider:didActivateAudioSession: once
    // the Ringtone tears down, so swallowing the throw is safe. Without this
    // guard the exception propagates: acceptCall → acceptPendingVoipCall*
    // catch → endCall(nonce) — dismissing the call the user just answered
    // (the chronic "swiped to answer and it died" pattern, intermittent ~50%).
    // Mirrors the existing tolerance pattern in _startRingback (≈line 944).
    try {
      await session.setActive(true);
    } catch (e) {
      // Phase 8.2 v2.1 — Conditional preservation. After CallKit delegation
      // the -12983 should drop to ~0% for incoming calls (acceptCall no longer
      // calls _configureAudioSession). Outgoing path (startCall L221) and
      // ringtone path (handleIncomingInvite L347) still call this. We monitor
      // the count; sustained > 1% means delegation is incomplete somewhere.
      _diagAudioPriorityRaceCount++;
      debugPrint('[CallService] _configureAudioSession setActive ignored '
          '(${e.runtimeType}) — CallKit owns activation via didActivateAudioSession '
          '(metric=$_diagAudioPriorityRaceCount)');
    }
  }

  /// The connection broke (ICE Failed, or Disconnected for 10 s). The offerer
  /// starts its restart attempts; the answerer waits for them until
  /// [iceRecoveryAnswererDeadline]. Once per broken spell: Failed and the
  /// Disconnected timer both lead here, and a restart passes through those
  /// states again.
  void _onIceTrouble() {
    final callId = _callId;
    if (_pc == null || callId == null || _iceRecovering) return;
    _iceRecovering = true;
    if (_isOfferer) {
      unawaited(_attemptIceRestart());
      return;
    }
    debugPrint('[CallService] ICE broken — waiting for the offerer\'s restart');
    _iceRecoveryTimer = Timer(iceRecoveryAnswererDeadline, () {
      if (_pc == null || _callId != callId || !_iceRecovering) return;
      unawaited(_endOnIceRecoveryExhausted());
    });
  }

  /// ICE connected again: the recovery (if any) is over.
  void _endIceRecovery() {
    _iceRecoveryTimer?.cancel();
    _iceRecoveryTimer = null;
    _iceRecovering = false;
    _iceRestartAttempts = 0;
  }

  /// The offerer's restart attempts (2026-04-21 international call disconnect
  /// fix): send an ICE-restart offer, wait [iceRestartWaits] for the
  /// connection to come back, try again; after the last one the call ends.
  Future<void> _attemptIceRestart() async {
    final callId = _callId;
    if (_pc == null || callId == null || !_iceRecovering) return;
    if (_iceRestartAttempts >= iceRestartWaits.length) {
      await _endOnIceRecoveryExhausted();
      return;
    }
    final wait = iceRestartWaits[_iceRestartAttempts];
    _iceRestartAttempts++;
    debugPrint('[CallService] ICE restart attempt '
        '$_iceRestartAttempts/${iceRestartWaits.length}');
    await _restartIce();
    if (_pc == null || _callId != callId || !_iceRecovering) return;
    _iceRecoveryTimer = Timer(wait, () {
      if (_pc == null || _callId != callId || !_iceRecovering) return;
      unawaited(_attemptIceRestart());
    });
  }

  /// One ICE-restart offer (handles network switching, §18.3): new TURN
  /// credentials, a new gathering round, and the offer sent once its
  /// candidates are in it (trickle is off — an offer sent before gathering
  /// carries none, and the restart cannot connect).
  Future<void> _restartIce() async {
    final callId = _callId;
    final remote = _remoteSnowchatId;
    if (_pc == null || remote == null || callId == null) return;
    try {
      await _refreshIceServers(callId);
      if (_pc == null || _callId != callId) return;
      final offer = await _pc!.createOffer({'iceRestart': true});
      _armIceGather();
      await _pc!.setLocalDescription(offer);
      final finalSdp = await _waitForIceGatherAndGetLocalSdp(fallback: offer.sdp);
      if (_pc == null || _callId != callId) return;
      final fpSig = _fingerprintSignatureField(finalSdp);
      if (fpSig == null) {
        await _endOnLocalSigningFailed(callId);
        return;
      }
      // A restart offer that cannot be sent is left to the recovery: the
      // next attempt, or call_end failed when the attempts run out.
      await _sendCallSignal(
        remote,
        callId,
        'rtc_offer',
        {
          'callId': callId,
          'sdp': finalSdp,
          'restart': true,
          ...fpSig,
        },
        setup: false,
      );
    } catch (e) {
      debugPrint('[CallService] ICE restart failed: ${e.runtimeType}');
    }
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
    await _cleanup(endedReason: 'failed');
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
    await _createPeerConnection(iceServers: servers, relay: relay);
    _emit(CallServiceStatus.connecting);
  }

  // ---------------------------------------------------------------------------
  // Cleanup + memory wipe (§23.4.5)
  // ---------------------------------------------------------------------------

  Future<void> _cleanup({String? endedReason}) async {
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

    // Phase J (§26): stop ringback/ringtone immediately. If end reason is busy, play busy tone for 2s
    // then dispose via its own timer — _cleanup itself does not block.
    unawaited(_stopRingback());
    unawaited(_stopRingtone());
    if (endedReason == 'busy') {
      unawaited(_playBusyTone());
    }

    // Cleanup ICE restart retry timer + reset counter (2026-04-21).
    _disconnectedTimer?.cancel();
    _disconnectedTimer = null;
    _endIceRecovery();
    _isOfferer = false;
    _pcRelay = false;
    // 2026-05-04 fix: cancel outgoing timeout (manual end before timeout).
    _cancelOutgoingTimeout();
    _cancelIncomingTimeout();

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
    _speakerOn = false;
    _localFingerprint = null;
    if (_iceGatheringCompleter != null &&
        !_iceGatheringCompleter!.isCompleted) {
      _iceGatheringCompleter!.complete();
    }
    _iceGatheringCompleter = null;
    _iceSettleTimer?.cancel();
    _iceSettleTimer = null;
    _iceGatherHasRelay = false;
    _clearOfferBuffer();
    _peerKey = null;
    _ringbackPlayer = null;
    debugPrint('[CallService] _cleanup wiped ${sw.elapsedMilliseconds}ms');

    // audio session also fire-and-forget + timeout — on iOS setActive(false) sometimes drags
    // due to routing negotiation with other audio clients.
    unawaited(() async {
      try {
        final session = await AudioSession.instance;
        await session.setActive(false).timeout(const Duration(seconds: 2));
      } catch (_) {
        // ignore — next call will re-configure via _configureAudioSession.
      }
    }());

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
      overrideCallId: capturedCallId,
      overrideRemoteSnowchatId: capturedRemoteSnow,
      overrideRemoteDisplayName: capturedRemoteName,
    );

    // Assert wipe — debug only
    assert(_pc == null);
    assert(_callId == null);
    assert(_remoteSnowchatId == null);
    // Phase J: ringback must always be null. busy is allowed during 2s playback (UX SFX).
    assert(_ringbackPlayer == null);

    _status = CallServiceStatus.idle;
    debugPrint('[CallService] _cleanup EXIT ${sw.elapsedMilliseconds}ms');
  }

  void _emit(
    CallServiceStatus status, {
    String? endedReason,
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
  // Phase J (Phase 8.2 §26): ringback / busy tone playback
  // ---------------------------------------------------------------------------

  /// Caller-side ringback tone loop playback. Caller only — for the callee CallKit owns the
  /// system ring. Plays throughout connecting/outgoing and is stopped by `_stopRingback`
  /// when entering `active`. Asset is a synthesized sine wave (425 Hz Korean standard,
  /// 1s on/2s off, royalty-free).
  ///
  /// Playback session: keeps the `voiceChat` category — WebRTC takes over the session
  /// automatically when entering `active`. We don't reconfigure audio focus here.
  Future<void> _startRingback() async {
    // Late-call guard (2026-04-21) — startCall's unawaited call may late-fire after cleanup,
    // causing ringback to keep playing even after busy tone ends. Prevents that bug.
    // _callId is set early in startCall and wiped to null in _cleanup, providing a stable
    // terminal check.
    if (_callId == null) {
      debugPrint('[CallService] _startRingback skipped — _callId null (late-fire after cleanup)');
      return;
    }
    if (_ringbackPlayer != null) return; // already playing
    try {
      final player = AudioPlayer();
      _ringbackPlayer = player;
      // Phase E-2 §26.5 dynamic-audit fix — defensive guard.
      // startCall already configures the audio session, but if that failed
      // silently, this ensures ringback still plays into an active session.
      try {
        final session = await AudioSession.instance;
        await session.setActive(true);
      } catch (_) {
        // Ignore — fall through to play; AudioPlayer may still work.
      }
      await player.setReleaseMode(ReleaseMode.loop);
      await player.play(AssetSource('audio/ringback.wav'));
    } catch (e, st) {
      // Playback failure is a UX degrade but the call itself continues — zero policy impact.
      debugPrint('[CallService] ringback start failed: ${e.runtimeType} — $e');
      debugPrint(st.toString());
      _ringbackPlayer = null;
    }
  }

  /// Stop the ringback loop + dispose AudioPlayer. Safe across multiple calls (idempotent).
  Future<void> _stopRingback() async {
    final player = _ringbackPlayer;
    _ringbackPlayer = null;
    if (player == null) return;
    try {
      await player.stop();
    } catch (_) {}
    try {
      await player.dispose();
    } catch (_) {}
  }

  /// v212 (2026-05-03): iOS FG-only in-app ringtone. Caller-gated by
  /// handleIncomingInvite (lifecycle.resumed && Platform.isIOS) so BG
  /// cold-launch never reaches here — that's where audio session priority
  /// race triggers OSStatus 560557684 (Phase E-2 hardening). FG path is
  /// safe because the app is active and owns the audio session by default.
  /// Reuses the ringback asset (425Hz tone, 1s on / 2s off) — distinct
  /// dedicated ringtone .wav is an optional future improvement.
  Future<void> _startRingtone() async {
    if (_callId == null) return; // late-fire guard (mirrors _startRingback)
    if (_ringtonePlayer != null) return;
    try {
      // v213 (2026-05-03): explicit audio session setup. Missing in v212 →
      // fixes the regression where audioplayers played silently on the default category
      // (SoloAmbient). CLAUDE.md §2.7 warns about exactly this: "iOS silences
      // audioplayers in an undefined session category". Playback category +
      // setActive(true) gives normal ringtone output. Respects the silent switch (iOS
      // standard ringtone behavior). FG, so no priority race (avoiding the BG cold-launch
      // OSStatus 560557684 is the job of handleIncomingInvite's lifecycle
      // gate).
      try {
        final session = await AudioSession.instance;
        await session.configure(const AudioSessionConfiguration(
          avAudioSessionCategory: AVAudioSessionCategory.playback,
          avAudioSessionCategoryOptions:
              AVAudioSessionCategoryOptions.duckOthers,
        ));
        await session.setActive(true);
      } catch (e) {
        debugPrint('[CallService] _startRingtone audio session setup failed: '
            '$e — continuing with AudioPlayer default');
      }

      final player = AudioPlayer();
      _ringtonePlayer = player;
      await player.setReleaseMode(ReleaseMode.loop);
      await player.play(AssetSource('audio/ringback.wav'));
    } catch (e) {
      debugPrint('[CallService] _startRingtone failed: $e');
      _ringtonePlayer = null;
    }
  }

  /// Stop the in-app ringtone loop + dispose. Idempotent.
  Future<void> _stopRingtone() async {
    final p = _ringtonePlayer;
    _ringtonePlayer = null;
    if (p == null) return;
    try {
      await p.stop();
    } catch (_) {}
    try {
      await p.dispose();
    } catch (_) {}
  }

  /// On end reason 'busy', play for 3s then auto-dispose. fire-and-forget so it doesn't
  /// block `_cleanup`. Fits within CallNotifier's 3s `ended → idle` delay.
  Future<void> _playBusyTone() async {
    if (_busyPlayer != null) {
      debugPrint('[CallService] _playBusyTone skipped (already playing)');
      return;
    }
    debugPrint('[CallService] _playBusyTone ENTER');
    try {
      final player = AudioPlayer();
      _busyPlayer = player;
      await player.play(AssetSource('audio/busy.wav'));
      debugPrint('[CallService] _playBusyTone play dispatched');
      // Stop after 3s — busy.wav is a 2s cushion loop. Generous timing for caller UX.
      Future<void>.delayed(const Duration(seconds: 3), () async {
        try {
          await player.stop();
        } catch (_) {}
        try {
          await player.dispose();
        } catch (_) {}
        if (identical(_busyPlayer, player)) {
          _busyPlayer = null;
        }
        debugPrint('[CallService] _playBusyTone disposed');
      });
    } catch (e) {
      debugPrint('[CallService] _playBusyTone failed: ${e.runtimeType}: $e');
      _busyPlayer = null;
    }
  }

  // Phase 8.2 v2.2 — Audio session CallKit delegation event subscription.
  //
  // Single primary path: CallKitManager broadcasts `audioSessionActivated`
  // when the plugin emits ACTION_CALL_TOGGLE_AUDIO_SESSION (isActivate=true).
  // CallNotifier wires CallKitManager.audioSessionActivated → this service
  // via `notifyAudioSessionActivatedFromCallKit`.
  //
  // Backup path: AppDelegate's CallkitIncomingAppDelegate hooks call
  // VoipNativeBridge → broadcast streams (this method's subscriptions). Used
  // only if the plugin's sendEvent sink was nil at fire time (e.g. PushKit
  // cold launch before isolate ready). Both paths are idempotent via the
  // Completer.isCompleted guard.
  //
  // Why path A (direct EventChannel subscribe) was removed:
  // EventChannel.receiveBroadcastStream() invokes native onListen on every
  // call. EventCallbackHandler.onListen overwrites its eventSink each time, so
  // having two subscribers (CallKitManager + CallService) caused the second
  // listener to silently kill the first sink — first ACCEPT tap dropped → user
  // forced to tap twice. CallKitManager owns the EventChannel exclusively now.
  //
  // v2.5 (2026-05-03): the old `_subscribeToAudioSessionEvents` registered a
  // `setMethodCallHandler` directly on `snowchat/voip_native`, colliding with
  // VoipNativeBridge's handler — whichever ran last won, silently dropping
  // the other side's MethodCalls. Bridge now owns the channel exclusively
  // and exposes audio session events as broadcast streams; this method
  // subscribes from `callServiceProvider`. Idempotent — re-wiring re-uses
  // the existing subs (cancels first), so a hot-restart-style re-init is safe.
  void wireNativeBridge({
    required Stream<void> audioSessionActivated,
    required Stream<void> audioSessionDeactivated,
    required Stream<void> systemReset,
  }) {
    if (!Platform.isIOS) return;             // Android: no CallKit delegation
    _bridgeAudioActivatedSub?.cancel();
    _bridgeAudioDeactivatedSub?.cancel();
    _bridgeSystemResetSub?.cancel();
    _bridgeAudioActivatedSub = audioSessionActivated.listen((_) {
      _onAudioSessionActivated(source: 'native_bridge');
    });
    _bridgeAudioDeactivatedSub = audioSessionDeactivated.listen((_) {
      // Observation only — cleanup is driven by endCall/decline, not by
      // audio lifecycle. Used for telemetry.
      debugPrint('[CallService] didDeactivateAudioSession (observation)');
    });
    _bridgeSystemResetSub = systemReset.listen((_) async {
      debugPrint('[CallService] providerDidReset → cleanup');
      await _cleanup(endedReason: 'system_reset');
    });
    // Replay invocation moved to CallKitManager.replayPendingFromBackground;
    // CallNotifier triggers it once the ckm.events listener is attached.
  }

  /// Public entry from CallNotifier when CallKitManager broadcasts an audio
  /// session activation. Idempotent via the Completer.isCompleted guard, so
  /// it's safe even if the backup MethodChannel path fires the same event.
  void notifyAudioSessionActivatedFromCallKit() {
    _onAudioSessionActivated(source: 'callkit_manager');
  }

  /// Idempotent — multiple paths may fire within ~5ms; first one completes
  /// the Completer, subsequent calls are no-ops.
  void _onAudioSessionActivated({required String source}) {
    final completer = _audioSessionActivatedCompleter;
    if (completer != null && !completer.isCompleted) {
      debugPrint('[CallService] didActivateAudioSession received via $source → completing');
      completer.complete();
    }
  }

  /// Public API for CallNotifier — create the Completer at the moment
  /// `actionCallAccept` is received (BEFORE `acceptCall` is invoked). This
  /// avoids the race where CallKit fires `didActivate` between accept event
  /// and `acceptCall` entry — without the Completer being created yet.
  void prepareAudioSessionAwaiter() {
    if (!Platform.isIOS) return;
    _audioSessionActivatedCompleter = Completer<void>();
  }

  /// Diagnostic snapshot for daily backend report.
  Map<String, int> get diagMetrics => {
        'audio_priority_race': _diagAudioPriorityRaceCount,
        'audio_session_timeout': _diagAudioSessionTimeoutCount,
        'fail_open_accept': _diagFailOpenAcceptCount,
      };

  Future<void> dispose() async {
    _cancelIncomingTimeout();
    _outgoingTimer?.cancel();
    _outgoingTimer = null;
    await _signalingSub.cancel();
    // v2.5: cancel bridge subscriptions instead of detaching the channel
    // handler — the channel is owned by VoipNativeBridge and dies with it.
    await _bridgeAudioActivatedSub?.cancel();
    await _bridgeAudioDeactivatedSub?.cancel();
    await _bridgeSystemResetSub?.cancel();
    _bridgeAudioActivatedSub = null;
    _bridgeAudioDeactivatedSub = null;
    _bridgeSystemResetSub = null;
    // Fix B revised (2026-05-06) — release anti-replay timers.
    _recentlyEndedSweepTimer?.cancel();
    _recentlyEndedSweepTimer = null;
    for (final t in _recentlyEndedExpirers.values) {
      t.cancel();
    }
    _recentlyEndedExpirers.clear();
    _recentlyEndedCallIds.clear();
    _remoteQueue.clear();
    await _eventController.close();
    await _sasController.close();
    await _unboundEndController.close();
    await _cleanup();
    // Phase J: also fully clean up any pending busy tone player.
    final busy = _busyPlayer;
    _busyPlayer = null;
    if (busy != null) {
      try {
        await busy.stop();
      } catch (_) {}
      try {
        await busy.dispose();
      } catch (_) {}
    }
  }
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
