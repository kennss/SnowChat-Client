/// @file        double_ratchet.dart
/// @description Double Ratchet algorithm implementation. Provides per-message forward and post-compromise (backward) secrecy
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-03-30
/// @lastUpdated 2026-12-22 (P-14, P-15: MessageGapException and MessageKeyEvictedException say why a healthy session does
///              not open a message). Earlier the same day (V-01: toJson() copies skippedKeys — a snapshot taken before a refused message kept following
///              the session, so the restore brought its changes back). Earlier 2026-12-10 (R-06 A1: EncryptedMessage.fromJson validates every field — strict even-length hex, a
///              32-byte ratchet key, a ciphertext of at least nonce + tag, counters in 0..2^32-1 — and throws only
///              FormatException; hex is strict everywhere). Earlier 2026-12-10 (Sealed Sender v3 §15.4: skipped keys pushed out by the limit are remembered (evictedSkippedKeys,
///              persisted) — such a message fails instead of reading as a copy). Earlier 2026-12-09 (Sealed Sender v3 design §7.2: DuplicateMessageException — a message of the current chain
///              below its counter, or of one of the last 5 peer ratchet keys (previousRemoteRatchetKeys, persisted),
///              with no skipped key, is refused before any state moves; never ratchets with an old key).
///              Earlier 2026-12-01 (remoteBaseKey: the sender's X3DH base key on a session made from an incoming prekey
///              message, persisted — the replay check of SC-38 §1.3-5). Earlier 2026-11-21 (remoteIdentityKey comment: a session without it is purged — no backfill). Earlier 2026-11-10 (B-2 §5.6: sessions persist remoteIdentityKey — the peer X25519 IK used in X3DH — so sessions can be re-verified against a bound identity). Earlier: 2026-04-26 (header English translation)
///
/// @functions
///  - EncryptedMessage: Encrypted message data class (ciphertext + ratchet key + message number)
///  - DuplicateMessageException / MessageGapException / MessageKeyEvictedException: why a session refused a message
///  - DoubleRatchetSession: Double Ratchet session state and encrypt/decrypt class
///  - DoubleRatchetSession.evictedWith(): the record of dropped skipped keys, with more of them
///  - DoubleRatchetSession.initSender(): Initialize sender session with X3DH shared secret
///  - DoubleRatchetSession.initReceiver(): Initialize receiver session with X3DH shared secret
///  - DoubleRatchetSession.encrypt(): Encrypt plaintext and return EncryptedMessage
///  - DoubleRatchetSession.decrypt(): Decrypt EncryptedMessage and return plaintext
///  - DoubleRatchetSession.toJson(): Serialize session state
///  - DoubleRatchetSession.fromJson(): Deserialize session state

import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:pinenacl/x25519.dart' as nacl_api;

import 'hkdf.dart';
import 'x25519.dart';

/// Maximum number of skipped message keys to store (per the E2EE protocol doc).
const int maxSkippedKeys = 500;

/// Info strings for HKDF domain separation.
final Uint8List _rkInfo = Uint8List.fromList(utf8.encode('SnowChat_Ratchet'));
final Uint8List _mkInfo = Uint8List.fromList(utf8.encode('SnowChat_MsgKey'));

// ---------------------------------------------------------------------------
// EncryptedMessage
// ---------------------------------------------------------------------------

/// A message encrypted by the Double Ratchet.
class EncryptedMessage {
  /// Encrypted ciphertext (includes 24-byte nonce prefix for XSalsa20-Poly1305).
  final Uint8List ciphertext;

  /// Sender's current DH ratchet public key.
  final Uint8List ratchetPublicKey;

  /// Message number in the current sending chain.
  final int messageNumber;

  /// Length of the previous sending chain (for skipped key calculation).
  final int previousChainLength;

  const EncryptedMessage({
    required this.ciphertext,
    required this.ratchetPublicKey,
    required this.messageNumber,
    required this.previousChainLength,
  });

  /// Serialize header fields to bytes for AEAD Associated Data binding.
  /// Format: ratchetPublicKey (32B) || messageNumber (4B BE) || prevChainLen (4B BE)
  Uint8List serializeHeader() {
    final header = Uint8List(32 + 4 + 4);
    header.setAll(0, ratchetPublicKey);
    header[32] = (messageNumber >> 24) & 0xFF;
    header[33] = (messageNumber >> 16) & 0xFF;
    header[34] = (messageNumber >> 8) & 0xFF;
    header[35] = messageNumber & 0xFF;
    header[36] = (previousChainLength >> 24) & 0xFF;
    header[37] = (previousChainLength >> 16) & 0xFF;
    header[38] = (previousChainLength >> 8) & 0xFF;
    header[39] = previousChainLength & 0xFF;
    return header;
  }

  /// Serialize to JSON-compatible map (keys hex-encoded).
  Map<String, dynamic> toJson() => {
        'ciphertext': _bytesToHex(ciphertext),
        'ratchetPublicKey': _bytesToHex(ratchetPublicKey),
        'messageNumber': messageNumber,
        'previousChainLength': previousChainLength,
      };

  /// Deserialize from JSON map.
  /// A message from the wire: every field is checked, and anything else is a [FormatException] (never a TypeError
  /// or RangeError) — the caller makes it a MalformedMessageException.
  factory EncryptedMessage.fromJson(Map<String, dynamic> json) {
    final ciphertext = _wireHex(json['ciphertext'], 'ciphertext');
    if (ciphertext.length < _minCiphertextLength) {
      throw const FormatException('ciphertext shorter than nonce + tag');
    }
    final ratchetPublicKey = _wireHex(json['ratchetPublicKey'], 'ratchetPublicKey');
    if (ratchetPublicKey.length != 32) throw const FormatException('ratchetPublicKey is not 32 bytes');
    return EncryptedMessage(
      ciphertext: ciphertext,
      ratchetPublicKey: ratchetPublicKey,
      messageNumber: _uint32(json['messageNumber'], 'messageNumber'),
      previousChainLength: _uint32(json['previousChainLength'], 'previousChainLength'),
    );
  }

  /// Nonce (24) + Poly1305 tag (16): the shortest XSalsa20-Poly1305 box.
  static const int _minCiphertextLength = 24 + 16;

  static Uint8List _wireHex(Object? value, String field) {
    if (value is! String) throw FormatException('$field is not a hex string');
    return _hexToBytes(value);
  }

  static int _uint32(Object? value, String field) {
    if (value is! int || value < 0 || value > 0xFFFFFFFF) {
      throw FormatException('$field is not an integer in 0..2^32-1');
    }
    return value;
  }
}

// ---------------------------------------------------------------------------
// Key for skipped messages
// ---------------------------------------------------------------------------

/// Composite key for the skipped-messages map: (ratchetPublicKey, messageNumber).
class _SkippedKey {
  final String ratchetKeyHex;
  final int messageNumber;

  _SkippedKey(this.ratchetKeyHex, this.messageNumber);

  String get mapKey => '$ratchetKeyHex:$messageNumber';
}

// ---------------------------------------------------------------------------
// DoubleRatchetSession
// ---------------------------------------------------------------------------

/// A message the session already opened (Sealed Sender v3 design §7.2): its counter is below the current chain's,
/// or its ratchet key is an earlier chain's, and no skipped key is left for it. Thrown before any state moves.
class DuplicateMessageException implements Exception {
  const DuplicateMessageException();

  @override
  String toString() => 'DuplicateMessageException';
}

/// The message is further ahead than [maxSkippedKeys]. Its header is not authenticated at that point, and a session
/// the message does not belong to says it too: it counts only when no other session opened the message.
class MessageGapException extends StateError {
  MessageGapException(int gap) : super('Too many skipped messages ($gap > $maxSkippedKeys)');
}

/// The key of this message was dropped (the skipped-key limit or its age). The session is healthy, the message lost.
class MessageKeyEvictedException extends StateError {
  MessageKeyEvictedException() : super('The key of this message was dropped');
}

/// Double Ratchet session state, implementing symmetric-key ratchet and
/// DH ratchet per the Signal specification.
///
/// Encryption uses XSalsa20-Poly1305 (pinenacl's SecretBox) which provides
/// AEAD semantics equivalent to AES-256-GCM in security properties.
class DoubleRatchetSession {
  /// Root key — updated on each DH ratchet step.
  Uint8List rootKey;

  /// Current sending chain key.
  Uint8List? sendingChainKey;

  /// Current receiving chain key.
  Uint8List? receivingChainKey;

  /// Our current DH ratchet key pair (private).
  Uint8List sendingRatchetPrivate;

  /// Our current DH ratchet public key.
  Uint8List sendingRatchetPublic;

  /// Their current DH ratchet public key.
  Uint8List? remoteRatchetKey;

  /// Number of messages sent in the current sending chain.
  int sendMessageNumber;

  /// Number of messages received in the current receiving chain.
  int receiveMessageNumber;

  /// Previous sending chain length (sent in message headers).
  int previousSendChainLength;

  /// Skipped message keys for out-of-order delivery.
  /// Key: "ratchetKeyHex:messageNumber", Value: hex-encoded message key.
  final Map<String, String> skippedKeys;

  /// The peer's last [maxPreviousRemoteRatchetKeys] ratchet keys before the current one, newest first (Sealed
  /// Sender v3 design §7.2): a message under one of them that has no skipped key is a copy of one this session
  /// already opened — never a reason to ratchet with an old key.
  final List<Uint8List> previousRemoteRatchetKeys;

  /// Sealed Sender v3 design §15.4: skipped keys pushed out by [maxSkippedKeys], as "ratchet key hex prefix:counter",
  /// oldest first, at most [maxEvictedSkippedKeys]. Such a message is not a copy (§7.2) — it is a message this
  /// device can no longer open, and it fails as one.
  final List<String> evictedSkippedKeys = <String>[];
  static const int maxEvictedSkippedKeys = 2000;

  static String _evictedMarker(String ratchetKeyHex, int counter) => '${ratchetKeyHex.substring(0, 16)}:$counter';

  /// [evicted] with the skipped keys [gone] (their keys in [skippedKeys]) added.
  static List<String> evictedWith(List<String> evicted, Iterable<String> gone) {
    final all = [...evicted, for (final key in gone) _markerOf(key)];
    return all.length > maxEvictedSkippedKeys ? all.sublist(all.length - maxEvictedSkippedKeys) : all;
  }

  static String _markerOf(String skippedKey) {
    final sep = skippedKey.lastIndexOf(':');
    return _evictedMarker(skippedKey.substring(0, sep), int.parse(skippedKey.substring(sep + 1)));
  }

  bool _wasEvicted(Uint8List ratchetKey, int counter) =>
      evictedSkippedKeys.contains(_evictedMarker(_bytesToHex(ratchetKey), counter));

  /// How many earlier peer ratchet keys a session remembers (libsignal keeps 5 chains, the current one included).
  static const int maxPreviousRemoteRatchetKeys = 5;

  DoubleRatchetSession._({
    required this.rootKey,
    this.sendingChainKey,
    this.receivingChainKey,
    required this.sendingRatchetPrivate,
    required this.sendingRatchetPublic,
    this.remoteRatchetKey,
    this.sendMessageNumber = 0,
    this.receiveMessageNumber = 0,
    this.previousSendChainLength = 0,
    Map<String, String>? skippedKeys,
    List<Uint8List>? previousRemoteRatchetKeys,
  })  : skippedKeys = skippedKeys ?? {},
        previousRemoteRatchetKeys = previousRemoteRatchetKeys ?? [];

  /// Initialize a session for the initiator (Alice) after X3DH.
  ///
  /// [sharedSecret] — 32-byte SK from X3DH.
  /// [remoteRatchetKey] — Bob's signed prekey (used as initial ratchet key).
  factory DoubleRatchetSession.initSender(
    Uint8List sharedSecret,
    Uint8List remoteRatchetKey,
  ) {
    // Generate our first sending ratchet key pair
    final sendingKp = X25519KeyPair.generate();

    // Perform initial DH ratchet step
    final dhOutput = x25519Dh(sendingKp.privateKey, remoteRatchetKey);
    final derived = _kdfRk(sharedSecret, dhOutput);

    return DoubleRatchetSession._(
      rootKey: derived.rootKey,
      sendingChainKey: derived.chainKey,
      receivingChainKey: null,
      sendingRatchetPrivate: sendingKp.privateKey,
      sendingRatchetPublic: sendingKp.publicKey,
      remoteRatchetKey: Uint8List.fromList(remoteRatchetKey),
      sendMessageNumber: 0,
      receiveMessageNumber: 0,
      previousSendChainLength: 0,
    );
  }

  /// Initialize a session for the receiver (Bob) after X3DH.
  ///
  /// [sharedSecret] — 32-byte SK from X3DH.
  /// [ratchetKeyPrivate] — Bob's signed prekey private (used as initial ratchet).
  /// [ratchetKeyPublic] — Bob's signed prekey public.
  factory DoubleRatchetSession.initReceiver(
    Uint8List sharedSecret,
    Uint8List ratchetKeyPrivate,
    Uint8List ratchetKeyPublic,
  ) {
    return DoubleRatchetSession._(
      rootKey: sharedSecret,
      sendingChainKey: null,
      receivingChainKey: null,
      sendingRatchetPrivate: ratchetKeyPrivate,
      sendingRatchetPublic: ratchetKeyPublic,
      remoteRatchetKey: null,
      sendMessageNumber: 0,
      receiveMessageNumber: 0,
      previousSendChainLength: 0,
    );
  }

  // ---------------------------------------------------------------------------
  // Encrypt
  // ---------------------------------------------------------------------------

  /// Encrypt [plaintext] and advance the sending chain.
  EncryptedMessage encrypt(Uint8List plaintext) {
    if (sendingChainKey == null) {
      throw StateError(
        'Sending chain not initialized. Receiver must decrypt first.',
      );
    }

    // Derive message key from chain key
    final ckResult = _kdfCk(sendingChainKey!);
    sendingChainKey = ckResult.chainKey;
    final messageKey = ckResult.messageKey;

    final msgNum = sendMessageNumber;
    sendMessageNumber++;

    // Build header bytes for AD binding
    final headerMsg = EncryptedMessage(
      ciphertext: Uint8List(0), // placeholder
      ratchetPublicKey: Uint8List.fromList(sendingRatchetPublic),
      messageNumber: msgNum,
      previousChainLength: previousSendChainLength,
    );
    final headerBytes = headerMsg.serializeHeader();

    // Encrypt with XSalsa20-Poly1305 + header bound as AD
    final ciphertext = _encrypt(messageKey, plaintext, header: headerBytes);

    return EncryptedMessage(
      ciphertext: ciphertext,
      ratchetPublicKey: Uint8List.fromList(sendingRatchetPublic),
      messageNumber: msgNum,
      previousChainLength: previousSendChainLength,
    );
  }

  // ---------------------------------------------------------------------------
  // Decrypt
  // ---------------------------------------------------------------------------

  /// Decrypt an [EncryptedMessage] and advance the receiving chain.
  ///
  /// Handles DH ratchet steps and out-of-order messages.
  Uint8List decrypt(EncryptedMessage message) {
    // Build header bytes for AD verification
    final headerBytes = message.serializeHeader();

    // 1. Check skipped keys first
    final skipKey =
        '${_bytesToHex(message.ratchetPublicKey)}:${message.messageNumber}';
    if (skippedKeys.containsKey(skipKey)) {
      final mk = _hexToBytes(skippedKeys.remove(skipKey)!);
      return _decrypt(mk, message.ciphertext, header: headerBytes);
    }

    // 1b. Sealed Sender v3 design §7.2 (libsignal double_ratchet.rs): a message of the current receiving chain
    //     below its counter, or of an earlier chain, with no skipped key left, was opened already — a copy.
    //     Refused before any state moves.
    final current = remoteRatchetKey;
    final belowCurrent = current != null &&
        _bytesEqual(message.ratchetPublicKey, current) &&
        message.messageNumber < receiveMessageNumber;
    final ofEarlierChain = previousRemoteRatchetKeys.any((old) => _bytesEqual(message.ratchetPublicKey, old));
    if (belowCurrent || ofEarlierChain) {
      // §15.4: its skipped key was pushed out by the limit — not a copy, a message lost here.
      if (_wasEvicted(message.ratchetPublicKey, message.messageNumber)) {
        throw MessageKeyEvictedException();
      }
      throw const DuplicateMessageException();
    }

    // 2. If the ratchet public key changed, perform a DH ratchet step
    if (remoteRatchetKey == null ||
        !_bytesEqual(message.ratchetPublicKey, remoteRatchetKey!)) {
      // Skip any remaining messages in the current receiving chain.
      // C-1 FIX: Use the OLD remoteRatchetKey (not the new one from the message)
      // so that skipped keys are stored under the correct ratchet public key.
      // Out-of-order messages from the previous chain carry the old ratchet key
      // in their header, so lookup must match.
      if (remoteRatchetKey != null) {
        _skipMessageKeys(
          remoteRatchetKey!,
          message.previousChainLength,
        );
      }

      // DH Ratchet step
      _dhRatchet(message.ratchetPublicKey);
    }

    // 3. Skip ahead if needed in the current receiving chain
    _skipMessageKeys(
      message.ratchetPublicKey,
      message.messageNumber,
    );

    // 4. Derive the message key
    if (receivingChainKey == null) {
      throw StateError('Receiving chain key is null after ratchet step');
    }
    final ckResult = _kdfCk(receivingChainKey!);
    receivingChainKey = ckResult.chainKey;
    final messageKey = ckResult.messageKey;
    receiveMessageNumber++;

    return _decrypt(messageKey, message.ciphertext, header: headerBytes);
  }

  // ---------------------------------------------------------------------------
  // DH Ratchet
  // ---------------------------------------------------------------------------

  void _dhRatchet(Uint8List newRemoteRatchetKey) {
    previousSendChainLength = sendMessageNumber;
    sendMessageNumber = 0;
    receiveMessageNumber = 0;
    final old = remoteRatchetKey;
    if (old != null) {
      previousRemoteRatchetKeys.insert(0, Uint8List.fromList(old));
      if (previousRemoteRatchetKeys.length > maxPreviousRemoteRatchetKeys) {
        previousRemoteRatchetKeys.removeRange(maxPreviousRemoteRatchetKeys, previousRemoteRatchetKeys.length);
      }
    }
    remoteRatchetKey = Uint8List.fromList(newRemoteRatchetKey);

    // Receiving chain: DH(our current private, their new public)
    final dhRecv = x25519Dh(sendingRatchetPrivate, newRemoteRatchetKey);
    final recvDerived = _kdfRk(rootKey, dhRecv);
    rootKey = recvDerived.rootKey;
    receivingChainKey = recvDerived.chainKey;

    // Generate new sending ratchet key pair
    final newKp = X25519KeyPair.generate();
    sendingRatchetPrivate = newKp.privateKey;
    sendingRatchetPublic = newKp.publicKey;

    // Sending chain: DH(our new private, their public)
    final dhSend = x25519Dh(newKp.privateKey, newRemoteRatchetKey);
    final sendDerived = _kdfRk(rootKey, dhSend);
    rootKey = sendDerived.rootKey;
    sendingChainKey = sendDerived.chainKey;
  }

  // ---------------------------------------------------------------------------
  // Skipped keys
  // ---------------------------------------------------------------------------

  void _skipMessageKeys(Uint8List ratchetKey, int until) {
    if (receivingChainKey == null) return;

    if (until - receiveMessageNumber > maxSkippedKeys) {
      throw MessageGapException(until - receiveMessageNumber);
    }

    while (receiveMessageNumber < until) {
      final ckResult = _kdfCk(receivingChainKey!);
      receivingChainKey = ckResult.chainKey;
      final key = _SkippedKey(
        _bytesToHex(ratchetKey),
        receiveMessageNumber,
      );
      skippedKeys[key.mapKey] = _bytesToHex(ckResult.messageKey);
      receiveMessageNumber++;

      // Enforce max skipped keys limit
      if (skippedKeys.length > maxSkippedKeys) {
        // Remove oldest entry (first key in insertion order), remembering it (§15.4).
        final gone = skippedKeys.keys.first;
        skippedKeys.remove(gone);
        evictedSkippedKeys.add(_markerOf(gone));
        if (evictedSkippedKeys.length > maxEvictedSkippedKeys) evictedSkippedKeys.removeAt(0);
      }
    }
  }

  // ---------------------------------------------------------------------------
  // Serialization
  // ---------------------------------------------------------------------------

  /// Serialize session state to a JSON-compatible map.
  /// PreKey session metadata (persisted for first message serialization).
  bool isPreKeySession = false;
  Uint8List? ephemeralPublicKey;
  int? preKeySignedPreKeyId;
  int? preKeyOneTimePreKeyId;

  /// B-2 §5.6: the remote X25519 identity key this session was established
  /// with (X3DH). Set by every session this build makes or restores; a
  /// session without it does not match a peer's account-bound identity key
  /// and is purged (SignalProtocolService._sessionMatchesBound).
  Uint8List? remoteIdentityKey;

  /// SC-38 (design 2026-11-30-audit-1130-fixes §1.3-5): on a session made from
  /// an incoming prekey message, the sender's X3DH base key (its ephemeral).
  /// A later prekey message with the same base key is handled by this session
  /// only — a replay never makes a new one. Absent on initiator sessions and
  /// on sessions from before this field.
  Uint8List? remoteBaseKey;

  Map<String, dynamic> toJson() => {
        'rootKey': _bytesToHex(rootKey),
        'sendingChainKey':
            sendingChainKey != null ? _bytesToHex(sendingChainKey!) : null,
        'receivingChainKey':
            receivingChainKey != null ? _bytesToHex(receivingChainKey!) : null,
        'sendingRatchetPrivate': _bytesToHex(sendingRatchetPrivate),
        'sendingRatchetPublic': _bytesToHex(sendingRatchetPublic),
        'remoteRatchetKey':
            remoteRatchetKey != null ? _bytesToHex(remoteRatchetKey!) : null,
        'sendMessageNumber': sendMessageNumber,
        'receiveMessageNumber': receiveMessageNumber,
        'previousSendChainLength': previousSendChainLength,
        // A copy: the caller's snapshot must not follow the session. decrypt()
        // moves skipped keys before the AEAD check, and a refused message is
        // undone from this snapshot (V-01).
        'skippedKeys': Map<String, String>.of(skippedKeys),
        'isPreKeySession': isPreKeySession,
        if (ephemeralPublicKey != null)
          'ephemeralPublicKey': _bytesToHex(ephemeralPublicKey!),
        if (preKeySignedPreKeyId != null)
          'preKeySignedPreKeyId': preKeySignedPreKeyId,
        if (preKeyOneTimePreKeyId != null)
          'preKeyOneTimePreKeyId': preKeyOneTimePreKeyId,
        if (remoteIdentityKey != null)
          'remoteIdentityKey': _bytesToHex(remoteIdentityKey!),
        if (remoteBaseKey != null) 'remoteBaseKey': _bytesToHex(remoteBaseKey!),
        if (previousRemoteRatchetKeys.isNotEmpty)
          'previousRemoteRatchetKeys': [for (final k in previousRemoteRatchetKeys) _bytesToHex(k)],
        if (evictedSkippedKeys.isNotEmpty) 'evictedSkippedKeys': List<String>.from(evictedSkippedKeys),
      };

  /// Deserialize session state from a JSON map.
  factory DoubleRatchetSession.fromJson(Map<String, dynamic> json) {
    return DoubleRatchetSession._(
      rootKey: _hexToBytes(json['rootKey'] as String),
      sendingChainKey: json['sendingChainKey'] != null
          ? _hexToBytes(json['sendingChainKey'] as String)
          : null,
      receivingChainKey: json['receivingChainKey'] != null
          ? _hexToBytes(json['receivingChainKey'] as String)
          : null,
      sendingRatchetPrivate:
          _hexToBytes(json['sendingRatchetPrivate'] as String),
      sendingRatchetPublic:
          _hexToBytes(json['sendingRatchetPublic'] as String),
      remoteRatchetKey: json['remoteRatchetKey'] != null
          ? _hexToBytes(json['remoteRatchetKey'] as String)
          : null,
      sendMessageNumber: json['sendMessageNumber'] as int,
      receiveMessageNumber: json['receiveMessageNumber'] as int,
      previousSendChainLength: json['previousSendChainLength'] as int,
      skippedKeys:
          Map<String, String>.from(json['skippedKeys'] as Map? ?? {}),
      previousRemoteRatchetKeys: [
        for (final k in (json['previousRemoteRatchetKeys'] as List? ?? const [])) _hexToBytes(k as String),
      ],
    )
      ..isPreKeySession = json['isPreKeySession'] as bool? ?? false
      ..ephemeralPublicKey = json['ephemeralPublicKey'] != null
          ? _hexToBytes(json['ephemeralPublicKey'] as String)
          : null
      ..preKeySignedPreKeyId = json['preKeySignedPreKeyId'] as int?
      ..preKeyOneTimePreKeyId = json['preKeyOneTimePreKeyId'] as int?
      ..remoteIdentityKey = json['remoteIdentityKey'] != null
          ? _hexToBytes(json['remoteIdentityKey'] as String)
          : null
      ..remoteBaseKey = json['remoteBaseKey'] != null
          ? _hexToBytes(json['remoteBaseKey'] as String)
          : null
      ..evictedSkippedKeys.addAll([
        for (final m in (json['evictedSkippedKeys'] as List? ?? const [])) m as String,
      ]);
  }
}

// =============================================================================
// KDF functions
// =============================================================================

class _RkResult {
  final Uint8List rootKey;
  final Uint8List chainKey;
  _RkResult(this.rootKey, this.chainKey);
}

class _CkResult {
  final Uint8List chainKey;
  final Uint8List messageKey;
  _CkResult(this.chainKey, this.messageKey);
}

/// KDF_RK: Derive new root key and chain key from current root key and DH output.
_RkResult _kdfRk(Uint8List rootKey, Uint8List dhOutput) {
  final derived = hkdfDerive(
    ikm: dhOutput,
    salt: rootKey,
    info: _rkInfo,
    length: 64,
  );
  return _RkResult(
    Uint8List.sublistView(derived, 0, 32),
    Uint8List.sublistView(derived, 32, 64),
  );
}

/// KDF_CK: Derive new chain key and message key from current chain key.
///
/// Uses HMAC-SHA256 with different constants:
/// - chainKey  = HMAC(ck, 0x02)
/// - messageKey = HMAC(ck, 0x01)
_CkResult _kdfCk(Uint8List chainKey) {
  final messageKey = hmacSha256(chainKey, Uint8List.fromList([0x01]));
  final newChainKey = hmacSha256(chainKey, Uint8List.fromList([0x02]));
  return _CkResult(newChainKey, messageKey);
}

// =============================================================================
// Symmetric encryption (XSalsa20-Poly1305 via pinenacl SecretBox)
// =============================================================================

final _rng = Random.secure();

/// Encrypt [plaintext] with [messageKey] using XSalsa20-Poly1305.
/// [header] is prepended to plaintext before encryption to bind it
/// as Associated Data (AD). Signal spec requires header authentication
/// to prevent header manipulation attacks.
/// Returns nonce (24 bytes) || ciphertext+tag.
Uint8List _encrypt(Uint8List messageKey, Uint8List plaintext,
    {Uint8List? header}) {
  final box = nacl_api.SecretBox(messageKey);
  final nonce = Uint8List(nacl_api.EncryptedMessage.nonceLength);
  for (var i = 0; i < nonce.length; i++) {
    nonce[i] = _rng.nextInt(256);
  }
  // Bind header as AD by prepending: [4-byte header length][header][plaintext]
  // XSalsa20-Poly1305 doesn't support AD natively, so we include it in plaintext
  Uint8List payload;
  if (header != null) {
    payload = Uint8List(4 + header.length + plaintext.length);
    final hLen = header.length;
    payload[0] = (hLen >> 24) & 0xFF;
    payload[1] = (hLen >> 16) & 0xFF;
    payload[2] = (hLen >> 8) & 0xFF;
    payload[3] = hLen & 0xFF;
    payload.setAll(4, header);
    payload.setAll(4 + header.length, plaintext);
  } else {
    payload = plaintext;
  }
  final encrypted = box.encrypt(payload, nonce: nonce);
  // encrypted includes nonce prefix already in pinenacl
  return Uint8List.fromList(encrypted.toList());
}

/// Decrypt [ciphertextWithNonce] with [messageKey] using XSalsa20-Poly1305.
/// If [header] is provided, verifies it matches the header bound during encryption.
Uint8List _decrypt(Uint8List messageKey, Uint8List ciphertextWithNonce,
    {Uint8List? header}) {
  final box = nacl_api.SecretBox(messageKey);
  final decrypted = box.decrypt(
    nacl_api.EncryptedMessage(
      nonce: ciphertextWithNonce.sublist(0, nacl_api.EncryptedMessage.nonceLength),
      cipherText: ciphertextWithNonce.sublist(nacl_api.EncryptedMessage.nonceLength),
    ),
  );
  final raw = Uint8List.fromList(decrypted.toList());
  // Strip and verify bound header
  if (header != null) {
    if (raw.length <= 4) {
      throw StateError('Double Ratchet: payload too short for header binding');
    }
    final hLen = (raw[0] << 24) | (raw[1] << 16) | (raw[2] << 8) | raw[3];
    if (hLen != header.length || raw.length < 4 + hLen) {
      throw StateError('Double Ratchet: header length mismatch — tampered');
    }
    // Constant-time header verification (no timing leak)
    var diff = 0;
    for (var i = 0; i < hLen; i++) {
      diff |= raw[4 + i] ^ header[i];
    }
    if (diff != 0) {
      throw StateError('Double Ratchet header mismatch — message tampered');
    }
    return raw.sublist(4 + hLen);
  }
  return raw;
}

// =============================================================================
// Utility
// =============================================================================

String _bytesToHex(Uint8List bytes) {
  return bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
}

final RegExp _hexPattern = RegExp(r'^[0-9a-fA-F]*$');

/// Strict hex: an even number of hex digits — no sign, no odd tail — else [FormatException].
Uint8List _hexToBytes(String hex) {
  if (hex.length.isOdd || !_hexPattern.hasMatch(hex)) throw const FormatException('not an even-length hex string');
  final bytes = Uint8List(hex.length ~/ 2);
  for (var i = 0; i < bytes.length; i++) {
    bytes[i] = int.parse(hex.substring(i * 2, i * 2 + 2), radix: 16);
  }
  return bytes;
}

bool _bytesEqual(Uint8List a, Uint8List b) {
  if (a.length != b.length) return false;
  var result = 0;
  for (var i = 0; i < a.length; i++) {
    result |= a[i] ^ b[i];
  }
  return result == 0;
}
