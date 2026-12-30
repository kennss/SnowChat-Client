/// @file        signal_session_manager.dart
/// @description High-level manager for Signal Protocol sessions. PreKey upload, session establishment, encrypt/decrypt orchestration
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-03-29
/// @lastUpdated 2026-12-30 (the rotation of the signed prekey reads the clock its acceptance was stamped with). Earlier 2026-12-22 (design 2026-12-22-audit-fixes-design §2-§5, §7: the Signal layer writes its own state — no store
///              file, no debounced or retried save, no SessionStore; ready is a signal of its own, before any server
///              check, and a failed start is tried again; every way of ending the sessions with a peer archives them all
///              (P-03, P-04); prekey uploads answer their batch, and one without an answer is sent again; a reset or a
///              refill the server asks for runs once in ten minutes; the proof of the account's epoch floor (P-06);
///              no exception text in a log line). Earlier 2026-12-20 (stopForAccountWipe(): the account wipe stops this manager for good before the identity is
///              deleted — no session-store save, no prekey upload, no new Signal identity; a running upload is waited
///              for — design Documentation/TO-DO/2026-12-19-account-switch-isolation-design.md §4.4 step 3).
///              Earlier 2026-12-15 (replaceSignalIdentity() — W-20 D1: the server refused our identity key at login because another
///              account holds it; a new Signal identity replaces the old one, sessions and prekeys included).
///              Earlier 2026-12-11 (QA-25: a bundle fetch answered 404 USER_NOT_FOUND (the account is gone) is not retried — RecipientAccountNotFound; QA-26: uploadPreKeys() returns whether the keys reached the server — an upload
///              that stopped because this device was not ready returned as if it had, and sign-up went on
///              with an account without keys). Earlier 2026-12-10 (R-06: a failed session-store write is retried with backoff — 1 s doubling to 60 s — until one
///              succeeds; saveRetryBackoff for tests). Earlier same day (decrypt keepOpenedAs, openedFor, forgetOpened — Sealed Sender v3 §15.3; no directory lookup on
///              receive — §15.8). Earlier 2026-12-09 (attributeFailure — Sealed Sender v3 design §6.2: a failure is the sender's only when this
///              device's bound record of it has the certificate's identity key; no network). Earlier 2026-12-08 (ensureFreshSession() replaces refreshPeerIdentity() + ensureSession(): the identity directory is asked once for a group invite or a contact notice, not twice — P5.5). Earlier 2026-12-01 (comments translated to English; SC-43 §2.5: archiveAndResetSession returns whether it ran and records the cooldown when it
///              starts; recoverAfterFailedDecrypt() — a reset only for a vouched account within a device-wide 6/min budget,
///              others archived locally; SC-08: no raw snowId in the missing-bundle exception; SC-38 §1.3: a server count of 0 one-time prekeys no longer deletes every session — it is
///              refilled; a new device row (hasIdentityBinding false AND count 0) archives the sessions once until the
///              server reports a binding again; signed prekeys record when the server accepted them, superseded
///              private keys go after 30 days, and a signed prekey is rotated on its own every 7 days
///              (rotateSignedPreKeyIfDue)). Earlier 2026-11-29 (A-14: decrypt() requires certifiedIdentityKey — the sealed certificate's
///              identity key, handed to the Signal layer; SC-23: no "store encrypted" flag — the store is only
///              ever read encrypted). Earlier 2026-11-27 (getPeerEd25519PublicKey documented for its one remaining user, the
///              call fingerprint check — the wallet that also read it is gone). Earlier 2026-11-23 (no account id in an exception message — they reach log lines; logRef). Earlier 2026-11-22 (no account or conversation id in a log line — logRef). Earlier 2026-11-22 (contract §12.1: no account id in a URL path — the prekey bundle is POST /keys/prekeys/fetch and the identity directory POST /keys/identity/fetch, both { snowchatId }; ensureSessionBatch and its POST /keys/prekeys/batch are gone (no caller; the route is removed)). Earlier 2026-11-22 (SC-05: the session_reset notice goes only through sessionResetNotifier —
///              a sealed control — never as a non-sealed private_message; the socket parameter is gone — nothing here sends). Earlier 2026-11-21 (legacy TOFU removed: no pending-key-change block or IdentityKeyChangedException; the identity store is always there; the peer Ed lookup admits only bound identities). Earlier 2026-11-20 (a peer whose directory device has no identity binding is refused — refuseUnbound(); v1 groups removed: the group Sender Key operations and saveGroupState() are gone. refreshPeerIdentity(): admit the peer's current directory identity and put aside sessions that do not match it — before a group invite, so that it is not sealed to an identity the peer no longer has. archivePeerSessions() is durable: the peer is recorded in secure storage first and the record cleared only once the store is saved; before initialize() only the record is made, and initialize() applies it right after loading the store — an archive asked for early is no longer lost. Optional sessionStorePath for tests. Earlier same day: archivePeerSessions(): a peer stated — with its own signature, group protocol v2 member_reset — that its sessions are gone; ours with it are archived and the next message starts a new one). Earlier 2026-11-13 (archiveAndResetSession(notifyPeer: false): group protocol v2 sends the first message of the new session itself, sealed over the group queue, instead of the non-sealed session_reset row). Earlier 2026-11-10 (B-2 Identity Binding v1: every POST /keys/prekeys body (full upload AND OPK replenish) carries identityKeyEd25519 + identityBinding; checkPreKeyCount() self-checks hasIdentityBinding/identityBindingEpoch against the server and repairs via PUT /keys/identity-binding; ensureSession picks the highest-epoch validly-bound device and never retries a hard identity rejection (memoized cooldown, no OPK burn); ensureSessionBatch is per-entry fault isolated; decrypt() hands the envelope deviceId + a cached non-consuming GET /keys/identity lookup to the Signal layer instead of pre-fetching a TOFU pin; the incoming deviceId is cached only after a verified decrypt; getPeerEd25519PublicKey returns the bound Ed (verified directory fallback). Removed dead _syncIdentityKeyToServer (posted keys without a binding)). Earlier 2026-05-05 (Fix A: pin-cache-first on msgType=2 decrypt — eliminates the ~500ms HTTP race that let sealed_call_signaling overtake an in-flight session_reset on long-idle pre-warm)
///
/// @functions
///  - SignalSessionManager: Signal session management class
///  - SignalSessionManager.initialize(): make the Signal layer ready, then check this device's keys on the server
///  - SignalSessionManager.whenReady / isInitialized / wake(): the ready signal, and trying again now
///  - SignalSessionManager.identityUpdateRefused: the server keeps refusing this device's binding (settings)
///  - SignalSessionManager.getDeviceId(): Get/create local device ID
///  - SignalSessionManager.uploadPreKeys(): Upload identity key, signed prekey, one-time prekeys to the server
///  - SignalSessionManager.handlePreKeysLow(): Replenish when prekeys are low
///  - SignalSessionManager.checkPreKeyCount(): Query remaining prekey count on server and replenish
///  - SignalSessionManager.ensureSession(): Ensure a session exists with the recipient (X3DH)
///  - SignalSessionManager.ensureFreshSession(): admit the peer's current directory identity, put aside
///    sessions that do not match it, then ensure a session — one directory lookup
///  - SignalSessionManager.encrypt(): Encrypt a message
///  - SignalSessionManager.decrypt(): Decrypt a message
///  - SignalSessionManager.getPeerEd25519PublicKey(): Peer Signal Ed25519 key — bound record first, verified identity-directory fallback (call fingerprint check)
///  - SignalSessionManager.fetchIdentityDirectory(): Non-consuming GET /keys/identity/:snowId (parsed, uncached)
///  - SignalSessionManager.peekDeviceIdForIncoming(): Resolve the deviceId for an inbound envelope WITHOUT caching it
///  - SignalSessionManager.refreshLocalIdentityBinding(): Mint/reuse our binding and install it for type-2 embedding
///  - SignalSessionManager.selfCheckIdentityBinding(): Compare server binding state with ours, PUT when missing/stale
///  - SignalSessionManager.archiveAndResetSession(): Archive session, then re-establish X3DH + notify peer over the sealed sessionResetNotifier (Phase 10 Mechanism 0 + P1-A)
///  - SignalSessionManager.archivePeerSessions(): Archive the sessions with a peer; nothing is fetched or sent
///  - SignalSessionManager.deleteSessionForPeer(): the same, for a deleted chat
///  - SignalSessionManager.resetSession(): Backward-compat wrapper for archiveAndResetSession
///  - SignalSessionManager.resetSessionData(): Reset all E2EE session data (on app reset/onboarding)
///  - SignalSessionManager.stopForAccountWipe(): stop saves and uploads for good before an account wipe
///  - SignalSessionManager.replaceSignalIdentity(): Make a new Signal identity when another account holds ours (W-20 D1)
///  - SignalSessionManager.dispose(): Release resources

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart' show DioException;
import 'package:flutter/foundation.dart';

import '../errors/device_failure.dart';
import '../network/account_not_found.dart';
import '../network/api_client.dart';
import '../network/api_endpoints.dart';
import '../storage/secure_storage.dart';
import '../time/trusted_time.dart';
import 'identity_admission.dart';
import 'identity_binding.dart';
import 'identity_binding_exception.dart';
import 'identity_manager.dart';
import 'sender_certificate_manager.dart' show OwnAddress;
import 'signal_protocol_service.dart';
import 'signal_state_store.dart' show SignalNotReady;
import 'double_ratchet.dart' show DuplicateMessageException;
import 'verified_identity_store.dart';
import '../diagnostics/log_ref.dart';

/// Higher-level session manager that coordinates between [SignalProtocolService],
/// the SnowChat API server, and local secure storage.
///
/// Responsibilities:
/// - Make the Signal layer ready on app start
/// - Upload pre-keys to the server and replenish when low
/// - Establish sessions on-demand by fetching pre-key bundles
/// - Encrypt / decrypt messages (delegates to [SignalProtocolService])
class SignalSessionManager {
  final SignalProtocolService _signal;

  /// Public access to the underlying protocol service (for Tracker access).
  SignalProtocolService get signal => _signal;
  final ApiClient _apiClient;
  final SecureStorageService _secureStorage;
  final IdentityManager _identityManager;

  /// B-2: verified identity store (owned by the Signal layer).
  VerifiedIdentityStore get _identityStore => _signal.identityStore;

  /// B-2: hard identity rejections are memoized per peer so callers that loop
  /// (group fan-out fallbacks, call recovery, queue resets) never refetch a
  /// bundle — and burn a one-time prekey — for a peer we just rejected.
  final Map<String, ({DateTime at, IdentityBindingInvalidException error})>
      _identityRejections = {};
  static const Duration _identityRejectionCooldown = Duration(minutes: 10);


  /// Number of one-time pre-keys to generate per batch.
  static const int preKeyBatchSize = 100;

  /// Threshold at which we proactively generate more pre-keys.
  static const int preKeyLowThreshold = 20;

  /// Secure-storage key for the next pre-key ID counter.
  static const _nextPreKeyIdKey = 'signal_next_prekey_id';

  /// Secure-storage key for the next signed pre-key ID counter.
  static const _nextSignedPreKeyIdKey = 'signal_next_signed_prekey_id';

  /// SC-38 §1.3-1: set once the sessions were archived because the server
  /// showed a new device row (no binding, no prekeys); cleared when the server
  /// reports a binding again.
  static const _displacedArchiveDoneKey = 'signal_displaced_archive_done';

  /// SC-38 §1.3-4: a signed prekey is uploaded on its own when none was
  /// accepted for this long (replenishing one-time prekeys rotates it too).
  static const Duration signedPreKeyRotation = Duration(days: 7);

  /// Secure-storage key for the local device ID.
  /// Reuses AuthService's device_id (UUID) to match server UserDevice record.
  static const _deviceIdKey = 'device_id';

  /// Secure-storage key of builds up to 1031: the peers whose sessions were to
  /// be archived when the store was not loaded yet. Applied and removed.
  static const _pendingArchivesKey = 'signal_pending_peer_archives';

  /// Secure-storage key: when the server last refused this device's binding
  /// for its epoch although it was signed anew (ms).
  static const _bindingRefusedAtKey = 'identity_binding_refused_at';

  bool _initialized = false;

  /// The Signal layer can encrypt and decrypt.
  bool get isInitialized => _initialized;

  Completer<void> _ready = Completer<void>();

  /// Completes when [isInitialized] is true. The queues and the calls wait for
  /// it: before it, no failure says anything about a message.
  Future<void> get whenReady => _ready.future;

  Future<void>? _starting;
  bool _serverChecked = false;
  Timer? _retryTimer;
  int _retryAttempt = 0;
  bool _disposed = false;

  /// Set by [stopForAccountWipe]: this account's Signal state is being erased —
  /// no prekey upload, no new Signal identity from here on.
  bool _wiping = false;

  /// A start that failed is tried again after this long: 2 s doubling, at most
  /// a minute.
  final Duration Function(int attempt) _retryBackoff;
  static Duration _defaultRetryBackoff(int attempt) => Duration(seconds: attempt < 5 ? 2 << attempt : 60);

  /// Cache of recipient snowchatId → actual device ID (from server prekey bundle).
  final Map<String, String> _recipientDeviceIds = {};

  /// Phase 10 Mechanism 0: Rate limit for session resets.
  /// Maps peer snowchatId → timestamp of last reset.
  /// Prevents rapid-fire resets for the same peer (5 min cooldown).
  final Map<String, DateTime> _lastResetTimestamps = {};

  /// 2026-05-04 — for the pre-warm decision. Records when encrypt succeeds → if CallService
  /// finds it idle for 1h or more right before startCall, archive_reset forces a fresh X3DH
  /// → the first invite is sent as a prekey-message → the recipient ignores the stale
  /// session and does a fresh bootstrap → decrypts normally from the very first attempt.
  final Map<String, DateTime> _lastEncryptTimestamps = {};

  DateTime? lastEncryptTimestamp(String snowId) =>
      _lastEncryptTimestamps[snowId];

  /// Minimum interval between session resets for the same peer.
  static const Duration _resetCooldown = Duration(minutes: 5);

  SignalSessionManager({
    required SignalProtocolService signalService,
    required ApiClient apiClient,
    required SecureStorageService secureStorage,
    required IdentityManager identityManager,
    Duration Function(int attempt)? retryBackoff,
  })  : _retryBackoff = retryBackoff ?? _defaultRetryBackoff,
        _signal = signalService,
        _apiClient = apiClient,
        _secureStorage = secureStorage,
        _identityManager = identityManager;

  // ---------------------------------------------------------------------------
  // Initialization
  // ---------------------------------------------------------------------------

  /// Make the Signal layer ready — the state from the database, the identity
  /// from secure storage; nothing here needs the server — then check this
  /// device's keys on the server, once. Failing checks are not fatal: the next
  /// connect runs them again.
  ///
  /// Throws [SignalNotReady] when the device could not be read; it is then
  /// tried again on its own ([wake] tries at once).
  Future<void> initialize() async {
    if (_wiping || _disposed) return;
    if (!_initialized) {
      final running = _starting ??= _start();
      try {
        await running;
      } finally {
        if (identical(_starting, running)) _starting = null;
      }
    }
    if (_serverChecked) return;
    final running = _checking ??= _checkServer();
    try {
      _serverChecked = await running;
    } finally {
      if (identical(_checking, running)) _checking = null;
    }
  }

  Future<bool>? _checking;

  /// The socket connected: the checks no server answered yet, else the prekey
  /// count alone.
  Future<void> connected() => _serverChecked ? checkPreKeyCount() : initialize();

  /// Try now what waits for its next attempt: the app came to the front, the
  /// socket connected.
  void wake() {
    if (_initialized || _retryTimer == null) return;
    _retryTimer?.cancel();
    _retryTimer = null;
    unawaited(_retryStart());
  }

  Future<void> _retryStart() async {
    try {
      await initialize();
    } on SignalNotReady {
      // The next attempt is on its way.
    }
  }

  Future<void> _start() async {
    try {
      await _signal.load();
      await _ensureLocalIdentity();
      await _applyOldPendingArchives();
    } catch (e) {
      debugPrint('[SignalSessionManager] not ready: ${errorLabel(e)}');
      if (!_disposed && !_wiping && _retryTimer == null) {
        _retryTimer = Timer(_retryBackoff(_retryAttempt++), () {
          _retryTimer = null;
          unawaited(_retryStart());
        });
      }
      throw e is SignalNotReady ? e : SignalNotReady(e);
    }
    if (_wiping) throw const SignalNotReady();
    _retryTimer?.cancel();
    _retryTimer = null;
    _retryAttempt = 0;
    _markReady();
    debugPrint('[SignalSessionManager] ready');
  }

  void _markReady() {
    _initialized = true;
    if (!_ready.isCompleted) _ready.complete();
  }

  void _markNotReady() {
    _initialized = false;
    _serverChecked = false;
    _ownAddress = null;
    if (_ready.isCompleted) _ready = Completer<void>();
  }

  /// The Signal identity in memory: from secure storage, else — a fresh
  /// install — a new one. The state in the store belongs to it from here on.
  Future<void> _ensureLocalIdentity() async {
    if (!_signal.hasIdentityKey) await _restoreIdentityKeyToSignal();
    if (_wiping) throw const SignalNotReady(); // never a new identity for an account being erased (§4.4)
    if (!_signal.hasIdentityKey) await _identityManager.generateSignalIdentityKey();
    // The Ed25519 seed alone can be missing (an install from before it was
    // stored): only it is made — the X25519 key and the sessions stay.
    if (_signal.signingKeySeed == null) {
      _signal.generateSigningKeyIfMissing();
      try {
        await _identityManager.saveSigningSeed(_signal.signingKeySeed!, _signal.verifyKey!);
      } catch (_) {
        _signal.forgetUnstoredIdentity(); // read again by the next attempt
        rethrow;
      }
    }
    if (await _signal.bindIdentity(_signal.identityPublicKey!)) {
      debugPrint('[SignalSessionManager] the stored state was of another identity — cleared');
      _recipientDeviceIds.clear();
    }
    // B-2: install our binding (local only) so type-2 messages carry it
    // even if the server cannot be reached.
    try {
      await refreshLocalIdentityBinding();
    } catch (e) {
      if (isDeviceFailure(e)) rethrow;
      debugPrint('[SignalSessionManager] local binding not ready: ${errorLabel(e)}');
    }
  }

  /// Returns whether the server answered; if not, the next connect checks again.
  Future<bool> _checkServer() async {
    final answered = await _checkCount();
    // The identity is here and no prekey is: the database was lost, or this is
    // a fresh install. What the server hands out opens nothing — replaced now.
    if (!_signal.hasAnySignedPreKey) {
      try {
        await uploadPreKeys();
      } catch (e) {
        debugPrint('[SignalSessionManager] prekey upload failed (will retry): ${errorLabel(e)}');
        return false;
      }
    }
    // SPK self-heal (2026-08-05): after checkPreKeyCount, whose uploads may
    // already have re-armed. A healthy account is a strict no-op here — no SPK
    // rotation, so no regression of the "rotate every restart breaks in-flight
    // X3DH" class.
    await reconcileSignedPreKey();
    // SC-38 §1.3-4: weekly signed prekey rotation + retirement.
    try {
      await rotateSignedPreKeyIfDue();
    } catch (e) {
      debugPrint('[SignalSessionManager] SPK rotation failed: ${errorLabel(e)}');
    }
    return answered;
  }

  OwnAddress? _ownAddress;

  /// This account and device. Throws [SignalNotReady] before they exist.
  Future<OwnAddress> ownAddress() async {
    final known = _ownAddress;
    if (known != null) return known;
    final snowId = await _identityManager.getSnowChatId();
    final deviceId = await _secureStorage.read('device_id');
    if (snowId == null || deviceId == null) throw const SignalNotReady();
    return _ownAddress = (snowId: snowId, deviceId: deviceId);
  }

  /// Get the local device ID (shared with AuthService).
  /// Must be called after authentication (AuthService creates the device_id).
  Future<String> getDeviceId() async {
    final deviceId = await _secureStorage.read(_deviceIdKey);
    if (deviceId == null || deviceId.isEmpty) {
      throw StateError('Device ID not found. Authenticate first.');
    }
    return deviceId;
  }

  // ---------------------------------------------------------------------------
  // Pre-key Management
  // ---------------------------------------------------------------------------

  /// Concurrent-upload guard. Restore + socket-connect race both call upload
  /// paths near-simultaneously; without this, we generate 100 X25519 pairs
  /// twice (~15s wasted). In-flight uploads merge into the same Future so
  /// late callers just await the first upload's result.
  ///
  /// True when the upload that ran put keys on the server (a merged caller
  /// gets the running upload's answer).
  Future<bool>? _uploadPreKeysInFlight;

  /// Generate identity key pair, signed pre-key, and one-time pre-keys,
  /// then upload them to the server.
  ///
  /// Called during initial registration and when pre-keys run low.
  /// Server endpoint: POST /api/v2/keys/prekeys
  /// Server expects: { signedPreKey: { keyId, publicKey(b64), signature(b64) },
  ///                   oneTimePreKeys: [{ keyId, publicKey(b64) }] }
  ///
  /// Returns true when the keys reached the server, false when nothing was
  /// sent because this device is not ready (no identity binding yet). Network
  /// failures throw, and so does a store that could not be written (INV-2).
  /// Sign-up must not go on with false (QA-26): the account would have no
  /// keys; the other callers try again on the next connect.
  Future<bool> uploadPreKeys() async {
    if (_wiping) return false; // the account is being erased (§4.4)
    // Merge concurrent calls: if an upload is already running, just await it.
    final inFlight = _uploadPreKeysInFlight;
    if (inFlight != null) {
      debugPrint('[SignalSessionManager] uploadPreKeys merged with in-flight upload');
      return inFlight;
    }
    return _upload();
  }

  /// One upload at a time: two would make two signed prekeys and leave the
  /// server advertising one of them by chance (INV-1).
  Future<bool> _upload({bool oneTimePreKeys = true}) async {
    final running = _uploadPreKeysInFlight;
    if (running != null) return running;
    final future = _uploadPreKeysInFlight = _doUploadPreKeys(oneTimePreKeys: oneTimePreKeys);
    try {
      return await future;
    } finally {
      _uploadPreKeysInFlight = null;
    }
  }

  Future<bool> _doUploadPreKeys({bool oneTimePreKeys = true}) async {
    await _signal.load();
    await _ensureLocalIdentity();

    // B-2: the upload always carries the Signal Ed25519 key AND our binding
    // over (deviceId, IK, Ed). Minted BEFORE any prekey is made, so a device
    // that is not ready makes none.
    final binding = await refreshLocalIdentityBinding();
    if (binding == null) {
      debugPrint('[SignalSessionManager] prekey upload: no identity binding '
          'yet (no deviceId) — nothing sent');
      return false;
    }

    // INV-2 (persist-before-advertise): the private keys are in the store when
    // these return, or they throw. A signed prekey the server never took and
    // a refused batch are sent again; a batch without an answer stays and a
    // new one is made, as the server may be handing the old one out. The ids
    // are taken before the keys are made, so no id names two keys.
    var signedPreKey = _signal.signedPreKeyToSendAgain;
    if (signedPreKey == null) {
      final id = await _nextSignedPreKeyId();
      await _secureStorage.write(_nextSignedPreKeyIdKey, (id + 1).toString());
      signedPreKey = await _signal.generateSignedPreKey(id);
    }
    OneTimePreKeyBatch? batch;
    if (oneTimePreKeys) {
      batch = _signal.oneTimePreKeysToSendAgain;
      if (batch == null) {
        final startId = await _nextPreKeyId();
        await _secureStorage.write(_nextPreKeyIdKey, (startId + preKeyBatchSize).toString());
        batch = await _signal.generateOneTimePreKeys(startId, preKeyBatchSize);
      }
    }
    if (_wiping) return false;

    final signedPreKeyId = signedPreKey['keyId'] as int;
    Future<void> answered(bool accepted) async {
      try {
        await _signal.preKeysAnswered(signedPreKeyId: signedPreKeyId, batch: batch?.id, accepted: accepted);
      } catch (e) {
        // Not recorded: they count as not answered and are sent again.
        debugPrint('[SignalSessionManager] prekey answer not recorded: ${errorLabel(e)}');
      }
    }

    try {
      final response = await _apiClient.post<dynamic>(
        ApiEndpoints.preKeys,
        data: {
          'identityKey': _encodeBytes(binding.identityKey),
          'identityKeyEd25519': _encodeBytes(binding.ed25519),
          'identityBinding': binding.wire.toWireJson(),
          'registrationId': _signal.registrationId ?? 0,
          'signedPreKey': {
            'keyId': signedPreKeyId,
            'publicKey': _encodeBytes(signedPreKey['publicKey'] as Uint8List),
            'signature': _encodeBytes(signedPreKey['signature'] as Uint8List),
          },
          'oneTimePreKeys': [
            for (final k in batch?.keys ?? const <Map<String, dynamic>>[])
              {'keyId': k['keyId'], 'publicKey': _encodeBytes(k['publicKey'] as Uint8List)},
          ],
        },
      );
      _logBindingAcceptance(response.data);
    } on DioException catch (e) {
      // 4xx: the server did not take them. Anything else says nothing.
      final status = e.response?.statusCode ?? 0;
      if (status >= 400 && status < 500 && status != 408) await answered(false);
      debugPrint('[SignalSessionManager] prekey upload failed: ${errorLabel(e)}');
      rethrow;
    }
    await answered(true);
    debugPrint('[SignalSessionManager] uploaded a signed prekey and ${batch?.keys.length ?? 0} one-time prekeys');
    return true;
  }

  /// A refill, a re-arm or an upload that only the server's word calls for:
  /// once in ten minutes, so a server cannot have this device make keys on end —
  /// in one minute when the last did not get through.
  static const Duration _serverDrivenEvery = Duration(minutes: 10);
  static const Duration _serverDrivenAgain = Duration(minutes: 1);
  Duration _serverDrivenWait = _serverDrivenEvery;
  final Stopwatch _sinceServerDriven = Stopwatch();

  bool _takeServerDrivenUpload() {
    if (_sinceServerDriven.isRunning && _sinceServerDriven.elapsed < _serverDrivenWait) {
      debugPrint('[SignalSessionManager] prekeys were sent a short while ago — not again yet');
      return false;
    }
    _sinceServerDriven
      ..reset()
      ..start();
    return true;
  }

  /// Called when the server notifies us that pre-keys are running low.
  Future<void> handlePreKeysLow(int remaining) async {
    debugPrint(
        '[SignalSessionManager] Pre-keys low: $remaining remaining, generating more');
    if (remaining < preKeyLowThreshold) {
      await _refillPreKeys();
    }
  }

  Future<void> _refillPreKeys() async {
    if (_uploadPreKeysInFlight == null && !_takeServerDrivenUpload()) return;
    _serverDrivenWait = _serverDrivenAgain;
    if (await uploadPreKeys()) _serverDrivenWait = _serverDrivenEvery;
  }

  /// Check remaining pre-key count on server and replenish if below threshold.
  /// Server endpoint: GET /api/v2/keys/prekey-count
  /// Server returns: { count: int }
  Future<void> checkPreKeyCount() => _checkCount();

  /// Returns whether the server answered.
  Future<bool> _checkCount() async {
    // Race guard: if restoreIdentity or another caller is currently uploading
    // prekeys, the server's count is still stale (upload hasn't landed yet).
    // Skip this check entirely — the in-flight upload will satisfy both the
    // count and the Ed25519 key requirements.
    if (_uploadPreKeysInFlight != null) {
      debugPrint('[SignalSessionManager] checkPreKeyCount skipped — '
          'full upload already in-flight');
      return false;
    }
    try {
      final response = await _apiClient.get<Map<String, dynamic>>(
        ApiEndpoints.preKeyCount,
      );
      final remaining = response.data?['count'] as int? ?? 0;
      final hasEd25519 = response.data?['hasEd25519'] as bool? ?? false;
      // H1: record the account-wide max binding epoch BEFORE any upload below
      // mints a binding, so a restore never signs below it.
      await _identityManager.recordAccountMaxBindingEpoch(
          response.data?['accountMaxIdentityBindingEpoch'],
          proof: response.data?['accountMaxIdentityBinding']);
      debugPrint(
          '[SignalSessionManager] Server has $remaining pre-keys remaining, '
          'hasEd25519=$hasEd25519');
      // SC-38 (§1.3-1): a count of 0 is refilled like any low count — it no
      // longer deletes sessions. Anyone could empty the count by fetching our
      // bundle; a server DB reset shows as 404 (refresh 403 → login), not 0.
      // One case still means our sessions are stale: this device was pushed
      // out by another and came back — its row is new, so the server says it
      // has no identity binding AND no one-time prekeys. Only the account's
      // JWT or account-key signature writes a binding, so nobody else can
      // produce that state. Then the sessions are archived once, until the
      // server reports a binding again (no re-archiving of sessions made in
      // between). A missing or null field is "unknown", never false.
      final hasBinding = response.data?['hasIdentityBinding'];
      if (hasBinding == false && remaining == 0) {
        if (await _secureStorage.read(_displacedArchiveDoneKey) == null) {
          final archived = await _signal.archiveAllSessions();
          _recipientDeviceIds.clear();
          await _secureStorage.write(_displacedArchiveDoneKey, '1');
          debugPrint('[SignalSessionManager] new device row (no binding, no '
              'prekeys) — archived sessions with $archived peer devices');
        }
      } else if (hasBinding == true) {
        await _secureStorage.delete(_displacedArchiveDoneKey);
      }
      // If a full upload is needed (missing Ed25519), do ONLY that — it
      // already uploads 100 one-time prekeys.
      if (!hasEd25519 && _signal.verifyKey != null) {
        debugPrint('[SignalSessionManager] Server missing Ed25519 key — triggering full upload');
        await _refillPreKeys();
        return true;
      }
      if (remaining < preKeyLowThreshold) {
        // The replenish body carries the binding — server state is now ours.
        await _refillPreKeys();
        return true;
      }
      // B-2 server-side self-check (no local "uploaded" flag: a server-side
      // delete or DB restore must be detectable). Old servers omit the field.
      await selfCheckIdentityBinding(response.data);
      return true;
    } catch (e) {
      // Non-fatal: we'll check again later
      debugPrint('[SignalSessionManager] Could not check pre-key count: ${errorLabel(e)}');
      return false;
    }
  }

  // ---------------------------------------------------------------------------
  // B-2 Identity Binding v1 — local binding + server self-check
  // ---------------------------------------------------------------------------

  /// Mint (or reuse) our Identity Binding over (deviceId, X25519 IK, Signal
  /// Ed25519) and install it into the Signal layer for type-2 embedding.
  /// Returns null when the inputs are not available yet (pre-auth: no
  /// deviceId; no identity keys). [minEpochExclusive] forces a fresh epoch
  /// above a value the server already holds.
  Future<LocalIdentityBinding?> refreshLocalIdentityBinding({
    int? minEpochExclusive,
  }) async {
    final deviceId = await _secureStorage.read(_deviceIdKey);
    if (deviceId == null || !IdentityBindingV1.isValidDeviceId(deviceId)) {
      return null;
    }
    final ik = await _identityManager.getSignalPublicKey();
    final edKey = _signal.verifyKey ?? await _identityManager.getSignalVerifyKey();
    if (ik == null || edKey == null || ik.length != 32 || edKey.length != 32) {
      return null;
    }
    final binding = await _identityManager.currentIdentityBinding(
      deviceId: deviceId,
      identityKey: ik,
      ed25519: edKey,
      minEpochExclusive: minEpochExclusive,
    );
    _signal.setLocalIdentityBinding(binding);
    return binding;
  }

  /// M3: at most one corrective action (re-sign or full upload) per app
  /// session, so a server that keeps refusing can never cause a loop.
  bool _bindingRepairAttempted = false;

  /// Reject reasons that a fresh epoch can fix.
  static const Set<String> _resignReasons = {'epoch_regression', 'epoch_range'};

  /// Reject reasons that mean the server's device row lacks / disagrees with
  /// our keys — a full prekey upload (IK + Ed + binding) repairs them.
  static const Set<String> _fullUploadReasons = {
    'missing_keys',
    'keys',
    'signature',
  };

  /// Compare the server's `hasIdentityBinding` / `identityBindingEpoch`
  /// (from GET /keys/prekey-count) with our binding and repair through
  /// PUT /keys/identity-binding when missing or different. No-op on servers
  /// that predate B-2 (field absent). Never throws.
  ///
  /// M3 recovery when the PUT is soft-rejected (`bindingAccepted:false` +
  /// `bindingRejectReason`), or when it was accepted but the server still
  /// reports no binding:
  ///  - epoch_regression / epoch_range → re-sign with a fresh epoch, PUT once
  ///  - missing_keys / keys / signature, or "still no binding" → one full
  ///    uploadPreKeys() (IK + Ed + binding in a single row update)
  ///  - anything else → logged only (a client/server format disagreement a
  ///    retry cannot fix).
  Future<void> selfCheckIdentityBinding(Map<String, dynamic>? countData) async {
    try {
      if (countData == null) return;
      // H1: learn the account-wide max epoch before minting anything.
      await _identityManager.recordAccountMaxBindingEpoch(
          countData['accountMaxIdentityBindingEpoch'],
          proof: countData['accountMaxIdentityBinding']);
      if (countData['hasIdentityBinding'] is! bool) {
        return; // pre-B-2 server
      }
      final hasBinding = countData['hasIdentityBinding'] as bool;
      final serverEpoch = IdentityBindingV1.parseEpoch(
          countData['identityBindingEpoch'] is String
              ? countData['identityBindingEpoch'] as String
              : null);
      var binding = await refreshLocalIdentityBinding();
      if (binding == null) return;
      if (hasBinding && serverEpoch == binding.epoch) {
        await _bindingAnswered(refused: false);
        return;
      }
      if (await _bindingRefusedLately()) return;
      final verified = await _identityManager.accountMaxBindingEpoch();
      if (hasBinding &&
          serverEpoch != null &&
          serverEpoch > binding.epoch &&
          (serverEpoch <= (verified ?? -1) || IdentityManager.plausibleEpoch(serverEpoch))) {
        // The server holds a newer epoch than our stored binding (e.g. our
        // local copy was lost). Re-sign above it so the server accepts it. An
        // epoch nobody could have signed is ignored (P-06).
        binding = await refreshLocalIdentityBinding(
            minEpochExclusive: serverEpoch);
        if (binding == null) return;
      }
      debugPrint('[SignalSessionManager] identity binding missing/stale on '
          'server — PUT /keys/identity-binding');
      var data = await _putIdentityBinding(binding);
      if (_bindingRepairAttempted) {
        final refused = data is Map && data['bindingAccepted'] == false;
        if (!refused || _resignReasons.contains(data['bindingRejectReason'])) {
          await _bindingAnswered(refused: refused);
        }
        return;
      }

      if (data is Map && data['bindingAccepted'] == false) {
        final reason = data['bindingRejectReason']?.toString() ?? '';
        if (_resignReasons.contains(reason)) {
          _bindingRepairAttempted = true;
          debugPrint('[SignalSessionManager] binding rejected ($reason) — '
              're-signing with a fresh epoch (once)');
          final fresh = await refreshLocalIdentityBinding(
              minEpochExclusive: binding.epoch);
          if (fresh != null) {
            final again = await _putIdentityBinding(fresh);
            await _bindingAnswered(refused: again is Map && again['bindingAccepted'] == false);
          }
          return;
        }
        if (_fullUploadReasons.contains(reason)) {
          _bindingRepairAttempted = true;
          debugPrint('[SignalSessionManager] binding rejected ($reason) — '
              'falling back to a full prekey upload (once)');
          await uploadPreKeys();
          return;
        }
        debugPrint('[SignalSessionManager] binding rejected ($reason) — '
            'not retryable from the client');
        return;
      }
      await _bindingAnswered(refused: false);

      // Accepted (or old server without the flag): confirm the server now
      // reports a binding; if not, one full upload.
      final confirm = await _apiClient.get<Map<String, dynamic>>(
        ApiEndpoints.preKeyCount,
      );
      data = confirm.data;
      if (data is Map && data['hasIdentityBinding'] == false) {
        _bindingRepairAttempted = true;
        debugPrint('[SignalSessionManager] server still reports no binding '
            'after PUT — falling back to a full prekey upload (once)');
        await uploadPreKeys();
      }
    } catch (e) {
      debugPrint('[SignalSessionManager] identity binding self-check failed '
          '(non-fatal): ${errorLabel(e)}');
    }
  }

  /// The server refused this device's binding for its epoch although it was
  /// signed anew: it names an epoch this account never signed (P-06). Tried
  /// again once a day; the settings show it.
  final ValueNotifier<bool> identityUpdateRefused = ValueNotifier(false);

  Future<void> _bindingAnswered({required bool refused}) async {
    identityUpdateRefused.value = refused;
    if (refused) {
      await _secureStorage.write(_bindingRefusedAtKey, '${DateTime.now().millisecondsSinceEpoch}');
    } else if (await _secureStorage.read(_bindingRefusedAtKey) != null) {
      await _secureStorage.delete(_bindingRefusedAtKey);
    }
  }

  Future<bool> _bindingRefusedLately() async {
    final at = int.tryParse(await _secureStorage.read(_bindingRefusedAtKey) ?? '');
    if (at == null) return false;
    identityUpdateRefused.value = true;
    final age = DateTime.now().millisecondsSinceEpoch - at;
    return age >= 0 && age < const Duration(days: 1).inMilliseconds;
  }

  /// PUT /keys/identity-binding for [binding]; returns the response body.
  Future<Object?> _putIdentityBinding(LocalIdentityBinding binding) async {
    final resp = await _apiClient.put<dynamic>(
      ApiEndpoints.identityBinding,
      data: {
        'deviceId': binding.deviceId,
        'identityKey': _encodeBytes(binding.identityKey),
        'identityKeyEd25519': _encodeBytes(binding.ed25519),
        'identityBinding': binding.wire.toWireJson(),
      },
    );
    _logBindingAcceptance(resp.data);
    final data = resp.data;
    if (data is Map) {
      await _identityManager.recordAccountMaxBindingEpoch(
          data['accountMaxIdentityBindingEpoch'],
          proof: data['accountMaxIdentityBinding']);
    }
    return data;
  }

  /// Log (never the values) when the server soft-rejected our binding.
  void _logBindingAcceptance(Object? data) {
    if (data is Map && data['bindingAccepted'] == false) {
      debugPrint('[SignalSessionManager] server reported bindingAccepted=false '
          '(${data['bindingRejectReason']}) — re-checked by the prekey-count '
          'self-check');
    }
  }

  /// SPK self-heal (2026-08-05): reconcile our LOCAL signed-prekey private store
  /// against the signed prekey the server currently advertises to peers, and
  /// re-arm iff we lack the private key for it.
  ///
  /// Root cause it heals: a device can end up with an empty/torn local store
  /// while the server still advertises its signed prekey (e.g. a replenish that
  /// POSTed a fresh SPK without persisting, or a fresh-install save that no-op'd
  /// before the store key existed). Peers then fetch that SPK and X3DH-encrypt
  /// their first message to it; the receiver's `_receiveSession` cannot find the
  /// private key → "Signed prekey not found" → the (sealed) message dead-letters
  /// silently. `checkPreKeyCount` never catches this because it only inspects the
  /// server-side OPK count, never the local↔server SPK match.
  ///
  /// Safety (design INV-3):
  ///  - Compare by PUBLIC KEY, not id — a same-id/different-key collision (from a
  ///    prior race) still re-arms.
  ///  - Rotate ONLY on a self-originated mismatch: the advertised id must be
  ///    below our secure-storage `nextSignedPreKeyId` counter (which survives a
  ///    session-store loss). A hostile server advertising an id we never minted
  ///    is refused — it cannot force perpetual rotation (which would break
  ///    in-flight X3DH).
  ///  - Re-arm delegates to the guarded [uploadPreKeys] (persist-before-advertise
  ///    + `_uploadPreKeysInFlight` mutex inherited for free).
  Future<void> reconcileSignedPreKey() async {
    // Don't fight an in-flight upload — it will leave us matched.
    if (_uploadPreKeysInFlight != null) {
      debugPrint('[SignalSessionManager] reconcileSignedPreKey skipped — '
          'prekey upload already in-flight');
      return;
    }
    try {
      final response = await _apiClient.get<Map<String, dynamic>>(
        ApiEndpoints.preKeyCount,
      );
      final advertisedId = response.data?['signedPreKeyId'] as int?;
      final advertisedPubB64 = response.data?['signedPreKey'] as String?;

      // Old server (advertised SPK not returned): fall back to the fully-empty
      // signal only — it's all we can safely detect.
      if (advertisedId == null || advertisedPubB64 == null) {
        if (!_signal.hasAnySignedPreKey) {
          debugPrint('[SignalSessionManager] reconcileSignedPreKey: local SPK '
              'store empty (old-server fallback) — re-arming');
          await _refillPreKeys();
        }
        return;
      }

      // Already hold the exact advertised public key → strict no-op (INV-3).
      final localPub = _signal.signedPreKeyPublicKey(advertisedId);
      final advertisedPub = _decodeBytes(advertisedPubB64);
      if (localPub != null && _bytesEqual(localPub, advertisedPub)) {
        return;
      }

      // Anti-churn (INV-3): only re-arm for an id we plausibly generated. The
      // counter lives in secure storage and survives session-store loss, so a
      // genuine self-heal has advertisedId < nextId. An id >= our counter was
      // never minted by us → a hostile/desynced server → refuse to rotate.
      final nextId = await _nextSignedPreKeyId();
      if (advertisedId >= nextId) {
        // Edge case (uncommon): if BOTH the session store AND the secure-storage
        // counter were lost, nextId falls back to 1, so a legitimately-ours
        // SPK #1 would be refused here. In practice the counter lives in
        // Keychain/Keystore and survives a session-store file loss (the Kara
        // case), so this only bites a near-total secure-storage wipe — which the
        // initialize() "missing identity/seed" path already treats as a fresh
        // install + full upload. Logged (not force-rotated) so it stays visible
        // rather than becoming a silent refusal.
        debugPrint('[SignalSessionManager] reconcileSignedPreKey: server '
            'advertises SPK #$advertisedId >= local counter #$nextId — not '
            'self-originated, refusing to rotate');
        return;
      }

      debugPrint('[SignalSessionManager] reconcileSignedPreKey: local store '
          'lacks advertised SPK #$advertisedId public key — re-arming (self-heal)');
      await _refillPreKeys();
    } catch (e) {
      debugPrint('[SignalSessionManager] reconcileSignedPreKey failed '
          '(non-fatal): ${errorLabel(e)}');
    }
  }

  // ---------------------------------------------------------------------------
  // Session Establishment
  // ---------------------------------------------------------------------------

  /// Ensure we have an active session with [recipientSnowchatId].
  /// If no session exists, fetch the recipient's pre-key bundle from the
  /// server and establish a new session via X3DH.
  ///
  /// Server endpoint: GET /api/v2/keys/prekeys/:snowchatId
  /// Server returns: { devices: [{ deviceId, identityKey, registrationId,
  ///                    signedPreKey: { keyId, publicKey, signature },
  ///                    oneTimePreKey: { keyId, publicKey } | null }] }
  /// Maximum retries when recipient's prekey bundle is not yet available.
  /// After DB reset, the recipient may still be uploading prekeys.
  static const _ensureSessionMaxRetries = 3;
  static const _ensureSessionRetryDelays = [
    Duration(seconds: 2),
    Duration(seconds: 4),
    Duration(seconds: 8),
  ];

  Future<void> ensureSession(String recipientSnowchatId) async {
    assert(
      recipientSnowchatId.length == 36 &&
          recipientSnowchatId.startsWith('snow'),
      'Invalid SnowChat ID: ${logRef(recipientSnowchatId)}',
    );

    // Check local session store first (fast path)
    if (await _hasActiveSession(recipientSnowchatId)) return;

    // B-2: fail fast — without a network call or OPK consumption — for a
    // peer we just hard-rejected.
    await _throwIfIdentityBlocked(recipientSnowchatId);

    // B-2 M4: admit the peer from the NON-consuming identity directory first.
    // A forged / downgraded / replayed / missing identity binding is refused
    // here, before the bundle endpoint pops a one-time prekey. Null → the
    // directory knows no such user (404): the bundle path decides (it retries
    // a 404 while the peer is still uploading keys).
    final preAdmittedDevice = await _admitFromDirectory(recipientSnowchatId);
    await _sessionFromBundle(recipientSnowchatId, preAdmittedDevice);
  }

  /// Whether a session with [snowId] is active on the device this manager
  /// last used for it.
  Future<bool> _hasActiveSession(String snowId) async {
    final cachedDeviceId = _recipientDeviceIds[snowId];
    return cachedDeviceId != null &&
        await _signal.hasSession(snowId, cachedDeviceId);
  }

  /// [_preAdmit], remembering a refused identity for the cooldown.
  Future<String?> _admitFromDirectory(String snowId) async {
    try {
      return await _preAdmit(snowId);
    } on IdentityBindingInvalidException catch (e) {
      _identityRejections[snowId] = (at: DateTime.now(), error: e);
      rethrow;
    }
  }

  /// Fetch [recipientSnowchatId]'s pre-key bundle and set up a session with
  /// the device the directory admitted ([preAdmittedDevice]), else the best
  /// validly bound one.
  Future<void> _sessionFromBundle(
    String recipientSnowchatId,
    String? preAdmittedDevice,
  ) async {
    // Fetch recipient's pre-key bundle from server — retry on 404
    // (recipient may still be uploading prekeys after DB reset/restore)
    for (var attempt = 0; attempt <= _ensureSessionMaxRetries; attempt++) {
      try {
        final response = await _apiClient.post<Map<String, dynamic>>(
          ApiEndpoints.preKeysFetch,
          data: {'snowchatId': recipientSnowchatId},
        );

        final data = response.data;
        if (data == null) {
          throw SignalProtocolException(
            'No pre-key bundle available for ${logRef(recipientSnowchatId)}',
          );
        }

        final devices = data['devices'] as List<dynamic>?;
        if (devices == null || devices.isEmpty) {
          throw SignalProtocolException(
            'No devices found for ${logRef(recipientSnowchatId)}',
          );
        }

        // B-2: pick ONE device — the one admitted from the directory (M4),
        // else the highest-epoch validly-bound one (a bundle with no binding
        // is refused by createSession). createSession re-verifies the bundle's
        // own binding, so a bundle that drifted from the directory between the
        // two requests is still judged on its own merits.
        final selected = await _selectBundleDevice(
          recipientSnowchatId,
          data['accountPublicKey'],
          devices,
          preferDeviceId: preAdmittedDevice,
        );
        final device = selected.device;
        final deviceId = device['deviceId'] as String;

        _recipientDeviceIds[recipientSnowchatId] = deviceId;

        // Does nothing when a session was made meanwhile.
        await _establishSession(
          recipientSnowchatId,
          deviceId,
          device,
          accountPublicKey: selected.accountPublicKey,
        );
        return; // Success — exit retry loop
      } on IdentityBindingInvalidException catch (e) {
        _identityRejections[recipientSnowchatId] =
            (at: DateTime.now(), error: e);
        rethrow; // never retried
      } on DioException catch (e) {
        // QA-25: the account does not exist (deleted or suspended) — no key
        // upload is coming, so nothing to wait for.
        if (isAccountNotFoundResponse(e)) {
          debugPrint('[SignalSessionManager] no such account: '
              '${logRef(recipientSnowchatId)}');
          throw const RecipientAccountNotFound();
        }
        if (!await _retryBundle(e, attempt, recipientSnowchatId)) rethrow;
      } catch (e) {
        if (!await _retryBundle(e, attempt, recipientSnowchatId)) rethrow;
      }
    }
  }

  /// Whether a failed bundle fetch ([e], attempt [attempt]) is tried again — a
  /// 404 of a peer that may still be uploading its keys — after its wait.
  Future<bool> _retryBundle(Object e, int attempt, String recipientSnowchatId) async {
    if (isDeviceFailure(e)) return false;
    final is404 = e.toString().contains('404') ||
        e.toString().contains('DEVICE_NOT_FOUND') ||
        e.toString().contains('No devices');

    if (is404 && attempt < _ensureSessionMaxRetries) {
      debugPrint(
          '[SignalSessionManager] Prekey bundle not ready for '
          '${logRef(recipientSnowchatId)}, retry ${attempt + 1}/$_ensureSessionMaxRetries '
          'in ${_ensureSessionRetryDelays[attempt].inSeconds}s');
      await Future.delayed(_ensureSessionRetryDelays[attempt]);
      return true;
    }
    debugPrint(
        '[SignalSessionManager] Failed to ensure session with '
        '${logRef(recipientSnowchatId)} after ${attempt + 1} attempts: ${errorLabel(e)}');
    return false;
  }

  /// B-2: throw (without network) when [snowId] is in the hard-rejection
  /// cooldown.
  Future<void> _throwIfIdentityBlocked(String snowId) async {
    final rejected = _identityRejections[snowId];
    if (rejected == null) return;
    if (DateTime.now().difference(rejected.at) < _identityRejectionCooldown) {
      throw rejected.error;
    }
    _identityRejections.remove(snowId);
  }

  /// M4: non-consuming pre-admission. Returns the admitted deviceId, or null
  /// when the directory answers 404 (no such user yet — the bundle path's
  /// own 404 retry and admission decide). Typed identity failures propagate;
  /// other network errors surface as a transient SignalProtocolException (no
  /// bundle fetched).
  Future<String?> _preAdmit(String snowId) async {
    final store = _identityStore;
    final RemoteIdentityDirectory dir;
    try {
      dir = await fetchIdentityDirectory(snowId);
    } on DioException catch (e) {
      if (e.response?.statusCode == 404) return null;
      throw SignalProtocolException(
          'Identity directory unavailable for ${logRef(snowId)} (transient): '
          '${e.type.name}');
    }
    if (dir.devices.isEmpty) {
      throw SignalProtocolException('No devices found for ${logRef(snowId)}');
    }
    final r = await IdentityAdmission(store)
        .admitDirectory(snowId: snowId, directory: dir);
    return r?.device.deviceId;
  }

  /// Look [snowId] up in the identity directory and admit what it shows —
  /// a newer binding replaces the one this device holds — then put aside
  /// every session that does not match the identity now bound (the peer
  /// reinstalled, or registered again with its recovery phrase). The next
  /// message to the peer then starts a session with its current identity
  /// instead of being sealed to one nobody holds any more: a sealed message
  /// to an identity the peer no longer has cannot be opened, and the peer
  /// cannot even tell who sent it (so no retry can be asked for).
  ///
  /// Then make sure a session with that identity exists ([ensureSession]),
  /// with the same directory answer: the directory is asked once (before,
  /// a group invite asked it twice — P5.5).
  ///
  /// For a first message after a long while that must not be lost (a group
  /// invite, a contact notice). Throws like [ensureSession] does: an
  /// identity that is refused or awaits re-verification, or a directory that
  /// cannot be reached.
  Future<void> ensureFreshSession(String snowId) async {
    await _throwIfIdentityBlocked(snowId);
    final admittedDevice = await _admitFromDirectory(snowId);
    final purged = await _signal.enforceBoundSessions(snowId);
    if (purged > 0) _recipientDeviceIds.remove(snowId);
    if (await _hasActiveSession(snowId)) return;
    // A session with the device the directory admitted is the one the
    // bundle path would pick (it prefers that device): no bundle is fetched.
    if (admittedDevice != null &&
        await _signal.hasSession(snowId, admittedDevice)) {
      _recipientDeviceIds[snowId] = admittedDevice;
      return;
    }
    await _sessionFromBundle(snowId, admittedDevice);
  }

  /// Clear the hard-rejection memo for [snowId] (verify screen re-check).
  void clearIdentityRejection(String snowId) {
    _identityRejections.remove(snowId);
  }

  /// B-2 device selection over a raw bundle `devices` list.
  Future<({Map<String, dynamic> device, Uint8List? accountPublicKey})>
      _selectBundleDevice(
    String snowId,
    Object? rawAccountKey,
    List<dynamic> devices, {
    String? preferDeviceId,
  }) async {
    final maps = devices.map((d) => Map<String, dynamic>.from(d as Map)).toList();
    if (preferDeviceId != null) {
      final store = _identityStore;
      Uint8List? account =
          IdentityBindingV1.parseAccountKeyHex(rawAccountKey as String?);
      account ??= (await store.get(snowId))?.accountPublicKey;
      for (final m in maps) {
        if (m['deviceId'] == preferDeviceId) {
          return (device: m, accountPublicKey: account);
        }
      }
      // The admitted device is not in the bundle (peer re-registered between
      // the requests) → treat as not-ready so the retry loop refetches.
      throw SignalProtocolException('No devices found for ${logRef(snowId)}');
    }
    final store = _identityStore;
    Uint8List? account =
        IdentityBindingV1.parseAccountKeyHex(rawAccountKey as String?);
    account ??= (await store.get(snowId))?.accountPublicKey;
    final parsed = <RemoteDeviceIdentity>[];
    for (var i = 0; i < maps.length; i++) {
      final r = _parseDeviceIdentity(maps[i], i);
      if (r != null) parsed.add(r);
    }
    final pick = IdentityAdmission(store).selectDevice(
      snowId: snowId,
      accountPublicKey: account,
      devices: parsed,
    );
    if (pick == null) {
      throw SignalProtocolException('No devices found for ${logRef(snowId)}');
    }
    return (device: maps[pick.index], accountPublicKey: account);
  }

  /// Parse one device entry (bundle or identity directory). Returns null when
  /// the entry has no usable deviceId / identity key.
  RemoteDeviceIdentity? _parseDeviceIdentity(Map<String, dynamic> raw, int index) {
    final deviceId = raw['deviceId'];
    final ikRaw = raw['identityKey'];
    if (deviceId is! String || ikRaw == null) return null;
    try {
      final ik = _safeDecodeKey(ikRaw);
      final edRaw = raw['identityKeyEd25519'];
      final edKey = edRaw == null ? null : _safeDecodeKey(edRaw);
      final rawBinding = raw['identityBinding'];
      final binding =
          rawBinding == null ? null : IdentityBinding.tryParseWire(rawBinding);
      return RemoteDeviceIdentity(
        deviceId: deviceId,
        identityKey: ik,
        ed25519: (edKey != null && edKey.length == 32) ? edKey : null,
        binding: binding,
        bindingUnparseable: rawBinding != null && binding == null,
        index: index,
      );
    } catch (_) {
      return null;
    }
  }

  /// Get the cached device ID for a recipient.
  ///
  /// Phase 8.7 Bug A: the previous implementation silently fell back to the
  /// placeholder string 'primary' on cache miss. That caused the sender to
  /// store/encrypt under session key `(recipient, 'primary')` while the
  /// recipient stored under their real device UUID — permanent decrypt
  /// failure. Callers MUST invoke [ensureSession] (followed by
  /// [hasDeviceIdFor] verification) before calling this method.
  Future<String> getDeviceIdForRecipient(String recipientSnowchatId) async {
    final cached = _recipientDeviceIds[recipientSnowchatId];
    if (cached == null) {
      throw StateError(
        'getDeviceIdForRecipient: no cached deviceId for '
        '${logRef(recipientSnowchatId)}. Caller must invoke ensureSession() first.',
      );
    }
    return cached;
  }

  /// Phase 8.7 Bug A helper: check whether the device-id cache is populated
  /// for the given recipient. Use after [ensureSession] to detect
  /// stragglers that need an individual [ensureSession] retry before sending.
  bool hasDeviceIdFor(String recipientSnowchatId) =>
      _recipientDeviceIds.containsKey(recipientSnowchatId);

  /// Phase 8.7 Bug A helper for the receive path.
  ///
  /// Returns the cached deviceId if present, otherwise the deviceId carried
  /// by the incoming envelope. B-2: this NO LONGER writes the cache — an
  /// unverified envelope must not be able to steer our outbound device
  /// selection. [decrypt] caches the deviceId only after a verified decrypt.
  /// Throws [StateError] only when both the cache and the incoming hint are
  /// missing (a real bug condition).
  String peekDeviceIdForIncoming(
    String senderSnowchatId,
    String? incomingDeviceId,
  ) {
    final cached = _recipientDeviceIds[senderSnowchatId];
    if (cached != null) return cached;
    if (incomingDeviceId != null && incomingDeviceId.isNotEmpty) {
      return incomingDeviceId;
    }
    throw StateError(
      'peekDeviceIdForIncoming: no cached deviceId for ${logRef(senderSnowchatId)} '
      'and the incoming envelope did not provide one.',
    );
  }

  /// The peer stated that its sessions are gone (a reinstall — group
  /// protocol v2 `member_reset`, which only the account itself can sign):
  /// archive ours with it, whatever device they were with, and forget which
  /// device it used. Nothing is fetched and nothing is sent: the next
  /// message to the peer finds no session, fetches the peer's current
  /// prekey bundle and starts a new one. Archived sessions still open what
  /// was in flight.
  ///
  /// In the store when this returns; before [initialize] too — the Signal
  /// layer reads its state first. Throws the device failure when it is not:
  /// the caller then tries again (a member notice is handled again later).
  Future<void> archivePeerSessions(String snowId) async {
    _recipientDeviceIds.remove(snowId);
    await _signal.archiveSessionsOf(snowId);
  }

  /// What a build up to 1031 recorded and never applied.
  Future<void> _applyOldPendingArchives() async {
    final raw = await _secureStorage.read(_pendingArchivesKey);
    if (raw == null) return;
    Object? peers;
    try {
      peers = jsonDecode(raw);
    } on FormatException {
      // Nothing to apply.
    }
    for (final peer in (peers is List ? peers : const []).whereType<String>()) {
      await archivePeerSessions(peer);
    }
    await _secureStorage.delete(_pendingArchivesKey);
  }

  /// Sends the sealed session_reset control to a peer after
  /// [archiveAndResetSession] re-established the session; true when it was
  /// sent. Set by providers.dart to EncryptedMessageHandler.sendSealedSessionReset
  /// (the handler owns the Sealed Sender path). Null: no notice is sent.
  Future<bool> Function(String snowId)? sessionResetNotifier;

  /// Phase 10 Mechanism 0: Archive the stale session and re-establish via X3DH.
  ///
  /// Unlike the previous hard-delete approach, this method **archives** the
  /// existing session(s) before creating a new one. Archived sessions are kept
  /// for 1 hour (Signal pattern) so that in-flight messages encrypted under
  /// the old ratchet can still be decrypted.
  ///
  /// Rate limited: same peer can only be reset once per 5 minutes to prevent
  /// rapid-fire reset loops (e.g. both peers resetting simultaneously).
  ///
  /// Atomicity: the archive is in the store BEFORE ensureSession() fetches the
  /// prekey bundle and runs X3DH. Even if ensureSession() fails, the old
  /// sessions are safely archived. A store that could not be written ends the
  /// reset there (it throws), and no cooldown starts.
  ///
  /// Triggered after repeated `SignalProtocolException` decrypt failures
  /// indicate the local Double Ratchet state has diverged from the peer
  /// (typically due to dropped chain hops, multi-device skew, or restored
  /// session stores).
  ///
  /// The peer learns of the new session from a sealed session_reset control
  /// ([sessionResetNotifier]) or, failing that, from the next outbound
  /// message (a prekey message either way).
  /// Returns true when the reset ran, false when the cooldown skipped it
  /// (SC-43 §2.5-4: a caller sends no retry receipt then). The cooldown is
  /// recorded when a reset STARTS — a reset whose bundle fetch fails is not
  /// retried (and does not fetch the bundle again) inside the cooldown.
  Future<bool> archiveAndResetSession(
    String snowId, {
    bool force = false,
    bool notifyPeer = true,
  }) async {
    // Rate limit check: skip if last reset for this peer was < 5 min ago.
    // [force]=true bypasses the cooldown — used by the retry_handler path
    // (2026-04-24 deadlock fix) where the peer explicitly asked for a resend,
    // meaning the current session is definitively broken and deferring the
    // reset only extends the deadlock.
    if (!force) {
      final lastReset = _lastResetTimestamps[snowId];
      if (lastReset != null) {
        final elapsed = DateTime.now().difference(lastReset);
        if (elapsed < _resetCooldown) {
          debugPrint('[SignalSessionManager] archiveAndResetSession SKIPPED '
              'for ${logRef(snowId)} — last reset ${elapsed.inSeconds}s ago '
              '(cooldown: ${_resetCooldown.inSeconds}s)');
          return false;
        }
      }
    } else {
      debugPrint('[SignalSessionManager] archiveAndResetSession FORCED '
          'for ${logRef(snowId)} — bypassing cooldown');
    }
    _lastResetTimestamps[snowId] = DateTime.now();

    // B-2: a peer we hard-rejected or that awaits re-verification cannot be
    // re-established — fail before archiving the current session (the reset
    // would only tear down state and then throw anyway).
    await _throwIfIdentityBlocked(snowId);

    // Step 1: archive the sessions with every device of the peer (NOT delete)
    // — in the store before anything is fetched.
    debugPrint('[SignalSessionManager] archiveAndResetSession START ${logRef(snowId)}');
    try {
      await archivePeerSessions(snowId);
    } catch (_) {
      _lastResetTimestamps.remove(snowId);
      rethrow;
    }

    // Step 2: Establish a fresh session via X3DH prekey bundle fetch.
    await ensureSession(snowId);

    // Step 3 (P1-A): Send session_reset notification to the peer.
    // This is a prekey message (type 2) which automatically establishes
    // the new session on the peer's side when they process it.
    // [notifyPeer]=false: the caller sends the first message of the new
    // session itself — group protocol v2 does, as a sealed pairwise message
    // over the group queue, so that no server row names sender and
    // recipient (design §7.2).
    if (!notifyPeer) {
      debugPrint('[SignalSessionManager] archiveAndResetSession DONE '
          '(peer notified by the caller)');
      return true;
    }
    // Sealed only (SC-05, 2026-11-10 report): a non-sealed private_message
    // told the server who reset a session with whom and was kept 7 days. No
    // notifier (Sealed Sender not wired) or a failed send: nothing is sent —
    // the next real message is a prekey message and builds the session on
    // the peer's side all the same.
    final notify = sessionResetNotifier;
    if (notify == null) {
      debugPrint('[SessionMgr] Session reset notification skipped '
          '(no sealed path)');
    } else {
      try {
        final sent = await notify(snowId);
        debugPrint('[SessionMgr] Session reset notification '
            '${sent ? 'sent (sealed)' : 'not sent (sealed path unavailable)'}');
      } catch (e) {
        // Non-fatal — the new session will still work for future messages
        debugPrint('[SessionMgr] Session reset notification failed: '
            '${e.runtimeType}');
      }
    }

    debugPrint('[SignalSessionManager] archiveAndResetSession DONE');
    return true;
  }

  /// SC-43 §2.5-5: automatic recovery sends (session resets and retry
  /// receipts, the 1:1 queue and calls together) — at most
  /// [autoRecoveryPerMinute] a minute for the whole device.
  static const int autoRecoveryPerMinute = 6;
  final List<DateTime> _autoRecoveries = [];

  /// Take one automatic-recovery slot; false when this minute's are spent.
  bool takeAutoRecoverySlot() {
    final now = DateTime.now();
    _autoRecoveries.removeWhere((t) => now.difference(t) >= const Duration(minutes: 1));
    if (_autoRecoveries.length >= autoRecoveryPerMinute) return false;
    _autoRecoveries.add(now);
    return true;
  }

  /// Sealed Sender v3 design §15.3 — the kept plaintext of a 1:1 envelope this device opened (by the SHA-256 of its
  /// ephemeral key) whose result the queue has not stored yet, or null.
  Uint8List? openedFor(Uint8List ekHash) => _signal.openedFor(ekHash);

  /// The queue stored the result of [ekHash]'s envelope: drop its kept plaintext.
  void forgetOpened(Uint8List ekHash) => _signal.forgetOpened(ekHash);

  /// The queue stored the placeholder of a first message this device refused:
  /// later copies of it are dropped silently.
  Future<void> refusalShown(RefusedFirstMessage refusal) => _signal.refusalShown(refusal);

  /// Sealed Sender v3 design §6.2 — whether a failure to open a sealed message from [snowId], whose certificate
  /// (and static layer) named [certifiedIdentityKey], may be attributed to that account: only when this device's
  /// record of it is bound and its identity key is [certifiedIdentityKey]. A bound record with another key (a
  /// reinstall whose old envelope came late, or a server's own key) is not attributed — nothing in that account's
  /// name happens, no alarm is raised. Also when a prekey message of the account proved this key in this run, with a
  /// binding newer than the record: a new identity — the first one, or that of a reinstall — is recorded only once its
  /// first message opened (L-26). No network: a lookup would tell
  /// the server whether this device knows the account.
  Future<bool> attributeFailure(String snowId, Uint8List certifiedIdentityKey) async {
    final record = await _identityStore.getFresh(snowId);
    final bound = record != null && record.bound;
    if (bound && constantTimeEquals(record.identityKey, certifiedIdentityKey)) return true;
    final proved = _signal.provedEpoch(snowId, certifiedIdentityKey);
    return proved != null && (!bound || proved > record.epoch!);
  }

  /// SC-43 §2.5: a decrypt from [snowId] failed. Only an account this user
  /// chose (isVouched) gets a reset (bundle fetch, session_reset notice) —
  /// within the cooldown and the device-wide budget; any other account's
  /// sessions are only archived locally: no network, no reply. Returns true
  /// when a reset ran (the caller may then send its retry receipt).
  Future<bool> recoverAfterFailedDecrypt(String snowId, {bool knownPeer = false}) async {
    final vouched = knownPeer || await _signal.isVouched(snowId);
    if (!vouched) {
      await archivePeerSessions(snowId);
      debugPrint('[SignalSessionManager] decrypt failure from an account not chosen — '
          'archived locally, nothing sent');
      return false;
    }
    if (!takeAutoRecoverySlot()) {
      debugPrint('[SignalSessionManager] automatic recovery budget spent — skipped');
      return false;
    }
    return archiveAndResetSession(snowId);
  }

  /// Backward-compatible wrapper for [archiveAndResetSession].
  ///
  /// Existing callers (e.g. message_queue.dart retry logic) can continue
  /// calling resetSession() without modification. Internally delegates to
  /// archiveAndResetSession() which archives instead of hard-deleting.
  Future<void> resetSession(String snowId) async {
    await archiveAndResetSession(snowId);
  }

  // ---------------------------------------------------------------------------
  // Encrypt / Decrypt
  // ---------------------------------------------------------------------------

  /// Encrypt [plaintext] for [recipientId]:[deviceId].
  /// Caller must ensure a session exists first (call [ensureSession]).
  ///
  /// Returns { 'ciphertext': Uint8List, 'messageType': int }
  /// where messageType 1 = normal cipher, 2 = pre-key message.
  Future<Map<String, dynamic>> encrypt(
    String recipientId,
    String deviceId,
    Uint8List plaintext,
  ) async {
    _assertInitialized();
    try {
      final result = await _signal.encryptMessage(
        recipientId: recipientId,
        deviceId: deviceId,
        plaintext: plaintext,
      );

      // 2026-05-04 — update the timestamp for the pre-warm decision.
      _lastEncryptTimestamps[recipientId] = DateTime.now();

      return result;
    } catch (e) {
      debugPrint('[SignalSessionManager] Encrypt error: ${errorLabel(e)}');
      rethrow;
    }
  }

  /// Decrypt [ciphertext] from [senderId]:[deviceId].
  /// [messageType]: 1 = normal ciphertext, 2 = pre-key message (first message).
  ///
  /// For messageType 2 (pre-key messages), the session is automatically
  /// established from the initial message before decryption.
  ///
  /// B-2: the Signal layer verifies the sender's binding embedded in the
  /// PreKey message (offline) against the X3DH header IK, [envelopeDeviceId]
  /// (socket envelope `senderDeviceId` / sealed certificate deviceId) and the
  /// epoch latch BEFORE deriving a session. The sender's deviceId is cached
  /// only after the verified decrypt succeeds.
  ///
  /// The new state (and the kept plaintext) is in the store when this returns.
  ///
  /// A-14: [certifiedIdentityKey] is the identity key of the sealed sender
  /// certificate the ciphertext came in — only a session with that identity
  /// may open it (SignalProtocolService.decryptMessage).
  Future<Uint8List> decrypt(
    String senderId,
    String deviceId,
    Uint8List ciphertext,
    int messageType, {
    required Uint8List certifiedIdentityKey,
    String? envelopeDeviceId,
    Uint8List? keepOpenedAs,
  }) async {
    _assertInitialized();

    try {
      final result = await _signal.decryptMessage(
        senderId: senderId,
        deviceId: deviceId,
        ciphertext: ciphertext,
        messageType: messageType,
        certifiedIdentityKey: certifiedIdentityKey,
        envelopeDeviceId: envelopeDeviceId,
        keepOpenedAs: keepOpenedAs,
      );
      // Cache the deviceId used for this sender so future lookups are
      // consistent — only now that the message decrypted under a verified
      // identity (B-2: never from an unverified envelope).
      _recipientDeviceIds.putIfAbsent(senderId, () => deviceId);

      return result;
    } on DuplicateMessageException {
      // A copy of a message already opened (Sealed Sender v3 §7.2) — the
      // caller decides; not an error.
      rethrow;
    } catch (e) {
      debugPrint('[SignalSessionManager] Decrypt error: ${errorLabel(e)}');
      rethrow;
    }
  }

  // ---------------------------------------------------------------------------
  // Cleanup
  // ---------------------------------------------------------------------------

  /// Wipe all E2EE session data, in memory and in the store.
  /// Call this on app reset or before fresh onboarding to prevent stale
  /// Double Ratchet state from surviving across server DB resets.
  Future<void> resetSessionData() async {
    _markNotReady();
    _recipientDeviceIds.clear();
    await _signal.clearAllSessions();
    debugPrint('[SignalSessionManager] All session data reset');
  }

  /// W-20 D1 (design 2026-12-14-w20-identity-key-one-account §9): the server
  /// refused our identity key at login — another account's device holds it.
  /// That happens only after this device's row was removed (a login on
  /// another phone replaced it) and someone took the key the directory had
  /// shown. Make a new Signal identity: every session, prekey and binding of
  /// the old one goes, in memory and on disk. Nothing is sent here — the caller logs in again with the
  /// new key, and the prekey check on the next connect uploads a signed
  /// prekey and one-time prekeys for it (the new device row has none).
  ///
  /// Nothing of value is lost: the sessions were with an identity the server
  /// had already moved away from, so peers start new sessions either way.
  /// Peers see a new identity key, as after any new device.
  Future<void> replaceSignalIdentity() async {
    await resetSessionData();
    await _identityManager.deleteSignalIdentity();
    // Made, stored and bound to the store before the login advertises it.
    await _start();
    debugPrint('[SignalSessionManager] Signal identity replaced');
  }

  /// A 1:1 chat was deleted: end the sessions with the peer on this side (no
  /// peer notification).
  ///
  /// 2026-05-04: with only the drift rows gone and the ratchet state left, the
  /// next exchange with the peer tried the stale ratchet → failed → reset both
  /// sides at once → each made another session → infinite session_reset loop.
  /// Nothing is sent, so there is no race of two resets: the peer's next first
  /// message, or ours, starts a new session.
  ///
  /// The sessions are archived, not deleted (P-03): what is on its way still
  /// opens, and no recorded first message makes a session again.
  Future<void> deleteSessionForPeer(String snowId) => archivePeerSessions(snowId);

  /// Account wipe, step 3 (design 2026-12-19-account-switch-isolation §4.4):
  /// stop for good before the wipe deletes the identity. The Signal layer
  /// refuses every later operation, no prekey upload, and so
  /// no new Signal identity — an upload that found the identity gone would
  /// make one and send it with the old account's session. An upload already
  /// running is waited for, at most [wait], so its writes land before the
  /// storage is erased (anything later is caught by the wipe's check).
  /// Terminal: the container restarts after the wipe.
  Future<void> stopForAccountWipe({Duration wait = const Duration(seconds: 5)}) async {
    _wiping = true;
    _disposed = true;
    _markNotReady();
    _retryTimer?.cancel();
    _retryTimer = null;
    final inFlight = _uploadPreKeysInFlight;
    if (inFlight != null) {
      try {
        await inFlight.timeout(wait);
      } catch (e) {
        debugPrint('[SignalSessionManager] upload at wipe ended (${errorLabel(e)})');
      }
    }
    await _signal.close();
  }

  /// Whether [stopForAccountWipe] ran (tests).
  @visibleForTesting
  bool get stoppedForAccountWipe => _wiping;

  Future<void> dispose() async {
    _disposed = true;
    _retryTimer?.cancel();
    _retryTimer = null;
  }

  // ---------------------------------------------------------------------------
  // Private helpers
  // ---------------------------------------------------------------------------

  /// Restore ALL identity keys from secure storage into SignalProtocolService.
  /// Restores: X25519 identity pair, Ed25519 signing seed/verify key, registration ID.
  Future<void> _restoreIdentityKeyToSignal() async {
    // X25519 identity key pair
    final publicKey = await _identityManager.getSignalPublicKey();
    final privateKey = await _identityManager.getSignalPrivateKey();
    if (publicKey != null && privateKey != null) {
      _signal.setIdentityKeyPair(publicKey, privateKey);
    } else {
      debugPrint('[SignalSessionManager] No X25519 identity key in secure storage');
      return;
    }

    // Ed25519 signing seed + verify key
    final signingSeed = await _identityManager.getSignalSigningSeed();
    final verifyKey = await _identityManager.getSignalVerifyKey();
    if (signingSeed != null && verifyKey != null) {
      _signal.setSigningKey(signingSeed, verifyKey);
    }

    // Registration ID
    final regId = await _identityManager.getSignalRegistrationId();
    if (regId != null) {
      _signal.setRegistrationId(regId);
    }

    debugPrint('[SignalSessionManager] Restored all identity keys from secure storage');
  }

  void _assertInitialized() {
    if (!_initialized) throw const SignalNotReady();
  }

  /// Establish a session with a specific device using fetched pre-key bundle data.
  Future<void> _establishSession(
    String recipientId,
    String deviceId,
    Map<String, dynamic> deviceBundle, {
    Uint8List? accountPublicKey,
  }) async {
    try {
      // Decode base64-encoded keys from server response
      final Map<String, dynamic> bundle;
      try {
        bundle = _decodePreKeyBundle(deviceBundle);
      } catch (_) {
        throw const SignalProtocolException('Prekey bundle refused: it does not decode', code: badPreKeyBundleCode);
      }
      // B-2: user-level account key travels with the selected device bundle
      // so createSession can verify the device's binding.
      if (accountPublicKey != null) {
        bundle['accountPublicKey'] = accountPublicKey;
      }

      // Validate: reject all-zero identity keys (server placeholder)
      final idKey = bundle['identityKey'] as Uint8List?;
      if (idKey == null || idKey.every((b) => b == 0)) {
        throw SignalProtocolException(
          'Recipient has not uploaded real identity key yet',
        );
      }

      await _signal.createSession(
        recipientId: recipientId,
        deviceId: deviceId,
        preKeyBundle: bundle,
        unlessActive: true,
      );

      debugPrint(
          '[SignalSessionManager] Session established with ${logRef(recipientId)}:$deviceId');
    } catch (e) {
      debugPrint(
          '[SignalSessionManager] Failed to establish session with '
          '${logRef(recipientId)}:$deviceId: ${errorLabel(e)}');
      rethrow;
    }
  }

  /// SC-38 §1.3-4: upload a new signed prekey on its own (empty one-time prekey
  /// list — POST /keys/prekeys takes that) when none was accepted for
  /// [signedPreKeyRotation]; retire superseded keys past their 30 days either
  /// way.
  Future<void> rotateSignedPreKeyIfDue() async {
    if (_wiping || _uploadPreKeysInFlight != null) return;
    await _signal.retireSignedPreKeys();
    if (_uploadPreKeysInFlight != null) return; // started meanwhile: it brings a signed prekey if one is due
    final last = _signal.lastSignedPreKeyAcceptedAt;
    // The clock the acceptance was stamped with (Stamp.now).
    if (last != null && TrustedTime.phoneMs - last.millisecondsSinceEpoch < signedPreKeyRotation.inMilliseconds) return;
    // Never accepted: the first upload is still to be done, one-time prekeys
    // with it.
    await _upload(oneTimePreKeys: last == null);
  }

  Future<int> _nextPreKeyId() async {
    final stored = await _secureStorage.read(_nextPreKeyIdKey);
    return stored != null ? int.parse(stored) : 1;
  }

  Future<int> _nextSignedPreKeyId() async {
    final stored = await _secureStorage.read(_nextSignedPreKeyIdKey);
    return stored != null ? int.parse(stored) : 1;
  }

  /// Look up the peer's Signal Ed25519 identity verify key.
  ///
  /// **Use**: CallService (SC-10) — verifies the signature the peer put on
  /// its call fingerprint (providers.dart wires it as peerFingerprintKey).
  ///
  /// **Lookup priority (B-2)**:
  /// 1. VerifiedIdentityStore bound record → the account-signed Ed.
  /// 2. Non-consuming `GET /keys/identity/:snowId` → highest-epoch device with
  ///    a VALID binding → admitted (recorded + latched) → its Ed.
  /// 3. No valid binding anywhere: refused (bindingRequired, or downgrade for
  ///    a latched peer).
  /// The server response is never pinned without verification.
  ///
  /// **Returns**: 32-byte raw Ed25519 verify key, or null when the peer has
  /// none. Throws on transient failures and on identity rejections.
  Future<Uint8List?> getPeerEd25519PublicKey(String peerSnowchatId) async {
    if (peerSnowchatId.isEmpty) return null;
    final store = _identityStore;
    final rec = await store.get(peerSnowchatId);
    if (rec != null && rec.bound && rec.ed25519 != null) return rec.ed25519;

    final dir = await fetchIdentityDirectory(peerSnowchatId);
    if (dir.devices.isEmpty) return null;

    final admission = IdentityAdmission(store);
    final account =
        dir.accountPublicKey ?? (await store.get(peerSnowchatId))?.accountPublicKey;
    final pick = admission.selectDevice(
      snowId: peerSnowchatId,
      accountPublicKey: account,
      devices: dir.devices,
    );
    if (pick == null) return null;
    final b = pick.binding;
    if (b != null && pick.ed25519 != null && account != null) {
      final admitted = await admission.admitBound(
        snowId: peerSnowchatId,
        deviceId: pick.deviceId,
        identityKey: pick.identityKey,
        ed25519: pick.ed25519!,
        accountPublicKey: account,
        epoch: b.epoch,
        signature: b.signature,
      );
      return admitted.ed25519;
    }
    throw await admission.refuseUnbound(peerSnowchatId);
  }

  /// B-2: non-consuming identity directory — `POST /keys/identity/fetch
  /// { snowchatId }` →
  /// `{accountPublicKey(hex), devices:[{deviceId, identityKey(b64),
  /// identityKeyEd25519(b64), identityBinding|null}]}`. Does NOT pop a
  /// one-time prekey and is not cached here.
  Future<RemoteIdentityDirectory> fetchIdentityDirectory(String snowId) async {
    final response = await _apiClient.post<Map<String, dynamic>>(
      ApiEndpoints.identityFetch,
      data: {'snowchatId': snowId},
    );
    final data = response.data;
    if (data == null) {
      throw StateError('Empty identity directory response');
    }
    final account =
        IdentityBindingV1.parseAccountKeyHex(data['accountPublicKey'] as String?);
    final rawDevices = data['devices'] as List<dynamic>? ?? const [];
    final devices = <RemoteDeviceIdentity>[];
    for (var i = 0; i < rawDevices.length; i++) {
      final parsed = _parseDeviceIdentity(
          Map<String, dynamic>.from(rawDevices[i] as Map), i);
      if (parsed != null) devices.add(parsed);
    }
    return RemoteIdentityDirectory(accountPublicKey: account, devices: devices);
  }

  /// Decode base64-encoded keys from the server's PreKeyBundleDevice response.
  Map<String, dynamic> _decodePreKeyBundle(Map<String, dynamic> raw) {
    final signedPreKey = raw['signedPreKey'] as Map<String, dynamic>;
    final rawBinding = raw['identityBinding'];
    final binding =
        rawBinding == null ? null : IdentityBinding.tryParseWire(rawBinding);

    return {
      'identityKey': _safeDecodeKey(raw['identityKey']),
      if (raw['identityKeyEd25519'] != null)
        'identityKeyEd25519': _safeDecodeKey(raw['identityKeyEd25519']),
      'signedPreKey': {
        'keyId': signedPreKey['keyId'],
        'publicKey': _safeDecodeKey(signedPreKey['publicKey']),
        'signature': _safeDecodeKey(signedPreKey['signature']),
      },
      if (raw['oneTimePreKey'] != null)
        'oneTimePreKey': {
          'keyId': (raw['oneTimePreKey'] as Map<String, dynamic>)['keyId'],
          'publicKey': _safeDecodeKey(
              (raw['oneTimePreKey'] as Map<String, dynamic>)['publicKey']),
        },
      'registrationId': raw['registrationId'],
      // B-2: per-device binding (an absent one is refused by admission). A present but
      // unparseable binding is flagged so admission rejects it (fail-closed).
      'identityBinding': ?binding,
      if (rawBinding != null && binding == null)
        'identityBindingUnparseable': true,
    };
  }

  static String _encodeBytes(Uint8List bytes) => base64Encode(bytes);
  static Uint8List _decodeBytes(String b64) => base64Decode(b64);

  /// Constant-time byte comparison — prevents timing side-channel leaks
  /// when comparing identity keys or other secret material.
  static bool _bytesEqual(Uint8List a, Uint8List b) {
    if (a.length != b.length) return false;
    var diff = 0;
    for (var i = 0; i < a.length; i++) {
      diff |= a[i] ^ b[i];
    }
    return diff == 0;
  }

  /// Decode a key value from the server prekey bundle.
  /// Server always sends base64 (Buffer.toString('base64')).
  /// Only treat as hex if the string is exactly 64 chars (32 bytes hex-encoded)
  /// AND contains no base64-specific chars, to avoid misidentifying base64
  /// strings that happen to contain only hex-valid characters.
  static Uint8List _safeDecodeKey(dynamic value) {
    if (value is Uint8List) return value;
    if (value is List<int>) return Uint8List.fromList(value);
    final str = value as String;
    // Hex detection: exactly 64 hex chars = 32 bytes (X25519 key size).
    // base64 of 32 bytes = 44 chars, so 64-char strings are unambiguously hex.
    if (str.length == 64 &&
        RegExp(r'^[0-9a-fA-F]+$').hasMatch(str)) {
      final bytes = <int>[];
      for (var i = 0; i < str.length; i += 2) {
        bytes.add(int.parse(str.substring(i, i + 2), radix: 16));
      }
      return Uint8List.fromList(bytes);
    }
    // Default: base64 (server's standard encoding)
    return base64Decode(str);
  }

}
