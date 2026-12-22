/// @file        sealed_attribution_test.dart
/// @description Sealed Sender v3 design §5 and §6.2 over the real classes: SignalSessionManager.attributeFailure
///              attributes a failure to an account only when this device's bound record of it has the
///              certificate's identity key — never for a bound record with another key (a reinstall whose old
///              envelope came late), an unbound record or no record — and asks the network nothing;
///              SenderCertificateManager.certificateFor returns a certificate for exactly the sealing identity key,
///              fetching once more when the cached one names another key, and refuses when the server's still does.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-09
/// @lastUpdated 2026-12-22 (the state is in SignalStateStore). Earlier 2026-12-09
///
/// @functions
///  - _CountingApi: an ApiClient that counts every call (and answers certificates when given)
///  - main(): the cases above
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
import 'package:snowchat/core/crypto/sender_certificate.dart';
import 'package:snowchat/core/crypto/sender_certificate_manager.dart';
import 'package:snowchat/core/crypto/signal_protocol_service.dart';
import 'package:snowchat/core/crypto/signal_session_manager.dart';
import 'package:snowchat/core/crypto/verified_identity_store.dart';
import 'package:snowchat/core/network/api_client.dart';

import 'identity_test_support.dart';
import 'memory_state_store.dart';

class _CountingApi extends Fake implements ApiClient {
  int calls = 0;

  /// Certificates answered by POST, in order.
  final List<SenderCertificate> certificates = [];

  /// The next POST answers once this completes.
  Future<void>? hold;

  Never _fail(String path) => throw DioException.connectionError(
        requestOptions: RequestOptions(path: path),
        reason: 'offline',
      );

  @override
  Future<Response<T>> get<T>(String path, {Map<String, dynamic>? queryParameters}) async {
    calls++;
    _fail(path);
  }

  @override
  Future<Response<T>> post<T>(String path, {dynamic data, Map<String, dynamic>? queryParameters, Options? options}) async {
    calls++;
    if (hold case final wait?) await wait;
    if (certificates.isEmpty) _fail(path);
    final cert = certificates.removeAt(0);
    return Response<T>(
      requestOptions: RequestOptions(path: path),
      data: {'certificate': base64Encode(cert.toBytes())} as T,
    );
  }

  @override
  Future<Response<T>> put<T>(String path, {dynamic data}) async {
    calls++;
    _fail(path);
  }
}

SenderCertificate _certificate(Uint8List identityKey) {
  final server = ed.SigningKey(seed: Uint8List.fromList(List.filled(32, 4)));
  SenderCertificate make(Uint8List sig) => SenderCertificate(
        version: 1,
        senderSnowchatId: 'snow11111111111111111111111111111111',
        senderDeviceId: '11111111-1111-4111-8111-111111111111',
        senderIdentityKey: identityKey,
        expiryMs: DateTime.now().millisecondsSinceEpoch + 86400000,
        serverSignature: sig,
      );
  final unsigned = make(Uint8List(64)).toBytes();
  return make(Uint8List.fromList(server.sign(unsigned.sublist(0, 113)).signature.asTypedList));
}

void main() {
  group('attributeFailure', () {
    late InMemorySecureStorage storage;
    late VerifiedIdentityStore store;
    late _CountingApi api;
    late SignalSessionManager manager;
    late TestParty bob;
    final keyA = Uint8List.fromList(List.filled(32, 0xa1));
    final keyB = Uint8List.fromList(List.filled(32, 0xb2));

    setUp(() async {
      storage = InMemorySecureStorage();
      final seed = Uint8List.fromList(List.filled(32, 21));
      final pub = Uint8List.fromList(ed.SigningKey(seed: seed).verifyKey);
      storage.data['identity_private_key'] = bytesToHexLower(seed);
      storage.data['identity_public_key'] = bytesToHexLower(pub);
      storage.data['snow_chat_id'] = KeyDerivation.deriveSnowChatId(pub);
      storage.data['device_id'] = 'aaaaaaaa-1111-4111-8111-111111111111';
      store = VerifiedIdentityStore(storage);
      final signal = SignalProtocolService(identityStore: store, stateStore: MemorySignalStateStore());
      final identity = IdentityManager(storage)..setSignalService(signal);
      await identity.generateSignalIdentityKey();
      api = _CountingApi();
      manager = SignalSessionManager(
        signalService: signal,
        apiClient: api,
        secureStorage: storage,
        identityManager: identity,
      );
      bob = await TestParty.create(seedByte: 2, deviceId: '22222222-2222-4222-8222-222222222222');
    });

    Future<void> record({required Uint8List key, required bool bound}) => store.put(VerifiedIdentityRecord(
          snowId: bob.snowId,
          accountPublicKey: bob.accountPub,
          deviceId: bob.deviceId,
          epoch: bound ? 1000 : null,
          identityKey: key,
          ed25519: bound ? bob.ed25519 : null,
          bound: bound,
          updatedAt: DateTime.now().millisecondsSinceEpoch,
        ));

    test("a bound record with the certificate's key: attributed", () async {
      await record(key: keyA, bound: true);
      expect(await manager.attributeFailure(bob.snowId, keyA), isTrue);
    });

    test('a bound record with another key (a reinstall race): not attributed', () async {
      await record(key: keyB, bound: true);
      expect(await manager.attributeFailure(bob.snowId, keyA), isFalse);
    });

    test('an unbound record, even with the same key: not attributed', () async {
      await record(key: keyA, bound: false);
      expect(await manager.attributeFailure(bob.snowId, keyA), isFalse);
    });

    test('no record: not attributed, and nothing is asked of the network', () async {
      expect(await manager.attributeFailure(bob.snowId, keyA), isFalse);
      expect(api.calls, 0);
    });

    test('a session made from a bound bundle attributes failures of its key', () async {
      await manager.signal.createSession(
        recipientId: bob.snowId,
        deviceId: bob.deviceId,
        preKeyBundle: bob.bundle(binding: bob.bindingFor(epoch: 1000), accountPublicKey: bob.accountPub),
      );
      expect(await manager.attributeFailure(bob.snowId, bob.identityKey), isTrue);
      expect(await manager.attributeFailure(bob.snowId, keyA), isFalse);
      expect(api.calls, 0);
    });
  });

  group('certificateFor', () {
    final mine = Uint8List.fromList(List.filled(32, 0x0c));
    final stale = Uint8List.fromList(List.filled(32, 0x0d));
    const own = (snowId: 'snow11111111111111111111111111111111', deviceId: '11111111-1111-4111-8111-111111111111');

    test('P-11: a certificate for another account or device is never sealed with', () async {
      for (final other in [
        (snowId: 'snow22222222222222222222222222222222', deviceId: own.deviceId),
        (snowId: own.snowId, deviceId: '22222222-2222-4222-8222-222222222222'),
      ]) {
        final api = _CountingApi()..certificates.addAll([_certificate(mine), _certificate(mine)]);
        final manager = SenderCertificateManager(apiClient: api);
        addTearDown(manager.dispose);
        await expectLater(manager.certificateFor(mine, other), throwsA(isA<SealingIdentityMismatch>()));
        expect(api.calls, 2);
      }
    });

    test('the cached certificate names this key: no second fetch', () async {
      final api = _CountingApi()..certificates.addAll([_certificate(mine)]);
      final manager = SenderCertificateManager(apiClient: api);
      addTearDown(manager.dispose);
      expect((await manager.certificateFor(mine, own)).senderIdentityKey, mine);
      expect((await manager.certificateFor(mine, own)).senderIdentityKey, mine);
      expect(api.calls, 1);
    });

    test('the cached certificate names another key: fetched once more', () async {
      final api = _CountingApi()..certificates.addAll([_certificate(stale), _certificate(mine)]);
      final manager = SenderCertificateManager(apiClient: api);
      addTearDown(manager.dispose);
      expect((await manager.certificateFor(mine, own)).senderIdentityKey, mine);
      expect(api.calls, 2);
    });

    test('disposed while a fetch runs: its certificate is neither kept nor renewed', () async {
      final answer = Completer<void>();
      final api = _CountingApi()
        ..certificates.addAll([_certificate(mine), _certificate(mine)])
        ..hold = answer.future;
      final manager = SenderCertificateManager(apiClient: api);
      final timers = <Duration>[];
      await runZoned(() async {
        final fetched = manager.getCertificate();
        manager.dispose();
        answer.complete();
        await fetched;
      }, zoneSpecification: ZoneSpecification(createTimer: (self, parent, zone, delay, run) {
        if (delay > const Duration(minutes: 1)) timers.add(delay);
        return parent.createTimer(zone, delay, run);
      }));
      expect(timers, isEmpty, reason: 'no renewal is planned');
      await manager.getCertificate();
      expect(api.calls, 2);
    });

    test("the server's certificate still names another key: SealingIdentityMismatch, no third fetch", () async {
      final api = _CountingApi()..certificates.addAll([_certificate(stale), _certificate(stale), _certificate(mine)]);
      final manager = SenderCertificateManager(apiClient: api);
      addTearDown(manager.dispose);
      await expectLater(manager.certificateFor(mine, own), throwsA(isA<SealingIdentityMismatch>()));
      expect(api.calls, 2);
    });
  });
}
