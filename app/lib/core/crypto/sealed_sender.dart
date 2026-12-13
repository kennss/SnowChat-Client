/// @file        sealed_sender.dart
/// @description Sealed Sender service, envelope format v3 (design 2026-12-09-sealed-sender-v2-design): two layers —
///              an ephemeral layer that hides the sender's identity key, and a static layer keyed by the sender's
///              identity key, so only the holder of the certificate's identity key can make an envelope in its
///              name. seal() / unseal(), the in-memory consumed-envelope cache, padding.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-04-11
/// @lastUpdated 2026-12-10 (R-06: F-20 — the certificate's expiry is judged at the receive time clamped to
///              [envelope time - skew, now]; A2 — an in-memory record lasts one millisecond past the window, the last
///              instant unseal accepts; sealedMaxWindowMs, the largest window, from which the base-key retention and
///              the opened journal's lifetime are derived). Earlier 2026-12-10 (design §15: windows per context — 8 days for 1:1/group (7-day retention + skew), 5 min for
///              calls; timestamps outside (0, 2^53) refused; certificate expiry at the server's receive time; the
///              in-memory consumed record kept per sender). Earlier 2026-12-09 (envelope v3 — version byte 0x03 (0x02 is the group v2 envelope), ephemeral + static
///              layers, nonces derived and never read from the wire, a call context 0x03 checked by every unseal,
///              certificate expiry judged at the envelope's authenticated timestamp, one rejection error for every
///              failure; SealingIdentity keeps the identity private key inside its owner; the replay check moved to
///              the callers (isConsumed before unseal, markConsumed once the outcome is final — design §7.1)).
///              Earlier 2026-12-09 (markConsumed after the inner decrypt). Earlier 2026-11-22 (trustedServerKeys
///              pinned in the build — SC-06). Earlier 2026-08-03 (F3 Step 9 comment). Earlier 2026-04-26 (header
///              English translation)
///
/// @functions
///  - SealingIdentity: this device's X25519 identity — its public key and DH with it (the private key stays inside)
///  - SealedSenderService.seal(): envelope v3 for a recipient identity key, in the name of [sender]
///  - SealedSenderService.unseal(): open, check the context, the time window, the certificate (at the envelope's
///    time) and that the certificate's identity key is the one the static layer proved
///  - SealedSenderService.isConsumed() / markConsumed(): the in-memory consumed-envelope cache (callers check before
///    unseal, record once the outcome is final)
///  - SealedSenderService.ephemeralKeyOf(): the E_pub of an envelope (the consumed-record key)
///  - SealedSenderService.sealWith(): seal with a given ephemeral key, time and padding (tests, golden vectors)
///  - UnsealedMessage: the unsealed result
///
/// Notes:
///  - Wire: 0x03 ‖ E_pub(32) ‖ C_static(48 = 32 + tag) ‖ C_content(|inner| + tag). Layer keys (design §3.2):
///      okm_e = HKDF(DH(e, IK_R), salt = IK_R ‖ E_pub, "SnowChat_SealedSender_v3_ephemeral", 88)
///              → chain(32) ‖ K_e(32) ‖ N_e(24);  C_static = secretbox(K_e, N_e, IK_S)
///      okm_s = HKDF(DH(IK_S, IK_R), salt = chain ‖ C_static, "SnowChat_SealedSender_v3_static", 56)
///              → K_s(32) ‖ N_s(24);  C_content = secretbox(K_s, N_s, inner)
///  - inner = context(1) ‖ certificate(177) ‖ timestamp(8, ms) ‖ len(4) ‖ ciphertext ‖ padding — as in v1.
///  - Every unseal failure is the same StateError('Sealed message rejected'), with no side effect.
///  - Key material (DH outputs, OKM, layer keys, the ephemeral private key) is wiped after use.

import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:pinenacl/x25519.dart' as nacl_api;

import 'hkdf.dart' show hkdfDerive;
import 'identity_binding.dart' show constantTimeEquals;
import 'sender_certificate.dart';
import 'x25519.dart';

/// Sealed Sender envelope version. Never 0x02: that is the first byte of a group protocol v2 envelope, and the
/// group inbox tells the two apart by it (gv2_inbox.dart).
const int sealedSenderVersion = 0x03;

/// Message context: 1:1 direct message.
const int sealedType1to1 = 0x01;

/// Message context: group protocol v2 pairwise message.
const int sealedTypeGroup = 0x02;

/// Message context: call signal.
const int sealedTypeCall = 0x03;

final Uint8List _infoEphemeral = Uint8List.fromList(utf8.encode('SnowChat_SealedSender_v3_ephemeral'));
final Uint8List _infoStatic = Uint8List.fromList(utf8.encode('SnowChat_SealedSender_v3_static'));

const int _keyLength = 32;
const int _x25519KeyLength = 32;
const int _nonceLength = 24;
const int _tagLength = 16;

/// The static layer: the sender's identity key (32) + tag.
const int _staticBoxLength = _x25519KeyLength + _tagLength;

/// version (1) + E_pub (32) + C_static (48).
const int _envelopeHeaderLength = 1 + _x25519KeyLength + _staticBoxLength;

const int _minInnerPayloadSize = 512;
const int _paddingGranularity = 64;
const int _maxPaddingBytes = 256;

/// messageContext (1) + certificate (177) + timestamp (8) + ciphertextLen (4) = 190 bytes.
const int _innerHeaderLength = 1 + senderCertificateLength + 8 + 4;

/// How long the server keeps an undelivered envelope (server utils/retention.ts OFFLINE_RETENTION_DAYS — design
/// §15.1, owner decision 2026-12-10). The two values change together.
const int sealedOfflineRetentionMs = 7 * 86400 * 1000;

/// Clock difference allowed between the sender's and the receiver's device.
const int sealedClockSkewMs = 86400 * 1000;

/// The time window of 1:1 and group pairwise envelopes: |now - envelope timestamp| <= retention + skew (8 days) —
/// an envelope the server kept for the whole retention still opens.
const int sealedEnvelopeWindowMs = sealedOfflineRetentionMs + sealedClockSkewMs;

/// The time window of call signals: the missed-call hint's lifetime (core/call/CLAUDE.md §2.2). A later call signal
/// is of no use, and the short window bounds replays of call envelopes, which leave no record on disk (§15.5).
const int sealedCallWindowMs = 5 * 60 * 1000;

/// The time window of [messageContext].
int sealedWindowMsFor(int messageContext) =>
    messageContext == sealedTypeCall ? sealedCallWindowMs : sealedEnvelopeWindowMs;

/// The largest of the windows above. What must outlive any envelope still accepted — the base keys of incoming
/// prekey messages (2 x this, F-09), the opened journal (this) — is derived from it, never set apart.
const int sealedMaxWindowMs =
    sealedEnvelopeWindowMs > sealedCallWindowMs ? sealedEnvelopeWindowMs : sealedCallWindowMs;

/// Envelope timestamps outside (0, 2^53) are refused — a value near 2^63 overflowed the window arithmetic (§15.1).
const int _maxTimestampMs = 9007199254740992;

/// In-memory consumed records kept per sender: one sender's traffic pushes out only its own records (§15.5).
const int _maxReplayEntriesPerSender = 512;

/// header (81) + inner header (190) + content tag (16).
const int _minEnvelopeSize = _envelopeHeaderLength + _innerHeaderLength + _tagLength;

/// This device's X25519 identity as sealing and unsealing use it: the public key, and Diffie-Hellman with the
/// private key — which never leaves the object that holds it (design §4).
abstract class SealingIdentity {
  /// The 32-byte X25519 identity public key.
  Uint8List get publicKey;

  /// X25519(private key, [peerPublic]), rejecting an all-zero result. The caller wipes what it gets.
  Uint8List dh(Uint8List peerPublic);
}

/// Result of successfully unsealing an envelope. The sender's identity key is the one the static layer proved and
/// the certificate binds to [senderSnowchatId] / [senderDeviceId].
class UnsealedMessage {
  final String senderSnowchatId;
  final String senderDeviceId;

  /// Sender's X25519 identity public key (certificate = static layer).
  final Uint8List senderIdentityKey;

  /// [sealedType1to1], [sealedTypeGroup] or [sealedTypeCall].
  final int messageContext;

  /// Sender's timestamp in milliseconds (from the authenticated inner payload).
  final int timestampMs;

  /// The inner Double Ratchet ciphertext.
  final Uint8List drCiphertext;

  /// The envelope's E_pub — the consumed-record key.
  final Uint8List ekSeal;

  const UnsealedMessage({
    required this.senderSnowchatId,
    required this.senderDeviceId,
    required this.senderIdentityKey,
    required this.messageContext,
    required this.timestampMs,
    required this.drCiphertext,
    required this.ekSeal,
  });
}

/// In-memory record of consumed envelopes, keyed by E_pub and kept per sender (at most [_maxReplayEntriesPerSender]
/// each, oldest out first). An entry lives until the envelope's timestamp plus its context's window — after that the
/// time window refuses the envelope anyway. Only outcomes attributed to their sender are recorded (the callers'
/// rule), so the senders are accounts this device holds bound.
class _ReplayCache {
  final Map<String, ({String sender, int expiresAtMs})> _byKey = {};
  final Map<String, List<String>> _bySender = {};

  bool contains(Uint8List ek, int nowMs) {
    _evictExpired(nowMs);
    return _byKey.containsKey(_hex(ek));
  }

  void record(Uint8List ek, String sender, int expiresAtMs, int nowMs) {
    _evictExpired(nowMs);
    final key = _hex(ek);
    final previous = _byKey[key];
    if (previous != null) _bySender[previous.sender]?.remove(key);
    _byKey[key] = (sender: sender, expiresAtMs: expiresAtMs);
    final keys = _bySender.putIfAbsent(sender, () => <String>[])..add(key);
    while (keys.length > _maxReplayEntriesPerSender) {
      _byKey.remove(keys.removeAt(0));
    }
  }

  void _evictExpired(int nowMs) {
    final gone = <String>[];
    _byKey.forEach((key, entry) {
      if (entry.expiresAtMs <= nowMs) gone.add(key);
    });
    for (final key in gone) {
      final entry = _byKey.remove(key)!;
      final keys = _bySender[entry.sender];
      keys?.remove(key);
      if (keys != null && keys.isEmpty) _bySender.remove(entry.sender);
    }
  }

  static String _hex(Uint8List bytes) => bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
}

/// Internal rejection; [SealedSenderService.unseal] turns every failure into one StateError.
class _Rejected implements Exception {
  const _Rejected();
}

class SealedSenderService {
  /// The server's Ed25519 verify keys this build trusts — pinned in the build (sealed_trusted_keys.dart).
  final List<Uint8List> trustedServerKeys;

  final int Function() _nowMs;
  final _ReplayCache _replayCache = _ReplayCache();

  static final _rng = Random.secure();

  SealedSenderService({
    required List<Uint8List> trustedServerKeys,
    @visibleForTesting int Function()? clockMs,
  })  : trustedServerKeys = List.unmodifiable(trustedServerKeys),
        _nowMs = clockMs ?? (() => DateTime.now().millisecondsSinceEpoch) {
    if (trustedServerKeys.isEmpty) {
      throw ArgumentError('no trusted server key');
    }
  }

  /// Seal [drCiphertext] for the holder of [recipientIdentityPubKey], in the name of [sender] — whose public key
  /// must be the certificate's identity key. Callers check that before they encrypt (design §5); this is the last
  /// guard and throws StateError.
  Uint8List seal({
    required Uint8List recipientIdentityPubKey,
    required SealingIdentity sender,
    required Uint8List drCiphertext,
    required SenderCertificate certificate,
    required int messageContext,
  }) {
    final padding = Uint8List(paddingLengthFor(drCiphertext.length));
    for (var i = 0; i < padding.length; i++) {
      padding[i] = _rng.nextInt(256);
    }
    return _seal(
      recipientIdentityPubKey: recipientIdentityPubKey,
      sender: sender,
      drCiphertext: drCiphertext,
      certificate: certificate,
      messageContext: messageContext,
      ephemeral: X25519KeyPair.generate(),
      timestampMs: _nowMs(),
      padding: padding,
    );
  }

  /// [seal] with a given ephemeral key pair, timestamp and padding — deterministic, for the golden vectors.
  /// [padding] must be [paddingLengthFor] bytes long.
  @visibleForTesting
  Uint8List sealWith({
    required Uint8List recipientIdentityPubKey,
    required SealingIdentity sender,
    required Uint8List drCiphertext,
    required SenderCertificate certificate,
    required int messageContext,
    required X25519KeyPair ephemeral,
    required int timestampMs,
    required Uint8List padding,
  }) =>
      _seal(
        recipientIdentityPubKey: recipientIdentityPubKey,
        sender: sender,
        drCiphertext: drCiphertext,
        certificate: certificate,
        messageContext: messageContext,
        ephemeral: X25519KeyPair(
          privateKey: Uint8List.fromList(ephemeral.privateKey),
          publicKey: Uint8List.fromList(ephemeral.publicKey),
        ),
        timestampMs: timestampMs,
        padding: padding,
      );

  /// The padding length for a ciphertext of [ciphertextLength] bytes: the inner payload rounded up to 64, at
  /// least 512, at most 256 bytes of padding above the minimum (unchanged from v1).
  static int paddingLengthFor(int ciphertextLength) {
    final rawLen = _innerHeaderLength + ciphertextLength;
    final alignedLen =
        ((max(rawLen, _minInnerPayloadSize) + _paddingGranularity - 1) ~/ _paddingGranularity) * _paddingGranularity;
    var paddingLen = alignedLen - rawLen;
    if (alignedLen > _minInnerPayloadSize && paddingLen > _maxPaddingBytes) {
      paddingLen = _maxPaddingBytes;
    }
    return paddingLen;
  }

  Uint8List _seal({
    required Uint8List recipientIdentityPubKey,
    required SealingIdentity sender,
    required Uint8List drCiphertext,
    required SenderCertificate certificate,
    required int messageContext,
    required X25519KeyPair ephemeral,
    required int timestampMs,
    required Uint8List padding,
  }) {
    final List<Uint8List> wipe = [];
    try {
      final senderPublic = sender.publicKey;
      if (!constantTimeEquals(senderPublic, certificate.senderIdentityKey)) {
        throw StateError('Sealing identity does not match the sender certificate');
      }
      if (padding.length != paddingLengthFor(drCiphertext.length)) {
        throw ArgumentError('wrong padding length');
      }

      // Layer 1 — ephemeral.
      final ikmE = x25519Dh(ephemeral.privateKey, recipientIdentityPubKey);
      wipe.add(ikmE);
      final okmE = hkdfDerive(
        ikm: ikmE,
        salt: _concat([recipientIdentityPubKey, ephemeral.publicKey]),
        info: _infoEphemeral,
        length: _keyLength + _keyLength + _nonceLength,
      );
      wipe.add(okmE);
      final chain = Uint8List.sublistView(okmE, 0, _keyLength);
      final cStatic = _box(
        Uint8List.sublistView(okmE, _keyLength, 2 * _keyLength),
        Uint8List.sublistView(okmE, 2 * _keyLength),
        senderPublic,
      );

      // Layer 2 — the sender's static identity key.
      final ikmS = sender.dh(recipientIdentityPubKey);
      wipe.add(ikmS);
      final salt2 = _concat([chain, cStatic]);
      wipe.add(salt2);
      final okmS = hkdfDerive(ikm: ikmS, salt: salt2, info: _infoStatic, length: _keyLength + _nonceLength);
      wipe.add(okmS);
      final inner = _buildInnerPayload(messageContext, certificate, timestampMs, drCiphertext, padding);
      final cContent = _box(Uint8List.sublistView(okmS, 0, _keyLength), Uint8List.sublistView(okmS, _keyLength), inner);

      final envelope = Uint8List(_envelopeHeaderLength + cContent.length);
      envelope[0] = sealedSenderVersion;
      envelope.setAll(1, ephemeral.publicKey);
      envelope.setAll(1 + _x25519KeyLength, cStatic);
      envelope.setAll(_envelopeHeaderLength, cContent);
      return envelope;
    } finally {
      ephemeral.privateKey.fillRange(0, ephemeral.privateKey.length, 0);
      for (final b in wipe) {
        b.fillRange(0, b.length, 0);
      }
    }
  }

  /// Open [sealedEnvelope] addressed to [receiver], expecting [expectedContext] (design §6.1): length, version,
  /// the ephemeral layer (giving the sender's identity key), the static layer, the inner payload, the context, the
  /// time window, the certificate signature and its expiry when the server received it, and that the certificate's
  /// identity key is the one the static layer proved. Every failure is the same StateError, with no side effect.
  /// The consumed-envelope check is the caller's ([isConsumed]).
  ///
  /// [receivedAtMs] is when the server took the envelope in (a queued row's `serverTimestamp`, a group row's day);
  /// the certificate must be valid then (design §15.2). Null — a live delivery — means now. It is the server's word,
  /// so it is clamped to [envelope timestamp - [sealedClockSkewMs], now] (F-20): a rewritten receive time buys at
  /// most the skew before the envelope's own authenticated time, and one in the future counts as now.
  UnsealedMessage unseal({
    required SealingIdentity receiver,
    required Uint8List sealedEnvelope,
    required int expectedContext,
    int? receivedAtMs,
  }) {
    try {
      return _unseal(receiver, sealedEnvelope, expectedContext, receivedAtMs);
    } catch (_) {
      throw StateError('Sealed message rejected');
    }
  }

  UnsealedMessage _unseal(SealingIdentity receiver, Uint8List envelope, int expectedContext, int? receivedAtMs) {
    if (envelope.length < _minEnvelopeSize) throw const _Rejected();
    if (envelope[0] != sealedSenderVersion) throw const _Rejected();
    final ePub = Uint8List.fromList(Uint8List.sublistView(envelope, 1, 1 + _x25519KeyLength));
    final cStatic = Uint8List.fromList(Uint8List.sublistView(envelope, 1 + _x25519KeyLength, _envelopeHeaderLength));
    final cContent = Uint8List.sublistView(envelope, _envelopeHeaderLength);

    final List<Uint8List> wipe = [];
    final Uint8List senderIk;
    final Uint8List inner;
    try {
      final ikmE = receiver.dh(ePub);
      wipe.add(ikmE);
      final okmE = hkdfDerive(
        ikm: ikmE,
        salt: _concat([receiver.publicKey, ePub]),
        info: _infoEphemeral,
        length: _keyLength + _keyLength + _nonceLength,
      );
      wipe.add(okmE);
      senderIk = _open(
        Uint8List.sublistView(okmE, _keyLength, 2 * _keyLength),
        Uint8List.sublistView(okmE, 2 * _keyLength),
        cStatic,
      );
      if (senderIk.length != _x25519KeyLength) throw const _Rejected();

      final ikmS = receiver.dh(senderIk);
      wipe.add(ikmS);
      final salt2 = _concat([Uint8List.sublistView(okmE, 0, _keyLength), cStatic]);
      wipe.add(salt2);
      final okmS = hkdfDerive(ikm: ikmS, salt: salt2, info: _infoStatic, length: _keyLength + _nonceLength);
      wipe.add(okmS);
      inner = _open(Uint8List.sublistView(okmS, 0, _keyLength), Uint8List.sublistView(okmS, _keyLength), cContent);
    } finally {
      for (final b in wipe) {
        b.fillRange(0, b.length, 0);
      }
    }

    if (inner.length < _innerHeaderLength) throw const _Rejected();
    var offset = 0;
    final messageContext = inner[offset];
    offset += 1;
    if (messageContext != expectedContext) throw const _Rejected();
    final certBytes = Uint8List.fromList(Uint8List.sublistView(inner, offset, offset + senderCertificateLength));
    offset += senderCertificateLength;
    final timestampMs = _getUint64BE(inner, offset);
    offset += 8;
    final ciphertextLen = _getUint32BE(inner, offset);
    offset += 4;
    if (offset + ciphertextLen > inner.length) throw const _Rejected();
    final drCiphertext = Uint8List.fromList(Uint8List.sublistView(inner, offset, offset + ciphertextLen));

    if (timestampMs <= 0 || timestampMs >= _maxTimestampMs) throw const _Rejected();
    final nowMs = _nowMs();
    if ((nowMs - timestampMs).abs() > sealedWindowMsFor(messageContext)) throw const _Rejected();

    final certificate = SenderCertificate.fromBytes(certBytes);
    // Expiry when the server took the envelope in (design §15.2): a message that waited in the queue past the
    // certificate's expiry is still the sender's, and a sender cannot date an envelope back to before its
    // certificate expired. F-20: the server's receive time is bounded by the envelope's own time minus the skew,
    // and by now.
    final judgedAtMs = min(max(receivedAtMs ?? nowMs, timestampMs - sealedClockSkewMs), nowMs);
    certificate.verify(trustedServerKeys, atMs: judgedAtMs);
    if (!constantTimeEquals(certificate.senderIdentityKey, senderIk)) throw const _Rejected();

    return UnsealedMessage(
      senderSnowchatId: certificate.senderSnowchatId,
      senderDeviceId: certificate.senderDeviceId,
      senderIdentityKey: Uint8List.fromList(senderIk),
      messageContext: messageContext,
      timestampMs: timestampMs,
      drCiphertext: drCiphertext,
      ekSeal: ePub,
    );
  }

  /// The E_pub of [envelope], or null when it is not a v3 envelope — the key of a consumed record.
  static Uint8List? ephemeralKeyOf(Uint8List envelope) {
    if (envelope.length < 1 + _x25519KeyLength || envelope[0] != sealedSenderVersion) return null;
    return Uint8List.fromList(Uint8List.sublistView(envelope, 1, 1 + _x25519KeyLength));
  }

  /// True when [envelope] was consumed in this process. Callers check this before [unseal].
  bool isConsumed(Uint8List envelope) {
    final ek = ephemeralKeyOf(envelope);
    return ek != null && _replayCache.contains(ek, _nowMs());
  }

  /// Record [message]'s envelope as consumed once its outcome is final (design §7.1, §15.5): decrypted, or a failure
  /// attributed to its sender handled — never an unattributed failure. Kept until the envelope's time window closes:
  /// one millisecond past timestamp + window, the last instant unseal still accepts it (A2).
  void markConsumed(UnsealedMessage message) => _replayCache.record(
        message.ekSeal,
        message.senderSnowchatId,
        message.timestampMs + sealedWindowMsFor(message.messageContext) + 1,
        _nowMs(),
      );

  static Uint8List _box(Uint8List key, Uint8List nonce, Uint8List plaintext) {
    final k = Uint8List.fromList(key);
    try {
      final encrypted = nacl_api.SecretBox(k).encrypt(plaintext, nonce: Uint8List.fromList(nonce));
      return Uint8List.fromList(encrypted.cipherText.toList());
    } finally {
      k.fillRange(0, k.length, 0);
    }
  }

  static Uint8List _open(Uint8List key, Uint8List nonce, Uint8List ciphertext) {
    final k = Uint8List.fromList(key);
    try {
      return nacl_api.SecretBox(k).decrypt(
        nacl_api.EncryptedMessage(nonce: Uint8List.fromList(nonce), cipherText: Uint8List.fromList(ciphertext)),
      );
    } finally {
      k.fillRange(0, k.length, 0);
    }
  }

  static Uint8List _concat(List<Uint8List> parts) {
    final out = Uint8List(parts.fold(0, (n, p) => n + p.length));
    var offset = 0;
    for (final p in parts) {
      out.setAll(offset, p);
      offset += p.length;
    }
    return out;
  }

  /// messageContext (1) | certificate (177) | timestamp (8) | ciphertextLen (4) | ciphertext (N) | padding (P)
  static Uint8List _buildInnerPayload(
    int messageContext,
    SenderCertificate certificate,
    int timestampMs,
    Uint8List drCiphertext,
    Uint8List padding,
  ) {
    final buffer = Uint8List(_innerHeaderLength + drCiphertext.length + padding.length);
    var offset = 0;
    buffer[offset] = messageContext;
    offset += 1;
    buffer.setAll(offset, certificate.toBytes());
    offset += senderCertificateLength;
    _putUint64BE(buffer, offset, timestampMs);
    offset += 8;
    _putUint32BE(buffer, offset, drCiphertext.length);
    offset += 4;
    buffer.setAll(offset, drCiphertext);
    offset += drCiphertext.length;
    buffer.setAll(offset, padding);
    return buffer;
  }

  static void _putUint64BE(Uint8List buffer, int offset, int value) {
    for (var i = 0; i < 8; i++) {
      buffer[offset + i] = (value >> (56 - 8 * i)) & 0xFF;
    }
  }

  static int _getUint64BE(Uint8List buffer, int offset) {
    var v = 0;
    for (var i = 0; i < 8; i++) {
      v = (v << 8) | buffer[offset + i];
    }
    return v;
  }

  static void _putUint32BE(Uint8List buffer, int offset, int value) {
    for (var i = 0; i < 4; i++) {
      buffer[offset + i] = (value >> (24 - 8 * i)) & 0xFF;
    }
  }

  static int _getUint32BE(Uint8List buffer, int offset) {
    var v = 0;
    for (var i = 0; i < 4; i++) {
      v = (v << 8) | buffer[offset + i];
    }
    return v;
  }
}
