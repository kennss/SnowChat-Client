/// @file        token_manager.dart
/// @description Phase 11 SSoT — the single-responsibility component for JWT tokens. Every access/refresh
///              path (HTTP, Socket.IO, FCM, push token sync) goes through this class's
///              `ensureFresh()`. With the mutex (`_inflight ??= …`), even 100x
///              concurrent callers perform only a single refresh. Decodes the JWT exp claim
///              and refreshes proactively when the access token is within 5 min of expiry. The proactive Timer is
///              an FG optimization (dies on entering background — not relied on / the `WidgetsBinding`
///              resumed callback runs ensureFresh at once when expiry is within 5 min).
///
///              IsolateNameServer guard: only the main isolate registers the 'main_token_owner' port.
///              A BG isolate (FCM bg handler etc.) calling `ensureFresh` gets a
///              `StateError` thrown — the push payload must use metadata only.
///
///              Storage: access + refresh + accessExpAt + version are saved as one JSON bundle
///              under the single secure_storage key `auth_tokens_v2`
///              (atomic). On the first hydrate, if legacy slots (`auth_token`,
///              `auth_refresh_token`) exist, they are read and re-saved as the bundled JSON
///              + the legacy slots deleted (one-time migration).
///
///              Events: hydrated / login / refreshed / expiredHard / logout
///              exposed as a broadcast. On expiredHard the UI shows a SnackBar + navigates to
///              onboarding. pushTokenAutoSync listens to login || hydrated only.
///
///              Security: TokenSnapshot.toString() is `*REDACTED*` — enforced so the full
///              access/refresh never leaks into debugPrint.
///
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-05-03
/// @lastUpdated 2026-12-20 (the proactive timer fires inside the fresh window: at accessExpAt - min(0.2 × ttl,
///              _kFreshThreshold - _kProactiveWindowMargin), so its ensureFresh really refreshes. Before, it fired at
///              0.2 × ttl before expiry — 12 min for the production 1 h token, outside the 5 min window — so
///              ensureFresh handed back the cached snapshot, nothing was refreshed and the timer was never re-armed;
///              requests' own pre-flight and the 401 retry were doing all the work. Clock injectable (now:) for tests.)
///              Earlier 2026-12-19 (device test P4, review round 9: dispose() is terminal like close() for every local
///              effect — a refresh in flight when the provider container goes (an account-change restart) stores and
///              clears nothing, arms no timer and emits nothing, so a disposed manager never writes the shared
///              auth_tokens_v2 slot; unlike close() it ends no session on the server (R9-1). deviceReplacedRefused:
///              a refresh refused with DEVICE_REPLACED, kept until the next login, so a refusal of the start-up —
///              before the app listened — is caught up like hardExpired (R9-D1)).
///              Earlier 2026-12-19 (TokenSnapshot.accountOf: the account (snowchatId claim) an access token was issued to — the
///              call engine binds what it remembers of a call to it, native CallKit device test review 6, R6-1).
///              Earlier 2026-12-11 (QA-5: RefreshDeviceReplaced — a refresh refused with 403 DEVICE_REPLACED clears the snapshot at once and emits deviceReplaced, never expiredHard). Earlier 2026-12-09 (R-08: a login refused after close() is logged out on the server with its own access token —
///              endRefusedSession). Earlier 2026-12-09 (hardExpired: an expiredHard emitted during start-up, before the app listened, was lost —
///              the app had no tokens and never logged in again). Earlier 2026-12-06 (SC-61: close() — terminal for this instance: no refresh, no login, no
///              hydrate, no expiredHard, and a refresh already in flight is dropped when it lands; the
///              reset closes the manager before it wipes the identity, so a request refused meanwhile
///              can no longer bring a session back). Earlier 2026-12-01 (comments translated to English; ensureFresh(rejectedAccess:): a token the server refused forces one refresh whatever time it
///              has left — SC-07 / SC-45). Earlier 2026-11-30 (RefreshUpgradeRequired: the server refused this build — ensureFresh rethrows at once, with no retry, no expiredHard and the tokens kept for the updated app). Earlier 2026-11-29 (A-10 / SC-21: every refresh makes one random attemptId
///              (16 bytes, hex) and sends it on each of its retries — RefreshFn
///              takes it. The server hands the cached rotation result only to a
///              retry of the winning attempt; any other reuse of a rotated
///              refresh token revokes the family. Held in memory only.)
///              Earlier 2026-05-07 (transient-aware failure classification —
///              RefreshTransientFailure (network/5xx) does NOT count toward
///              the 3-strike expiredHard cap; only the 60s wall-clock cap
///              trips it. RefreshHardReject (4xx / malformed body) counts
///              as before. Pre-this-fix every DioException was equal weight
///              so a 7s network blip wrongly bounced users to /welcome —
///              pajooman003 Galaxy hit at UTC 10:55 with no server-side
///              refresh request reaching the server, recovered manually
///              via swipe-restart cold-start re-auth 5 minutes later.)
///
/// @functions
///  - TokenSnapshot: in-memory immutable JWT pair + exp + version
///  - TokenSnapshot.accountOf(access): the snowchatId claim of an access token (the account it was issued to), or null
///  - TokenEvent: hydrated / login / refreshed / expiredHard / logout broadcast
///  - TokenManager.ensureFresh(): mutex-safe refresh entry — the single entry for every caller
///  - TokenManager.hydrateFromStorage(): includes the legacy → v2 migration on cold boot
///  - TokenManager.setFromLogin(): injects the authenticate() result into the SSoT
///  - TokenManager.clear(): wipe + cancel timer after logout / expiredHard
///  - TokenManager.hardExpired: an expiredHard happened and no login since (caught up by the app after start-up)
///  - TokenManager.deviceReplacedRefused: a refresh refused with DEVICE_REPLACED and no login since (caught up by the app)
///  - TokenManager.close(): terminal stop for this instance (reset — SC-61); TokenManagerClosed
///  - TokenManager.dispose(): terminal too (R9-1) — no refresh, store, timer or event; no server request
///  - TokenManager.isMainIsolateOwner(): IsolateNameServer guard (blocks BG isolates)
///  - TokenManager._decodeExpAt(): exp claim of the JWT payload → DateTime
///  - TokenManager._scheduleProactive(): Timer at exp - min(0.2 × ttl, fresh window - margin), inside the fresh window
///  - newRefreshAttemptId(): 16 random bytes as lowercase hex — one per refresh
///  - RefreshUpgradeRequired: the server refused this build (426) — rethrown at once, tokens kept

library;

import 'dart:async';
import 'dart:convert';
import 'dart:isolate' show ReceivePort;
import 'dart:math' show Random;
import 'dart:ui' show IsolateNameServer;

import 'package:flutter/foundation.dart';

import '../storage/secure_storage.dart';

/// Storage layout v2: single key, JSON envelope.
const String _kStorageKey = 'auth_tokens_v2';

/// Legacy slots — read for migration, then deleted.
const String _kLegacyAccessKey = 'auth_token';
const String _kLegacyRefreshKey = 'auth_refresh_token';

/// IsolateNameServer port name. main isolate registers in main.dart;
/// BG isolate looks up — null result = refuse refresh.
const String _kMainOwnerPort = 'main_token_owner';

/// 5-minute "near expiry" window — `ensureFresh` returns the cached snapshot
/// only if `accessExpAt - now > 5min`. Below this, force a refresh.
const Duration _kFreshThreshold = Duration(minutes: 5);

/// The proactive timer fires `min(0.2 × ttl, _kFreshThreshold - _kProactiveWindowMargin)`
/// before expiry. The cap keeps the firing inside the fresh window, so the
/// timer's ensureFresh refreshes instead of handing back the cached snapshot
/// (for the production 1 h token 0.2 × ttl is 12 min, outside the 5 min
/// window — the timer did nothing until 2026-12-20). 1 h token: fires 4 min
/// before expiry; a 10 min token: 2 min before.
const double _kProactiveAdvanceRatio = 0.2;

/// How far inside the fresh window the proactive timer fires — room for a
/// timer that fires a little early and for clock granularity.
const Duration _kProactiveWindowMargin = Duration(minutes: 1);

/// Backoff base — 1s, 2s, 4s on attempts 1, 2, 3.
const Duration _kBackoffUnit = Duration(seconds: 1);

/// Max HARD-reject attempts before declaring the refresh dead and emitting
/// expiredHard. "Hard reject" = the server explicitly refused the refresh
/// (e.g. 401 family revoked, 400 malformed). Transient failures (network
/// timeout, 5xx, no-response DioException) do NOT count toward this cap —
/// they only trip the wall-clock cap below.
const int _kMaxAttempts = 3;

/// Wall-clock cap on TRANSIENT failures (network unreachable / 5xx). If the
/// cumulative time spent retrying transient errors exceeds this, the refresh
/// gives up and emits expiredHard. Past this threshold the device is most
/// likely offline for an extended period; the caller (HTTP request / socket
/// connect) abandoning is healthier than infinite background retry.
///
/// 2026-05-07 — added so a brief network blip on Galaxy/iPhone wakeup does
/// not bounce the user all the way to onboarding. Pre-this fix any 3
/// consecutive DioException (no-response) within ~7s (1+2+4 backoff) emitted
/// expiredHard regardless of cause; pajooman003 hit this exact path at UTC
/// 10:55, recovered manually 5 minutes later via swipe-restart cold-start.
const Duration _kTransientWallCap = Duration(seconds: 60);

/// Immutable snapshot of the current JWT pair. `toString()` redacts the raw
/// access/refresh material so accidental debugPrint does not leak. Construct
/// only via the named factories so the JWT exp claim decode is uniform.
@immutable
class TokenSnapshot {
  /// JWT access token (Bearer header value).
  final String access;

  /// JWT refresh token — long-lived (30d).
  final String refresh;

  /// Expiry instant decoded from access JWT `exp` claim.
  final DateTime accessExpAt;

  /// Monotonic counter — bumped on every successful login / refresh. Useful
  /// for downstream listeners to detect "the same access string was rotated"
  /// (rare but possible if server returns the same token within the same
  /// second).
  final int version;

  const TokenSnapshot({
    required this.access,
    required this.refresh,
    required this.accessExpAt,
    required this.version,
  });

  /// Review round 6 of the native CallKit device test (R6-1): the account an
  /// access token was issued to — the `snowchatId` claim the server signs
  /// into it (server AuthService) — or null when the token cannot be read.
  /// The call engine compares it with the account its remembered call facts
  /// belong to. Never logged.
  static String? accountOf(String accessToken) {
    try {
      final parts = accessToken.split('.');
      if (parts.length != 3) return null;
      final payload = json.decode(utf8.decode(base64Url.decode(base64Url.normalize(parts[1]))));
      if (payload is! Map) return null;
      final account = payload['snowchatId'];
      return account is String && account.isNotEmpty ? account : null;
    } catch (_) {
      return null;
    }
  }

  /// Decode JWT exp claim from raw access token. JWT format: `header.payload.signature`,
  /// base64url-decoded payload contains `exp` (unix seconds).
  static DateTime decodeExpAt(String accessToken) {
    final parts = accessToken.split('.');
    if (parts.length != 3) {
      throw const FormatException('Invalid JWT — expected 3 parts');
    }
    final payloadStr = utf8.decode(
      base64Url.decode(base64Url.normalize(parts[1])),
    );
    final payload = json.decode(payloadStr) as Map<String, dynamic>;
    final expSec = payload['exp'];
    if (expSec is! int) {
      throw const FormatException('JWT missing/invalid `exp` claim');
    }
    return DateTime.fromMillisecondsSinceEpoch(expSec * 1000, isUtc: true);
  }

  /// Construct from a freshly-issued JWT pair (login or refresh response).
  /// `version` should be the previous snapshot's version + 1, or 1 for first.
  factory TokenSnapshot.fromTokens({
    required String access,
    required String refresh,
    required int version,
  }) {
    return TokenSnapshot(
      access: access,
      refresh: refresh,
      accessExpAt: decodeExpAt(access),
      version: version,
    );
  }

  /// JSON envelope written to secure storage under `auth_tokens_v2`.
  Map<String, dynamic> toJson() => {
        'access': access,
        'refresh': refresh,
        'accessExpAt': accessExpAt.millisecondsSinceEpoch,
        'version': version,
      };

  factory TokenSnapshot.fromJson(Map<String, dynamic> j) {
    final accessStr = j['access'] as String;
    final refreshStr = j['refresh'] as String;
    final expMs = j['accessExpAt'] as int?;
    final ver = j['version'] as int? ?? 1;
    return TokenSnapshot(
      access: accessStr,
      refresh: refreshStr,
      // Prefer the server-decoded exp; fall back to re-decoding the JWT if
      // the stored field is missing (very old format).
      accessExpAt: expMs != null
          ? DateTime.fromMillisecondsSinceEpoch(expMs, isUtc: true)
          : decodeExpAt(accessStr),
      version: ver,
    );
  }

  /// Brief, non-leaky representation. The access prefix is shown only as the
  /// first 8 chars so logs can correlate refresh events without exposing the
  /// full bearer string.
  String get accessPrefix =>
      access.length > 8 ? access.substring(0, 8) : access;

  @override
  String toString() =>
      'TokenSnapshot(*REDACTED*, prefix=$accessPrefix, exp=$accessExpAt, v=$version)';

  @override
  bool operator ==(Object other) =>
      other is TokenSnapshot &&
      other.access == access &&
      other.refresh == refresh &&
      other.version == version;

  @override
  int get hashCode => Object.hash(access, refresh, version);
}

/// TokenEvent broadcast type. Listeners filter via `event.type ==`.
enum TokenEventType {
  /// hydrateFromStorage() loaded a stored snapshot (cold boot path).
  hydrated,

  /// setFromLogin() injected a fresh authenticate() result (onboarding).
  login,

  /// _doRefresh() succeeded — snapshot rotated.
  refreshed,

  /// 3x refresh exhausted — caller MUST re-authenticate. Snapshot cleared.
  expiredHard,

  /// QA-5: the server refused the refresh because a login on another device
  /// took the account (403 DEVICE_REPLACED). Snapshot cleared, no retry and no
  /// expiredHard — nothing logs in again by itself; the app tells the user.
  deviceReplaced,

  /// clear() invoked (explicit logout).
  logout,
}

/// Single broadcast envelope. `snapshot` is null for `expiredHard` and
/// `logout`. `reason` is a free-form debug hint ("pre-flight" / "socket-connect"
/// / "proactive" / "resume" / "refresh failed 3x").
class TokenEvent {
  final TokenEventType type;
  final String? reason;
  final TokenSnapshot? snapshot;

  const TokenEvent._(this.type, {this.reason, this.snapshot});

  factory TokenEvent.hydrated(TokenSnapshot s) =>
      TokenEvent._(TokenEventType.hydrated, snapshot: s);

  factory TokenEvent.login(TokenSnapshot s) =>
      TokenEvent._(TokenEventType.login, snapshot: s);

  factory TokenEvent.refreshed({required String reason, TokenSnapshot? snapshot}) =>
      TokenEvent._(TokenEventType.refreshed, reason: reason, snapshot: snapshot);

  factory TokenEvent.expiredHard({required String reason}) =>
      TokenEvent._(TokenEventType.expiredHard, reason: reason);

  factory TokenEvent.logout() => const TokenEvent._(TokenEventType.logout);

  factory TokenEvent.deviceReplaced() =>
      const TokenEvent._(TokenEventType.deviceReplaced, reason: 'device replaced');

  @override
  String toString() =>
      'TokenEvent(${type.name}, reason=$reason, snapshot=$snapshot)';
}

/// Refresh signature — caller supplies the actual HTTP refresh implementation.
/// The function receives the current refresh token and must return the next
/// snapshot (with rotated access + refresh). The function MUST throw on
/// failure; the manager handles backoff + retry.
///
/// 2026-05-07 — failures must be classified as either [RefreshTransientFailure]
/// (network-side / server outage — retry without counting toward exhaustion)
/// or [RefreshHardReject] (server explicitly refused — count toward the
/// 3-strike expiredHard cap). Anything else thrown is treated as a hard
/// reject (defensive default). The actual classifier lives in the closure
/// at `app/lib/app/providers.dart:tokenManagerProvider` so this layer stays
/// HTTP-library-agnostic.
/// [attemptId] is the same on every retry of one refresh and new for the next
/// refresh (see [newRefreshAttemptId]); the HTTP implementation sends it with
/// the refresh token.
typedef RefreshFn = Future<TokenSnapshot> Function(String refresh, String attemptId);

/// A refresh attemptId: 16 bytes from a secure random source, lowercase hex
/// (32 chars — the server refuses any other shape). The server gives the
/// cached result of a rotation only to a request carrying the attemptId that
/// won it, so a retry of a refresh whose answer was lost still gets its pair,
/// while someone replaying a stolen rotated token (who never saw the id) gets
/// the family revoked. Never stored: a cold start begins a new attempt.
String newRefreshAttemptId() {
  final random = Random.secure();
  final buffer = StringBuffer();
  for (var i = 0; i < 16; i++) {
    buffer.write(random.nextInt(256).toRadixString(16).padLeft(2, '0'));
  }
  return buffer.toString();
}

/// The server refused this app build (426 CLIENT_UPGRADE_REQUIRED). Not a
/// token problem: [TokenManager] rethrows it at once — no retry, no
/// expiredHard, no wipe — and the update screen takes over (client_build.dart).
class RefreshUpgradeRequired implements Exception {
  final int minBuild;
  const RefreshUpgradeRequired(this.minBuild);
  @override
  String toString() => 'RefreshUpgradeRequired(minBuild=$minBuild)';
}

/// QA-5: the server refused the refresh with 403 DEVICE_REPLACED — the
/// account logged in on another device, which signed this one out. Not a
/// token problem to retry: [TokenManager] clears the snapshot at once, emits
/// [TokenEventType.deviceReplaced] (never expiredHard, so no automatic login
/// runs — it would take the account back from the other device, or warn it of
/// an "attempt") and rethrows.
class RefreshDeviceReplaced implements Exception {
  const RefreshDeviceReplaced();
  @override
  String toString() => 'RefreshDeviceReplaced';
}

/// Network-side or transient server failure during a refresh attempt. The
/// manager will retry these without counting toward `_kMaxAttempts`, capping
/// only on cumulative wall-clock time (`_kTransientWallCap`).
///
/// Use for: DioException with no response (connectionError, *Timeout, cancel),
/// 5xx server responses, plain SocketException, etc.
class RefreshTransientFailure implements Exception {
  final Object cause;
  final StackTrace? causeStack;
  const RefreshTransientFailure(this.cause, [this.causeStack]);
  @override
  String toString() => 'RefreshTransientFailure(cause=${cause.runtimeType})';
}

/// Server-side explicit rejection of the refresh — the token is presumed
/// invalid (rotated by another device, family revoked, malformed, etc.).
/// Counts toward `_kMaxAttempts` and triggers expiredHard on exhaustion.
class RefreshHardReject implements Exception {
  final Object cause;
  final StackTrace? causeStack;
  final int? statusCode;
  const RefreshHardReject(this.cause, {this.statusCode, this.causeStack});
  @override
  String toString() =>
      'RefreshHardReject(status=$statusCode, cause=${cause.runtimeType})';
}

/// SSoT for JWT lifecycle. Constructed once at app start (Riverpod KeepAlive).
/// All HTTP/Socket/Push paths route through `ensureFresh()`.
/// The manager was closed ([TokenManager.close]): it refreshes, logs in and
/// loads nothing any more. The app restarts with a new manager.
class TokenManagerClosed implements Exception {
  const TokenManagerClosed(this.operation);
  final String operation;
  @override
  String toString() => 'TokenManagerClosed($operation)';
}

class TokenManager {
  final SecureStorageService _storage;
  final RefreshFn _refreshFn;

  TokenSnapshot? _current;

  /// Mutex — `ensureFresh` does `_inflight ??= _doRefresh(...)` so 100
  /// concurrent callers end up awaiting the same Future. CRITICAL: there
  /// MUST be no `await` between the `_current` check and the `_inflight ??=`
  /// assignment, otherwise two callers can race past the cache check and
  /// each fire `_doRefresh`. Hence `ensureFresh` is intentionally
  /// non-async — it returns Future synchronously.
  Future<TokenSnapshot>? _inflight;

  /// Proactive timer — only meaningful in FG. Cancelled on background
  /// (Timer naturally fires later if process survives). Re-armed on every
  /// successful refresh.
  Timer? _proactiveTimer;

  final StreamController<TokenEvent> _events =
      StreamController<TokenEvent>.broadcast();

  bool _disposed = false;

  /// SC-61: set by [close]; never cleared on this instance.
  bool _closed = false;

  /// R-08 (report 2.4 "settings reset"): ends on the server a session whose
  /// login landed after [close] — an automatic re-login that had passed its
  /// checks before the reset began. Its tokens are refused here, so nothing
  /// on the device holds that session; without this it would live on the
  /// server until it expired. Given the refused snapshot; errors are its own.
  final Future<void> Function(TokenSnapshot refused)? _endRefusedSession;

  TokenManager({
    required SecureStorageService storage,
    required RefreshFn refreshFn,
    Future<void> Function(TokenSnapshot refused)? endRefusedSession,
    DateTime Function()? now,
  })  : _storage = storage,
        _refreshFn = refreshFn,
        _endRefusedSession = endRefusedSession,
        _now = now ?? _utcNow;

  static DateTime _utcNow() => DateTime.now().toUtc();

  /// The clock every expiry decision reads (UTC). Injected only by tests,
  /// where fake_async moves timers but not DateTime.now().
  final DateTime Function() _now;

  // ── Sync getters ─────────────────────────────────────────────────────

  /// Current in-memory snapshot. Null = unauthenticated.
  TokenSnapshot? get snapshot => _current;

  /// True iff an access token is loaded AND not yet past its decoded expiry.
  /// Use this for cheap pre-checks; `ensureFresh()` is the real entry.
  bool get hasValidToken {
    final s = _current;
    if (s == null) return false;
    return s.accessExpAt.isAfter(_now());
  }

  /// Broadcast stream — listeners survive multiple subscribers.
  Stream<TokenEvent> get events => _events.stream;

  /// True once [close] or [dispose] ran: nothing refreshes, logs in or loads
  /// any more.
  bool get isClosed => _terminal;

  /// Review round 9 (R9-1): [close] and [dispose] both end every local effect
  /// of this instance — no refresh, no store write, no timer, no event. Only
  /// [close] ends a refused login's session on the server (R-08).
  bool get _terminal => _closed || _disposed;

  /// True from an expiredHard until the next login. The app's expiredHard
  /// listener is registered only once start-up is over; one emitted before
  /// (a refresh refused during start-up) is caught up through this.
  bool get hardExpired => _hardExpired;
  bool _hardExpired = false;

  /// Review round 9 (R9-D1, QA-5): true from a refresh refused with 403
  /// DEVICE_REPLACED until the next login. The deviceReplaced event of a
  /// refusal during start-up reaches no listener (the app's handler is made
  /// after start-up); the handler catches it up through this, as it does
  /// [hardExpired].
  bool get deviceReplacedRefused => _deviceReplacedRefused;
  bool _deviceReplacedRefused = false;

  // ── Mutex-safe refresh entry ─────────────────────────────────────────

  /// Returns a snapshot that is GUARANTEED fresh for at least
  /// [_kFreshThreshold] (5 min). If the cached snapshot already satisfies that,
  /// returns it synchronously (Future.value). Otherwise enters the mutex.
  ///
  /// CRITICAL: this method MUST stay non-async. Inserting `await` between the
  /// cache check and the `_inflight ??=` assignment opens a race window.
  ///
  /// SC-07 / SC-45 (design §3.2, §3.8): [rejectedAccess] is the access token
  /// the server just refused (HTTP 401, socket SESSION_REVOKED or token
  /// error). While it is still the current one, one refresh is forced
  /// whatever time it has left — a session can end long before its token
  /// expires. When the current token is already another one (someone else
  /// refreshed meanwhile), that one is returned.
  Future<TokenSnapshot> ensureFresh({required String reason, String? rejectedAccess}) {
    // SC-61: a closed manager hands out nothing — no refresh, no expiredHard.
    // R9-1: nor does a disposed one.
    if (_terminal) return Future.error(TokenManagerClosed('ensureFresh($reason)'));
    final s = _current;
    if (s != null && rejectedAccess != null && s.access != rejectedAccess) {
      return Future.value(s);
    }
    final forced = s != null && rejectedAccess != null;
    if (s != null &&
        !forced &&
        s.accessExpAt.difference(_now()) > _kFreshThreshold) {
      return Future.value(s);
    }
    if (s == null) {
      // Nothing to refresh — caller must invoke setFromLogin() first.
      return Future.error(
        StateError('ensureFresh($reason) called with no snapshot — login required'),
      );
    }
    // BG isolate guard. If main isolate didn't register the port name,
    // we are running in an FCM bg handler / equivalent — refuse so we
    // don't double-refresh and clobber main isolate's state.
    if (!isMainIsolateOwnerSync()) {
      return Future.error(
        StateError('ensureFresh($reason) refused — not main isolate owner'),
      );
    }
    // ⚠ NO AWAIT before the assign — race-free.
    return _inflight ??= _doRefresh(reason);
  }

  /// Internal refresh loop. 3 attempts with 1s, 2s, 4s backoff. On final
  /// failure: emits `expiredHard`, clears state, rethrows so the caller
  /// (HTTP request / socket connect) sees the error.
  ///
  /// 2026-05-07 — failure classification is two-track:
  /// * [RefreshHardReject] (4xx, malformed response, etc.) — increments the
  ///   hard-attempt counter; expiredHard fires after `_kMaxAttempts` strikes.
  /// * [RefreshTransientFailure] (network unreachable, 5xx, request cancel)
  ///   — does NOT increment the hard counter; only the wall-clock cap
  ///   (`_kTransientWallCap`) trips expiredHard. This stops a brief network
  ///   blip from bouncing the user to /welcome (pajooman003 incident
  ///   2026-05-07 UTC 10:55 — Galaxy hit expiredHard with no server-side
  ///   refresh request reaching the server, manual recovery only via
  ///   swipe-restart cold-start 5 minutes later).
  ///
  /// Anything else thrown by `_refreshFn` is treated as a hard reject
  /// (defensive — unknown errors shouldn't keep the user offline forever).
  Future<TokenSnapshot> _doRefresh(String reason) async {
    int hardAttempts = 0;
    DateTime? transientStartedAt;
    // One attempt id for this refresh and all of its retries (A-10 / SC-21).
    final attemptId = newRefreshAttemptId();
    try {
      while (true) {
        if (_terminal) throw TokenManagerClosed('refresh($reason)');
        try {
          final cur = _current;
          if (cur == null) {
            throw StateError('refresh: snapshot disappeared mid-flight');
          }
          final next = await _refreshFn(cur.refresh, attemptId);
          // SC-61: closed while the request was out — the result is dropped,
          // never stored (the reset may already have wiped the store). R9-1:
          // the same when the provider container was disposed meanwhile —
          // the next container may already have stored another account's
          // session in the same slot.
          if (_terminal) throw TokenManagerClosed('refresh($reason)');
          _current = next;
          await _saveAtomic();
          _scheduleProactive();
          if (!_disposed) {
            _events.add(TokenEvent.refreshed(reason: reason, snapshot: next));
          }
          if (kDebugMode) {
            debugPrint(
                '[TokenManager] refreshed reason=$reason prefix=${next.accessPrefix} v=${next.version}');
          }
          return next;
        } catch (e, st) {
          // SC-61: closed — no retry, no expiredHard, nothing cleared or
          // emitted (the reset owns what happens next). R9-1: disposed, the
          // same (the next container owns the store).
          if (_terminal || e is TokenManagerClosed) {
            Error.throwWithStackTrace(
                e is TokenManagerClosed ? e : TokenManagerClosed('refresh($reason)'), st);
          }
          // The build is too old: retrying cannot help and the tokens are
          // still good for the updated app.
          if (e is RefreshUpgradeRequired) {
            Error.throwWithStackTrace(e, st);
          }
          // QA-5: another device took the account — no retry, no expiredHard.
          if (e is RefreshDeviceReplaced) {
            _deviceReplacedRefused = true;
            if (!_disposed) _events.add(TokenEvent.deviceReplaced());
            await _clearInternal(emitLogout: false);
            Error.throwWithStackTrace(e, st);
          }
          final isTransient = e is RefreshTransientFailure;
          if (isTransient) {
            transientStartedAt ??= _now();
            final elapsed = _now().difference(transientStartedAt);
            if (kDebugMode) {
              debugPrint(
                  '[TokenManager] refresh transient: ${e.runtimeType} '
                  'elapsed=${elapsed.inSeconds}s/${_kTransientWallCap.inSeconds}s');
            }
            if (elapsed >= _kTransientWallCap) {
              _hardExpired = true;
              if (!_disposed) {
                _events.add(TokenEvent.expiredHard(
                  reason:
                      'refresh transient > ${_kTransientWallCap.inSeconds}s',
                ));
              }
              await _clearInternal(emitLogout: false);
              Error.throwWithStackTrace(e, st);
            }
            // Fixed 2s backoff for transient — keep the retry quiet but
            // responsive. Network blips usually clear within seconds.
            await Future<void>.delayed(const Duration(seconds: 2));
            continue;
          }
          // Hard reject — server explicitly refused, or unknown error.
          hardAttempts++;
          if (kDebugMode) {
            debugPrint(
                '[TokenManager] refresh hard attempt $hardAttempts/$_kMaxAttempts: ${e.runtimeType}');
          }
          if (hardAttempts >= _kMaxAttempts) {
            _hardExpired = true;
            if (!_disposed) {
              _events.add(TokenEvent.expiredHard(
                reason: 'refresh hard-rejected ${_kMaxAttempts}x',
              ));
            }
            await _clearInternal(emitLogout: false);
            Error.throwWithStackTrace(e, st);
          }
          // Exponential backoff for hard rejects: 1s, 2s, 4s.
          final waitMs =
              _kBackoffUnit.inMilliseconds * (1 << (hardAttempts - 1));
          await Future<void>.delayed(Duration(milliseconds: waitMs));
        }
      }
    } finally {
      _inflight = null;
    }
  }

  // ── Lifecycle ────────────────────────────────────────────────────────

  /// Cold-boot loader. Reads `auth_tokens_v2` first; if absent, reads legacy
  /// (`auth_token` + `auth_refresh_token`) and re-saves as bundled JSON +
  /// deletes legacy slots (one-time migration). Emits `hydrated` on success.
  Future<void> hydrateFromStorage() async {
    if (_terminal) return; // SC-61, R9-1
    if (_current != null) return; // idempotent

    // Try v2 envelope.
    final raw = await _storage.read(_kStorageKey);
    if (_terminal) return; // closed or disposed during the read
    if (raw != null && raw.isNotEmpty) {
      try {
        final j = json.decode(raw) as Map<String, dynamic>;
        final s = TokenSnapshot.fromJson(j);
        _current = s;
        _scheduleProactive();
        if (!_disposed) _events.add(TokenEvent.hydrated(s));
        if (kDebugMode) {
          debugPrint(
              '[TokenManager] hydrated v2 prefix=${s.accessPrefix} v=${s.version}');
        }
        return;
      } catch (e) {
        debugPrint('[TokenManager] v2 parse failed — falling through to legacy: $e');
        // Fall through to legacy migration.
      }
    }

    // Legacy migration. Read both old slots; if either present, attempt to
    // build a snapshot and persist as v2 + delete legacy slots.
    final legacyAccess = await _storage.read(_kLegacyAccessKey);
    final legacyRefresh = await _storage.read(_kLegacyRefreshKey);
    if (_terminal) return; // closed or disposed during the reads
    if (legacyAccess == null ||
        legacyAccess.isEmpty ||
        legacyRefresh == null ||
        legacyRefresh.isEmpty) {
      // No tokens at all — fresh install or post-logout. Stay null.
      return;
    }
    try {
      final s = TokenSnapshot.fromTokens(
        access: legacyAccess,
        refresh: legacyRefresh,
        version: 1,
      );
      _current = s;
      await _saveAtomic();
      // Best-effort delete of legacy slots so they don't shadow next boot.
      try {
        await _storage.delete(_kLegacyAccessKey);
      } catch (_) {/* non-fatal */}
      try {
        await _storage.delete(_kLegacyRefreshKey);
      } catch (_) {/* non-fatal */}
      _scheduleProactive();
      if (!_disposed) _events.add(TokenEvent.hydrated(s));
      if (kDebugMode) {
        debugPrint(
            '[TokenManager] hydrated via legacy migration prefix=${s.accessPrefix}');
      }
    } catch (e) {
      debugPrint('[TokenManager] legacy migration failed (will not crash): $e');
      // Leave _current null — caller will redirect to onboarding.
    }
  }

  /// Inject a freshly-issued snapshot from `AuthService.authenticate()`.
  /// Bumps version (or sets to 1 if first). Persists + emits `login`.
  ///
  /// SC-61: refused once the manager is closed — nothing stored, nothing
  /// emitted ([TokenManagerClosed]). The refused session is logged out on the
  /// server with its own access token (R-08, [_endRefusedSession]).
  Future<void> setFromLogin(TokenSnapshot s) async {
    if (_closed) {
      final end = _endRefusedSession;
      if (end != null) unawaited(end(s).catchError((Object _) {}));
      throw const TokenManagerClosed('setFromLogin');
    }
    // R9-1: a disposed manager stores nothing either, but sends nothing: a
    // logout sent as the next container signs in would link the two accounts
    // by its timing. A caller that must end the refused session closes the
    // manager first (the expiredHard recovery does, app.dart).
    if (_disposed) throw const TokenManagerClosed('setFromLogin');
    final prev = _current;
    final next = TokenSnapshot(
      access: s.access,
      refresh: s.refresh,
      accessExpAt: s.accessExpAt,
      version: prev != null ? prev.version + 1 : (s.version > 0 ? s.version : 1),
    );
    _current = next;
    _hardExpired = false;
    _deviceReplacedRefused = false;
    await _saveAtomic();
    _scheduleProactive();
    if (!_disposed) _events.add(TokenEvent.login(next));
  }

  /// SC-61 (design 2026-12-06-next-app-build §2): stop for good. The app
  /// reset closes the manager before it wipes the identity: from then on no
  /// refresh runs (a request the server refused meanwhile cannot refresh and
  /// cannot raise expiredHard, so nothing logs in again), no login is stored
  /// and nothing is loaded; a refresh already in flight is dropped when it
  /// lands. [clear] still wipes the store. Not undone — the reset restarts
  /// the app, which makes a new manager. [dispose] is terminal the same way
  /// (R9-1).
  void close() {
    _closed = true;
    _proactiveTimer?.cancel();
    _proactiveTimer = null;
  }

  /// Explicit logout / wipe. Emits `logout` so listeners can navigate.
  Future<void> clear() async {
    await _clearInternal(emitLogout: true);
  }

  Future<void> _clearInternal({required bool emitLogout}) async {
    _proactiveTimer?.cancel();
    _proactiveTimer = null;
    _current = null;
    // R9-1: a disposed manager no longer owns the store — the next container
    // may hold another account's session in the same slot. (A closed one
    // still wipes it: the reset's clear() after close().)
    if (_disposed) return;
    try {
      await _storage.delete(_kStorageKey);
    } catch (_) {/* non-fatal */}
    // Also wipe legacy slots in case migration didn't.
    try {
      await _storage.delete(_kLegacyAccessKey);
    } catch (_) {/* non-fatal */}
    try {
      await _storage.delete(_kLegacyRefreshKey);
    } catch (_) {/* non-fatal */}
    if (emitLogout && !_disposed) _events.add(TokenEvent.logout());
  }

  /// Cleanup — call on Riverpod dispose: the provider container goes (an
  /// account-change restart or Reset App's restart, RestartWidget.restartRoot),
  /// tests, hot-restart.
  ///
  /// Review round 9 (R9-1): terminal, like [close], for every local effect. A
  /// refresh in flight when the container goes drops its result when it lands
  /// — nothing stored or cleared, no timer re-armed, no event — and nothing
  /// refreshes, logs in or loads afterwards ([TokenManagerClosed]). Before, an
  /// account-change restart disposed the old account's manager without closing
  /// it: a refresh landing after the new account's login wrote the old
  /// account's tokens over it in the shared `auth_tokens_v2` slot and re-armed
  /// a proactive timer that kept refreshing them. Unlike [close], no request
  /// goes to the server here or for a login refused later (see [setFromLogin]).
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _proactiveTimer?.cancel();
    _proactiveTimer = null;
    _inflight = null;
    _events.close();
  }

  // ── Internal helpers ─────────────────────────────────────────────────

  Future<void> _saveAtomic() async {
    if (_terminal) return; // SC-61, R9-1: never written once closed or disposed
    final s = _current;
    if (s == null) return;
    final body = json.encode(s.toJson());
    // SecureStorage's underlying flutter_secure_storage write is itself a
    // single platform-channel call — atomic at the storage layer. Single
    // key = atomic at the application layer too. No write-then-write pair.
    await _storage.write(_kStorageKey, body);
  }

  /// Schedule a proactive refresh `min(0.2 × ttl, _kFreshThreshold -
  /// _kProactiveWindowMargin)` before expiry — always inside the fresh
  /// window, so the ensureFresh it calls refreshes. For a 1 h JWT that is
  /// 56 minutes after issuance. Never schedules a negative delay.
  void _scheduleProactive() {
    _proactiveTimer?.cancel();
    _proactiveTimer = null;
    if (_terminal) return; // SC-61, R9-1
    final s = _current;
    if (s == null) return;
    final now = _now();
    final ttl = s.accessExpAt.difference(now);
    if (ttl.isNegative || ttl.inSeconds <= 0) {
      // Already expired — let the next ensureFresh handle it.
      return;
    }
    final byRatio = Duration(milliseconds: (ttl.inMilliseconds * _kProactiveAdvanceRatio).round());
    final windowCap = _kFreshThreshold - _kProactiveWindowMargin;
    final advance = byRatio < windowCap ? byRatio : windowCap;
    final fireDelay = ttl - advance;
    if (fireDelay.isNegative) return;
    _proactiveTimer = Timer(fireDelay, () async {
      // Fire-and-forget. The expiredHard event was already emitted by
      // _doRefresh on exhaustion; the listener (app.dart +267) handles
      // user-visible recovery. We swallow the error here because this
      // future has no caller waiting on it — rethrowing only produces
      // an unhandled async exception. 2026-05-07 — pre-fix the
      // .catchError did `return _current ?? (throw e)` which became
      // unhandled when _doRefresh had just cleared _current as part of
      // exhaustion (Galaxy logcat 22:14:49.425).
      try {
        await ensureFresh(reason: 'proactive');
      } catch (e) {
        debugPrint('[TokenManager] proactive refresh failed: $e');
      }
    });
  }

  // ── BG isolate guard ─────────────────────────────────────────────────

  /// Sync version — checks IsolateNameServer registration. main isolate
  /// registers in main.dart. BG isolates (FCM bg handler, audio service, …)
  /// do NOT register, so this returns false there → ensureFresh refuses.
  static bool isMainIsolateOwnerSync() {
    try {
      final port = IsolateNameServer.lookupPortByName(_kMainOwnerPort);
      return port != null;
    } catch (_) {
      // In flutter_test the IsolateNameServer is available but lookup may
      // throw on some platforms. Default to true so unit tests can run.
      return true;
    }
  }

  /// Async wrapper — kept for spec compatibility. Returns the same as the
  /// sync version.
  static Future<bool> isMainIsolateOwner() async => isMainIsolateOwnerSync();

  /// Register the main-isolate marker port. Call ONCE from main.dart before
  /// running the app. Idempotent — safe to call after hot-restart.
  static void registerMainIsolateOwner() {
    try {
      final existing = IsolateNameServer.lookupPortByName(_kMainOwnerPort);
      if (existing != null) {
        // Hot-restart path — old port is dead but lookup still returns it.
        // Remove and re-register so the new isolate is recognised.
        IsolateNameServer.removePortNameMapping(_kMainOwnerPort);
      }
      final port = ReceivePort();
      final ok = IsolateNameServer.registerPortWithName(
        port.sendPort,
        _kMainOwnerPort,
      );
      if (!ok) {
        debugPrint('[TokenManager] registerMainIsolateOwner — register returned false');
      }
    } catch (e) {
      debugPrint('[TokenManager] registerMainIsolateOwner failed: $e');
    }
  }
}
