/// @file        client_build_test.dart
/// @description Minimum-build gate, app side: the build number (APP_BUILD define or the platform
///              value), the X-SnowChat-Build header on requests, a 426 CLIENT_UPGRADE_REQUIRED
///              recorded with its minimum build (first refusal wins, other errors ignored), the
///              socket refusal text, the download page, and TokenManager on a refused build: one
///              call, no retry, no expiredHard, tokens kept; ApiClient sends nothing once refused.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-11-30
/// @lastUpdated 2026-12-01 (the download page is a build setting, not the server's site — SC-49). Earlier 2026-11-30
///
/// @functions
///  - _Adapter: HttpClientAdapter that records the request and returns a fixed answer
///  - test groups: build number, interceptor, 426 parsing, socket text, TokenManager
library;

import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:snowchat/core/network/api_client.dart';
import 'package:snowchat/core/network/client_build.dart';
import 'package:snowchat/core/network/token_manager.dart';
import 'package:snowchat/core/storage/secure_storage.dart';
import 'package:snowchat/utils/version.dart';

class _Adapter implements HttpClientAdapter {
  _Adapter(this.status, this.body);
  final int status;
  final Map<String, dynamic> body;
  RequestOptions? last;

  @override
  Future<ResponseBody> fetch(RequestOptions options, Stream<Uint8List>? requestStream, Future<void>? cancelFuture) async {
    last = options;
    return ResponseBody.fromString(jsonEncode(body), status, headers: {
      Headers.contentTypeHeader: ['application/json'],
    });
  }

  @override
  void close({bool force = false}) {}
}

Dio _dio(_Adapter adapter, int? build) {
  final dio = Dio(BaseOptions(baseUrl: 'http://localhost'));
  dio.httpClientAdapter = adapter;
  dio.interceptors.add(ClientBuildInterceptor(buildNumber: () async => build));
  return dio;
}

const _refused = {
  'error': {'minBuild': 1009, 'code': 'CLIENT_UPGRADE_REQUIRED', 'message': 'Update SnowChat to build 1009 or later'},
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    const channel = MethodChannel('snowchat/keychain_relaxed');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async => null);
    TokenManager.registerMainIsolateOwner();
  });

  setUp(resetUpgradeRequiredForTest);

  group('build number', () {
    test('the APP_BUILD define wins', () {
      expect(resolveAppBuild(definedBuild: 1009, rawBuildNumber: '3009'), 1009);
    });
    test('without the define, the platform value as is (no prefix stripping)', () {
      expect(resolveAppBuild(definedBuild: 0, rawBuildNumber: '1009'), 1009);
      expect(resolveAppBuild(definedBuild: 0, rawBuildNumber: '306'), 306);
    });
    test('an unreadable platform value is null', () {
      expect(resolveAppBuild(definedBuild: 0, rawBuildNumber: ''), isNull);
      expect(resolveAppBuild(definedBuild: 0, rawBuildNumber: 'abc'), isNull);
      expect(resolveAppBuild(definedBuild: 0, rawBuildNumber: '0'), isNull);
    });
  });

  group('interceptor', () {
    test('adds X-SnowChat-Build', () async {
      final adapter = _Adapter(200, {'ok': true});
      await _dio(adapter, 1009).get('/users/me');
      expect(adapter.last?.headers[kClientBuildHeader], '1009');
      expect(clientUpgradeRequired.value, isNull);
    });
    test('no header when the build is unknown', () async {
      final adapter = _Adapter(200, {'ok': true});
      await _dio(adapter, null).get('/users/me');
      expect(adapter.last?.headers.containsKey(kClientBuildHeader), isFalse);
    });
    test('a 426 refusal is recorded with its minimum build', () async {
      final adapter = _Adapter(426, _refused);
      await expectLater(_dio(adapter, 1008).post('/auth/challenge'), throwsA(isA<DioException>()));
      expect(clientUpgradeRequired.value, 1009);
    });
    test('other errors are not a refusal', () async {
      await expectLater(
        _dio(_Adapter(401, {'error': {'code': 'INVALID_TOKEN'}}), 1009).get('/users/me'),
        throwsA(isA<DioException>()),
      );
      await expectLater(
        _dio(_Adapter(426, {'error': {'code': 'SOMETHING_ELSE'}}), 1009).get('/users/me'),
        throwsA(isA<DioException>()),
      );
      expect(clientUpgradeRequired.value, isNull);
    });
    test('the first refusal wins', () {
      reportUpgradeRequired(1009);
      reportUpgradeRequired(0);
      expect(clientUpgradeRequired.value, 1009);
    });
  });

  group('socket and download page', () {
    test('the socket refusal is recognised, a token error is not', () {
      expect(isSocketUpgradeRequired(Exception('CLIENT_UPGRADE_REQUIRED')), isTrue);
      expect(isSocketUpgradeRequired('jwt expired: INVALID_TOKEN'), isFalse);
      expect(isSocketUpgradeRequired(null), isFalse);
    });
    test('the download page comes only from the release build (SC-49) — none in a test build', () {
      expect(downloadPageUri(), isNull);
      expect(() => assertReleaseDownloadInfo(isAndroid: true), returnsNormally,
          reason: 'not a release build: nothing to enforce');
    });
  });

  group('ApiClient after a refusal', () {
    test('requests fail at once, nothing is sent', () async {
      final client = ApiClient(baseUrl: 'http://localhost');
      final adapter = _Adapter(200, {'ok': true});
      client.dioForTest.httpClientAdapter = adapter;
      reportUpgradeRequired(1009);
      await expectLater(client.get('/users/me'), throwsA(isA<DioException>()));
      expect(adapter.last, isNull);
    });
  });

  group('TokenManager on a refused build', () {
    test('one call, rethrown, no expiredHard, tokens kept', () async {
      final storage = _MemoryStorage();
      var calls = 0;
      final tm = TokenManager(
        storage: storage,
        refreshFn: (refresh, attemptId) async {
          calls++;
          throw const RefreshUpgradeRequired(1009);
        },
      );
      final events = <TokenEvent>[];
      final sub = tm.events.listen(events.add);
      await tm.setFromLogin(TokenSnapshot.fromTokens(
        access: _makeJwt(expSec: DateTime.now().millisecondsSinceEpoch ~/ 1000 + 30),
        refresh: 'refresh-token',
        version: 1,
      ));
      await expectLater(tm.ensureFresh(reason: 'test'), throwsA(isA<RefreshUpgradeRequired>()));
      await Future<void>.delayed(Duration.zero);
      expect(calls, 1);
      expect(events.where((e) => e.type == TokenEventType.expiredHard), isEmpty);
      expect(tm.snapshot, isNotNull);
      expect(tm.snapshot!.refresh, 'refresh-token');
      await sub.cancel();
      tm.dispose();
    });
  });
}

String _makeJwt({required int expSec}) {
  String b64(Map<String, dynamic> m) =>
      base64Url.encode(utf8.encode(jsonEncode(m))).replaceAll('=', '');
  return '${b64({'alg': 'HS256', 'typ': 'JWT'})}.${b64({'exp': expSec, 'sub': 'u'})}.sig';
}

class _MemoryStorage extends SecureStorageService {
  final Map<String, String> _data = {};
  @override
  Future<void> write(String key, String value) async => _data[key] = value;
  @override
  Future<String?> read(String key) async => _data[key];
  @override
  Future<void> delete(String key) async => _data.remove(key);
}
