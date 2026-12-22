/// @file        identity_test_support.dart
/// @description Shared helpers for the B-2 Identity Binding v1 tests: an
///              in-memory SecureStorageService fake (no platform channels)
///              and a "party" builder that owns a real account key, a real
///              SignalProtocolService (X3DH / Double Ratchet) and a
///              VerifiedIdentityStore — no mocks of the crypto under test.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-11-10
/// @lastUpdated 2026-12-22 (the party's Signal state is in a MemorySignalStateStore; restarted(), setTestTime()).
///              Earlier 2026-12-09 (TestSealingIdentity — Sealed Sender v3 seal / unseal over a bare key pair). Earlier 2026-12-01 (PrivacySwitchesOn — SC-44 §3.1). Earlier 2026-11-13
///
/// @functions
///  - InMemorySecureStorage: SecureStorageService fake with failure injection
///  - PrivacySwitchesOn: every privacy switch on (PrivacySwitches.storage)
///  - TestParty.create(): account key + Signal identity + store for one user
///  - TestParty.restarted(): the party's Signal service as the next process would have it
///  - setTestTime(): the phone's and the server's clock
///  - TestParty.bindingFor(): sign an Identity Binding v1 with the account key
///  - TestParty.bundle(): a decoded prekey bundle (as SignalSessionManager builds)
///  - TestParty.localBinding(): LocalIdentityBinding for type-2 embedding
library;

import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:pinenacl/ed25519.dart' as ed;
import 'package:snowchat/core/crypto/identity_binding.dart';
import 'package:snowchat/core/crypto/key_derivation.dart';
import 'package:snowchat/core/crypto/signal_protocol_service.dart';
import 'package:snowchat/core/crypto/verified_identity_store.dart';
import 'package:snowchat/core/crypto/sealed_sender.dart' show SealingIdentity;
import 'package:snowchat/core/crypto/x25519.dart';
import 'package:snowchat/core/storage/secure_storage.dart';
import 'package:snowchat/core/time/trusted_time.dart';

import 'memory_state_store.dart';

/// The phone's clock and the server's both say [now]. TrustedTime.reset() ends it.
void setTestTime(DateTime now) {
  TrustedTime.phone = () => now;
  TrustedTime.sawServer(now.millisecondsSinceEpoch);
}

/// In-memory SecureStorageService. [failReadAll] simulates an Android
/// EncryptedSharedPreferences corrupt entry / iOS enumeration failure;
/// [failReadsFor] makes individual reads throw (BFU-style).
class InMemorySecureStorage extends Fake implements SecureStorageService {
  final Map<String, String> data = {};
  bool failReadAll = false;
  final Set<String> failReadsFor = {};

  @override
  Future<String?> read(String key) async {
    if (failReadsFor.contains(key)) {
      throw StateError('keychain locked');
    }
    return data[key];
  }

  @override
  Future<void> write(String key, String value) async {
    data[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    data.remove(key);
  }

  @override
  Future<bool> containsKey(String key) async => data.containsKey(key);

  @override
  Future<Map<String, String>> readAll() async {
    if (failReadAll) throw StateError('corrupt entry');
    return Map<String, String>.from(data);
  }
}

/// The store PrivacySwitches reads, with every switch on (read receipts,
/// typing indicators, link previews) — for tests of the paths they gate.
class PrivacySwitchesOn extends Fake implements SecureStorageService {
  @override
  Future<bool> getReadReceipts() async => true;
  @override
  Future<bool> getTypingIndicators() async => true;
  @override
  Future<bool> getLinkPreviews() async => true;
}

/// One user: account key (snowId root) + Signal identity + identity store.
class TestParty {
  final ed.SigningKey accountKey;
  final Uint8List accountPub;
  final String snowId;
  final String deviceId;
  final SignalProtocolService signal;
  final VerifiedIdentityStore store;
  final MemorySignalStateStore stateStore;
  final InMemorySecureStorage storage;
  final Uint8List _identityPrivateKey;
  final List<Map<String, dynamic>> oneTimePreKeys;
  final Map<String, dynamic> preKeyBundle;

  TestParty._({
    required this.accountKey,
    required this.accountPub,
    required this.snowId,
    required this.deviceId,
    required this.signal,
    required this.store,
    required this.stateStore,
    required this.storage,
    required Uint8List identityPrivateKey,
    required this.oneTimePreKeys,
    required this.preKeyBundle,
  }) : _identityPrivateKey = identityPrivateKey;

  /// [seedByte] makes the account deterministic per party; [accountSeed],
  /// when given, is the account seed instead (to be the same account as a
  /// test member of a group).
  static Future<TestParty> create({
    int seedByte = 0,
    Uint8List? accountSeed,
    required String deviceId,
    int opkCount = 3,
  }) async {
    final accountKey = ed.SigningKey(
        seed: accountSeed ?? Uint8List.fromList(List.filled(32, seedByte)));
    final accountPub = Uint8List.fromList(accountKey.verifyKey.toList());
    final snowId = KeyDerivation.deriveSnowChatId(accountPub);
    final storage = InMemorySecureStorage();
    final store = VerifiedIdentityStore(storage);
    final stateStore = MemorySignalStateStore();
    final signal = SignalProtocolService(identityStore: store, stateStore: stateStore);
    final pair = await signal.generateIdentityKeyPair();
    await signal.generateSignedPreKey(1);
    final opks = await signal.generateOneTimePreKeys(1, opkCount);
    final bundle = await signal.getPreKeyBundle();
    return TestParty._(
      accountKey: accountKey,
      accountPub: accountPub,
      snowId: snowId,
      deviceId: deviceId,
      signal: signal,
      store: store,
      stateStore: stateStore,
      storage: storage,
      identityPrivateKey: pair['privateKey'] as Uint8List,
      oneTimePreKeys: opks.keys,
      preKeyBundle: bundle,
    );
  }

  /// A process killed now and started again: only what is in the stores is left.
  Future<SignalProtocolService> restarted({MemorySignalStateStore? from}) async {
    final next =
        SignalProtocolService(identityStore: VerifiedIdentityStore(storage), stateStore: from ?? stateStore.copy())
          ..setIdentityKeyPair(identityKey, _identityPrivateKey)
          ..setSigningKey(signal.signingKeySeed!, ed25519)
          ..setRegistrationId(signal.registrationId!)
          ..setLocalIdentityBinding(signal.localIdentityBinding);
    await next.load();
    return next;
  }

  Uint8List get identityKey => preKeyBundle['identityKey'] as Uint8List;
  Uint8List get ed25519 => preKeyBundle['identityKeyEd25519'] as Uint8List;

  /// Binding over this party's CURRENT keys (or overrides).
  IdentityBinding bindingFor({
    required int epoch,
    String? deviceIdOverride,
    String? snowIdOverride,
    Uint8List? ikOverride,
    Uint8List? edOverride,
  }) {
    final msg = IdentityBindingV1.buildMessage(
      snowId: snowIdOverride ?? snowId,
      deviceId: deviceIdOverride ?? deviceId,
      epoch: epoch,
      identityKey: ikOverride ?? identityKey,
      ed25519: edOverride ?? ed25519,
    );
    final sig = Uint8List.fromList(accountKey.sign(msg).signature.toList());
    return IdentityBinding(signature: sig, epoch: epoch);
  }

  LocalIdentityBinding localBinding({required int epoch}) {
    final b = bindingFor(epoch: epoch);
    return LocalIdentityBinding(
      snowId: snowId,
      accountPublicKey: accountPub,
      deviceId: deviceId,
      epoch: epoch,
      identityKey: identityKey,
      ed25519: ed25519,
      signature: b.signature,
    );
  }

  /// Decoded bundle as SignalSessionManager hands it to createSession.
  /// [opkIndex] selects a one-time prekey (null → none).
  Map<String, dynamic> bundle({
    IdentityBinding? binding,
    Uint8List? accountPublicKey,
    int? opkIndex = 0,
  }) {
    final spk = preKeyBundle['signedPreKey'] as Map<String, dynamic>;
    return {
      'identityKey': identityKey,
      'identityKeyEd25519': ed25519,
      'signedPreKey': {
        'keyId': spk['keyId'],
        'publicKey': spk['publicKey'],
        'signature': spk['signature'],
      },
      if (opkIndex != null)
        'oneTimePreKey': {
          'keyId': oneTimePreKeys[opkIndex]['keyId'],
          'publicKey': oneTimePreKeys[opkIndex]['publicKey'],
        },
      'registrationId': preKeyBundle['registrationId'],
      'identityBinding': ?binding,
      'accountPublicKey': ?accountPublicKey,
    };
  }
}

/// A sealing identity over a bare X25519 key pair, for tests that seal to or open as a party with no
/// SignalProtocolService.
class TestSealingIdentity implements SealingIdentity {
  final X25519KeyPair pair;
  TestSealingIdentity(this.pair);

  @override
  Uint8List get publicKey => pair.publicKey;

  @override
  Uint8List dh(Uint8List peerPublic) => x25519Dh(pair.privateKey, peerPublic);
}
