/// @file        signal_device.dart
/// @description Support for tests of the Signal state of this device: a local account with the real SignalSessionManager over a
///              database file, a stand-in key server, and a run of the app that ends as a killed process does.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-22
/// @lastUpdated 2026-12-22
///
/// @functions
///  - KeyServer: ApiClient that serves test parties' identities and prekey bundles and takes prekey uploads
///  - SignalDevice.start(): one run of the app over a secure storage and a store path; it ends the run before it
///  - SignalDevice.kill(): the process is gone, with what it was writing
///  - SignalDevice.connect / say / hear / bundle: this account's side of a conversation
///  - PeerOfDevice.say / hear / startSession: a test party's side of it
///  - testPeer(): a party whose first messages carry its identity binding
///  - quiet(): no debugPrint in the tests of a file
///
/// Notes:
///  - The database of a store path is the path with '.db' added; the store file of builds up to 1031 is the path itself.
///  - Operations of a killed run end with an error, or not at all: do not wait for them.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:drift/drift.dart' show ApplyInterceptor, driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter_test/flutter_test.dart';
import 'package:pinenacl/ed25519.dart' as ed;
import 'package:snowchat/core/crypto/identity_binding.dart';
import 'package:snowchat/core/crypto/identity_manager.dart';
import 'package:snowchat/core/crypto/key_derivation.dart';
import 'package:snowchat/core/crypto/old_signal_store.dart';
import 'package:snowchat/core/crypto/signal_protocol_service.dart';
import 'package:snowchat/core/crypto/signal_session_manager.dart';
import 'package:snowchat/core/crypto/signal_state_store.dart';
import 'package:snowchat/core/crypto/verified_identity_store.dart';
import 'package:snowchat/core/network/api_client.dart';
import 'package:snowchat/core/network/api_endpoints.dart';
import 'package:snowchat/core/storage/database.dart';
import 'package:sqlite3/sqlite3.dart' as sql;

import '../storage/failing_database.dart';
import 'identity_test_support.dart';

/// The epoch of every identity binding here.
const int testEpoch = 1000;

/// What the server does with an upload of prekeys. [lost]: it takes them, and the answer does not arrive.
enum UploadAnswer { accepts, refuses, lost }

class KeyServer extends Fake implements ApiClient {
  final Map<String, TestParty> parties = {};

  /// What the prekey count endpoint answers; null: the server is unreachable for this account's own keys.
  Map<String, dynamic>? preKeyCount;
  UploadAnswer uploadAnswer = UploadAnswer.accepts;

  /// The bodies of the uploads that reached the server.
  final List<Map<String, dynamic>> uploads = [];

  Never _offline(String path) =>
      throw DioException.connectionError(requestOptions: RequestOptions(path: path), reason: 'offline');

  Response<T> _answer<T>(String path, Map<String, dynamic> data) =>
      Response<T>(requestOptions: RequestOptions(path: path), statusCode: 200, data: data as T);

  static Map<String, dynamic> _device(TestParty p, {required bool preKeys}) {
    final signed = p.preKeyBundle['signedPreKey'] as Map<String, dynamic>;
    final binding = p.bindingFor(epoch: testEpoch);
    return {
      'deviceId': p.deviceId,
      'identityKey': base64Encode(p.identityKey),
      'identityKeyEd25519': base64Encode(p.ed25519),
      'identityBinding': {'version': 1, 'sig': base64Encode(binding.signature), 'epoch': '${binding.epoch}'},
      if (preKeys) ...{
        'registrationId': p.preKeyBundle['registrationId'],
        'signedPreKey': {
          'keyId': signed['keyId'],
          'publicKey': base64Encode(signed['publicKey'] as Uint8List),
          'signature': base64Encode(signed['signature'] as Uint8List),
        },
      },
    };
  }

  @override
  Future<Response<T>> get<T>(String path, {Map<String, dynamic>? queryParameters}) async {
    if (path == ApiEndpoints.preKeyCount && preKeyCount != null) return _answer(path, preKeyCount!);
    _offline(path);
  }

  @override
  Future<Response<T>> post<T>(String path,
      {dynamic data, Map<String, dynamic>? queryParameters, Options? options}) async {
    if (path == ApiEndpoints.preKeys && preKeyCount != null) {
      uploads.add((data as Map).cast<String, dynamic>());
      switch (uploadAnswer) {
        case UploadAnswer.accepts:
          return _answer(path, {'bindingAccepted': true});
        case UploadAnswer.lost:
          _offline(path);
        case UploadAnswer.refuses:
          final request = RequestOptions(path: path);
          throw DioException.badResponse(
              statusCode: 400, requestOptions: request, response: Response(requestOptions: request, statusCode: 400));
      }
    }
    final party = data is Map ? parties[data['snowchatId']] : null;
    if (party == null || (path != ApiEndpoints.identityFetch && path != ApiEndpoints.preKeysFetch)) _offline(path);
    return _answer(path, {
      'accountPublicKey': bytesToHexLower(party.accountPub),
      'devices': [_device(party, preKeys: path == ApiEndpoints.preKeysFetch)],
    });
  }

  @override
  Future<Response<T>> put<T>(String path, {dynamic data}) async => _offline(path);
}

class SignalDevice {
  final InMemorySecureStorage storage;
  final SignalSessionManager manager;
  final IdentityManager identity;
  final OldSignalStore oldStore;
  final SnowDatabase db;
  final sql.Database raw;
  final FailingDatabase faults;

  SignalDevice._(this.storage, this.manager, this.identity, this.oldStore, this.db, this.raw, this.faults);

  /// The run that has the database of a path open.
  static final Map<String, SignalDevice> _running = {};

  static final Uint8List _accountSeed = Uint8List.fromList(List.filled(32, 21));

  SignalProtocolService get signal => manager.signal;
  String get snowId => storage.data['snow_chat_id']!;
  String get deviceId => storage.data['device_id']!;
  Uint8List get identityKey => signal.sealingIdentity!.publicKey;

  /// One run of the app. A run that still has [path] open is killed first.
  ///
  /// A fresh [storage] gets an account, a Signal identity and one signed prekey the server took — [preKeys] false: none,
  /// the manager makes and uploads its own.
  static Future<SignalDevice> start(
    InMemorySecureStorage storage,
    String path, {
    KeyServer? server,
    FailingDatabase? faults,
    bool initialize = true,
    bool preKeys = true,
  }) async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    _running[path]?.kill();
    final interceptor = faults ?? FailingDatabase();
    final raw = sql.sqlite3.open('$path.db')..execute('PRAGMA synchronous = OFF'); // a kill, not a power cut
    final db = SnowDatabase(NativeDatabase.opened(raw).interceptWith(interceptor));
    final fresh = !storage.data.containsKey('identity_private_key');
    if (fresh) {
      final pub = Uint8List.fromList(ed.SigningKey(seed: _accountSeed).verifyKey);
      storage.data['identity_private_key'] = bytesToHexLower(_accountSeed);
      storage.data['identity_public_key'] = bytesToHexLower(pub);
      storage.data['snow_chat_id'] = KeyDerivation.deriveSnowChatId(pub);
      storage.data['device_id'] = 'aaaaaaaa-1111-4111-8111-111111111111';
    }
    final identity = IdentityManager(storage);
    final oldStore = OldSignalStore(path: () async => path, identityPrivateKey: identity.getSignalPrivateKey);
    final signal = SignalProtocolService(
        identityStore: VerifiedIdentityStore(storage), stateStore: DriftSignalStateStore(db), oldStore: oldStore);
    identity.setSignalService(signal);
    final manager = SignalSessionManager(
      signalService: signal,
      apiClient: server ?? KeyServer(),
      secureStorage: storage,
      identityManager: identity,
      retryBackoff: (_) => const Duration(hours: 1),
    );
    final device = _running[path] = SignalDevice._(storage, manager, identity, oldStore, db, raw, interceptor);
    if (fresh) {
      await identity.generateSignalIdentityKey();
      if (preKeys) {
        await signal.generateSignedPreKey(1);
        await signal.preKeysAnswered(signedPreKeyId: 1, accepted: true);
        storage.data['signal_next_signed_prekey_id'] = '2';
      }
    }
    if (initialize) await manager.initialize();
    return device;
  }

  void kill() {
    if (!_running.containsValue(this)) return;
    faults.die();
    if (!raw.autocommit) raw.execute('ROLLBACK'); // the lock goes with the process
    raw.close();
    manager.dispose();
    _running.removeWhere((_, d) => identical(d, this));
  }

  /// The stored records of [kind].
  Map<String, String> rows(String kind) => {
        for (final r in raw.select('SELECT key, value FROM signal_state WHERE kind = ?', [kind]))
          r['key'] as String: r['value'] as String,
      };

  /// The base-key records of [peer], as stored.
  List<Map<String, dynamic>> basesOf(TestParty peer) => [
        for (final e in rows(StateKind.base).entries)
          if (e.key.startsWith(peer.snowId)) jsonDecode(e.value) as Map<String, dynamic>,
      ];

  /// How many states are kept under base keys of [peer].
  int statesOf(TestParty peer) => basesOf(peer).where((b) => b['sessionJson'] != null).length;

  int activeWith(TestParty peer) => _listOf(StateKind.session, peer);
  int archivedWith(TestParty peer) => _listOf(StateKind.archive, peer);
  int _listOf(String kind, TestParty peer) {
    final value = rows(kind)['${peer.snowId}:${peer.deviceId}'];
    return value == null ? 0 : (jsonDecode(value) as List).length;
  }

  /// A new session from this side.
  Future<void> connect(TestParty to, {int? opkIndex}) => signal.createSession(
        recipientId: to.snowId,
        deviceId: to.deviceId,
        preKeyBundle:
            to.bundle(binding: to.bindingFor(epoch: testEpoch), accountPublicKey: to.accountPub, opkIndex: opkIndex),
      );

  /// What this device sends [to].
  Future<Uint8List> say(TestParty to, String text) async =>
      (await manager.encrypt(to.snowId, to.deviceId, Uint8List.fromList(utf8.encode(text))))['ciphertext'] as Uint8List;

  /// This device opens [ciphertext] of [from]. [as]: the envelope key its plaintext is kept under.
  Future<String> hear(TestParty from, Uint8List ciphertext, {Uint8List? as}) async => utf8.decode(await manager.decrypt(
        from.snowId,
        from.deviceId,
        ciphertext,
        signal.resolveSealedMessageType(ciphertext, from.identityKey),
        certifiedIdentityKey: from.identityKey,
        envelopeDeviceId: from.deviceId,
        keepOpenedAs: as,
      ));

  /// The bundle the server hands out for this device. [oneTimePreKey]: one of an [OneTimePreKeyBatch].
  Future<Map<String, dynamic>> bundle({Map<String, dynamic>? oneTimePreKey}) async {
    final account = ed.SigningKey(seed: _accountSeed);
    final bundle = await signal.getPreKeyBundle();
    final message = IdentityBindingV1.buildMessage(
      snowId: snowId,
      deviceId: deviceId,
      epoch: testEpoch,
      identityKey: bundle['identityKey'] as Uint8List,
      ed25519: bundle['identityKeyEd25519'] as Uint8List,
    );
    return {
      ...bundle,
      'identityBinding':
          IdentityBinding(signature: Uint8List.fromList(account.sign(message).signature.toList()), epoch: testEpoch),
      'accountPublicKey': Uint8List.fromList(account.verifyKey.toList()),
      'oneTimePreKey': ?oneTimePreKey,
    };
  }
}

extension PeerOfDevice on TestParty {
  /// A new session with [to] from this party's side, by the [bundle] of it.
  Future<void> startSession(SignalDevice to, Map<String, dynamic> bundle) =>
      signal.createSession(recipientId: to.snowId, deviceId: to.deviceId, preKeyBundle: bundle);

  Future<Uint8List> say(SignalDevice to, String text) async => (await signal.encryptMessage(
        recipientId: to.snowId,
        deviceId: to.deviceId,
        plaintext: Uint8List.fromList(utf8.encode(text)),
      ))['ciphertext'] as Uint8List;

  /// This party opens [ciphertext] of [from].
  Future<String> hear(SignalDevice from, Uint8List ciphertext) async => utf8.decode(await signal.decryptMessage(
        senderId: from.snowId,
        deviceId: from.deviceId,
        ciphertext: ciphertext,
        messageType: signal.resolveSealedMessageType(ciphertext, from.identityKey),
        certifiedIdentityKey: from.identityKey,
        envelopeDeviceId: from.deviceId,
      ));
}

/// Party number [i] (1 to 90).
Future<TestParty> testPeer(int i, {int opkCount = 1}) async {
  final n = i.toRadixString(16).padLeft(8, '0');
  final party = await TestParty.create(
      seedByte: 40 + i, deviceId: '$n-2222-4222-8222-222222222222', opkCount: opkCount);
  party.signal.setLocalIdentityBinding(party.localBinding(epoch: testEpoch));
  return party;
}

/// An envelope key.
Uint8List envelopeKey(int n) => Uint8List(32)..buffer.asByteData().setUint32(0, n + 1);

/// What [body] ends with: its value, or its error.
Future<Object?> outcome(Future<Object?> body) => body.then<Object?>((v) => v, onError: (Object e) => e);

/// No debugPrint while the tests of the calling file run.
void quiet() {
  final print = debugPrint;
  setUpAll(() => debugPrint = (String? message, {int? wrapWidth}) {});
  tearDownAll(() => debugPrint = print);
}
