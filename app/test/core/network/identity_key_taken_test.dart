/// @file        identity_key_taken_test.dart
/// @description W-20 D1 (design 2026-12-14-w20-identity-key-one-account §9): a login the server answers with 409
///              IDENTITY_KEY_TAKEN — another account's device holds this device's identity key — replaces the Signal
///              identity once and logs in again with the new key; a second such answer is not retried.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-15
/// @lastUpdated 2026-12-22 (the state is in SignalStateStore). Earlier 2026-12-15
///
/// @functions
///  - main(): the cases above
///  - _Server: an ApiClient fake that answers the challenge and refuses the first [refusals] verifies with 409
library;

import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:snowchat/core/crypto/identity_manager.dart';
import 'package:snowchat/core/crypto/signal_protocol_service.dart';
import 'package:snowchat/core/crypto/verified_identity_store.dart';
import 'package:snowchat/core/network/api_client.dart';
import 'package:snowchat/core/network/api_endpoints.dart';
import 'package:snowchat/core/network/auth_service.dart';

import '../crypto/identity_test_support.dart';
import '../crypto/memory_state_store.dart';

/// A JWT the token code can read (only its exp claim is decoded).
String _jwt() {
  String part(Map<String, Object> m) => base64Url.encode(utf8.encode(jsonEncode(m))).replaceAll('=', '');
  final exp = DateTime.now().add(const Duration(minutes: 10)).millisecondsSinceEpoch ~/ 1000;
  return '${part({'alg': 'HS256'})}.${part({'exp': exp})}.c2ln';
}

class _Server extends Fake implements ApiClient {
  _Server(this.refusals);

  /// How many verifies are refused with 409 IDENTITY_KEY_TAKEN before one is taken.
  final int refusals;

  /// The identity key of each verify, in order.
  final List<String> identityKeys = [];

  @override
  Future<Response<T>> post<T>(String path, {dynamic data, Map<String, dynamic>? queryParameters, Options? options}) async {
    final request = RequestOptions(path: path);
    if (path == ApiEndpoints.authChallenge) {
      return Response<T>(
        requestOptions: request,
        statusCode: 200,
        data: {'nonce': '0f6e5b1c-2d3a-4b5c-8d9e-0a1b2c3d4e5f-${DateTime.now().millisecondsSinceEpoch.toRadixString(36)}'}
            as T,
      );
    }
    if (path == ApiEndpoints.authVerify) {
      final deviceInfo = (data as Map)['deviceInfo'] as Map;
      identityKeys.add(deviceInfo['identityKey'] as String);
      if (identityKeys.length <= refusals) {
        throw DioException(
          requestOptions: request,
          response: Response<dynamic>(requestOptions: request, statusCode: 409, data: {
            'error': {'code': 'IDENTITY_KEY_TAKEN', 'message': 'identityKey is registered to another account'},
          }),
          type: DioExceptionType.badResponse,
        );
      }
      return Response<T>(
        requestOptions: request,
        statusCode: 200,
        data: {'token': _jwt(), 'refreshToken': _jwt(), 'accountMaxIdentityBindingEpoch': null} as T,
      );
    }
    throw StateError('unexpected request $path');
  }
}

void main() {
  late InMemorySecureStorage storage;
  late IdentityManager identity;
  late int replacements;

  setUp(() async {
    storage = InMemorySecureStorage();
    identity = IdentityManager(storage)
      ..setSignalService(SignalProtocolService(
        identityStore: VerifiedIdentityStore(storage),
        stateStore: MemorySignalStateStore(),
      ));
    await identity.createIdentity();
    await identity.generateSignalIdentityKey();
    replacements = 0;
  });

  AuthService auth(_Server server) => AuthService(
        apiClient: server,
        identityManager: identity,
        secureStorage: storage,
        // What SignalSessionManager.replaceSignalIdentity does to the identity itself.
        replaceSignalIdentity: () async {
          replacements++;
          await identity.deleteSignalIdentity();
          await identity.generateSignalIdentityKey();
        },
      );

  test('409 IDENTITY_KEY_TAKEN: a new identity, and the login goes through with it', () async {
    final before = await identity.getSignalPublicKey();
    final edBefore = await identity.getSignalVerifyKey();
    final server = _Server(1);

    final snapshot = await auth(server).authenticate();

    expect(snapshot.access, isNotEmpty);
    expect(replacements, 1);
    expect(server.identityKeys, hasLength(2));
    expect(server.identityKeys.first, base64Encode(before!));
    final after = await identity.getSignalPublicKey();
    expect(server.identityKeys.last, base64Encode(after!));
    expect(after, isNot(equals(before)));
    expect(await identity.getSignalVerifyKey(), isNot(equals(edBefore)),
        reason: 'the Ed25519 key is new too — it was bound to the old identity');
  });

  test('a second 409 is not retried', () async {
    final server = _Server(2);
    await expectLater(auth(server).authenticate(), throwsA(isA<DioException>()));
    expect(replacements, 1);
    expect(server.identityKeys, hasLength(2));
  });

  test('the 409 of another code is not this answer', () {
    final request = RequestOptions(path: ApiEndpoints.authVerify);
    DioException answer(int status, String code) => DioException(
          requestOptions: request,
          response: Response<dynamic>(requestOptions: request, statusCode: status, data: {
            'error': {'code': code, 'message': ''},
          }),
        );
    expect(isIdentityKeyTakenResponse(answer(409, 'IDENTITY_KEY_TAKEN')), isTrue);
    expect(isIdentityKeyTakenResponse(answer(409, 'BLOCK_LIMIT')), isFalse);
    expect(isIdentityKeyTakenResponse(answer(403, 'IDENTITY_KEY_TAKEN')), isFalse);
  });
}
