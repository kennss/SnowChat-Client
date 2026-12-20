/// @file        voip_push_service.dart
/// @description iOS PushKit (VoIP) token registration with the SnowChat
///              server. Takes the token from the call plugin
///              (flutter_native_callkit — its VoipToken event through
///              CallKitManager.voipTokenUpdates, and CallKitManager.voipToken
///              for the stored one) and PUTs the hex token to
///              /devices/voip-token.
///              iOS only — no-op on Android.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-04-29
/// @lastUpdated 2026-12-20 (the token goes up again after every login — on a logout, expiredHard or deviceReplaced
///              event the uploaded token is forgotten, on a login event the plugin's token is read and PUT again, even
///              when it is the same token: the server clears a token when another account registers it or a session
///              ends, design Documentation/TO-DO/2026-12-19-account-switch-isolation-design.md §3.5). Earlier 2026-12-19 (flutter_native_callkit — the stored token is read through the injected readVoipToken
///              (CallKitManager.voipToken) in place of the fork's getDevicePushTokenVoIP; failures are logged by type only —
///              design Documentation/TO-DO/2026-12-18-native-callkit-design.md §8). Earlier 2026-12-06 (the token comes from CallKitManager.voipTokenUpdates — this service no longer listens to
///              FlutterCallkitIncoming.onEvent: the plugin keeps one native event sink, and this listener took it
///              from CallKitManager, so no CallKit accept reached Dart on iOS in 1010/1011). Earlier 2026-11-22 (the device id travels in the body: PUT /devices/voip-token { deviceId, voipPushToken } — contract §12.1). Earlier 2026-04-29 (Phase E-2 #2 fix: poll loop retries on upload
///              failure instead of exiting; window extended 30s → 60s + slow
///              retry 30min. Release-build race fix where the first PUT lost
///              the token forever.)
///
/// @functions
///  - VoipPushService.start(): listen to CallKitManager.voipTokenUpdates and poll the plugin's stored token (readVoipToken)
///  - VoipPushService.reupload(): read the plugin's token and PUT it again (a login), retrying a few times
///  - VoipPushService.forgetUploadedToken(): the session ended — the next login uploads whatever token there is
///  - VoipPushService.dispose(): cancel subscriptions
///  - VoipPushService._upload(): returns bool — caller retries on failure

library;

import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';

import '../network/api_client.dart';
import '../network/api_endpoints.dart';
import '../network/token_manager.dart';
import '../storage/secure_storage.dart';

class VoipPushService {
  VoipPushService({
    required ApiClient apiClient,
    required SecureStorageService secureStorage,
    required Stream<String> voipTokenUpdates,
    required Future<String?> Function() readVoipToken,
    Stream<TokenEvent>? sessionEvents,
    bool? isIOS,
    Duration reuploadRetryDelay = const Duration(seconds: 5),
  })  : _apiClient = apiClient,
        _secureStorage = secureStorage,
        _voipTokenUpdates = voipTokenUpdates,
        _readVoipToken = readVoipToken,
        _isIOS = isIOS ?? Platform.isIOS,
        _reuploadRetryDelay = reuploadRetryDelay {
    // §3.5: the server clears this device's VoIP token when the session ends
    // (logout, refresh reuse, expired session) or another account registers
    // it, so every login in this container uploads it again — start() runs
    // once per container and skips a token it already sent.
    if (_isIOS && sessionEvents != null) {
      _sessionSub = sessionEvents.listen((event) {
        switch (event.type) {
          case TokenEventType.logout:
          case TokenEventType.expiredHard:
          case TokenEventType.deviceReplaced:
            forgetUploadedToken();
          case TokenEventType.login:
            unawaited(reupload());
          case TokenEventType.hydrated:
          case TokenEventType.refreshed:
            break;
        }
      });
    }
  }

  final bool _isIOS;

  /// The wait between the attempts of [reupload].
  final Duration _reuploadRetryDelay;

  /// Attempts of one [reupload] (the device id or the network may lag the
  /// login by a few seconds).
  static const int reuploadAttempts = 6;
  StreamSubscription<TokenEvent>? _sessionSub;

  /// Bumped by every [reupload] and [forgetUploadedToken]: an older retry loop
  /// stops.
  int _reuploadGeneration = 0;
  bool _disposed = false;

  final ApiClient _apiClient;
  final SecureStorageService _secureStorage;

  /// CallKitManager.voipTokenUpdates — the app's one listener on the plugin's
  /// events in this engine is CallKitManager (design §8.1; in 1010/1011 a
  /// second listener here took the fork's single sink from it).
  final Stream<String> _voipTokenUpdates;

  /// The token the plugin holds now (CallKitManager.voipToken), or null.
  final Future<String?> Function() _readVoipToken;
  StreamSubscription<String>? _sub;
  String? _lastUploadedToken;

  /// Start listening + polling. Idempotent — calling twice returns immediately.
  Future<void> start() async {
    debugPrint('[VoipPush] start() entered platform=${Platform.operatingSystem} build=${DateTime.now().toIso8601String()}');
    if (!_isIOS) return;
    if (_sub != null || _disposed) return;

    // Path 1: the token as the plugin reports it, through CallKitManager —
    // the app's only listener on the plugin's events. A report before this
    // subscription is not replayed — path 2 below covers it.
    _sub = _voipTokenUpdates.listen((token) async {
      if (token == _lastUploadedToken) return;
      await _upload(token);
    });
    debugPrint('[VoipPush] subscribed to VoIP token updates');

    // Path 2 (fallback): read the plugin's token every second for the first
    // 60 s, then slowly — the plugin holds the latest token even if our event
    // listener missed the emission. Upload once it appears + matches the
    // dedup guard.
    unawaited(_pollUntilTokenSeen());
  }

  Future<void> _pollUntilTokenSeen() async {
    // Initial poll: 60 attempts × 1s = 60s. Token usually arrives within 5s,
    // but auth (JWT) and device_id (secure storage) need to be ready first
    // — release builds race differently than debug due to AOT timing.
    for (var i = 0; i < 60; i++) {
      await Future.delayed(const Duration(seconds: 1));
      try {
        final token = (await _readVoipToken())?.trim() ?? '';
        if (token.isEmpty) continue;
        if (token == _lastUploadedToken) return; // already done
        debugPrint('[VoipPush] poll[$i]: plugin token len=${token.length}');
        if (await _upload(token)) return; // success
        // upload failed — continue polling so the next iteration retries
      } catch (e) {
        debugPrint('[VoipPush] poll[$i] failed (${e.runtimeType})');
      }
    }
    debugPrint('[VoipPush] initial poll exhausted (60s) — switching to slow retry');
    // Slow retry: every 30s for 30min (60 iterations). Covers cases where
    // the first 60s window expired before auth/device_id was ready.
    for (var i = 0; i < 60; i++) {
      await Future.delayed(const Duration(seconds: 30));
      try {
        final token = (await _readVoipToken())?.trim() ?? '';
        if (token.isEmpty) continue;
        if (token == _lastUploadedToken) return;
        debugPrint('[VoipPush] slowRetry[$i]: token len=${token.length}');
        if (await _upload(token)) return;
      } catch (e) {
        debugPrint('[VoipPush] slowRetry[$i] failed (${e.runtimeType})');
      }
    }
    debugPrint('[VoipPush] slow retry exhausted (30min) — gave up');
  }

  /// Returns true on successful upload, false on any failure (deferred or error).
  /// Caller relies on this to decide whether to keep retrying.
  Future<bool> _upload(String token) async {
    final deviceId = await _secureStorage.read('device_id');
    if (deviceId == null || deviceId.isEmpty) {
      debugPrint('[VoipPush] no deviceId yet — defer upload');
      return false;
    }
    try {
      await _apiClient.put(
        ApiEndpoints.deviceVoipToken,
        data: {'deviceId': deviceId, 'voipPushToken': token},
      );
      _lastUploadedToken = token;
      debugPrint('[VoipPush] uploaded token len=${token.length}');
      return true;
    } catch (e) {
      debugPrint('[VoipPush] upload failed (${e.runtimeType})');
      return false;
    }
  }

  /// The session ended (logout, expiredHard, deviceReplaced): the server may
  /// have cleared the token, so the next login uploads it even when it is the
  /// same one. A retry of an earlier [reupload] stops.
  void forgetUploadedToken() {
    _reuploadGeneration++;
    _lastUploadedToken = null;
  }

  /// A login: read the plugin's token and PUT it again, whatever was sent
  /// before (§3.5). Retries [reuploadAttempts] times, [_reuploadRetryDelay]
  /// apart, while no newer login or logout came. Returns whether it went up.
  Future<bool> reupload() async {
    if (!_isIOS || _disposed) return false;
    final generation = ++_reuploadGeneration;
    _lastUploadedToken = null;
    for (var attempt = 0; attempt < reuploadAttempts; attempt++) {
      if (attempt > 0) await Future<void>.delayed(_reuploadRetryDelay);
      if (_disposed || generation != _reuploadGeneration) return false;
      try {
        final token = (await _readVoipToken())?.trim() ?? '';
        if (token.isEmpty) continue;
        if (_disposed || generation != _reuploadGeneration) return false;
        if (await _upload(token)) return true;
      } catch (e) {
        debugPrint('[VoipPush] reupload[$attempt] failed (${e.runtimeType})');
      }
    }
    debugPrint('[VoipPush] reupload gave up');
    return false;
  }

  void dispose() {
    _disposed = true;
    _reuploadGeneration++;
    _sub?.cancel();
    _sub = null;
    _sessionSub?.cancel();
    _sessionSub = null;
  }
}
