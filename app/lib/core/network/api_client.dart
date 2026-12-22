/// @file        api_client.dart
/// @description Dio-based HTTP client. Handles REST communication with the SnowChat API server.
///              Phase 11 (2026-05-03): integrates TokenManager SSoT. Every
///              request is preceded by `tokenManager.ensureFresh(reason:
///              'pre-flight')` so the Authorization header always carries a
///              JWT with > 5 min remaining TTL. 401 responses trigger one
///              follow-up `ensureFresh(reason: 'on-401')` + a single retry
///              with the rotated bearer. Hard refresh failure (3× retries
///              exhausted inside TokenManager) propagates as the original
///              DioException.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-03-29
/// @lastUpdated 2026-12-22 (the Date header of every answer goes to TrustedTime). Earlier 2026-12-09 (WorkProofInterceptor — a sign-up or login past a prefix ceiling brings work, R-06; /org/keys is
///              read without a login — stage 3-5). Earlier 2026-12-06 (postWithAccessToken: a request that carries a token the caller holds — no
///              pre-flight ensureFresh, no 401 refresh; the app reset logs out with it after the
///              TokenManager is closed and the identity wiped — SC-61). Earlier 2026-12-01 (a 401 forces one refresh of the refused token — SC-07 / SC-45). Earlier 2026-11-30 (ClientBuildInterceptor first: every request carries X-SnowChat-Build, a 426 CLIENT_UPGRADE_REQUIRED shows the update screen — client_build.dart; once refused, requests fail at once instead of refreshing and asking again). Earlier 2026-11-22 (/auth/server-key left the auth-exempt set — the app pins the Sealed key and never calls it). Earlier 2026-11-12 (the logging interceptor printed every request and response body and header in ALL build modes — tokens included; replaced by a debug-only method/path/status trace). Earlier 2026-05-03 (Phase 11 — onTokenRefresh callback removed; pre-flight + 401 retry both go through TokenManager.ensureFresh)
///
/// @functions
///  - ApiClient: Dio-based HTTP client class with TokenManager integration
///  - ApiClient.tokenProvider: callback supplying the current TokenManager instance
///  - ApiClient.get(): GET request
///  - ApiClient.post(): POST request
///  - ApiClient.postRaw(): raw binary POST request (file upload)
///  - ApiClient.postWithAccessToken(): POST with a token the caller holds — TokenManager left out (SC-61)
///  - ApiClient.put(): PUT request
///  - ApiClient.patch(): PATCH request
///  - ApiClient.delete(): DELETE request
///  - ApiClient.upload(): multipart file upload

import 'dart:io' show HttpDate, HttpException;

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';

import '../time/trusted_time.dart';
import 'api_endpoints.dart';
import 'client_build.dart';
import 'token_manager.dart';
import 'work_proof.dart';

/// Dio-based HTTP client for SnowChat API.
class ApiClient {
  late final Dio _dio;

  /// The underlying Dio, for tests that swap its adapter.
  @visibleForTesting
  Dio get dioForTest => _dio;

  /// Phase 11: callback that returns the current TokenManager. Wired by
  /// `apiClientProvider` in `providers.dart`. Must be set before the first
  /// authenticated request, otherwise the request goes out without a bearer.
  TokenManager Function()? tokenProvider;

  /// Endpoints exempt from the pre-flight ensureFresh gate. The /auth/refresh
  /// route in particular MUST not recurse through ensureFresh — it would
  /// deadlock on the same `_inflight` mutex. /auth/challenge and /auth/verify
  /// run pre-authentication (no token to refresh).
  static const Set<String> _authExemptPaths = {
    '/auth/register',
    '/auth/challenge',
    '/auth/verify',
    '/auth/refresh',
    // Stage 3-5: the organisation's key statements — read before sign-up too.
    '/org/keys',
  };

  ApiClient({String? baseUrl}) {
    _dio = Dio(
      BaseOptions(
        baseUrl: baseUrl ?? ApiEndpoints.getBaseUrl(),
        connectTimeout: const Duration(seconds: 15),
        receiveTimeout: const Duration(seconds: 15),
        headers: {
          'Content-Type': 'application/json',
          'Accept': 'application/json',
        },
      ),
    );

    // The minimum-build gate: this build's number on every request, and a
    // 426 CLIENT_UPGRADE_REQUIRED recorded for the update screen.
    _dio.interceptors.add(ClientBuildInterceptor());

    // Request trace for debug builds only: method, path and status. Headers
    // and bodies are never written anywhere — they carry bearer / refresh
    // tokens, prekey bundles, sender certificates and queue envelopes, and a
    // release build's console output is readable from the device log.
    if (kDebugMode) {
      _dio.interceptors.add(InterceptorsWrapper(
        onResponse: (response, handler) {
          debugPrint('[API] ${response.requestOptions.method} '
              '${response.requestOptions.path} → ${response.statusCode}');
          handler.next(response);
        },
        onError: (error, handler) {
          debugPrint('[API] ${error.requestOptions.method} '
              '${error.requestOptions.path} → '
              '${error.response?.statusCode ?? error.type.name}');
          handler.next(error);
        },
      ));
    }

    // The server's clock, for what is deleted by its age (TrustedTime).
    _dio.interceptors.add(InterceptorsWrapper(
      onResponse: (response, handler) {
        _noteServerTime(response);
        handler.next(response);
      },
      onError: (error, handler) {
        _noteServerTime(error.response);
        handler.next(error);
      },
    ));

    // R-06: past a prefix ceiling the server asks for work (429 WORK_REQUIRED)
    // instead of refusing — solved off the main isolate, sent once more.
    _dio.interceptors.add(WorkProofInterceptor(_dio));

    // Phase 11: pre-flight + 401 retry, both via TokenManager.ensureFresh.
    // The interceptor uses `extra['_retried']` to clamp retries to a single
    // attempt — TokenManager owns the 3× backoff inside ensureFresh.
    _dio.interceptors.add(InterceptorsWrapper(
      onRequest: (options, handler) async {
        // The server refused this build: every request would be refused the
        // same way (after a refresh attempt each) — fail here instead.
        final minBuild = clientUpgradeRequired.value;
        if (minBuild != null) {
          return handler.reject(DioException(
            requestOptions: options,
            type: DioExceptionType.cancel,
            error: RefreshUpgradeRequired(minBuild),
          ));
        }
        if (_authExemptPaths.contains(options.path)) {
          return handler.next(options);
        }
        // SC-61: the caller set the token itself (postWithAccessToken).
        if (options.extra[_presetAuthorizationKey] == true) {
          return handler.next(options);
        }
        final tm = tokenProvider?.call();
        if (tm == null) {
          // Token plumbing not wired yet — let the request go out unauthenticated;
          // server returns 401 and the bootstrap path handles it.
          return handler.next(options);
        }
        try {
          final snap = await tm.ensureFresh(reason: 'pre-flight');
          options.headers['Authorization'] = 'Bearer ${snap.access}';
        } catch (e) {
          // ensureFresh failed (no snapshot yet, or 3× refresh exhausted).
          // Surface the original API call's failure rather than aborting here
          // — TokenManager already emitted expiredHard so the UI navigates.
          debugPrint('[ApiClient] pre-flight ensureFresh failed: $e');
        }
        return handler.next(options);
      },
      onError: (error, handler) async {
        final alreadyRetried = error.requestOptions.extra['_retried'] == true;
        if (error.response?.statusCode != 401 || alreadyRetried) {
          return handler.next(error);
        }
        final options = error.requestOptions;
        if (_authExemptPaths.contains(options.path)) {
          // refresh / challenge / verify produced 401 — let it propagate.
          return handler.next(error);
        }
        // SC-61: a caller-held token is not refreshed — the 401 is the answer.
        if (options.extra[_presetAuthorizationKey] == true) {
          return handler.next(error);
        }
        final tm = tokenProvider?.call();
        if (tm == null) {
          return handler.next(error);
        }
        try {
          // The token this request carried: refused, so one refresh is forced
          // whatever its remaining time (a session can end early — §3.2).
          final sent = (options.headers['Authorization'] as String?)?.replaceFirst('Bearer ', '');
          final snap = await tm.ensureFresh(reason: 'on-401', rejectedAccess: sent);
          options.headers['Authorization'] = 'Bearer ${snap.access}';
          options.extra['_retried'] = true;
          final response = await _dio.fetch(options);
          return handler.resolve(response);
        } catch (_) {
          // Refresh fully failed — propagate the original 401.
          return handler.next(error);
        }
      },
    ));
  }

  static void _noteServerTime(Response<dynamic>? response) {
    final date = response?.headers.value('date');
    if (date == null) return;
    try {
      TrustedTime.sawServer(HttpDate.parse(date).millisecondsSinceEpoch);
    } on HttpException catch (_) {
      // Not a date: no server time from this answer.
    }
  }

  /// Marks a request whose Authorization the caller set (postWithAccessToken).
  static const String _presetAuthorizationKey = 'presetAuthorization';

  // --- HTTP Methods ---

  /// POST carrying [accessToken], a token the caller holds in memory. The
  /// TokenManager is left out: no pre-flight refresh and no refresh on 401.
  /// SC-61: the app reset closes the manager and wipes the identity before it
  /// logs out with the token it kept, so nothing can log in again meanwhile.
  Future<Response<T>> postWithAccessToken<T>(
    String path, {
    required String accessToken,
    dynamic data,
  }) {
    return _dio.post<T>(
      path,
      data: data,
      options: Options(
        headers: {'Authorization': 'Bearer $accessToken'},
        extra: {_presetAuthorizationKey: true},
      ),
    );
  }

  Future<Response<T>> get<T>(
    String path, {
    Map<String, dynamic>? queryParameters,
  }) {
    return _dio.get<T>(path, queryParameters: queryParameters);
  }

  Future<Response<T>> post<T>(
    String path, {
    dynamic data,
    Map<String, dynamic>? queryParameters,
    Options? options,
  }) {
    return _dio.post<T>(path, data: data, queryParameters: queryParameters, options: options);
  }

  /// POST with raw binary body and custom headers (for file uploads).
  Future<Response<T>> postRaw<T>(
    String path, {
    required List<int> bytes,
    required Map<String, String> headers,
  }) {
    return _dio.post<T>(
      path,
      data: Stream.fromIterable([bytes]),
      options: Options(
        headers: {
          ...headers,
          'Content-Length': bytes.length,
        },
      ),
    );
  }

  Future<Response<T>> put<T>(
    String path, {
    dynamic data,
  }) {
    return _dio.put<T>(path, data: data);
  }

  Future<Response<T>> patch<T>(
    String path, {
    dynamic data,
  }) {
    return _dio.patch<T>(path, data: data);
  }

  Future<Response<T>> delete<T>(String path) {
    return _dio.delete<T>(path);
  }

  /// Upload file with multipart form data.
  Future<Response<T>> upload<T>(
    String path, {
    required FormData formData,
    void Function(int, int)? onSendProgress,
  }) {
    return _dio.post<T>(
      path,
      data: formData,
      onSendProgress: onSendProgress,
    );
  }

  /// Access the underlying Dio instance if needed.
  Dio get dio => _dio;
}
