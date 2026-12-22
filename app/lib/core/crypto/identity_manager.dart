/// @file        identity_manager.dart
/// @description User Ed25519 ID keypair management. Creation, restore, signing, and integrated Signal Protocol key management
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-03-29
/// @lastUpdated 2026-12-22 (P-06, design 2026-12-22-audit-fixes-design §5.1: the account's epoch floor is taken only with
///              the account's own signature over it, or up to a day ahead of the clock; deleteSignalIdentity() waits for
///              the state store; the identity's public key — what says it exists — is written last).
///              Earlier 2026-12-20 (snowIdForRecoveryPhrase(): the SnowChat ID a phrase restores, derived only — the Welcome
///              decision of the account-switch isolation design §4.3 compares it before anything is written; the
///              derived private key is wiped). Earlier 2026-12-15 (deleteSignalIdentity(): the whole Signal identity — X25519 pair, Ed25519 signing key, registration
///              id, binding — from storage and memory; deleteIdentity() uses it and drops the account's binding epochs,
///              so an account made again on this install gets a new Ed25519 key — W-21).
///              Earlier 2026-12-09 (signRegistrationV2(): the registration proof on an organisation's server — stage 3-2).
///              Earlier 2026-12-09 (deriveListingKey(): the key of a public community listing, design 2026-12-08 §3.10).
///              Earlier 2026-12-01 (signRegistration(): the registration proof of SC-46 §3.3-2). Earlier 2026-11-22 (createIdentity() refuses to overwrite an existing identity — IdentityExistsException; deriveContactBackupKey(): the key of the sealed contact backup). Earlier 2026-11-21 (snowIdStorageKey made public: the database key manager's readability probe). Earlier 2026-11-20 (matchesRecoveryPhrase(): local proof of the recovery phrase, for resetting a forgotten PIN). Earlier 2026-11-20 (group protocol v2: purpose-bound uses of the account key — deriveGroupMemberKey(), signGroupMemberCert(), signAccountDeleted(), deriveGroupBackupKey()). Earlier 2026-11-10 (B-2 Identity Binding v1: account-key signing is purpose-bound — signAuthChallenge() with a strict nonce regex and signIdentityBinding(); the generic sign()/signString() are private (signing-oracle fix §3.1). currentIdentityBinding() mints/reuses the local binding with a monotonic epoch, re-signed whenever the X25519 IK, the Signal Ed25519 key or the deviceId changes). Earlier 2026-04-26 (header English translation)
///
/// @functions
///  - IdentityManager: User ID keypair and Signal key management class
///  - IdentityManager.setSignalService(): Wire up SignalProtocolService
///  - IdentityManager.hasIdentity(): Check whether an identity exists on this device
///  - IdentityManager.createIdentity(): Create a new identity, return mnemonic (refuses when one exists)
///  - IdentityExistsException: what createIdentity() throws on a device that has an identity
///  - IdentityManager.snowIdForRecoveryPhrase(): The SnowChat ID a phrase restores — derived only, nothing stored
///  - IdentityManager.restoreIdentity(): Restore identity from mnemonic (derives again and writes)
///  - IdentityManager.getSnowChatId(): Get the current SnowChat ID
///  - IdentityManager.getMnemonic(): Get the stored mnemonic
///  - IdentityManager.matchesRecoveryPhrase(): Whether a phrase derives this account's key
///  - IdentityManager.getPublicKey(): Get public key bytes
///  - IdentityManager.getPublicKeyHex(): Get public key as hex string
///  - IdentityManager.getPrivateKey(): Get private key bytes
///  - IdentityManager.signAuthChallenge(): Sign a server login nonce (strict format check)
///  - IdentityManager.signRegistration(): Sign the registration proof (snowId, time, nickname)
///  - IdentityManager.signIdentityBinding(): Sign an Identity Binding v1 message
///  - IdentityManager.currentIdentityBinding(): Reuse or mint the local binding (monotonic epoch)
///  - IdentityManager.invalidateIdentityBinding(): Force a re-sign on next use
///  - IdentityManager.recordAccountMaxBindingEpoch(): Persist the server's account-wide max epoch (H1)
///  - IdentityManager.accountMaxBindingEpoch(): Read it back
///  - IdentityManager.plausibleEpoch(): whether an epoch nobody proved may be the account's
///  - IdentityManager._sign(): Private Ed25519 detached signing with the account key
///  - IdentityManager.deriveGroupMemberKey(): This account's member signing key in one v2 group
///  - IdentityManager.deriveGroupBackupKey(): The key sealing this account's backup of its v2 group keys
///  - IdentityManager.signRegistrationV2(): The registration proof on an organisation's server (with its enrolment)
///  - IdentityManager.deriveListingKey(): The key signing this account's public listing of one community
///  - IdentityManager.deriveContactBackupKey(): The key sealing this account's contact backup
///  - IdentityManager.signGroupMemberCert(): Account key vouches for that member key
///  - IdentityManager.signAccountDeleted(): Account deletion proof for this account
///  - IdentityManager.generateSignalIdentityKey(): Generate and store Signal Curve25519 keypair
///  - IdentityManager.getSignalPublicKey(): Get Signal public key
///  - IdentityManager.hasSignalIdentity(): Check whether Signal keypair exists
///  - IdentityManager.deleteSignalIdentity(): Delete the Signal identity (storage and memory), keep the account
///  - IdentityManager.deleteIdentity(): Delete all identity data

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:pinenacl/ed25519.dart';

import '../contacts/contact_backup.dart' as contact_backup;
import '../group_v2/gv2_keys.dart';
import '../storage/secure_storage.dart';
import '../time/trusted_time.dart';
import 'account_deletion_proof.dart';
import 'identity_binding.dart';
import 'key_derivation.dart';
import 'signal_protocol_service.dart';
import 'registration_proof.dart';

/// Thrown by IdentityManager.createIdentity() on a device that holds an
/// identity: its account seed is never overwritten.
class IdentityExistsException implements Exception {
  const IdentityExistsException();

  @override
  String toString() => 'IdentityExistsException: an identity exists on this device';
}

/// Manages the user's Ed25519 identity keypair.
/// Private keys are stored in flutter_secure_storage (Keychain / Android Keystore).
///
/// Also coordinates with [SignalProtocolService] to generate and store the
/// Curve25519 identity key pair used by the Signal Protocol (separate from the
/// Ed25519 key used for SnowChat ID derivation).
class IdentityManager {
  final SecureStorageService _secureStorage;
  SignalProtocolService? _signalService;

  static const _mnemonicKey = 'identity_mnemonic';
  static const _privateKeyKey = 'identity_private_key';
  static const _publicKeyKey = 'identity_public_key';
  static const _snowIdKey = snowIdStorageKey;

  /// Secure-storage key of this account's snowId. It exists on every
  /// onboarded install, in the regular (first-unlock) keychain class — a
  /// read of it is the readability probe of the database key manager.
  static const String snowIdStorageKey = 'snow_chat_id';
  static const _signalIdentityPublicKey = 'signal_identity_public_key';
  static const _signalIdentityPrivateKey = 'signal_identity_private_key';
  static const _signalSigningSeedKey = 'signal_signing_seed';
  static const _signalVerifyKeyKey = 'signal_verify_key';
  static const _signalRegistrationIdKey = 'signal_registration_id';

  /// B-2: our current Identity Binding (JSON, see LocalIdentityBinding).
  static const _localBindingKey = 'identity_binding_v1_local';

  /// B-2: highest binding epoch ever minted on this install. Survives
  /// invalidation so a re-minted binding always has a strictly larger epoch.
  static const _lastBindingEpochKey = 'identity_binding_v1_last_epoch';

  /// B-2 H1: highest binding epoch the SERVER has seen for this account
  /// (`accountMaxIdentityBindingEpoch` from /auth/verify and
  /// /keys/prekey-count). A fresh install / restore has no local high-water
  /// mark, so without this it could mint below an epoch the account already
  /// used and be rejected as a regression.
  static const _accountMaxBindingEpochKey = 'identity_binding_v1_account_max';

  /// The highest epoch the server showed WITH the binding of it, signed by this
  /// account's key.
  static const _accountMaxProvenEpochKey = 'identity_binding_v1_account_max_proven';

  /// How far ahead an epoch without a proof may lie. Epochs are times: another
  /// device of the account is never further ahead than its clock is wrong. A
  /// number the server made up would have this device sign above it, up to
  /// using up the epochs (P-06).
  static const Duration _unprovenEpochAhead = Duration(hours: 24);

  /// Largest epoch representable on the wire (u64 field, but kept <= 2^63-1
  /// to match the server and Dart's native int).
  static const int _maxEpoch = 0x7fffffffffffffff;

  /// Login nonce format issued by the server: UUIDv4 + '-' + base36(ms).
  /// Anything else is refused BEFORE touching the account key, so a hostile
  /// server cannot turn the login challenge into a general signing oracle.
  static final RegExp _authNonceRe = RegExp(r'^[0-9a-f-]{36}-[0-9a-z]{1,12}$');
  static const int _authNonceMaxLength = 49;

  /// Serializes binding minting so two concurrent callers never mint two
  /// different epochs for the same keys.
  Future<LocalIdentityBinding>? _bindingInFlight;

  /// Attach a [SignalProtocolService] instance for Signal key management.
  /// This is optional -- if not set, Signal-related operations are skipped.
  void setSignalService(SignalProtocolService service) {
    _signalService = service;
  }

  IdentityManager(this._secureStorage);

  /// Check if identity already exists on this device.
  Future<bool> hasIdentity() async {
    final id = await _secureStorage.read(_snowIdKey);
    return id != null && id.isNotEmpty;
  }

  /// Create a new identity. Returns the mnemonic for backup. Throws
  /// [IdentityExistsException] when this device holds an identity already:
  /// the account seed is never overwritten (a user sent back to sign-up
  /// would lose the account). Removing an identity is deleteIdentity(), an
  /// explicit step of its own.
  Future<List<String>> createIdentity() async {
    if (await hasIdentity()) throw const IdentityExistsException();
    final mnemonic = KeyDerivation.generateMnemonic();
    final keyPair = await KeyDerivation.deriveKeyPair(mnemonic);

    await _secureStorage.write(_mnemonicKey, mnemonic.join(' '));
    await _secureStorage.write(
        _privateKeyKey, _bytesToHex(keyPair.privateKey));
    await _secureStorage.write(
        _publicKeyKey, _bytesToHex(keyPair.publicKey));
    await _secureStorage.write(_snowIdKey, keyPair.snowChatId);

    return mnemonic;
  }

  /// The SnowChat ID [words] restore — derived, nothing stored, and the derived
  /// private key wiped before returning (account-switch isolation §4.3: the
  /// Welcome decision compares it with this device's account before anything
  /// is written; [restoreIdentity] derives the keys again when it writes, so no
  /// key material waits in memory while the user decides). Throws
  /// [ArgumentError] for a phrase that is not valid BIP39.
  Future<String> snowIdForRecoveryPhrase(List<String> words) async {
    if (!KeyDerivation.isValidMnemonic(words)) {
      throw ArgumentError('Invalid mnemonic: must be 12 or 24 valid BIP39 words');
    }
    final derived = await KeyDerivation.deriveKeyPair(words);
    try {
      return derived.snowChatId;
    } finally {
      derived.privateKey.fillRange(0, derived.privateKey.length, 0);
    }
  }

  /// Restore identity from mnemonic.
  Future<String> restoreIdentity(List<String> mnemonic) async {
    if (!KeyDerivation.isValidMnemonic(mnemonic)) {
      throw ArgumentError('Invalid mnemonic: must be 12 or 24 valid BIP39 words');
    }

    final _sw = Stopwatch()..start();
    final keyPair = await KeyDerivation.deriveKeyPair(mnemonic);
    debugPrint('[Perf]   BIP39 + SLIP-0010 deriveKeyPair: ${_sw.elapsedMilliseconds}ms');

    _sw.reset();
    await _secureStorage.write(_mnemonicKey, mnemonic.join(' '));
    debugPrint('[Perf]   write mnemonic: ${_sw.elapsedMilliseconds}ms');

    _sw.reset();
    await _secureStorage.write(
        _privateKeyKey, _bytesToHex(keyPair.privateKey));
    debugPrint('[Perf]   write privateKey: ${_sw.elapsedMilliseconds}ms');

    _sw.reset();
    await _secureStorage.write(
        _publicKeyKey, _bytesToHex(keyPair.publicKey));
    debugPrint('[Perf]   write publicKey: ${_sw.elapsedMilliseconds}ms');

    _sw.reset();
    await _secureStorage.write(_snowIdKey, keyPair.snowChatId);
    debugPrint('[Perf]   write snowId: ${_sw.elapsedMilliseconds}ms');

    return keyPair.snowChatId;
  }

  /// Get the current SnowChat ID.
  Future<String?> getSnowChatId() async {
    return _secureStorage.read(_snowIdKey);
  }

  /// Get the stored mnemonic (for backup display).
  Future<List<String>?> getMnemonic() async {
    final stored = await _secureStorage.read(_mnemonicKey);
    if (stored == null) return null;
    return stored.split(' ');
  }

  /// Whether [words] is the recovery phrase of the account on this device:
  /// the account key derived from it equals the stored one. It proves the
  /// user holds the account's root secret, so a forgotten PIN can be replaced
  /// with it (the phrase already grants the whole account — this gives it no
  /// new power). Purely local: nothing is stored or sent, and the derived
  /// private key is wiped before returning.
  Future<bool> matchesRecoveryPhrase(List<String> words) async {
    if (!KeyDerivation.isValidMnemonic(words)) return false;
    final stored = await getPublicKey();
    if (stored == null) return false;
    final derived = await KeyDerivation.deriveKeyPair(words);
    try {
      return constantTimeEquals(derived.publicKey, stored);
    } finally {
      derived.privateKey.fillRange(0, derived.privateKey.length, 0);
    }
  }

  /// Get the public key bytes.
  Future<Uint8List?> getPublicKey() async {
    final hex = await _secureStorage.read(_publicKeyKey);
    if (hex == null) return null;
    return _hexToBytes(hex);
  }

  /// Get the public key as hex string (for server registration).
  Future<String?> getPublicKeyHex() async {
    return _secureStorage.read(_publicKeyKey);
  }

  /// Get the private key bytes (use with caution).
  Future<Uint8List?> getPrivateKey() async {
    final hex = await _secureStorage.read(_privateKeyKey);
    if (hex == null) return null;
    return _hexToBytes(hex);
  }

  /// Sign [data] with the ACCOUNT key (Ed25519 detached, 64 bytes).
  /// Private on purpose (§3.1): the account key now vouches for the Signal
  /// identity, so only purpose-bound wrappers may reach it.
  Future<Uint8List> _sign(Uint8List data) async {
    final privateKeySeed = await getPrivateKey();
    if (privateKeySeed == null) {
      throw StateError('No identity key available');
    }

    // pinenacl SigningKey from 32-byte seed produces tweetnacl-compatible signatures
    final signingKey = SigningKey(seed: privateKeySeed);
    final signedMessage = signingKey.sign(data);
    // signedMessage.signature is the 64-byte detached signature
    return Uint8List.fromList(signedMessage.signature.toList());
  }

  /// Sign the server's login challenge [nonce] and return the hex signature.
  /// Throws [FormatException] — aborting the login — when the nonce is not
  /// exactly the server's `uuidv4-base36(ms)` shape.
  Future<String> signAuthChallenge(String nonce) async {
    if (nonce.length > _authNonceMaxLength || !_authNonceRe.hasMatch(nonce)) {
      throw const FormatException(
          'Login challenge nonce has an unexpected format — refusing to sign');
    }
    final signature = await _sign(Uint8List.fromList(utf8.encode(nonce)));
    return _bytesToHex(signature);
  }

  /// Sign an Identity Binding v1 message for this account. The message starts
  /// with 0xFF, which utf8.encode never emits, so it can never collide with a
  /// login-challenge signature.
  Future<Uint8List> signIdentityBinding({
    required String deviceId,
    required int epoch,
    required Uint8List identityKey,
    required Uint8List ed25519,
  }) async {
    final snowId = await getSnowChatId();
    final accountPub = await getPublicKey();
    if (snowId == null || accountPub == null) {
      throw StateError('No identity available for binding');
    }
    if (KeyDerivation.deriveSnowChatId(accountPub) != snowId) {
      throw StateError('Stored account key does not derive the stored snowId');
    }
    final msg = IdentityBindingV1.buildMessage(
      snowId: snowId,
      deviceId: deviceId,
      epoch: epoch,
      identityKey: identityKey,
      ed25519: ed25519,
    );
    return _sign(msg);
  }

  /// Group protocol v2: this account's member signing key in the group
  /// [groupId]. The key is derived from the account seed and the group id, so
  /// a reinstall from the recovery phrase gets the same key, and the keys of
  /// two groups cannot be linked. Only the derived key leaves this class; the
  /// account seed does not.
  Future<Gv2SigningKey> deriveGroupMemberKey(Uint8List groupId) async {
    final accountSeed = await getPrivateKey();
    if (accountSeed == null) {
      throw StateError('No identity key available');
    }
    return Gv2SigningKey.fromSeed(gv2DeriveMemberSeed(accountSeed, groupId));
  }

  /// The key that signs this account's public listing of the community
  /// [groupId] (design 2026-12-08 §3.10, appendix A.12): derived from the
  /// account seed and the group id, so a reinstall from the recovery phrase
  /// can still update or withdraw it, and the listings of two communities
  /// cannot be linked by their keys. Only the derived key leaves this class.
  Future<Gv2SigningKey> deriveListingKey(Uint8List groupId) async {
    final accountSeed = await getPrivateKey();
    if (accountSeed == null) {
      throw StateError('No identity key available');
    }
    return Gv2SigningKey.fromSeed(gv2DeriveListingSeed(accountSeed, groupId));
  }

  /// Group protocol v2: the key that seals this account's backup of its
  /// group keys (design §9.8). Derived from the account seed, so the same
  /// recovery phrase opens the backup on a new install. Only the derived
  /// key leaves this class.
  Future<Uint8List> deriveGroupBackupKey() async {
    final accountSeed = await getPrivateKey();
    if (accountSeed == null) {
      throw StateError('No identity key available');
    }
    return gv2DeriveBackupKey(accountSeed);
  }

  /// The key that seals this account's contact backup (design 2026-11-22
  /// §5.10, contract §12.5): HKDF of the account seed with its own salt, so
  /// the same recovery phrase opens it on a new install. Only the derived
  /// key leaves this class.
  Future<Uint8List> deriveContactBackupKey() async {
    final accountSeed = await getPrivateKey();
    if (accountSeed == null) {
      throw StateError('No identity key available');
    }
    return contact_backup.deriveContactBackupKey(accountSeed);
  }

  /// Group protocol v2: the member certificate — the account key vouching
  /// that its own member key in [groupId] speaks for this account from
  /// [issuedAtMs] (Unix milliseconds) on. The member key is derived here, not
  /// taken from the caller, so the account key never certifies a key it does
  /// not own. The message starts with 0xFF and its own label.
  Future<Uint8List> signGroupMemberCert({
    required Uint8List groupId,
    required int issuedAtMs,
  }) async {
    final memberKey = await deriveGroupMemberKey(groupId);
    return _sign(gv2MemberCertMessage(
      groupId: groupId,
      memberPub: memberKey.publicKey,
      issuedAtMs: issuedAtMs,
    ));
  }

  /// SC-46 §3.3-2: the proof that THIS account registers its own snowId with
  /// [nickname] (exactly as the request carries it; '' for none) at
  /// [registeredAtMs]. Signs for the stored snowId only; the message starts
  /// with 0xFF and its own label.
  /// Stage 3-2 (design 2026-12-08 §6.3, appendix A.7): the registration proof of version 2 — this account on the
  /// organisation [orgId], enrolled by an invite ([enrollKind] 1, [enrollKey] the invite key) or directly (2, 32
  /// zero bytes).
  Future<RegistrationProof> signRegistrationV2({
    required int registeredAtMs,
    required String nickname,
    required Uint8List orgId,
    required int enrollKind,
    required Uint8List enrollKey,
  }) async {
    final snowId = await getSnowChatId();
    final accountPub = await getPublicKey();
    if (snowId == null || accountPub == null) {
      throw StateError('No identity available for a registration proof');
    }
    if (KeyDerivation.deriveSnowChatId(accountPub) != snowId) {
      throw StateError('Stored account key does not derive the stored snowId');
    }
    final signature = await _sign(RegistrationProofV2.buildMessage(
      snowId: snowId,
      registeredAtMs: registeredAtMs,
      orgId: orgId,
      enrollKind: enrollKind,
      enrollKey: enrollKey,
      nickname: nickname,
    ));
    return RegistrationProof(registeredAtMs: registeredAtMs, signature: signature);
  }

  Future<RegistrationProof> signRegistration({
    required int registeredAtMs,
    required String nickname,
  }) async {
    final snowId = await getSnowChatId();
    final accountPub = await getPublicKey();
    if (snowId == null || accountPub == null) {
      throw StateError('No identity available for a registration proof');
    }
    if (KeyDerivation.deriveSnowChatId(accountPub) != snowId) {
      throw StateError('Stored account key does not derive the stored snowId');
    }
    final signature = await _sign(RegistrationProofV1.buildMessage(
      snowId: snowId,
      registeredAtMs: registeredAtMs,
      nickname: nickname,
    ));
    return RegistrationProof(registeredAtMs: registeredAtMs, signature: signature);
  }

  /// The proof that THIS account was deleted at [deletedAtMs] (Unix
  /// milliseconds), sent with the account deletion request. Signs for the
  /// stored snowId only; the message starts with 0xFF and its own label.
  Future<AccountDeletionProof> signAccountDeleted(int deletedAtMs) async {
    final snowId = await getSnowChatId();
    final accountPub = await getPublicKey();
    if (snowId == null || accountPub == null) {
      throw StateError('No identity available for a deletion proof');
    }
    if (KeyDerivation.deriveSnowChatId(accountPub) != snowId) {
      throw StateError('Stored account key does not derive the stored snowId');
    }
    final signature = await _sign(AccountDeletionProofV1.buildMessage(
      snowId: snowId,
      deletedAtMs: deletedAtMs,
    ));
    return AccountDeletionProof(deletedAtMs: deletedAtMs, signature: signature);
  }

  /// Return the local Identity Binding covering exactly ([deviceId],
  /// [identityKey], [ed25519]). Reuses the stored binding when it already
  /// covers these values (and its epoch is above [minEpochExclusive]);
  /// otherwise mints a new one with epoch = max(now ms, last+1, min+1), so the
  /// epoch is strictly monotonic per install even within one millisecond or
  /// after a clock step backwards.
  Future<LocalIdentityBinding> currentIdentityBinding({
    required String deviceId,
    required Uint8List identityKey,
    required Uint8List ed25519,
    int? minEpochExclusive,
  }) async {
    while (_bindingInFlight != null) {
      try {
        await _bindingInFlight;
      } catch (_) {}
    }
    final future = _currentIdentityBindingLocked(
      deviceId: deviceId,
      identityKey: identityKey,
      ed25519: ed25519,
      minEpochExclusive: minEpochExclusive,
    );
    _bindingInFlight = future;
    try {
      return await future;
    } finally {
      if (identical(_bindingInFlight, future)) _bindingInFlight = null;
    }
  }

  Future<LocalIdentityBinding> _currentIdentityBindingLocked({
    required String deviceId,
    required Uint8List identityKey,
    required Uint8List ed25519,
    int? minEpochExclusive,
  }) async {
    final snowId = await getSnowChatId();
    final accountPub = await getPublicKey();
    if (snowId == null || accountPub == null) {
      throw StateError('No identity available for binding');
    }
    final accountMax = await accountMaxBindingEpoch();
    final storedRaw = await _secureStorage.read(_localBindingKey);
    if (storedRaw != null) {
      LocalIdentityBinding? stored;
      try {
        stored = LocalIdentityBinding.tryParseStorage(jsonDecode(storedRaw));
      } catch (_) {
        stored = null;
      }
      if (stored != null &&
          stored.snowId == snowId &&
          constantTimeEquals(stored.accountPublicKey, accountPub) &&
          stored.covers(deviceId: deviceId, ik: identityKey, edKey: ed25519) &&
          (minEpochExclusive == null || stored.epoch > minEpochExclusive) &&
          (accountMax == null || stored.epoch >= accountMax)) {
        return stored;
      }
    }

    final last = IdentityBindingV1.parseEpoch(
            await _secureStorage.read(_lastBindingEpochKey)) ??
        -1;
    // epoch = max(now ms, localLast+1, accountMax+1, minExclusive+1)
    var epoch = DateTime.now().millisecondsSinceEpoch;
    for (final floor in [last, accountMax, minEpochExclusive]) {
      if (floor == null) continue;
      if (floor >= _maxEpoch) {
        throw StateError('Identity binding epoch space exhausted');
      }
      if (epoch <= floor) epoch = floor + 1;
    }
    // Persist the epoch high-water mark BEFORE signing so a crash can never
    // lead to re-using an epoch for different keys.
    await _secureStorage.write(_lastBindingEpochKey, epoch.toString());
    final sig = await signIdentityBinding(
      deviceId: deviceId,
      epoch: epoch,
      identityKey: identityKey,
      ed25519: ed25519,
    );
    final binding = LocalIdentityBinding(
      snowId: snowId,
      accountPublicKey: accountPub,
      deviceId: deviceId,
      epoch: epoch,
      identityKey: Uint8List.fromList(identityKey),
      ed25519: Uint8List.fromList(ed25519),
      signature: sig,
    );
    await _secureStorage.write(
        _localBindingKey, jsonEncode(binding.toStorageJson()));
    debugPrint('[IdentityManager] minted identity binding (new epoch)');
    return binding;
  }

  /// B-2 H1: remember the account-wide max binding epoch reported by the
  /// server (monotonic — a lower value never overwrites a higher one).
  /// Accepts the raw wire value (decimal string or null).
  ///
  /// [proof]: `accountMaxIdentityBinding` of the same answer — the signed
  /// binding of that epoch. Without a valid one an epoch counts only while it
  /// is [plausibleEpoch].
  Future<void> recordAccountMaxBindingEpoch(Object? raw, {Object? proof}) async {
    if (raw is! String) return;
    final epoch = IdentityBindingV1.parseEpoch(raw);
    if (epoch == null) return;
    final current = await accountMaxBindingEpoch();
    if (await _provesEpoch(proof, epoch)) {
      final proven = IdentityBindingV1.parseEpoch(await _secureStorage.read(_accountMaxProvenEpochKey));
      if (proven == null || proven < epoch) {
        await _secureStorage.write(_accountMaxProvenEpochKey, epoch.toString());
      }
      return;
    }
    if (current != null && current >= epoch) return;
    if (!plausibleEpoch(epoch)) {
      debugPrint('[IdentityManager] the server names a binding epoch far ahead, without a proof — ignored');
      return;
    }
    await _secureStorage.write(_accountMaxBindingEpochKey, epoch.toString());
  }

  /// Judged by the phone's own clock: the server names the epoch, so its clock says nothing here.
  static bool plausibleEpoch(int epoch) => epoch <= TrustedTime.phoneMs + _unprovenEpochAhead.inMilliseconds;

  /// Whether [proof] is a binding of [epoch] signed by this account.
  Future<bool> _provesEpoch(Object? proof, int epoch) async {
    if (proof is! Map) return false;
    final snowId = await getSnowChatId(), account = await getPublicKey();
    if (snowId == null || account == null) return false;
    try {
      return proof['version'] == 1 &&
          IdentityBindingV1.parseEpoch(proof['epoch'] as String) == epoch &&
          IdentityBindingV1.verify(
            snowId: snowId,
            accountPublicKey: account,
            deviceId: proof['deviceId'] as String,
            epoch: epoch,
            identityKey: base64Decode(proof['identityKey'] as String),
            ed25519: base64Decode(proof['identityKeyEd25519'] as String),
            signature: base64Decode(proof['sig'] as String),
          );
    } catch (_) {
      return false;
    }
  }

  /// Account-wide max binding epoch last reported by the server, or null. What
  /// builds up to 1031 stored came without a proof.
  Future<int?> accountMaxBindingEpoch() async {
    final proven = IdentityBindingV1.parseEpoch(await _secureStorage.read(_accountMaxProvenEpochKey));
    final claimed = IdentityBindingV1.parseEpoch(await _secureStorage.read(_accountMaxBindingEpochKey));
    if (claimed == null || !plausibleEpoch(claimed)) return proven;
    return proven == null || claimed > proven ? claimed : proven;
  }

  /// Drop the stored local binding so the next [currentIdentityBinding] call
  /// re-signs with a fresh epoch. Called whenever the IK or Ed is regenerated.
  Future<void> invalidateIdentityBinding() async {
    await _secureStorage.delete(_localBindingKey);
  }

  // ---------------------------------------------------------------------------
  // Signal Protocol Identity Key (Curve25519)
  // ---------------------------------------------------------------------------

  /// Generate and store the Signal Protocol identity key pair (Curve25519).
  /// This is separate from the Ed25519 key used for SnowChat ID.
  /// Called once during initial setup or identity creation.
  Future<Map<String, dynamic>> generateSignalIdentityKey() async {
    final signal = _signalService;
    if (signal == null) {
      throw StateError('SignalProtocolService not attached to IdentityManager');
    }

    final keyPair = await signal.generateIdentityKeyPair();
    try {
      await _storeSignalIdentity(signal, keyPair);
    } catch (_) {
      // The next attempt starts from what is stored.
      signal.forgetUnstoredIdentity();
      rethrow;
    }
    return keyPair;
  }

  Future<void> _storeSignalIdentity(SignalProtocolService signal, Map<String, dynamic> keyPair) async {
    // B-2: new IK (and possibly new Ed) → the old binding no longer covers
    // our keys; force a re-sign with a new epoch on next use.
    await invalidateIdentityBinding();
    final publicKey = keyPair['publicKey'] as Uint8List;
    final privateKey = keyPair['privateKey'] as Uint8List;

    // Store X25519 identity key pair — the public key last: it says the
    // identity exists.
    await _secureStorage.write(
        _signalIdentityPrivateKey, _bytesToHex(privateKey));

    // Store Ed25519 signing seed + verify key + registration ID
    // (generated inside generateIdentityKeyPair)
    if (signal.signingKeySeed != null) {
      await _secureStorage.write(
          _signalSigningSeedKey, _bytesToHex(signal.signingKeySeed!));
    }
    if (signal.verifyKey != null) {
      await _secureStorage.write(
          _signalVerifyKeyKey, _bytesToHex(signal.verifyKey!));
    }
    if (signal.registrationId != null) {
      await _secureStorage.write(
          _signalRegistrationIdKey, signal.registrationId.toString());
    }
    await _secureStorage.write(
        _signalIdentityPublicKey, _bytesToHex(publicKey));
  }

  /// Get the stored Signal identity public key.
  Future<Uint8List?> getSignalPublicKey() async {
    final hex = await _secureStorage.read(_signalIdentityPublicKey);
    if (hex == null) return null;
    return _hexToBytes(hex);
  }

  /// Get the stored Signal identity private key.
  Future<Uint8List?> getSignalPrivateKey() async {
    final hex = await _secureStorage.read(_signalIdentityPrivateKey);
    if (hex == null) return null;
    return _hexToBytes(hex);
  }

  /// Get the stored Ed25519 signing seed.
  Future<Uint8List?> getSignalSigningSeed() async {
    final hex = await _secureStorage.read(_signalSigningSeedKey);
    if (hex == null) return null;
    return _hexToBytes(hex);
  }

  /// Get the stored Ed25519 verify key.
  Future<Uint8List?> getSignalVerifyKey() async {
    final hex = await _secureStorage.read(_signalVerifyKeyKey);
    if (hex == null) return null;
    return _hexToBytes(hex);
  }

  /// Get the stored Signal registration ID.
  Future<int?> getSignalRegistrationId() async {
    final str = await _secureStorage.read(_signalRegistrationIdKey);
    if (str == null) return null;
    return int.tryParse(str);
  }

  /// Save Ed25519 signing seed + verify key to secure storage.
  /// B-2: a regenerated Ed invalidates the binding (re-signed on next use).
  Future<void> saveSigningSeed(Uint8List seed, Uint8List verifyKey) async {
    await _secureStorage.write(_signalSigningSeedKey, _bytesToHex(seed));
    await _secureStorage.write(_signalVerifyKeyKey, _bytesToHex(verifyKey));
    await invalidateIdentityBinding();
  }

  /// Check if a Signal identity key pair exists.
  Future<bool> hasSignalIdentity() async {
    final key = await _secureStorage.read(_signalIdentityPublicKey);
    return key != null && key.isNotEmpty;
  }

  /// Delete this device's Signal identity — the X25519 pair, the Ed25519
  /// signing key, the registration id and the binding over them — from secure
  /// storage and from the Signal layer's memory. The account key and the
  /// binding epochs stay (a new binding must still land above them); the next
  /// [generateSignalIdentityKey] makes every Signal key anew.
  ///
  /// W-20 D1: the server refused our identity key — another account holds it.
  /// W-21: part of [deleteIdentity], so an account made again on this install
  /// does not reuse the deleted one's Ed25519 key.
  Future<void> deleteSignalIdentity() async {
    try {
      await _signalService?.clearIdentity();
    } finally {
      // Whatever became of the store: its records are bound to the identity
      // (SignalProtocolService.bindIdentity) and go when the next one comes.
      await _secureStorage.delete(_signalIdentityPublicKey);
      await _secureStorage.delete(_signalIdentityPrivateKey);
      await _secureStorage.delete(_signalSigningSeedKey);
      await _secureStorage.delete(_signalVerifyKeyKey);
      await _secureStorage.delete(_signalRegistrationIdKey);
      await _secureStorage.delete(_localBindingKey);
    }
  }

  /// Delete all identity data (dangerous!): the account key and everything
  /// of the Signal identity (W-21 — the Ed25519 key too), with the binding
  /// epochs that belonged to this account.
  Future<void> deleteIdentity() async {
    await _secureStorage.delete(_mnemonicKey);
    await _secureStorage.delete(_privateKeyKey);
    await _secureStorage.delete(_publicKeyKey);
    await _secureStorage.delete(_snowIdKey);
    await deleteSignalIdentity();
    await _secureStorage.delete(_lastBindingEpochKey);
    await _secureStorage.delete(_accountMaxBindingEpochKey);
    await _secureStorage.delete(_accountMaxProvenEpochKey);
  }

  // --- Hex helpers ---

  static String _bytesToHex(Uint8List bytes) {
    return bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  }

  static Uint8List _hexToBytes(String hex) {
    final bytes = Uint8List(hex.length ~/ 2);
    for (int i = 0; i < bytes.length; i++) {
      bytes[i] = int.parse(hex.substring(i * 2, i * 2 + 2), radix: 16);
    }
    return bytes;
  }
}
