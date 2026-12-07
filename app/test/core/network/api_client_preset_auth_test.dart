/// @file        api_client_preset_auth_test.dart
/// @description SC-61: postWithAccessToken sends the token the caller holds and leaves the
///              TokenManager out — no pre-flight refresh, and a 401 is the answer (no refresh, no
///              retry). The app reset logs out with it after the manager is closed.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-06
/// @lastUpdated 2026-12-06
///
/// @functions
///  - _Adapter: HttpClientAdapter that records each request and returns a fixed status
///  - main(): the cases
library;

import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:snowchat/core/network/api_client.dart';
import 'package:snowchat/core/network/token_manager.dart';
import 'package:snowchat/core/storage/secure_storage.dart';

class _Adapter implements HttpClientAdapter {
  _Adapter(this.status);
  final int status;
  final List<RequestOptions> requests = [];

  @override
  Future<ResponseBody> fetch(RequestOptions options,
      Stream<Uint8List>? requestStream, Future<void>? cancelFuture) async {
    requests.add(options);
    return ResponseBody.fromString(jsonEncode({'ok': status == 200}), status,
        headers: {
          Headers.contentTypeHeader: ['application/json'],
        });
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  ApiClient clientWith(_Adapter adapter, void Function() onTokenAsked) {
    final client = ApiClient(baseUrl: 'http://localhost');
    client.dioForTest.httpClientAdapter = adapter;
    client.tokenProvider = () {
      onTokenAsked();
      throw StateError('the TokenManager must not be asked');
    };
    return client;
  }

  test('the held token goes out as is; the TokenManager is not asked', () async {
    final adapter = _Adapter(200);
    var asked = 0;
    final client = clientWith(adapter, () => asked++);
    final res = await client.postWithAccessToken<dynamic>('/auth/logout',
        accessToken: 'held-token');
    expect(res.statusCode, 200);
    expect(adapter.requests.single.headers['Authorization'], 'Bearer held-token');
    expect(asked, 0);
  });

  test('a 401 is the answer: no refresh, no retry', () async {
    final adapter = _Adapter(401);
    var asked = 0;
    final client = clientWith(adapter, () => asked++);
    await expectLater(
        client.postWithAccessToken<dynamic>('/auth/logout',
            accessToken: 'held-token'),
        throwsA(isA<DioException>()));
    expect(adapter.requests.length, 1, reason: 'sent once, not retried');
    expect(asked, 0, reason: 'no refresh through the TokenManager');
  });

  test('an ordinary request still goes through the TokenManager', () async {
    final adapter = _Adapter(200);
    var asked = 0;
    final client = ApiClient(baseUrl: 'http://localhost');
    client.dioForTest.httpClientAdapter = adapter;
    final closed = TokenManager(
      storage: _NoStorage(),
      refreshFn: (_, _) async => throw StateError('unused'),
    )..close();
    client.tokenProvider = () {
      asked++;
      return closed;
    };
    await client.post<dynamic>('/users/me');
    expect(asked, 1, reason: 'the preset path is the only one that skips it');
    expect(adapter.requests.single.headers['Authorization'], isNull,
        reason: 'a closed manager hands out no token');
  });
}

/// Storage that is never reached: the closed manager reads and writes nothing.
class _NoStorage extends SecureStorageService {
  @override
  Future<String?> read(String key) async => throw StateError('not reached');
  @override
  Future<void> write(String key, String value) async => throw StateError('not reached');
  @override
  Future<void> delete(String key) async => throw StateError('not reached');
}
