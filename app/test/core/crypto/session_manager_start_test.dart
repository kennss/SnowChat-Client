/// @file        session_manager_start_test.dart
/// @description How SignalSessionManager starts (design 2026-12-22-audit-fixes-design §2.7, §3.1): ready before any server check; a device that cannot be read is not ready, is tried again, and never gets a new identity; prekeys are stored before they are sent, sent again when no answer came, and uploaded at once when the store is empty.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-22
/// @lastUpdated 2026-12-22
///
/// @functions
///  - main(): the cases above
///  - _Api: takes uploads, refuses them, or is offline
library;

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pinenacl/ed25519.dart' as ed;
import 'package:snowchat/core/crypto/identity_binding.dart' show bytesToHexLower;
import 'package:snowchat/core/crypto/identity_manager.dart';
import 'package:snowchat/core/crypto/key_derivation.dart';
import 'package:snowchat/core/crypto/signal_protocol_service.dart';
import 'package:snowchat/core/crypto/signal_session_manager.dart';
import 'package:snowchat/core/crypto/signal_state_store.dart';
import 'package:snowchat/core/crypto/verified_identity_store.dart';
import 'package:snowchat/core/network/api_client.dart';
import 'package:snowchat/core/network/api_endpoints.dart';

import 'identity_test_support.dart';
import 'memory_state_store.dart';

enum _Answer { offline, accepts, refuses }

class _Api extends Fake implements ApiClient {
  _Answer answer = _Answer.offline;
  final List<Map<String, dynamic>> uploads = [];
  int calls = 0;

  Future<Response<T>> _call<T>(String path, dynamic data) async {
    calls++;
    final options = RequestOptions(path: path);
    if (path == ApiEndpoints.preKeys) uploads.add((data as Map).cast<String, dynamic>());
    switch (answer) {
      case _Answer.offline:
        throw DioException.connectionError(requestOptions: options, reason: 'offline');
      case _Answer.refuses:
        throw DioException.badResponse(
            statusCode: 400, requestOptions: options, response: Response(requestOptions: options, statusCode: 400));
      case _Answer.accepts:
        final body = path == ApiEndpoints.preKeyCount
            ? {'count': 100, 'hasEd25519': true, 'hasIdentityBinding': true}
            : {'bindingAccepted': true};
        return Response<T>(requestOptions: options, statusCode: 200, data: body as T);
    }
  }

  @override
  Future<Response<T>> get<T>(String path, {Map<String, dynamic>? queryParameters}) => _call<T>(path, null);

  @override
  Future<Response<T>> post<T>(String path, {dynamic data, Map<String, dynamic>? queryParameters, Options? options}) =>
      _call<T>(path, data);

  @override
  Future<Response<T>> put<T>(String path, {dynamic data}) => _call<T>(path, data);
}

class _Storage extends InMemorySecureStorage {
  bool unreadable = false;

  /// The write of this key fails while set.
  String? failKey;

  @override
  Future<void> write(String key, String value) async {
    if (key == failKey) throw StateError('keychain write failed');
    return super.write(key, value);
  }

  @override
  Future<String?> read(String key) async {
    if (unreadable) throw StateError('keychain locked');
    return super.read(key);
  }
}

void main() {
  late _Storage storage;
  late MemorySignalStateStore state;
  late _Api api;

  setUp(() {
    storage = _Storage();
    state = MemorySignalStateStore();
    api = _Api();
    final seed = Uint8List.fromList(List.filled(32, 31));
    final pub = Uint8List.fromList(ed.SigningKey(seed: seed).verifyKey);
    storage.data['identity_private_key'] = bytesToHexLower(seed);
    storage.data['identity_public_key'] = bytesToHexLower(pub);
    storage.data['snow_chat_id'] = KeyDerivation.deriveSnowChatId(pub);
    storage.data['device_id'] = 'bbbbbbbb-1111-4111-8111-111111111111';
  });

  SignalSessionManager run({Duration retry = const Duration(milliseconds: 5)}) {
    final signal = SignalProtocolService(identityStore: VerifiedIdentityStore(storage), stateStore: state);
    final manager = SignalSessionManager(
      signalService: signal,
      apiClient: api,
      secureStorage: storage,
      identityManager: IdentityManager(storage)..setSignalService(signal),
      retryBackoff: (_) => retry,
    );
    addTearDown(manager.dispose);
    return manager;
  }

  List<Object?> oneTimeKeys(Map<String, dynamic> upload) =>
      [for (final k in upload['oneTimePreKeys'] as List) (k as Map)['publicKey']];

  test('ready without the server; the first start makes an identity and sends its prekeys', () async {
    final manager = run();
    await manager.initialize();
    expect(manager.isInitialized, isTrue);
    await manager.whenReady;
    expect(storage.data['signal_identity_public_key'], isNotNull);
    expect(api.uploads, hasLength(1), reason: 'tried at once');
  });

  test('a store that cannot be read: not ready, nothing sent, tried again until it can', () async {
    state.failReads = true;
    final manager = run();
    await expectLater(manager.initialize(), throwsA(isA<SignalNotReady>()));
    expect(manager.isInitialized, isFalse);
    expect(api.calls, 0);
    expect(() => manager.encrypt('snow', 'device', Uint8List(1)), throwsA(isA<SignalNotReady>()));

    var ready = false;
    unawaited(manager.whenReady.then((_) => ready = true));
    await Future<void>.delayed(const Duration(milliseconds: 40));
    expect(ready, isFalse);
    state.failReads = false;
    await manager.whenReady.timeout(const Duration(seconds: 2));
    expect(manager.isInitialized, isTrue);
  });

  test('secure storage that cannot be read never leads to a new identity', () async {
    await run().initialize();
    final before = Map.of(storage.data);
    final records = state.records.length;

    storage.unreadable = true;
    final manager = run(retry: const Duration(hours: 1));
    await expectLater(manager.initialize(), throwsA(isA<SignalNotReady>()));
    expect(storage.data, before);
    expect(state.records.length, records);

    storage.unreadable = false;
    manager.wake(); // the app came to the front: now, not in an hour
    await manager.whenReady.timeout(const Duration(seconds: 2));
    expect(manager.signal.identityPublicKey, isNotNull);
    expect(storage.data['signal_identity_public_key'], before['signal_identity_public_key']);
  });

  test('an identity that could not be stored is not used: nothing sent, and the next attempt stores what it has', () async {
    api.answer = _Answer.accepts;
    for (final key in ['signal_identity_private_key', 'signal_identity_public_key']) {
      storage.data.removeWhere((k, _) => k.startsWith('signal_'));
      state = MemorySignalStateStore();
      api.uploads.clear();
      storage.failKey = key;
      final manager = run(retry: const Duration(hours: 1));
      await expectLater(manager.initialize(), throwsA(isA<SignalNotReady>()));
      expect(manager.signal.hasIdentityKey, isFalse, reason: key);
      expect(api.uploads, isEmpty);
      expect(state.records, isEmpty);

      storage.failKey = null;
      manager.wake();
      await manager.whenReady.timeout(const Duration(seconds: 2));
      expect(storage.data['signal_identity_public_key'], bytesToHexLower(manager.signal.identityPublicKey!));
      expect(storage.data['signal_signing_seed'], bytesToHexLower(manager.signal.signingKeySeed!));
    }
  });

  test('a missing signing seed that could not be stored is made again, the identity key stays', () async {
    api.answer = _Answer.accepts;
    await run().initialize();
    final identity = storage.data['signal_identity_public_key'];
    storage.data.removeWhere((k, _) => k == 'signal_signing_seed' || k == 'signal_verify_key');
    storage.failKey = 'signal_verify_key';
    final manager = run(retry: const Duration(hours: 1));
    await expectLater(manager.initialize(), throwsA(isA<SignalNotReady>()));
    storage.failKey = null;
    manager.wake();
    await manager.whenReady.timeout(const Duration(seconds: 2));
    expect(storage.data['signal_identity_public_key'], identity);
    expect(storage.data['signal_signing_seed'], bytesToHexLower(manager.signal.signingKeySeed!));
    expect(storage.data['signal_verify_key'], bytesToHexLower(manager.signal.verifyKey!));
  });

  test('uploads and a due rotation at the same moment make one signed prekey', () async {
    final manager = run();
    await manager.initialize(); // offline: nothing accepted yet, so a rotation is due
    api.uploads.clear();
    api.answer = _Answer.accepts;
    await Future.wait([
      manager.rotateSignedPreKeyIfDue(),
      manager.uploadPreKeys(),
      manager.rotateSignedPreKeyIfDue(),
    ]);
    expect(api.uploads, hasLength(1));
  });

  test('a signed prekey accepted late is the current one again', () async {
    api.answer = _Answer.accepts;
    final manager = run();
    await manager.initialize();
    final first = (api.uploads.single['signedPreKey'] as Map)['keyId'] as int;
    await manager.uploadPreKeys();
    await manager.signal.preKeysAnswered(signedPreKeyId: first, accepted: true);
    final current = [
      for (final r in state.of(StateKind.spk))
        if ((jsonDecode(r.value) as Map)['supersededAt'] == null) r.key,
    ];
    expect(current, ['$first']);
  });

  test('an upload nobody answered: the same signed prekey goes again, with new one-time prekeys', () async {
    await run().initialize();
    final manager = run(); // after a restart too
    await manager.initialize();
    api.answer = _Answer.accepts;
    await manager.uploadPreKeys();
    final signed = {for (final u in api.uploads) (u['signedPreKey'] as Map)['publicKey']};
    expect(signed, hasLength(1));
    // The server may be handing out the first batch: its keys are never offered twice.
    final all = [for (final u in api.uploads) ...oneTimeKeys(u)];
    expect(all.toSet(), hasLength(all.length));
    expect(state.of(StateKind.opk), hasLength(all.length), reason: 'and all of them still open');

    // Answered: the next upload has a new signed prekey.
    await manager.uploadPreKeys();
    expect(signed, isNot(contains((api.uploads.last['signedPreKey'] as Map)['publicKey'])));
  });

  test('an upload the server refused is sent again as it was', () async {
    api.answer = _Answer.refuses;
    final manager = run();
    await manager.initialize();
    final first = api.uploads.single;
    api.answer = _Answer.accepts;
    await manager.uploadPreKeys();
    expect(oneTimeKeys(api.uploads.last), oneTimeKeys(first));
    expect(api.uploads.last['signedPreKey'], first['signedPreKey']);
  });

  test('prekeys that could not be stored are not sent', () async {
    api.answer = _Answer.accepts;
    final manager = run();
    await manager.initialize();
    final sent = api.uploads.length;
    state.failWrites = true;
    await expectLater(manager.uploadPreKeys(), throwsA(isA<SignalStoreUnavailable>()));
    expect(api.uploads, hasLength(sent));
  });

  test('the database is lost and the identity is not: new prekeys go up at once', () async {
    api.answer = _Answer.accepts;
    await run().initialize();
    final sent = api.uploads.length;
    state = MemorySignalStateStore();
    final manager = run();
    await manager.initialize();
    expect(api.uploads, hasLength(sent + 1));
    expect(manager.signal.hasAnySignedPreKey, isTrue);
  });

  test('state of another identity is cleared, prekeys too', () async {
    api.answer = _Answer.accepts;
    final first = run();
    await first.initialize();
    final bob = await TestParty.create(seedByte: 2, deviceId: '22222222-2222-4222-8222-222222222222');
    await first.signal.createSession(
      recipientId: bob.snowId,
      deviceId: bob.deviceId,
      preKeyBundle: bob.bundle(binding: bob.bindingFor(epoch: 1000), accountPublicKey: bob.accountPub),
    );
    final oldPreKeys = {for (final r in state.of(StateKind.spk)) r.value};
    storage.data.removeWhere((k, _) => k.startsWith('signal_') || k == 'identity_binding_v1_local');

    final second = run();
    await second.initialize();
    expect(await second.signal.hasSession(bob.snowId, bob.deviceId), isFalse);
    expect(state.of(StateKind.spk).map((r) => r.value).toSet().intersection(oldPreKeys), isEmpty);
    expect(state.of(StateKind.spk), isNotEmpty);
  });

  test('after stopForAccountWipe nothing starts again', () async {
    final manager = run();
    await manager.initialize();
    await manager.stopForAccountWipe();
    expect(manager.isInitialized, isFalse);
    final calls = api.calls, records = state.records.length;
    await manager.initialize();
    expect(await manager.uploadPreKeys(), isFalse);
    expect(manager.isInitialized, isFalse);
    expect(api.calls, calls);
    expect(state.records.length, records);
  });
}
