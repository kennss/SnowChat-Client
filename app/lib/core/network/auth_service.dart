/// @file        auth_service.dart
/// @description Challenge-response authentication service. Issues JWT pair
///              based on Ed25519 signatures and hands the result off as a
///              `TokenSnapshot` so the caller can store it via TokenManager.
///              Phase 11 (2026-05-03): refresh logic moved to TokenManager.
///              This service ONLY handles register, authenticate and isRegistered.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-03-29
/// @lastUpdated 2026-12-22 (the proof of the account's epoch floor is handed on — P-06). Earlier 2026-12-15 (W-20 D1: on 409 IDENTITY_KEY_TAKEN — another account holds this device's identity key —
///              the Signal identity is replaced (replaceSignalIdentity) and the login tried once more).
///              Earlier 2026-12-09 (authenticate(): 403 ACCOUNT_SUSPENDED → accountSuspended + AccountSuspended — stage 3-3).
///              Earlier 2026-12-09 (register() on an organisation build: proof v2 with the kept enrolment; the invite key
///              goes and the account proof stays once the server took it; ENROLLMENT_REFUSED → OrgEnrollmentRefused —
///              stage 3-2). Earlier 2026-12-01 (register() sends the registration proof — SC-46 §3.3-2). Earlier 2026-11-30 (deviceInfo carries no appVersion — the server stores no build number (the build travels in the X-SnowChat-Build header)). Earlier 2026-11-29 (A-10: isRegistered() answers false only on 404 — any other failure,
///              e.g. a spent challenge budget (429) or a server without its challenge store (503), is
///              rethrown instead of sending an existing account to the new-profile screen). Earlier
///              2026-11-22 (no logout(): its only caller ran when the session had already ended
///              (expiredHard — no bearer left), so its request could never be authorized; the server
///              clears the push and VoIP tokens of a device whose refresh token ran out). Earlier
///              2026-11-22 (the device id travels in the body: PUT /devices/push-token { deviceId, … } — contract §12.1). Earlier 2026-11-10 (B-2: the login nonce is signed via IdentityManager.signAuthChallenge (strict format — signing-oracle fix); deviceInfo carries identityKeyEd25519 + identityBinding so a freshly registered device row is bound from the start; records accountMaxIdentityBindingEpoch from the verify response (H1); on the 403 "deviceId is registered to another account" regenerates device_id and retries the full challenge once (L5); retries the 503 registration-conflict race with a short backoff without touching device_id). Earlier 2026-05-03 (Phase 11 — refreshToken/restoreToken removed; authenticate returns TokenSnapshot)
///
/// @functions
///  - AuthService: authentication service class
///  - AuthService.register(): register new ID with server
///  - AuthService.authenticate(): challenge-response (signAuthChallenge), returns TokenSnapshot
///  - AuthService._buildDeviceInfo(): device payload incl. Ed25519 key + identity binding (B-2)
///  - AuthService._isDeviceIdOwnedByAnotherAccount(): detect the 403 deviceId-conflict (L5)
///  - isIdentityKeyTakenResponse(e): detect the 409 IDENTITY_KEY_TAKEN (W-20)
///  - AuthService._authenticateWithConflictRetry(): 503 registration-race backoff
///  - AuthService.isRegistered(): check whether registered with the server

import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart' show DioException, Response;
import 'package:flutter/foundation.dart';
import 'package:uuid/uuid.dart';

import 'api_client.dart';
import 'api_endpoints.dart';
import 'token_manager.dart';
import '../crypto/identity_binding.dart';
import '../config/server_profile.dart';
import '../crypto/identity_manager.dart';
import '../org/org_enrollment.dart';
import '../org/org_keys_sync.dart';
import 'account_suspension.dart';
import '../storage/secure_storage.dart';

/// Challenge-response authentication service.
///
/// Flow:
/// 1. Client registers with POST /auth/register { publicKey, snowchatId, displayName }
/// 2. Client sends snowchatId to POST /auth/challenge
/// 3. Server returns a random nonce
/// 4. Client signs the nonce with Ed25519 private key
/// 5. Client sends signature (hex) to POST /auth/verify with deviceInfo
/// 6. Server verifies and returns JWT tokens
class AuthService {
  final ApiClient apiClient;
  final IdentityManager identityManager;
  final SecureStorageService secureStorage;

  /// W-20 D1: make a new Signal identity (SignalSessionManager.replaceSignalIdentity) — run when the server answers
  /// the login with 409 IDENTITY_KEY_TAKEN, before the login is tried once more.
  final Future<void> Function() replaceSignalIdentity;

  static const _deviceIdKey = 'device_id';

  AuthService({
    required this.apiClient,
    required this.identityManager,
    required this.secureStorage,
    required this.replaceSignalIdentity,
  });

  /// Register a new identity with the server.
  /// Returns the server response { userId, snowchatId }.
  Future<Map<String, dynamic>> register({String? displayName}) async {
    final snowId = await identityManager.getSnowChatId();
    final publicKeyHex = await identityManager.getPublicKeyHex();

    if (snowId == null || publicKeyHex == null) {
      throw StateError('No identity found. Create identity first.');
    }

    // SC-46 §3.3-2: the account key proves it registers itself, with this
    // nickname, now (the server allows ±24 h of clock difference). On an
    // organisation's server (stage 3-2) the proof is version 2 and carries the
    // enrolment kept on this device — none kept, no sign-up.
    final registeredAtMs = DateTime.now().millisecondsSinceEpoch;
    // Stage 3-5: the keys in force — the statements the server has applied first
    // (an invite signed with a key rotated in verifies only then).
    if (activeServerProfile.isOrganisation) {
      try {
        await syncOrgKeys(apiClient, secureStorage);
      } on Object catch (e) {
        debugPrint('[AuthService] organisation keys not refreshed: ${e.runtimeType}');
      }
    }
    final pins = await OrgPins.current(secureStorage);
    final Map<String, Object> wireProof;
    EnrollmentRequest? enrollment;
    final store = OrgEnrollmentStore(secureStorage);
    if (pins == null) {
      final proof = await identityManager.signRegistration(
        registeredAtMs: registeredAtMs,
        nickname: displayName ?? '',
      );
      wireProof = Map<String, Object>.from(proof.toWireJson());
    } else {
      final pending = await store.pending();
      final accountPub = await identityManager.getPublicKey();
      if (pending == null || accountPub == null) throw const OrgEnrollmentRequired();
      enrollment = pending.request(pins, accountPub);
      final proof = await identityManager.signRegistrationV2(
        registeredAtMs: registeredAtMs,
        nickname: displayName ?? '',
        orgId: pins.orgId,
        enrollKind: enrollment.kind,
        enrollKey: enrollment.enrollKey,
      );
      wireProof = {
        'v': 2,
        ...proof.toWireJson(),
        'orgId': base64Encode(pins.orgId),
        'enroll': enrollment.enroll,
      };
    }
    final Response<dynamic> response;
    try {
      response = await apiClient.post(
        ApiEndpoints.authRegister,
        data: {
          'publicKey': publicKeyHex,
          'snowchatId': snowId,
          if (displayName != null) 'displayName': displayName,
          'registrationProof': wireProof,
        },
      );
    } on DioException catch (e) {
      final error = e.response?.data is Map ? (e.response!.data as Map)['error'] : null;
      if (error is Map && error['code'] == 'ENROLLMENT_REFUSED') {
        final reason = error['reason'] is String ? error['reason'] as String : '';
        // An enrolment the server refused for itself cannot succeed again.
        if (reason != 'version') await store.discard();
        throw OrgEnrollmentRefused(reason);
      }
      rethrow;
    }
    // The server took it: the invite key goes, the account proof stays.
    if (enrollment != null) await store.finish(enrollment.proof);

    debugPrint('[AuthService] Registered: ${response.data}');
    return Map<String, dynamic>.from(response.data as Map);
  }

  /// Check if the current identity is already registered on the server.
  /// Attempts a challenge: false only when the server says the account does
  /// not exist (404). Any other failure — no network, a spent per-address
  /// challenge budget (429), a server without its challenge store (503) —
  /// is rethrown: read as "not registered", it sent an existing account to
  /// the new-profile screen.
  Future<bool> isRegistered() async {
    final snowId = await identityManager.getSnowChatId();
    if (snowId == null) return false;

    try {
      await apiClient.post(
        ApiEndpoints.authChallenge,
        data: {'snowchatId': snowId},
      );
      return true;
    } on DioException catch (e) {
      if (e.response?.statusCode == 404) return false;
      rethrow;
    }
  }

  /// Perform challenge-response auth and return a [TokenSnapshot].
  ///
  /// Phase 11: The caller is responsible for handing the returned snapshot to
  /// `tokenManager.setFromLogin(snapshot)` so the SSoT picks it up. This
  /// service no longer touches secure_storage for token persistence — that's
  /// TokenManager's job (single key `auth_tokens_v2`).
  ///
  /// Steps:
  /// 1. POST /auth/challenge { snowchatId } -> { nonce, expiresAt }
  /// 2. Sign nonce with Ed25519 private key -> hex signature
  /// 3. POST /auth/verify { snowchatId, nonce, signature, deviceInfo }
  /// 4. Decode JWT exp claim and return TokenSnapshot
  Future<TokenSnapshot> authenticate() async {
    try {
      final snapshot = await _authenticateOrRebind();
      accountSuspended.value = false;
      return snapshot;
    } on DioException catch (e) {
      // Stage 3-3: the organisation suspended this account — the app covers
      // itself (AccountSuspendedGate) and keeps everything.
      if (isAccountSuspendedResponse(e)) {
        accountSuspended.value = true;
        throw const AccountSuspended();
      }
      rethrow;
    }
  }

  Future<TokenSnapshot> _authenticateOrRebind() async {
    var deviceIdRenewed = false;
    var identityReplaced = false;
    while (true) {
      try {
        return await _authenticateWithConflictRetry();
      } on DioException catch (e) {
        if (!deviceIdRenewed && _isDeviceIdOwnedByAnotherAccount(e)) {
          // B-2 L5: our stored device_id belongs to another account on the
          // server (e.g. a Keychain item that survived an account switch). The
          // server refuses to rebind it — mint a fresh deviceId and retry ONCE
          // with a brand-new challenge (the old nonce may already be consumed).
          // This is the ONLY error that regenerates the deviceId.
          debugPrint('[AuthService] deviceId owned by another account — '
              'regenerating deviceId and retrying once');
          deviceIdRenewed = true;
          await secureStorage.write(_deviceIdKey, const Uuid().v4());
          continue;
        }
        if (!identityReplaced && isIdentityKeyTakenResponse(e)) {
          // W-20 D1: another account's device holds our identity key — it was
          // freed when a login on another phone removed this device's row, and
          // taken. This key can never be ours on the server again: make a new
          // Signal identity and retry ONCE (a new key is never taken).
          debugPrint('[AuthService] identity key held by another account — '
              'replacing the Signal identity and retrying once');
          identityReplaced = true;
          await replaceSignalIdentity();
          continue;
        }
        rethrow;
      }
    }
  }

  /// Backoff for the server's transient 503 "Device registration conflict.
  /// Please retry." (concurrent-registration race on /auth/verify).
  static const List<Duration> _conflictRetryDelays = [
    Duration(milliseconds: 400),
    Duration(milliseconds: 1200),
  ];

  /// Full challenge/verify, retried with a short backoff ONLY on the 503
  /// registration-conflict race. Never regenerates the deviceId and never
  /// surfaces as an auth failure while retries remain (no forced logout).
  Future<TokenSnapshot> _authenticateWithConflictRetry() async {
    for (var attempt = 0;; attempt++) {
      try {
        return await _authenticateOnce();
      } on DioException catch (e) {
        final retryable = e.response?.statusCode == 503;
        if (!retryable || attempt >= _conflictRetryDelays.length) rethrow;
        debugPrint('[AuthService] device registration conflict (503) — '
            'retry ${attempt + 1}/${_conflictRetryDelays.length}');
        await Future<void>.delayed(_conflictRetryDelays[attempt]);
      }
    }
  }

  /// True for the server's 403 "deviceId is registered to another account".
  static bool _isDeviceIdOwnedByAnotherAccount(DioException e) {
    if (e.response?.statusCode != 403) return false;
    final body = e.response?.data;
    return body != null &&
        body.toString().contains('deviceId is registered to another account');
  }

  Future<TokenSnapshot> _authenticateOnce() async {
    final snowId = await identityManager.getSnowChatId();
    if (snowId == null) {
      throw StateError('No identity found. Create or restore identity first.');
    }

    // Step 1: Request challenge nonce
    final challengeResponse = await apiClient.post(
      ApiEndpoints.authChallenge,
      data: {'snowchatId': snowId},
    );

    final challengeData = Map<String, dynamic>.from(
      challengeResponse.data as Map,
    );
    final nonce = challengeData['nonce'] as String;

    // Step 2: Sign nonce with Ed25519 private key (hex-encoded signature).
    // B-2 §3.1: signAuthChallenge refuses (FormatException → login aborted)
    // any nonce that is not the server's `uuidv4-base36(ms)` shape, so the
    // login challenge cannot be abused as a general account-key oracle.
    final signatureHex = await identityManager.signAuthChallenge(nonce);

    // Step 3: Build device info and verify
    final deviceId = await _getOrCreateDeviceId();
    final deviceInfo = await _buildDeviceInfo(deviceId);

    final verifyResponse = await apiClient.post(
      ApiEndpoints.authVerify,
      data: {
        'snowchatId': snowId,
        'nonce': nonce,
        'signature': signatureHex,
        'deviceInfo': deviceInfo,
      },
    );

    final verifyData = Map<String, dynamic>.from(
      verifyResponse.data as Map,
    );
    final token = verifyData['token'] as String;
    final refreshToken = verifyData['refreshToken'] as String;

    // B-2 H1: remember the account-wide max binding epoch so every later
    // mint lands above it (a restore / fresh install has no local history).
    // A soft-rejected login binding is repaired by the prekey-count
    // self-check right after initialize().
    try {
      await identityManager.recordAccountMaxBindingEpoch(
          verifyData['accountMaxIdentityBindingEpoch'],
          proof: verifyData['accountMaxIdentityBinding']);
      if (verifyData['bindingAccepted'] == false) {
        debugPrint('[AuthService] login binding soft-rejected '
            '(${verifyData['bindingRejectReason']}) — self-check will repair');
      }
    } catch (e) {
      debugPrint('[AuthService] account max epoch not recorded: '
          '${e.runtimeType}');
    }

    debugPrint('[AuthService] Authenticated successfully');
    return TokenSnapshot.fromTokens(
      access: token,
      refresh: refreshToken,
      version: 1,
    );
  }

  /// Get stored device ID or create a new one.
  Future<String> _getOrCreateDeviceId() async {
    var deviceId = await secureStorage.read(_deviceIdKey);
    if (deviceId == null) {
      deviceId = const Uuid().v4();
      await secureStorage.write(_deviceIdKey, deviceId);
    }
    return deviceId;
  }

  /// Build device info payload for the verify request.
  /// Includes Signal Protocol keys from the SignalProtocolService.
  Future<Map<String, dynamic>> _buildDeviceInfo(String deviceId) async {
    // Phase 8.7 round 4 — Layer C1: never let a fresh-install device send
    // an all-zero placeholder identityKey. The previous fallback caused
    // the server's CREATE path to register the device with an invisible
    // identity key — fetchPreKeyBundle then 404'd for every other sender
    // and the user could not receive group messages until the (slow)
    // follow-up POST /keys/prekeys finally updated the row.
    //
    // Idempotent: only generate when the secure-storage slot is empty
    // AND hasSignalIdentity() reports false (the latter accounts for the
    // race where another caller writes the slot between checks). Generating
    // unconditionally on every authenticate() would rotate the X25519 key
    // and invalidate every existing X3DH session — that is the regression
    // both the audit and the simulation agent flagged as critical.
    var realPublicKey = await identityManager.getSignalPublicKey();
    if (realPublicKey == null) {
      final hasIdentity = await identityManager.hasSignalIdentity();
      if (!hasIdentity) {
        debugPrint('[AuthService] _buildDeviceInfo: generating fresh '
            'Signal identity (first device registration)');
        await identityManager.generateSignalIdentityKey();
        realPublicKey = await identityManager.getSignalPublicKey();
      }
    }
    if (realPublicKey == null) {
      // Should never happen — fail loud rather than send a placeholder.
      throw StateError(
        '_buildDeviceInfo: Signal identity key still null after generate. '
        'Aborting registration to prevent placeholder pollution.',
      );
    }

    // Signed prekey / sig are uploaded properly via POST /keys/prekeys
    // after auth — send placeholders here unless we have real ones.
    // (Server's CREATE path stores them as placeholders until uploadPreKeys
    //  arrives. fetchPreKeyBundle does NOT placeholder-check signedPreKey,
    //  so this does not break group E2EE — but a separate cleanup PR
    //  should send a real signed prekey here too for full correctness.)
    final signedPreKey = base64Encode(List<int>.filled(32, 0));
    final signedPreKeySig = base64Encode(List<int>.filled(64, 0));

    // B-2 Identity Binding v1: ship the Signal Ed25519 key and the account-
    // signed binding with the device registration so the server row is bound
    // from the first request (no unbound window). Omitted only when the Ed
    // key does not exist yet; the prekey upload / self-check covers that.
    Map<String, dynamic>? bindingFields;
    final ed25519 = await identityManager.getSignalVerifyKey();
    if (ed25519 != null &&
        ed25519.length == 32 &&
        realPublicKey.length == 32 &&
        IdentityBindingV1.isValidDeviceId(deviceId)) {
      try {
        final binding = await identityManager.currentIdentityBinding(
          deviceId: deviceId,
          identityKey: realPublicKey,
          ed25519: ed25519,
        );
        bindingFields = {
          'identityKeyEd25519': base64Encode(ed25519),
          'identityBinding': binding.wire.toWireJson(),
        };
      } catch (e) {
        // Never block login on the binding: the prekey upload and the
        // prekey-count self-check (PUT /keys/identity-binding) repair it.
        debugPrint('[AuthService] identity binding unavailable at login: '
            '${e.runtimeType}');
      }
    }

    return {
      'deviceId': deviceId,
      'identityKey': base64Encode(realPublicKey),
      ...?bindingFields,
      'signedPreKey': signedPreKey,
      'signedPreKeySig': signedPreKeySig,
      'signedPreKeyId': 0,
      'registrationId': 0,
      'deviceName': _getDeviceName(),
      'osType': Platform.isIOS ? 'ios' : 'android',
    };
  }

  /// Get a human-readable device name.
  static String _getDeviceName() {
    if (Platform.isIOS) return 'iPhone';
    if (Platform.isAndroid) return 'Android';
    return 'Unknown';
  }
}

/// W-20: true for the server's 409 IDENTITY_KEY_TAKEN — the identity key sent
/// is held by another account's device.
bool isIdentityKeyTakenResponse(DioException e) {
  if (e.response?.statusCode != 409) return false;
  final data = e.response?.data;
  final error = data is Map ? data['error'] : null;
  return error is Map && error['code'] == 'IDENTITY_KEY_TAKEN';
}
