/// @file        signal_identity_replace_test.dart
/// @description The whole Signal identity leaves with deleteSignalIdentity(): W-21 — an account deleted on this install
///              does not hand its Ed25519 key to the next account made here (the directory would link the two); W-20 D1
///              — SignalSessionManager.replaceSignalIdentity() makes a new identity (X25519 and Ed25519), drops the old
///              sessions, keeps the account, binds the new keys locally and seals the store under the new key, so the
///              next run of the app opens it.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-15
/// @lastUpdated 2026-12-15
///
/// @functions
///  - main(): the cases above
///  - _Device: a local account with a real Signal identity and a real session manager over a session store file in a
///    temporary directory (as session_manager_archive_test.dart); the server is not reachable
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:snowchat/core/crypto/identity_manager.dart';
import 'package:snowchat/core/crypto/session_store.dart';
import 'package:snowchat/core/crypto/signal_protocol_service.dart';
import 'package:snowchat/core/crypto/signal_session_manager.dart';
import 'package:snowchat/core/crypto/verified_identity_store.dart';
import 'package:snowchat/core/network/api_client.dart';

import 'identity_test_support.dart';

const _epoch = 1000;

/// Every call fails as when the server cannot be reached.
class _OfflineApi extends Fake implements ApiClient {
  Never _fail(String path) => throw DioException.connectionError(
        requestOptions: RequestOptions(path: path),
        reason: 'offline',
      );

  @override
  Future<Response<T>> get<T>(String path, {Map<String, dynamic>? queryParameters}) async => _fail(path);

  @override
  Future<Response<T>> post<T>(String path, {dynamic data, Map<String, dynamic>? queryParameters, Options? options}) async =>
      _fail(path);

  @override
  Future<Response<T>> put<T>(String path, {dynamic data}) async => _fail(path);
}

class _SessionStore extends Fake implements SessionStore {
  @override
  Future<void> initialize() async {}

  @override
  Future<void> deleteAll() async {}
}

class _Device {
  _Device._(this.identity, this.manager);
  final IdentityManager identity;
  final SignalSessionManager manager;

  SignalProtocolService get signal => manager.signal;

  /// One run of the app on [storage]: the account (made the first time) and its Signal identity.
  static Future<_Device> start(InMemorySecureStorage storage, String storePath) async {
    final signal = SignalProtocolService(identityStore: VerifiedIdentityStore(storage));
    final identity = IdentityManager(storage)..setSignalService(signal);
    if (!await identity.hasIdentity()) {
      await identity.createIdentity();
      storage.data['device_id'] = 'aaaaaaaa-1111-4111-8111-111111111111';
      await identity.generateSignalIdentityKey();
    }
    final manager = SignalSessionManager(
      signalService: signal,
      apiClient: _OfflineApi(),
      secureStorage: storage,
      identityManager: identity,
      sessionStore: _SessionStore(),
      sessionStorePath: () async => storePath,
    );
    return _Device._(identity, manager);
  }

  Future<void> connect(TestParty to) => signal.createSession(
        recipientId: to.snowId,
        deviceId: to.deviceId,
        preKeyBundle: to.bundle(binding: to.bindingFor(epoch: _epoch), accountPublicKey: to.accountPub),
      );
}

void main() {
  late Directory dir;
  late String storePath;
  late InMemorySecureStorage storage;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('signal_identity_replace');
    storePath = '${dir.path}/signal_session_store.bin';
    storage = InMemorySecureStorage();
  });
  tearDown(() => dir.deleteSync(recursive: true));

  test('W-21: an account made again on this install gets a new Ed25519 key', () async {
    final signal = SignalProtocolService(identityStore: VerifiedIdentityStore(storage));
    final identity = IdentityManager(storage)..setSignalService(signal);
    await identity.createIdentity();
    await identity.generateSignalIdentityKey();
    final ik1 = await identity.getSignalPublicKey();
    final ed1 = await identity.getSignalVerifyKey();
    expect(ed1, isNotNull);

    await identity.deleteIdentity();
    for (final key in [
      'signal_identity_public_key',
      'signal_identity_private_key',
      'signal_signing_seed',
      'signal_verify_key',
      'signal_registration_id',
      'identity_binding_v1_local',
    ]) {
      expect(storage.data.containsKey(key), isFalse, reason: '$key is gone with the identity');
    }
    expect(signal.hasIdentityKey, isFalse);
    expect(signal.signingKeySeed, isNull, reason: 'the seed in memory would be reused by the next account');

    await identity.createIdentity();
    await identity.generateSignalIdentityKey();
    expect(await identity.getSignalPublicKey(), isNot(equals(ik1)));
    expect(await identity.getSignalVerifyKey(), isNot(equals(ed1)));
  });

  test('W-20 D1: replaceSignalIdentity makes new keys, drops the sessions, keeps the account', () async {
    final bob = await TestParty.create(seedByte: 2, deviceId: '22222222-2222-4222-8222-222222222222');
    final device = await _Device.start(storage, storePath);
    await device.manager.initialize();
    expect(device.manager.isInitialized, isTrue);
    await device.connect(bob);
    expect(await device.signal.hasSession(bob.snowId, bob.deviceId), isTrue);

    final snowId = await device.identity.getSnowChatId();
    final ik1 = await device.identity.getSignalPublicKey();
    final ed1 = await device.identity.getSignalVerifyKey();

    await device.manager.replaceSignalIdentity();

    final ik2 = await device.identity.getSignalPublicKey();
    final ed2 = await device.identity.getSignalVerifyKey();
    expect(ik2, isNot(equals(ik1)));
    expect(ed2, isNot(equals(ed1)));
    expect(device.signal.identityPublicKey, equals(ik2));
    expect(device.signal.verifyKey, equals(ed2));
    expect(await device.identity.getSnowChatId(), snowId, reason: 'the account stays');
    expect(await device.signal.hasSession(bob.snowId, bob.deviceId), isFalse);
    expect(device.manager.isInitialized, isTrue);
    final binding = device.signal.localIdentityBinding;
    expect(binding, isNotNull);
    expect(binding!.covers(deviceId: storage.data['device_id']!, ik: ik2!, edKey: ed2!), isTrue,
        reason: 'type-2 messages carry a binding over the new keys');

    // The next run of the app opens the store sealed under the new key.
    final restarted = await _Device.start(storage, storePath);
    await restarted.manager.initialize();
    expect(restarted.manager.isInitialized, isTrue);
    expect(restarted.signal.identityPublicKey, equals(ik2));
    expect(await restarted.signal.hasSession(bob.snowId, bob.deviceId), isFalse);
    expect(Uint8List.fromList(restarted.signal.verifyKey!), equals(ed2));
  });
}
