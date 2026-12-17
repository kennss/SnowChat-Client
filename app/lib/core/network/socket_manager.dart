/// @file        socket_manager.dart
/// @description Socket.IO-based realtime messaging connection management. Handles connection lifecycle, reconnect, and event routing.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-03-29
/// @lastUpdated 2026-12-17 (a network change while the socket looks connected — Wi-Fi → mobile, or one Wi-Fi to
///              another, the same kind — checks that socket: an address the device had at the connect is gone →
///              reconnect at once; else an empty gv2_ack probe, no answer in 3 s → reconnect. Such a socket rode the
///              network that went away and call signals on it were lost until the server's ping, up to 55 s. The
///              connectivity stream and the address listing can be injected for tests.
///              Design Documentation/TO-DO/2026-12-17-call-reconnect-design.md §6.1). Earlier 2026-12-15 (call signals on a dropped socket: a disconnect the network caused — transport close,
///              transport error, ping timeout — reconnects at once (0-500 ms) the first time, a server disconnect
///              after 5 s as before, a disconnect this app made not at all; the backoff resets only after a
///              connection held 30 s. A handshake in flight is never restarted (connectNow, the retry timer,
///              resume and connectivity wait for it). connectNow(), reconnectNow() — drops a socket that looks
///              connected but did not answer — and waitConnected(), for a call signal to wait for the
///              connection before it is sealed. Design Documentation/TO-DO/2026-12-15-call-signal-offline-send-design.md
///              §4). Earlier 2026-12-13 (I-1: a socket that connects while the app is in the background sends app_state=background at
///              once — the server forgets a user's app state when its socket drops, so a background reconnect read as
///              foreground: a call's later signals went over the socket only, with no pending list, durable row or
///              Android cancel push behind them). Earlier 2026-12-11 (QA-13: sendSealedMessage and sendSealedCallSignaling carry recipientIdentityKey — the
///              recipient identity key the envelope was sealed to; the server refuses one sealed to a key the
///              recipient no longer has, RECIPIENT_KEY_CHANGED). Earlier 2026-12-09 (a connect error that is not a token problem — the server restarting, a network drop
///              mid-handshake — schedules a reconnect: library reconnection is off, so the app stayed offline until
///              the next resume or network change. One backoff for it and onDisconnect: 5 s doubling to 60 s, reset
///              by a connection. socket_io_client 2.x hands a handshake refused in the server's middleware —
///              SESSION_REVOKED, CLIENT_UPGRADE_REQUIRED, an expired token — to the socket's 'error' event, never
///              'connect_error': none of them was handled; 'error' before a connection now goes to _onConnectError).
///              Earlier 2026-12-08 (the six community events — channel_member_joined / _left / _role_changed / channel_owner_changed / channel_deleted / channel_application_received — and their streams are gone with the server's communities). Earlier 2026-12-01 (comments translated to English; SC-41: the AI task relay streams, listeners and senders are gone; SC-45 §3.2: a SESSION_REVOKED handshake refusal forces one refresh of the refused token
///              (ensureFreshToken(rejectedAccess:)); SC-08: no token prefix in the connect log). Earlier 2026-11-30 (no force_prekey_upload listener or onForcePrekeyUpload stream — the server no longer sends it: it hands out only bound devices, and the prekey-count self-check repairs a missing key). Earlier 2026-11-30 (minimum-build gate: the handshake carries auth.build; a CLIENT_UPGRADE_REQUIRED connect error is recorded for the update screen and the socket stays down — no refresh, no reconnect). Earlier 2026-11-29 (W-14: the call signal ack is {accepted: true} or an error — doc
///              only). Earlier 2026-11-29 (A-15: no message_status listener or onMessageStatus stream — the server
///              sends no status events any more ("delivered" is the peer device's sealed receipt);
///              sendSealedMessage sends no clientMessageId — nothing echoes it back). Earlier
///              2026-11-22 (no account or conversation id in a log line — logRef; no message_deleted
///              listener — the server sends no such event any more). Earlier 2026-11-22 (a sealed message, a sealed call signal and a typing event go only to a
///              canonical SnowChat ID — `snow` + 32 lowercase hex; anything else is not sent (the
///              server refuses internal ids). Friend graph off the server — contract §12.2: no presence (online_users /
///              user_online / user_offline, onPresence), no friend_request_received, no
///              profile_updated; Part 3 E: no non-sealed 1:1 — the new_message and
///              message_retry_request listeners, sendPrivateMessage and sendMessageRetryRequest are
///              gone; every 1:1 envelope arrives as sealed_message). Earlier 2026-11-22 (sendMessageRetryRequest only for a non-sealed message — the sender is
///              required, never a sealed one; the unused legacy non-sealed sendMessage is gone, SC-05). Earlier 2026-11-21 (isReadyToSend: the live socket state for the 1:1 outbox). Earlier
///              2026-11-21 (no chat_deleted listener: a peer's deletion of a 1:1 arrives only as its sealed delete_chat control). Earlier 2026-11-20 (v1 groups removed: no v1 group events, streams or sends — group_*, sender_key_request*, group_message_retry_request, request_gmk / gmk_response, send_group_message; typing is 1:1 only. The handlers that remain and take a conversation id — chat_deleted, typing — still drop one that names a v2 group. attachForTest(): the event listeners on a socket a test hands in. Group protocol v2: every v1 group event that names a v2 group id is dropped before any listener sees it — namesV2Group()). Earlier 2026-11-13 (group protocol v2: onGv2Row — rows of the group queue delivered as `gv2_message` — and sendGv2Ack(), the acknowledgement with the server's answer). Earlier 2026-11-12 (removed sendSealedGroupMessage: it had no caller and the server handler is gone). Earlier 2026-11-12 (requestGmk backs off per group — 30 s — so an undecryptable
///              group name cannot drive a request storm). Earlier 2026-08-03 (removed the dead onUserRegistered stream + user_registered listener — the server no longer broadcasts user_registered globally, per the contact-directory privacy fix). Earlier 2026-07-15 (sealed_control: sendSealedMessage control flag +
///              preserve server-sent envelope type in the sealed_message
///              listener; plaintext sendReadReceipt/ackMessage removed — read
///              receipts now travel E2EE). Earlier 2026-05-03 (Phase 11 fix — connect() async + pre-flight
///              `await ensureFreshToken!()` + library auto-reconnect disabled
///              (`setReconnectionAttempts(0)`) + `_connecting` single-flight
///              guard. Original Phase 11 cut over only wired the reactive
///              onConnectError branch — connect() entry kept reading the
///              cached snapshot synchronously, so a stale access JWT (idle
///              65min past 1h TTL) launched the handshake, got rejected,
///              and relied on reactive recovery. Server log evidence
///              2026-05-03 16:08~16:16 UTC: 13 jwt-expired Socket auth
///              failures vs only 3 actual /auth/refresh hits in 8 minutes —
///              gap was Socket.IO library's enableReconnection retrying in
///              the background with stale auth captured at io.io
///              construction. Earlier same day: token field + updateToken +
///              _refreshing + onJwtExpired/onAuthFailed callbacks all
///              removed. SocketManager receives `tokenProvider` (sync read)
///              + `ensureFreshToken` (async refresh) callbacks from
///              providers.dart. Earlier v206: didChangeAppLifecycleState
///              emits app_state=background on inactive too. Earlier
///              2026-04-26: header English translation; Layer 7 send-time
///              actual socket state check + stale _isConnected self-heal.)
///  - Fix: added enableForceNewConnection() — resolves socket_io_client URL caching issue
///
/// @functions
///  - SocketManager: WebSocket connection management class
///  - SocketManager.connect(): connect to WebSocket server
///  - SocketManager.disconnect(): disconnect from server
///  - SocketManager.sendTyping(): send typing indicator
///  - SocketManager.stopTyping(): send typing stop
///  - SocketManager.emit(): general-purpose socket event send
///  - SocketManager.sendSealedMessage(): Sealed Sender 1:1 message send (sealed_message event; control=true for silent E2EE control envelopes)
///  - SocketManager.dispose(): resource cleanup
///  - SocketManager.connectNow(why): connect now unless connected or connecting
///  - SocketManager.reconnectNow(why): drop the current socket (it looked connected but did not answer) and connect
///  - SocketManager._onConnectivity(results) / _checkSocketAfterNetworkChange(): online with no connection →
///    connect; a network change while connected → reconnectNow when an address of the connection is gone, else
///    when the probe gets no answer
///  - SocketManager.probe(timeout): whether the socket still reaches the server (an empty gv2_ack)
///  - SocketManager.waitConnected(timeout, cancel): wait for a connection a send can use; false at once when none
///    can come (update required, account suspended, no token, disposed)
///  - SocketManager.attachForTest(socket): set up the event listeners on a
///    socket a test provides (no connection is made)

import 'dart:async';
import 'dart:convert';
import 'dart:io' show NetworkInterface;
import 'dart:math' show Random;

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show WidgetsBinding, WidgetsBindingObserver, AppLifecycleState;
import 'package:socket_io_client/socket_io_client.dart' as io;

import '../crypto/identity_binding.dart' show IdentityBindingV1;
import '../group_v2/gv2_codec.dart' show gv2IsGroupId;
import 'account_suspension.dart';
import 'api_endpoints.dart';
import 'client_build.dart';
import '../../utils/version.dart';
import '../diagnostics/log_ref.dart';

/// Socket.IO connection manager for real-time messaging.
/// Handles connection lifecycle, reconnection, and event routing.
class SocketManager with WidgetsBindingObserver {
  /// Phase 11: sync read of the current access JWT. Returns null if the user
  /// is unauthenticated. The wiring (providers.dart) points this at
  /// `tokenManager.snapshot?.access`.
  String? Function()? tokenProvider;

  /// Phase 11: async refresh entry. On JWT expiry detected via
  /// `onConnectError`, this is invoked to obtain a fresh access JWT before
  /// reconnecting. Routes through `tokenManager.ensureFresh()` so the
  /// 100-concurrent caller mutex covers HTTP + Socket simultaneously.
  /// Returns null if refresh failed (caller falls through to disconnected).
  /// [rejectedAccess]: the token the server just refused at the handshake —
  /// TokenManager forces one refresh for it (SC-45 §3.2).
  Future<String?> Function({String? rejectedAccess})? ensureFreshToken;

  /// The access token of the last handshake (what a refusal refers to).
  String? _handshakeToken;

  io.Socket? _socket;
  bool _isConnected = false;
  bool _disposed = false;
  bool get isConnected => _isConnected;

  /// Whether a send can go now — the live socket state, not only the flag
  /// (which can be stale after a background → foreground reconnect; reading
  /// this heals it). The 1:1 outbox decides by it.
  bool get isReadyToSend => _isReadyToSend();

  // Event stream controllers
  // Phase 6: Single envelope stream — every 1:1 message flows through
  // _incomingEnvelopeController. The MessageQueue is the only consumer that
  // stores messages; onMessage is retained for non-message UI reactions.
  // (Group messages are rows of the group queue — gv2_message.)
  final _incomingEnvelopeController =
      StreamController<Map<String, dynamic>>.broadcast();
  final _typingController = StreamController<Map<String, dynamic>>.broadcast();
  final _connectionController = StreamController<bool>.broadcast();
  final _prekeysLowController = StreamController<void>.broadcast();
  // Vuln 2 Stage B: server-side fetch noticed our device is missing
  // identityKeyEd25519 → asks us to re-run uploadPreKeys with the verify key.

  // Phase 8.2 VoIP — Sealed Sender opaque signaling relay (§24.2)
  // Server has no idea about the envelope contents. Client unseals and dispatches by inner event type.
  final _sealedCallSignalingController =
      StreamController<Map<String, dynamic>>.broadcast();

  /// Phase 6: Single source of truth for all incoming message envelopes.
  /// Subscribed to by GlobalMessageRouter → MessageQueue.
  Stream<Map<String, dynamic>> get onIncomingEnvelope =>
      _incomingEnvelopeController.stream;

  // Group protocol v2: rows of the group queue ({id, seq, envelope, silent}).
  // A row names neither a group nor a sender; nothing of it is logged.
  final _gv2RowController = StreamController<Map<String, dynamic>>.broadcast();

  /// Group protocol v2: a row of the group queue, as the server delivers it
  /// to a connected device. Handed to the local inbox (Gv2Runtime).
  Stream<Map<String, dynamic>> get onGv2Row => _gv2RowController.stream;

  /// 1:1 message envelopes, for UI reactions that do not store messages
  /// (the MessageQueue stores them, from [onIncomingEnvelope]).
  Stream<Map<String, dynamic>> get onMessage =>
      _incomingEnvelopeController.stream;

  /// Whether an event names a group protocol v2 group. Nothing the server
  /// says over this socket about such a group is believed — its members,
  /// its messages and its end are decided by its change log and its
  /// members' keys (core/group_v2) — so every event that takes a
  /// conversation id and names one (typing) is dropped here,
  /// before any listener sees it. (`gv2_message`, the rows of the group
  /// queue, is the only event of a v2 group.)
  static bool namesV2Group(Object? data) =>
      data is Map &&
      (gv2IsGroupId(data['groupChatId']) ||
          gv2IsGroupId(data['groupId']) ||
          gv2IsGroupId(data['conversationId']));

  /// Phase 8.2 VoIP: Sealed Sender signaling receive stream (§24.2).
  /// Each event has the form `{envelope: base64}`. Subscriber (CallSignaling) unseals.
  Stream<Map<String, dynamic>> get onSealedCallSignaling =>
      _sealedCallSignalingController.stream;

  Stream<Map<String, dynamic>> get onTyping => _typingController.stream;

  final _unauthorizedLoginController =
      StreamController<Map<String, dynamic>>.broadcast();
  Stream<Map<String, dynamic>> get onUnauthorizedLoginAttempt =>
      _unauthorizedLoginController.stream;

  Stream<bool> get onConnectionChange => _connectionController.stream;
  Stream<void> get onPrekeysLow => _prekeysLowController.stream;

  StreamSubscription<List<ConnectivityResult>>? _connectivitySub;
  StreamSubscription<bool>? _ownConnectionSub;

  /// See the constructor ([localAddresses]).
  final Future<Set<String>> Function() _localAddresses;

  /// [random]: the jitter of the first immediate reconnect (tests pass a seeded one).
  /// [connectivityChanges]: the OS network changes; [localAddresses]: the
  /// device's own addresses (tests pass their own; defaults connectivity_plus
  /// and NetworkInterface.list).
  SocketManager({
    this.tokenProvider,
    this.ensureFreshToken,
    Random? random,
    Stream<List<ConnectivityResult>>? connectivityChanges,
    Future<Set<String>> Function()? localAddresses,
  })  : _random = random ?? Random(),
        _localAddresses = localAddresses ?? _listLocalAddresses {
    _ownConnectionSub = _connectionController.stream.listen(_onOwnConnectionChange);
    // App lifecycle observer — recover dead socket when returning background → foreground.
    // If the OS killed the socket in background, Socket.IO may not detect it immediately →
    // trigger explicit reconnect on resume (falls back to onConnectError → JWT refresh path if needed).
    WidgetsBinding.instance.addObserver(this);

    // Network connectivity observer — reconnect socket immediately on none → wifi/mobile transition.
    // Don't rely on Socket.IO's internal exponential backoff (5~60s); fire on the first OS connectivity
    // event. Recovers within 1s for airplane mode toggle / WiFi switch / signal recovery.
    _connectivitySub = (connectivityChanges ?? Connectivity().onConnectivityChanged)
        .listen(_onConnectivity);
  }

  /// The device's own addresses (non-loopback, not link-local) when the
  /// current socket connected — the socket rides one of them. Kept in memory
  /// only, never logged; null until listed and while not connected.
  Set<String>? _connectedAddresses;
  int _addressListing = 0;

  /// A network-change check is running; another change meanwhile runs it once
  /// more afterwards.
  bool _networkCheckInFlight = false;
  bool _networkCheckAgain = false;

  /// How long the liveness probe after a network change waits for the
  /// server's answer before the socket is taken for dead.
  static const Duration networkChangeProbeTimeout = Duration(seconds: 3);

  /// An OS network change (design 2026-12-17-call-reconnect-design §6.1).
  /// Online with no connection: connect. Online while the socket looks
  /// connected: the socket may ride a network that went away — Wi-Fi to
  /// mobile, or one Wi-Fi to another (the same kind, so the kind tells
  /// nothing) — and then it is dead though nothing says so until the server's
  /// ping (up to 55 s), every call signal on it lost: [_checkSocketAfterNetworkChange].
  void _onConnectivity(List<ConnectivityResult> results) {
    if (_disposed) return;
    if (tokenProvider?.call() == null) return;
    if (!results.any(_isOnlineKind)) return;
    if (!_isConnected) {
      if (!_jwtRefreshInFlight && !_connectInFlight) {
        debugPrint('[SocketManager] Connectivity restored ($results) — reconnecting');
        unawaited(connect());
      }
      return;
    }
    if (_networkCheckInFlight) {
      _networkCheckAgain = true;
      return;
    }
    unawaited(_checkSocketAfterNetworkChange());
  }

  static bool _isOnlineKind(ConnectivityResult r) =>
      r == ConnectivityResult.wifi ||
      r == ConnectivityResult.mobile ||
      r == ConnectivityResult.ethernet ||
      r == ConnectivityResult.vpn;

  /// After a network change, while the socket looks connected: when an
  /// address the device had at the connect is gone, the socket may be on it —
  /// reconnect at once. Otherwise (a new Wi-Fi that gave the same address,
  /// only a network added, a change that touched nothing) ask the server
  /// ([probe]): no answer in [networkChangeProbeTimeout] → reconnect.
  Future<void> _checkSocketAfterNetworkChange() async {
    _networkCheckInFlight = true;
    try {
      do {
        _networkCheckAgain = false;
        final socket = _socket;
        final before = _connectedAddresses;
        Set<String>? now;
        try {
          now = await _localAddresses();
        } catch (e) {
          debugPrint('[SocketManager] local addresses unreadable (${e.runtimeType})');
        }
        if (_disposed || !_isConnected || !identical(_socket, socket)) return;
        if (before != null && now != null && !now.containsAll(before)) {
          reconnectNow('network changed — an address of the connection is gone');
          return;
        }
        if (await probe(timeout: networkChangeProbeTimeout)) continue;
        if (_disposed || !_isConnected || !identical(_socket, socket)) return;
        reconnectNow('network changed — no answer from the server');
        return;
      } while (_networkCheckAgain);
    } finally {
      _networkCheckInFlight = false;
      _networkCheckAgain = false;
    }
  }

  /// Note the device's addresses for the socket that just connected (the
  /// listing is async; a newer connect or a disconnect meanwhile wins).
  void _onOwnConnectionChange(bool up) {
    final listing = ++_addressListing;
    _connectedAddresses = null;
    if (!up) return;
    unawaited(() async {
      try {
        final addresses = await _localAddresses();
        if (listing == _addressListing && _isConnected) _connectedAddresses = addresses;
      } catch (_) {/* unreadable: a later network change goes to the probe */}
    }());
  }

  /// The device's own interface addresses — non-loopback, not link-local.
  static Future<Set<String>> _listLocalAddresses() async {
    final interfaces = await NetworkInterface.list(includeLinkLocal: false);
    return {
      for (final i in interfaces)
        for (final a in i.addresses) a.address,
    };
  }

  /// Whether the current socket still reaches the server: an empty gv2_ack,
  /// which every server since group protocol v2 answers at once
  /// (`{acked: 0}`) without touching the queue or writing a log. Any answer
  /// is a live socket; none within [timeout] (or no socket) is false.
  Future<bool> probe({Duration timeout = networkChangeProbeTimeout}) {
    if (!_isReadyToSend()) return Future.value(false);
    final done = Completer<bool>();
    _socket!.emitWithAck('gv2_ack', {'ids': const <String>[]}, ack: (_) {
      if (!done.isCompleted) done.complete(true);
    });
    return done.future.timeout(timeout, onTimeout: () => false);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (_disposed) return;
    final token = tokenProvider?.call();

    // [Phase 8.2 §8-B fix — app_state presence emit]
    // The proper fix for iPhone not receiving incoming within 30s of fg→bg (matrix #4).
    // Server `wantPush = isOffline` is based on socket presence, but when iOS
    // enters background the socket does not die at once (~10-30s grace) → server
    // judges it "online" → sends no push → even if the socket emit goes out, the background app
    // can't deliver it → the invite vanishes.
    //
    // Solution: the client explicitly notifies the server on entering background. The server
    // records 'background' in userAppState → included in the wantPush condition. The emit is
    // delivered within iOS's ~5s grace window, so the server knows the exact state.
    //
    // Emit on returning to foreground too — the server resets it so the next call is normal.
    //
    // AppLifecycleState.paused = iOS applicationDidEnterBackground / Android onStop
    // AppLifecycleState.inactive = iOS willResignActive (transient: phone call / notification etc.)
    // AppLifecycleState.resumed = back to foreground
    //
    // v206 (2026-05-03): to narrow the race where iOS's paused emit is lost to the socket
    // I/O freeze in the BG transition window, emit background on inactive too.
    // inactive also fires on transients (control center / notification banner),
    // but the server's userAppState is an idempotent map, and if paused never
    // comes and resumed comes, the normal return emit overwrites it, so no side effects.
    // Paired with the server-side v206 iOS-always-push — the server already always
    // fires PushKit for iOS, so this emit serves Android's BG-aware push accuracy + as an
    // auxiliary signal for iOS.
    if (_isConnected && _socket != null && token != null) {
      if (state == AppLifecycleState.paused ||
          state == AppLifecycleState.inactive) {
        debugPrint('[SocketManager] App ${state.name} — emit app_state=background');
        try {
          _socket!.emit('app_state', {'state': 'background'});
        } catch (e) {
          debugPrint('[SocketManager] app_state background emit failed: ${e.runtimeType}');
        }
      } else if (state == AppLifecycleState.resumed) {
        debugPrint('[SocketManager] App resumed — emit app_state=foreground');
        try {
          _socket!.emit('app_state', {'state': 'foreground'});
        } catch (e) {
          debugPrint('[SocketManager] app_state foreground emit failed: ${e.runtimeType}');
        }
      }
    }

    if (state == AppLifecycleState.resumed && token != null) {
      if (!_isConnected && !_jwtRefreshInFlight && !_connectInFlight) {
        debugPrint('[SocketManager] App resumed — reconnecting (was disconnected)');
        unawaited(connect());
      } else {
        debugPrint('[SocketManager] App resumed — already connected or refreshing, skip');
      }
    }
  }

  /// Local guard for socket-driven JWT refresh — prevents the onConnectError
  /// branch from firing two ensureFreshToken calls in parallel for the same
  /// expired token. The TokenManager mutex would coalesce them anyway, but
  /// keeping this avoids a noisy log + double socket recreate.
  bool _jwtRefreshInFlight = false;

  /// Phase 11 fix (2026-05-03): single-flight guard for connect() itself.
  /// connect() is now async + awaits ensureFresh — without this guard, a
  /// rapid burst (lifecycle resume + connectivity restored + onDisconnect
  /// 5s timer) could race two parallel handshakes against the server.
  bool _connecting = false;

  /// The handshake of the current socket is under way: from `_socket.connect()`
  /// until it connects, fails, or [handshakeTimeout] passes. While it runs no
  /// other connect starts — connect() would drop it and begin again, and on a
  /// slow network a burst of connect requests kept any handshake from finishing.
  bool _handshakeInFlight = false;
  Timer? _handshakeTimer;

  /// A backstop for a handshake that never reports back (the library's own
  /// connect timeout is 20 s).
  static const Duration handshakeTimeout = Duration(seconds: 25);

  /// connect() is running (token, socket set-up) or its handshake is.
  bool get _connectInFlight => _connecting || _handshakeInFlight;

  /// Reconnect backoff (onDisconnect and network connect errors): 5 s, then
  /// doubling to 60 s. A disconnect the network caused may first take one
  /// immediate retry (0-[immediateRetryJitterMs] ms). Both reset only after a
  /// connection has held [stableConnection] — a server that accepts and drops
  /// at once must not be hammered. One timer at a time.
  Timer? _retryTimer;
  int _retryAttempt = 0;
  bool _immediateSpent = false;
  Timer? _stableTimer;
  final Random _random;

  static const int immediateRetryJitterMs = 500;
  static const Duration stableConnection = Duration(seconds: 30);

  /// The disconnect reasons (socket_io_client 2.x) where the network or the
  /// transport went — the server did not end the session and this app did not
  /// close it. The first retry after one is immediate: a push that wakes a
  /// suspended iOS app finds its socket dead, and a call answered in the
  /// seconds after must find it back.
  static const Set<String> networkDropReasons = {
    'transport close',
    'transport error',
    'ping timeout',
  };

  /// The reasons this app closed the socket itself (disconnect(), connect()
  /// replacing a socket, reconnectNow): no retry.
  static const Set<String> clientCloseReasons = {
    'io client disconnect',
    'forced close',
  };

  @visibleForTesting
  static Duration retryDelay(int attempt) {
    final seconds = 5 * (1 << (attempt < 4 ? attempt : 4));
    return Duration(seconds: seconds > 60 ? 60 : seconds);
  }

  void _scheduleRetry(String why, {bool immediate = false}) {
    if (_disposed || tokenProvider?.call() == null) return;
    if (_retryTimer?.isActive ?? false) return;
    final Duration delay;
    if (immediate && !_immediateSpent) {
      _immediateSpent = true;
      delay = Duration(milliseconds: _random.nextInt(immediateRetryJitterMs + 1));
    } else {
      delay = retryDelay(_retryAttempt);
      _retryAttempt++;
    }
    debugPrint('[SocketManager] Scheduled reconnect after $why (${delay.inMilliseconds}ms)');
    _retryTimer = Timer(delay, () {
      _retryTimer = null;
      if (!_disposed && !_isConnected && !_connectInFlight) unawaited(connect());
    });
  }

  void _startHandshake() {
    _handshakeInFlight = true;
    _handshakeTimer?.cancel();
    _handshakeTimer = Timer(handshakeTimeout, () {
      _handshakeTimer = null;
      if (!_handshakeInFlight) return;
      debugPrint('[SocketManager] Handshake did not report back — dropping it');
      _handshakeInFlight = false;
      final stale = _socket;
      _socket = null;
      _isConnected = false;
      try { stale?.disconnect(); } catch (_) {}
      try { stale?.dispose(); } catch (_) {}
      _scheduleRetry('handshake timeout');
    });
  }

  void _endHandshake() {
    _handshakeInFlight = false;
    _handshakeTimer?.cancel();
    _handshakeTimer = null;
  }

  /// Connect now — a call window is up, a call signal waits — instead of
  /// waiting for a scheduled retry. Nothing when connected, when a connect or
  /// its handshake is under way, or when no connection can be made.
  void connectNow(String why) {
    if (_disposed || clientUpgradeRequired.value != null) return;
    if (tokenProvider?.call() == null) return;
    if (_isReadyToSend() || _connectInFlight || _jwtRefreshInFlight) return;
    _retryTimer?.cancel();
    _retryTimer = null;
    debugPrint('[SocketManager] Connecting now ($why)');
    unawaited(connect());
  }

  /// The current socket looks connected but a send on it got no answer (a
  /// call signal's ack timed out): the connection died and the client has not
  /// noticed yet — the server's ping would tell after up to 55 s. Drop it and
  /// connect again. Nothing while a handshake is already under way (that is a
  /// new socket already).
  void reconnectNow(String why) {
    if (_disposed || clientUpgradeRequired.value != null) return;
    if (_handshakeInFlight) return;
    _retryTimer?.cancel();
    _retryTimer = null;
    _stableTimer?.cancel();
    _stableTimer = null;
    final old = _socket;
    if (old != null) {
      debugPrint('[SocketManager] Reconnecting now ($why) — dropping the current socket');
      _socket = null;
      final wasConnected = _isConnected;
      _isConnected = false;
      try { old.disconnect(); } catch (_) {}
      try { old.dispose(); } catch (_) {}
      if (wasConnected) _connectionController.add(false);
    }
    if (!_connecting && !_jwtRefreshInFlight) unawaited(connect());
  }

  /// No connection can come now: the server refused this build, the
  /// organisation suspended the account, there is no token, or the manager
  /// is disposed — a wait would only run out.
  bool _cannotConnect() =>
      _disposed ||
      clientUpgradeRequired.value != null ||
      accountSuspended.value ||
      tokenProvider?.call() == null;

  /// Wait for a connection a send can use, at most [timeout]; [cancel]
  /// completing ends the wait too. True once connected (at once when it is);
  /// false when the time runs out, [cancel] completes, or no connection can
  /// come ([_cannotConnect], checked at the start and on every drop).
  /// Starts a connect when none is under way.
  Future<bool> waitConnected({
    required Duration timeout,
    Future<void>? cancel,
  }) async {
    final done = Completer<bool>();
    void finish(bool value) {
      if (!done.isCompleted) done.complete(value);
    }

    // Listen before looking, so a connection that comes in between is seen.
    final sub = _connectionController.stream.listen(
      (up) {
        if (up) {
          if (_isReadyToSend()) finish(true);
        } else if (_cannotConnect()) {
          finish(false);
        }
      },
      onDone: () => finish(false),
    );
    Timer? timer;
    try {
      if (_cannotConnect()) return false;
      if (_isReadyToSend()) return true;
      if (timeout <= Duration.zero) return false;
      connectNow('send waits');
      timer = Timer(timeout, () => finish(false));
      if (cancel != null) unawaited(cancel.then((_) => finish(false), onError: (_) => finish(false)));
      return await done.future;
    } finally {
      timer?.cancel();
      // Not awaited: a broadcast subscription stops at once, and its cancel
      // future can belong to another zone.
      unawaited(sub.cancel());
    }
  }

  /// Connect to the Socket.IO server with JWT authentication.
  ///
  /// Phase 11 spec (`Documentation/Dev-plan2/Phase11-JWT-Token-Permanent-Solution.md` §4.3):
  /// "await tokenManager.ensureFresh() before connect()". The original cut over
  /// only wired the reactive onConnectError branch — connect() entry kept
  /// reading the cached snapshot synchronously, so a stale access JWT (idle
  /// 65min past 1h TTL) would launch the handshake, get rejected, and rely
  /// on the reactive path to recover. Server log evidence (2026-05-03
  /// 16:08~16:16): 13 jwt-expired Socket auth failures vs only 3 actual
  /// /auth/refresh hits in 8 minutes — the gap was the Socket.IO library's
  /// `enableReconnection()` retrying in the background with the stale auth
  /// captured at io.io construction time, while our onConnectError branch
  /// could not see those retries (they fire on the disposed socket's
  /// listeners).
  ///
  /// Fix:
  ///   1. async + pre-flight `await ensureFreshToken!()` so every handshake
  ///      starts with a guaranteed fresh access JWT (5min near-expiry
  ///      threshold inside TokenManager.ensureFresh).
  ///   2. `setReconnectionAttempts(0)` + drop `enableReconnection()` —
  ///      this client owns ALL reconnect logic. The library's silent
  ///      stale-auth retry loop is permanently disabled.
  ///   3. `_connecting` single-flight guard so concurrent lifecycle events
  ///      (resume + connectivity + 5s disconnect timer) coalesce into one
  ///      handshake instead of racing.
  Future<void> connect() async {
    if (_disposed) return;
    // The server refused this build: no handshake can succeed until the app
    // is updated (client_build.dart).
    if (clientUpgradeRequired.value != null) return;
    if (_connectInFlight) {
      debugPrint('[SocketManager] connect() already in flight — skip');
      return;
    }
    _connecting = true;
    try {
      // Pre-flight: ensure access JWT is fresh BEFORE the handshake.
      // ensureFreshToken returns null when refresh fails 3x — TokenManager
      // already emitted `expiredHard` so providers.dart listener handles
      // logout. We just stay disconnected.
      String? freshToken;
      if (ensureFreshToken != null) {
        freshToken = await ensureFreshToken!();
      } else {
        // Defensive fallback for tests / pre-Phase 11 wiring.
        freshToken = tokenProvider?.call();
      }
      if (_disposed) return;
      if (freshToken == null) {
        debugPrint('[SocketManager] connect() — no valid token, staying disconnected');
        return;
      }

      // Already connected — nothing to do (idempotent). Re-check after the
      // await so a parallel onConnect that fired during ensureFresh wins.
      if (_isConnected && _socket != null) {
        debugPrint('[SocketManager] Already connected, skipping reconnect');
        return;
      }

      // Clean up existing socket before reconnect.
      _socket?.disconnect();
      _socket?.dispose();
      _socket = null;
      _isConnected = false;

      final build = await getAppBuildNumber();
      if (_disposed) return;
      final socketUrl = ApiEndpoints.getSocketUrl();
      // SC-08: no part of the token in a log line.
      debugPrint('[SocketManager] Connecting');
      _handshakeToken = freshToken;

      _socket = io.io(
        socketUrl,
        io.OptionBuilder()
            .setTransports(['websocket'])
            // build: the minimum-build gate (server utils/clientBuild.ts).
            .setAuth({'token': freshToken, 'build': ?build})
            .disableAutoConnect()
            .enableForceNewConnection() // Prevent stale cached socket after reconnect
            // Phase 11 fix: disable library auto-reconnect. We own ALL retry
            // via onDisconnect (5s timer) + onConnectError (ensureFresh +
            // reconnect) + lifecycle / connectivity observers. Otherwise the
            // library captures auth at io.io construction and silently
            // retries with stale token on its own backoff schedule — server
            // sees ghost handshakes the client cannot observe.
            .setReconnectionAttempts(0)
            .build(),
      );

      _setupEventListeners();
      _startHandshake();
      _socket!.connect();
    } finally {
      _connecting = false;
    }
  }

  /// A handshake that failed: a network error, or the server's refusal (a
  /// token or session problem → one refresh, an old build → the update
  /// screen); anything else is retried with the backoff.
  void _onConnectError(dynamic error) {
    debugPrint('[SocketManager] Connection error: $error');
    _endHandshake();
    _isConnected = false;
    _connectionController.add(false);

    // Detect JWT expiry → ensureFresh via TokenManager, then reconnect.
    // Server (auth.ts:91) sends "jwt expired: INVALID_TOKEN" / "jwt invalid: INVALID_TOKEN" /
    // "jwt missing: AUTH_REQUIRED". Also include 'token' / 'invalid' for backward compat
    // with the old format ("INVALID_TOKEN"/"AUTH_REQUIRED").
    // The server refused this build — not a token problem. Record it for
    // the update screen and stay down (connect() refuses from now on).
    if (isSocketUpgradeRequired(error)) {
      reportUpgradeRequired(0);
      try { _socket?.disconnect(); } catch (_) {}
      return;
    }
    final msg = error?.toString().toLowerCase() ?? '';
    // SC-45 §3.2: the session behind this token ended (logout, reuse,
    // eviction, account deletion) — refresh once; if that fails too, the
    // TokenManager signs in again.
    final looksExpired = msg.contains('session_revoked') ||
        msg.contains('jwt') ||
        msg.contains('expired') ||
        msg.contains('auth') ||
        msg.contains('token') ||
        msg.contains('invalid');
    if (!looksExpired) {
      // The server could not be reached (a restart, a deploy, a network
      // drop mid-handshake): library reconnection is off, so without this
      // the app stayed offline until the next resume or network change.
      _scheduleRetry('connect error');
      return;
    }
    if (ensureFreshToken != null && !_jwtRefreshInFlight && !_disposed) {
      _jwtRefreshInFlight = true;
      debugPrint('[SocketManager] JWT expired suspected — triggering ensureFresh');
      // Stop the old socket's internal auto-reconnect first to avoid stale-token retry race.
      try { _socket?.disconnect(); } catch (_) {}
      () async {
        try {
          final newToken = await ensureFreshToken!(rejectedAccess: _handshakeToken);
          if (_disposed) return;
          if (newToken == null) {
            // TokenManager already emitted expiredHard event so the
            // providers.dart listener fires logout + UI navigate. We just
            // stay disconnected — no need to call out.
            debugPrint('[SocketManager] ensureFresh returned null — staying disconnected');
            return;
          }
          debugPrint('[SocketManager] Token refreshed — reconnecting');
          unawaited(connect());
        } catch (e) {
          debugPrint('[SocketManager] ensureFresh failed: $e — staying disconnected');
        } finally {
          _jwtRefreshInFlight = false;
        }
      }();
    }
  }

  /// Set up the event listeners on [socket] without connecting: a test
  /// drives the events through it and reads what the streams pass on.
  @visibleForTesting
  void attachForTest(io.Socket socket) {
    _socket = socket;
    _setupEventListeners();
  }

  /// Set up all Socket.IO event listeners.
  void _setupEventListeners() {
    final socket = _socket;
    if (socket == null) return;

    socket.onConnect((_) {
      debugPrint('[SocketManager] Connected (id: ${socket.id})');
      _endHandshake();
      _isConnected = true;
      _retryTimer?.cancel();
      _retryTimer = null;
      // The backoff resets once this connection has held — not at once: a
      // server that accepts and drops would otherwise get an immediate retry
      // every time.
      _stableTimer?.cancel();
      _stableTimer = Timer(stableConnection, () {
        _stableTimer = null;
        _retryAttempt = 0;
        _immediateSpent = false;
      });
      // I-1: the server drops a user's app_state when its socket goes
      // (socket.ts disconnect handler) and reads no entry as foreground. A
      // socket that comes back while the app is in the background (a push woke
      // it, the network returned) says so again before anything else — else a
      // call's later signals (the caller's end) go over the socket only, with
      // no pending list, durable row or Android cancel push behind them.
      final lifecycle = WidgetsBinding.instance.lifecycleState;
      if (lifecycle != null && lifecycle != AppLifecycleState.resumed) {
        debugPrint('[SocketManager] Connected in the background — emit app_state=background');
        try {
          socket.emit('app_state', {'state': 'background'});
        } catch (e) {
          debugPrint('[SocketManager] app_state background emit failed: ${e.runtimeType}');
        }
      }
      _connectionController.add(true);
    });

    socket.onDisconnect((reason) {
      debugPrint('[SocketManager] Disconnected (reason: $reason)');
      _endHandshake();
      _stableTimer?.cancel();
      _stableTimer = null;
      _isConnected = false;
      _connectionController.add(false);
      // Phase 11 fix: library reconnection is disabled (setReconnectionAttempts(0)),
      // so this timer is the ONLY auto-reconnect path on a clean disconnect.
      // connect() does its own pre-flight ensureFresh, so we do not need to
      // gate on _jwtRefreshInFlight — the TokenManager mutex and our
      // _connecting flag coalesce.
      // 2026-12-15: by reason — the network went: at once the first time (a
      // push woke the app and a call may be answered within seconds); the
      // server ended it: the backoff from 5 s; this app closed it: nothing.
      final why = reason?.toString() ?? '';
      if (clientCloseReasons.contains(why)) return;
      _scheduleRetry('disconnect', immediate: networkDropReasons.contains(why));
    });

    socket.onConnectError(_onConnectError);
    // socket_io_client 2.x hands a handshake the server refused in its auth
    // middleware (SESSION_REVOKED, CLIENT_UPGRADE_REQUIRED, an expired or
    // invalid token) to the socket's own 'error' event, not 'connect_error' —
    // so none of those refusals was ever handled: the server closed the
    // half-open connection after 45 s and the app retried with the same token
    // (found 2026-12-09 with a suspended account). Same handler while not
    // connected. (socket.onError() would listen on the manager, not here.)
    socket.on('error', (data) {
      if (!_isConnected) _onConnectError(data);
    });

    socket.onReconnect((_) {
      debugPrint('[SocketManager] Reconnected');
      _isConnected = true;
      _connectionController.add(true);
    });

    // --- Application events ---

    // Phase 10.1: Sealed Sender message — server relays opaque blob
    // with type='sealed' (or 'sealed_control' for silent E2EE control
    // envelopes like read receipts). Feeds into same envelope stream so
    // MessageQueue can dispatch to the right handler.
    socket.on('sealed_message', (data) {
      if (data is Map) {
        final envelope = Map<String, dynamic>.from(data);
        // Preserve the server-sent type — 'sealed_control' must NOT be
        // stomped to 'sealed' or control envelopes would render as
        // phantom chat messages. Default 'sealed' for old envelopes.
        envelope['type'] = (envelope['type'] as String?) ?? 'sealed';
        final id = envelope['id'] ?? envelope['messageId'];
        debugPrint('[DIAG:Socket] sealed_message RECEIVED id=$id type=${envelope['type']}');
        _incomingEnvelopeController.add(envelope);
      }
    });

    // Group protocol v2: a row of the group queue. Not logged.
    socket.on('gv2_message', (data) {
      if (data is Map) {
        _gv2RowController.add(Map<String, dynamic>.from(data));
      }
    });

    // Phase 8.2 VoIP — Sealed Sender signaling opaque receive (§24.2)
    // Don't log envelope content/size (Zero-Trace §23)
    socket.on('sealed_call_signaling', (data) {
      if (data is Map) {
        _sealedCallSignalingController.add(
          Map<String, dynamic>.from(data),
        );
      }
    });

    // Typing indicators
    socket.on('user_typing', (data) {
      if (namesV2Group(data)) return;
      if (data is Map) {
        _typingController.add(Map<String, dynamic>.from(data));
      }
    });

    socket.on('user_stopped_typing', (data) {
      if (namesV2Group(data)) return;
      if (data is Map) {
        _typingController.add({
          ...Map<String, dynamic>.from(data),
          'stopped': true,
        });
      }
    });

    // PreKeys low warning
    socket.on('prekeys_low', (_) {
      debugPrint('[SocketManager] prekeys_low warning received');
      _prekeysLowController.add(null);
    });

    // Security: unauthorized login attempt from another device
    socket.on('unauthorized_login_attempt', (data) {
      debugPrint('[SocketManager] ⚠️ unauthorized_login_attempt received');
      if (data is Map) {
        _unauthorizedLoginController.add(Map<String, dynamic>.from(data));
      }
    });

  }

  /// Disconnect from the server.
  void disconnect() {
    _retryTimer?.cancel();
    _retryTimer = null;
    _stableTimer?.cancel();
    _stableTimer = null;
    _endHandshake();
    _socket?.disconnect();
    _isConnected = false;
    _connectionController.add(false);
  }

  /// Phase 6: Send a batch ACK for processed messages.
  void sendMessageAck(List<String> messageIds) {
    if (!_isReadyToSend()) return;
    if (messageIds.isEmpty) return;
    _socket!.emit('message_ack', {'messageIds': messageIds});
  }

  /// Group protocol v2: acknowledge rows of the group queue (the server
  /// deletes them). Completes normally only when the server answered that
  /// it handled the request; throws [StateError] when not connected, when
  /// the server reports an error, or when no answer comes within
  /// [timeout] — the caller then acknowledges again later.
  Future<void> sendGv2Ack(
    List<String> ids, {
    Duration timeout = const Duration(seconds: 10),
  }) {
    if (ids.isEmpty) return Future.value();
    if (!_isReadyToSend()) {
      return Future.error(StateError('gv2_ack: not connected'));
    }
    final done = Completer<void>();
    _socket!.emitWithAck('gv2_ack', {'ids': ids}, ack: (response) {
      if (done.isCompleted) return;
      if (response is Map && response['acked'] is int) {
        done.complete();
      } else {
        done.completeError(StateError('gv2_ack: refused'));
      }
    });
    return done.future.timeout(
      timeout,
      onTimeout: () => throw StateError('gv2_ack: no answer'),
    );
  }

  /// Whether send is possible — prevents mismatch between `_isConnected` flag and actual socket state.
  ///
  /// On background → foreground transition there are cases where Socket.IO's internal reconnect
  /// fires but the onConnect callback doesn't (especially iOS), leaving `_isConnected` stuck
  /// stale at false so only sends are blocked (receive works fine — socket is alive). If the
  /// actual `_socket.connected` is true, sync the flag and proceed with send.
  bool _isReadyToSend() {
    if (_socket == null) return false;
    final actualConnected = _socket!.connected;
    if (actualConnected && !_isConnected) {
      // Missing onConnect — flag self-heal.
      debugPrint('[SocketManager] Stale _isConnected=false but socket.connected=true — syncing');
      _isConnected = true;
      _connectionController.add(true);
    }
    return actualConnected;
  }

  /// Phase 10.1: Send a Sealed Sender 1:1 message.
  ///
  /// The server receives an opaque sealed envelope — it does NOT know the
  /// sender identity. Only the recipient can unseal and discover the sender.
  ///
  /// [recipientId]: Recipient's SnowChat ID (for server routing)
  /// [sealedContent]: Base64-encoded sealed envelope bytes
  /// [expiresIn]: Optional TTL in seconds
  /// [control]: Silent E2EE control envelope (read receipt etc.) — server
  ///            stores it as type='sealed_control': no push, no badge count,
  ///            pruned by the 7-day control cleanup.
  /// [recipientIdentityKey]: the recipient identity key the envelope was
  ///            sealed to (QA-13) — the server refuses it with
  ///            RECIPIENT_KEY_CHANGED when the recipient has another key now.
  ///            A public key; the server knows it already.
  void sendSealedMessage({
    required String recipientId,
    required String sealedContent,
    required Uint8List recipientIdentityKey,
    int? expiresIn,
    bool control = false,
    Function(dynamic)? onAck,
  }) {
    if (!IdentityBindingV1.isValidSnowId(recipientId)) {
      onAck?.call({'error': {'code': 'INVALID_REQUEST', 'message': 'Not a SnowChat ID'}});
      return;
    }
    if (!_isReadyToSend()) {
      debugPrint('[SocketManager] Cannot send sealed_message: not connected (isConnected=$_isConnected, actual=${_socket?.connected})');
      onAck?.call({'error': {'code': 'NOT_CONNECTED', 'message': 'Socket not connected'}});
      return;
    }
    debugPrint('[SocketManager] Sending sealed_message to ${logRef(recipientId)} (control=$control)');
    _socket!.emitWithAck('sealed_message', {
      'recipientId': recipientId,
      'sealedContent': sealedContent,
      'recipientIdentityKey': base64Encode(recipientIdentityKey),
      if (expiresIn != null) 'expiresIn': expiresIn,
      if (control) 'control': true,
    }, ack: (response) {
      debugPrint('[SocketManager] sealed_message ack: $response');
      onAck?.call(response);
    });
  }

  /// Send a typing-start indicator to the 1:1 peer [recipientSnowchatId].
  ///
  /// Metadata-min Batch 2 (2026-08-07): typing is peer-addressed — the server
  /// relays ONLY to that peer, carrying the typer's snow-id (no global
  /// broadcast, no server-side pair id). Groups have no typing indicator.
  void sendTyping({required String recipientSnowchatId}) {
    if (!IdentityBindingV1.isValidSnowId(recipientSnowchatId)) return;
    if (!_isReadyToSend()) return;
    _socket!.emit('typing_start', {'recipientSnowchatId': recipientSnowchatId});
  }

  /// Send a typing-stop indicator to the 1:1 peer [recipientSnowchatId].
  void stopTyping({required String recipientSnowchatId}) {
    if (!IdentityBindingV1.isValidSnowId(recipientSnowchatId)) return;
    if (!_isReadyToSend()) return;
    _socket!.emit('typing_stop', {'recipientSnowchatId': recipientSnowchatId});
  }

  // sendReadReceipt() / ackMessage() REMOVED (2026-07-15, metadata
  // minimization): the plaintext 'message_read' emit let the server observe
  // who-read-whom-and-when, and the server handler is gone. Read receipts
  // now travel as sealed E2EE control envelopes — see
  // EncryptedMessageHandler.sendSealedReadReceipt().

  /// Emit a generic Socket.IO event with data.
  void emit(String event, Map<String, dynamic> data) {
    if (!_isReadyToSend()) {
      debugPrint('[SocketManager] Cannot emit $event: not connected');
      return;
    }
    _socket!.emit(event, data);
  }

  /// Clean up resources.
  void dispose() {
    _disposed = true;
    WidgetsBinding.instance.removeObserver(this);
    _connectivitySub?.cancel();
    _ownConnectionSub?.cancel();
    _connectivitySub = null;
    disconnect();
    _socket?.dispose();
    _socket = null;
    _incomingEnvelopeController.close();
    _gv2RowController.close();
    _typingController.close();
    _connectionController.close();
    _prekeysLowController.close();
    _sealedCallSignalingController.close();
  }

  /// Phase 8.2 VoIP: Sealed Sender signaling send (§24.2).
  /// Server does not know envelope contents and only performs memory-only relay.
  /// onAck callback receives `{accepted: true}` or an error response — never the callee's
  /// state (W-14).
  ///
  /// Path B v4 (C2) + Fix D/E (2026-05-06):
  /// - [signalType]: coarse type tag for server push gating.
  ///   'invite' → triggers always-push when callee on PATHB_MIN_CLIENT_VERSION.
  ///   'end'    → reuse-branch enqueue1to1 + sendVoipCancel FCM (Android BG isolate
  ///              dismisses Telecom Connection without main engine boot).
  ///   'other'  → legacy isOffline-only path for offer/answer/ICE.
  ///   Plan §2.5 / §2.7 / §10.16, §2.6.2 callId class.
  /// - [callId]: caller-allocated RFC4122 v4 UUID for end-to-end nonce alignment
  ///   (F1, Plan §2.10, Z-fix §2.6.2). Server uses this as PushKit nonce on invite
  ///   so callee's Telecom Connection id == envelope-internal callId. On call_end
  ///   server passes this to sendVoipCancel so the BG isolate's `endCall(callId)`
  ///   matches the Connection raised at invite time. Other signal types may pass null.
  void sendSealedCallSignaling({
    required String recipientSnowchatId,
    required String envelope,
    required Uint8List recipientIdentityKey,
    String signalType = 'other',
    String? callId,
    void Function(dynamic)? onAck,
  }) {
    if (!IdentityBindingV1.isValidSnowId(recipientSnowchatId)) {
      onAck?.call({
        'error': {'code': 'INVALID_REQUEST', 'message': 'Not a SnowChat ID'},
      });
      return;
    }
    if (!_isReadyToSend()) {
      onAck?.call({
        'error': {
          'code': 'NOT_CONNECTED',
          'message': 'Socket not connected',
        },
      });
      return;
    }
    // Don't log envelope/recipient — Zero-Trace §23
    final payload = <String, dynamic>{
      'recipientSnowchatId': recipientSnowchatId,
      'envelope': envelope,
      'signalType': signalType,
      // QA-13: the callee key it was sealed to (public; see sendSealedMessage).
      'recipientIdentityKey': base64Encode(recipientIdentityKey),
    };
    if (callId != null) {
      payload['callId'] = callId;
    }
    _socket!.emitWithAck(
      'sealed_call_signaling',
      payload,
      ack: (response) {
        onAck?.call(response);
      },
    );
  }
}
