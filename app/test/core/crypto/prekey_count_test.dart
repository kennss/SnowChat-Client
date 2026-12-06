/// @file        prekey_count_test.dart
/// @description SC-38 (design 2026-11-30-audit-1130-fixes §1.3-1): SignalSessionManager.checkPreKeyCount() never
///              deletes sessions for a count of 0 — it refills; a new device row (hasIdentityBinding false AND count
///              0, the shape of a device that was pushed out and came back) archives the sessions once, not again
///              until the server reports a binding; a response without the field archives nothing.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-01
/// @lastUpdated 2026-12-01
///
/// @functions
///  - main(): the cases above
///  - _ScriptedApi: answers GET /keys/prekey-count with [countData] (offline while null) and takes uploads
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pinenacl/ed25519.dart' as ed;
import 'package:snowchat/core/crypto/identity_binding.dart' show bytesToHexLower;
import 'package:snowchat/core/crypto/identity_manager.dart';
import 'package:snowchat/core/crypto/key_derivation.dart';
import 'package:snowchat/core/crypto/session_store.dart';
import 'package:snowchat/core/crypto/signal_protocol_service.dart';
import 'package:snowchat/core/crypto/signal_session_manager.dart';
import 'package:snowchat/core/crypto/verified_identity_store.dart';
import 'package:snowchat/core/network/api_client.dart';
import 'package:snowchat/core/network/api_endpoints.dart';

import 'identity_test_support.dart';

const _doneKey = 'signal_displaced_archive_done';

class _ScriptedApi extends Fake implements ApiClient {
  Map<String, dynamic>? countData;
  int uploads = 0;

  Never _fail(String path) => throw DioException.connectionError(
        requestOptions: RequestOptions(path: path),
        reason: 'offline',
      );

  Response<T> _ok<T>(String path, Object? data) =>
      Response<T>(requestOptions: RequestOptions(path: path), statusCode: 200, data: data as T?);

  @override
  Future<Response<T>> get<T>(String path, {Map<String, dynamic>? queryParameters}) async {
    if (path == ApiEndpoints.preKeyCount && countData != null) return _ok<T>(path, countData);
    _fail(path);
  }

  @override
  Future<Response<T>> post<T>(String path, {dynamic data, Map<String, dynamic>? queryParameters, Options? options}) async {
    if (countData == null) _fail(path);
    if (path == ApiEndpoints.preKeys) uploads++;
    return _ok<T>(path, <String, dynamic>{'bindingAccepted': true});
  }

  @override
  Future<Response<T>> put<T>(String path, {dynamic data}) async {
    if (countData == null) _fail(path);
    return _ok<T>(path, <String, dynamic>{'bindingAccepted': true});
  }
}

class _SessionStore extends Fake implements SessionStore {
  @override
  Future<void> initialize() async {}
}

void main() {
  late Directory dir;
  late InMemorySecureStorage storage;
  late _ScriptedApi api;
  late SignalSessionManager manager;
  late TestParty bob;

  setUp(() async {
    dir = Directory.systemTemp.createTempSync('prekey_count');
    storage = InMemorySecureStorage();
    final seed = Uint8List.fromList(List.filled(32, 21));
    final pub = Uint8List.fromList(ed.SigningKey(seed: seed).verifyKey);
    storage.data['identity_private_key'] = bytesToHexLower(seed);
    storage.data['identity_public_key'] = bytesToHexLower(pub);
    storage.data['snow_chat_id'] = KeyDerivation.deriveSnowChatId(pub);
    storage.data['device_id'] = 'aaaaaaaa-1111-4111-8111-111111111111';
    final signal = SignalProtocolService(identityStore: VerifiedIdentityStore(storage));
    final identity = IdentityManager(storage)..setSignalService(signal);
    await identity.generateSignalIdentityKey();
    api = _ScriptedApi();
    manager = SignalSessionManager(
      signalService: signal,
      apiClient: api,
      secureStorage: storage,
      identityManager: identity,
      sessionStore: _SessionStore(),
      sessionStorePath: () async => '${dir.path}/store.bin',
    );
    await manager.initialize(); // offline: no server answers
    bob = await TestParty.create(seedByte: 2, deviceId: '22222222-2222-4222-8222-222222222222');
    await manager.signal.createSession(
      recipientId: bob.snowId,
      deviceId: bob.deviceId,
      preKeyBundle: bob.bundle(binding: bob.bindingFor(epoch: 1000), accountPublicKey: bob.accountPub),
    );
  });

  tearDown(() => dir.deleteSync(recursive: true));

  Future<bool> hasBob() => manager.signal.hasSession(bob.snowId, bob.deviceId);

  test('a count of 0 refills and keeps every session', () async {
    api.countData = {'count': 0, 'hasEd25519': true, 'hasIdentityBinding': true};
    await manager.checkPreKeyCount();
    expect(await hasBob(), isTrue);
    expect(api.uploads, greaterThan(0), reason: 'one-time prekeys are refilled');
  });

  test('a new device row (no binding, count 0) archives the sessions once', () async {
    api.countData = {'count': 0, 'hasEd25519': true, 'hasIdentityBinding': false};
    await manager.checkPreKeyCount();
    expect(await hasBob(), isFalse);
    expect(storage.data[_doneKey], '1');

    // A session made afterwards is not archived by the next check.
    await manager.signal.createSession(
      recipientId: bob.snowId,
      deviceId: bob.deviceId,
      preKeyBundle: bob.bundle(binding: bob.bindingFor(epoch: 1000), accountPublicKey: bob.accountPub, opkIndex: 1),
    );
    await manager.checkPreKeyCount();
    expect(await hasBob(), isTrue);

    // A binding again: the record is cleared.
    api.countData = {'count': 50, 'hasEd25519': true, 'hasIdentityBinding': true};
    await manager.checkPreKeyCount();
    expect(storage.data.containsKey(_doneKey), isFalse);
  });

  test('a response without the field archives nothing', () async {
    api.countData = {'count': 0, 'hasEd25519': true};
    await manager.checkPreKeyCount();
    expect(await hasBob(), isTrue);
    expect(storage.data.containsKey(_doneKey), isFalse);
  });
}
