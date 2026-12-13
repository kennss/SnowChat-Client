/// @file        session_store_save_retry_test.dart
/// @description R-06: a session-store write that fails is written again. The
///              store file sits in a directory that does not exist yet, so
///              every write fails; the manager schedules a retry with backoff,
///              and once the directory exists the retry writes the store and
///              no further retry is pending. dispose() cancels a pending retry.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-10
/// @lastUpdated 2026-12-10
///
/// @functions
///  - main(): the cases above
///  - _manager(): a real SignalSessionManager over a real Signal identity, with
///    the server unreachable and a short retry backoff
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

import 'identity_test_support.dart';

/// Every call fails as when the server cannot be reached.
class _OfflineApi extends Fake implements ApiClient {
  Never _fail(String path) => throw DioException.connectionError(
    requestOptions: RequestOptions(path: path),
    reason: 'offline',
  );

  @override
  Future<Response<T>> get<T>(String path, {Map<String, dynamic>? queryParameters}) async =>
      _fail(path);

  @override
  Future<Response<T>> post<T>(
    String path, {
    dynamic data,
    Map<String, dynamic>? queryParameters,
    Options? options,
  }) async => _fail(path);

  @override
  Future<Response<T>> put<T>(String path, {dynamic data}) async => _fail(path);
}

class _SessionStore extends Fake implements SessionStore {
  @override
  Future<void> initialize() async {}
}

Future<SignalSessionManager> _manager(String storePath) async {
  final storage = InMemorySecureStorage();
  final seed = Uint8List.fromList(List.filled(32, 31));
  final pub = Uint8List.fromList(ed.SigningKey(seed: seed).verifyKey);
  storage.data['identity_private_key'] = bytesToHexLower(seed);
  storage.data['identity_public_key'] = bytesToHexLower(pub);
  storage.data['snow_chat_id'] = KeyDerivation.deriveSnowChatId(pub);
  storage.data['device_id'] = 'bbbbbbbb-1111-4111-8111-111111111111';
  final signal = SignalProtocolService(identityStore: VerifiedIdentityStore(storage));
  final identity = IdentityManager(storage)..setSignalService(signal);
  await identity.generateSignalIdentityKey();
  return SignalSessionManager(
    signalService: signal,
    apiClient: _OfflineApi(),
    secureStorage: storage,
    identityManager: identity,
    sessionStore: _SessionStore(),
    sessionStorePath: () async => storePath,
    saveRetryBackoff: (_) => const Duration(milliseconds: 20),
  );
}

Future<void> _until(bool Function() done) async {
  for (var i = 0; i < 200 && !done(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

void main() {
  late Directory dir;

  setUp(() => dir = Directory.systemTemp.createTempSync('session_store_retry'));
  tearDown(() => dir.deleteSync(recursive: true));

  test('a failed write is retried until it succeeds, then no retry is left', () async {
    final missing = Directory('${dir.path}/later');
    final storePath = '${missing.path}/signal_session_store.bin';
    final manager = await _manager(storePath);
    await manager.initialize();
    // Prekeys could not be uploaded (offline) but the store write is what
    // matters: it failed — the directory is missing — and a retry waits.
    await manager.signal.saveSessionStore(storePath); // a direct write fails too
    expect(File(storePath).existsSync(), isFalse);
    await _until(() => manager.hasPendingSaveRetry);
    expect(manager.hasPendingSaveRetry, isTrue);

    missing.createSync();
    await _until(() => File(storePath).existsSync() && !manager.hasPendingSaveRetry);
    expect(File(storePath).existsSync(), isTrue);
    expect(manager.hasPendingSaveRetry, isFalse);

    await manager.dispose();
  });

  test('dispose cancels a pending retry', () async {
    final storePath = '${dir.path}/never/signal_session_store.bin';
    final manager = await _manager(storePath);
    await manager.initialize();
    await _until(() => manager.hasPendingSaveRetry);
    expect(manager.hasPendingSaveRetry, isTrue);
    await manager.dispose();
    expect(manager.hasPendingSaveRetry, isFalse);
  });
}
