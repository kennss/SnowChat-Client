/// @file        account_suspension_test.dart
/// @description Stage 3-3: a login the server answers with 403 ACCOUNT_SUSPENDED makes AuthService.authenticate()
///              throw AccountSuspended and raise accountSuspended (the app covers itself and keeps everything); any
///              other 403 stays a DioException and raises nothing.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-09
/// @lastUpdated 2026-12-15 (AuthService takes replaceSignalIdentity — never called on these answers)
library;

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:snowchat/core/crypto/identity_manager.dart';
import 'package:snowchat/core/network/account_suspension.dart';
import 'package:snowchat/core/network/api_client.dart';
import 'package:snowchat/core/network/auth_service.dart';

import '../crypto/identity_test_support.dart';

class _Refusing extends Fake implements ApiClient {
  _Refusing(this.body);
  final Map<String, Object?> body;

  @override
  Future<Response<T>> post<T>(String path, {dynamic data, Map<String, dynamic>? queryParameters, Options? options}) async {
    final request = RequestOptions(path: path);
    throw DioException(
      requestOptions: request,
      response: Response<dynamic>(requestOptions: request, statusCode: 403, data: body),
      type: DioExceptionType.badResponse,
    );
  }
}

void main() {
  late InMemorySecureStorage storage;
  late IdentityManager identity;

  setUp(() async {
    accountSuspended.value = false;
    storage = InMemorySecureStorage();
    identity = IdentityManager(storage);
    await identity.createIdentity();
  });

  test('403 ACCOUNT_SUSPENDED: AccountSuspended, and the app is told', () async {
    final auth = AuthService(
      apiClient: _Refusing({'error': {'code': 'ACCOUNT_SUSPENDED', 'message': 'This account is suspended'}}),
      identityManager: identity,
      secureStorage: storage,
      replaceSignalIdentity: () async => fail('the identity is not replaced on this answer'),
    );
    await expectLater(auth.authenticate(), throwsA(isA<AccountSuspended>()));
    expect(accountSuspended.value, isTrue);
  });

  test('another 403 stays what it was', () async {
    final auth = AuthService(
      apiClient: _Refusing({'error': {'code': 'FORBIDDEN', 'message': 'Account deletion in progress'}}),
      identityManager: identity,
      secureStorage: storage,
      replaceSignalIdentity: () async => fail('the identity is not replaced on this answer'),
    );
    await expectLater(auth.authenticate(), throwsA(isA<DioException>()));
    expect(accountSuspended.value, isFalse);
  });
}
