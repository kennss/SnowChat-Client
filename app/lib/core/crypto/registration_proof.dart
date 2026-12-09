/// @file        registration_proof.dart
/// @description Registration proof v1 (SC-46, design 2026-11-30-audit-1130-fixes §3.3-2): the account key signs
///              that it registers this snowId with this nickname at this time, so nobody can register an account
///              for a key they do not hold. Sent with POST /auth/register; the server verifies it and requires it
///              on every registration (stage G, design 2026-12-07-stage-g-min-build — not tied to MIN_CLIENT_BUILD).
///
///              Signed message:
///                0xFF ‖ "SnowChat_Register_v1" (20 ASCII) ‖ snowId (36 ASCII) ‖ registeredAtMs (u64 BE)
///                ‖ nickLen (u16 BE) ‖ nickname UTF-8 (the exact string the request carries)
///              The server implements the same format (server/src/utils/registrationProof.ts); both sides are
///              tested against test/fixtures/registration_v1.json.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-01
/// @lastUpdated 2026-12-08 (RegistrationProofV2 — organisation servers, design
///              2026-12-08-enterprise-admin-hidden-communities §6.3 and appendix A.7; shared vectors
///              test/fixtures/registration_v2.json; not used by the sign-up flow yet). Earlier 2026-12-07 (comment: the server
///              always requires the proof — stage G)
///
/// @functions
///  - RegistrationProofV1.buildMessage(): encode the message
///  - RegistrationProof.toWireJson(): {registeredAtMs: int, sig: base64}
///  - RegistrationProofV2.buildMessage(): v2 — 0xFF ‖ "SnowChat_Register_v2" ‖ snowId (36) ‖ registeredAtMs (u64)
///    ‖ orgId (32) ‖ enrollKind (u8: 1 invite, 2 direct) ‖ enrollKey (32; zeros for direct) ‖ nickLen (u16) ‖ nick
library;

import 'dart:convert';
import 'dart:typed_data';

import 'identity_binding.dart';

class RegistrationProofV1 {
  RegistrationProofV1._();

  static const int domainPrefix = 0xFF;
  static const String label = 'SnowChat_Register_v1';

  /// Throws [ArgumentError] on a malformed snowId, a negative time or a
  /// nickname with a lone surrogate (its UTF-8 would not round-trip).
  static Uint8List buildMessage({
    required String snowId,
    required int registeredAtMs,
    required String nickname,
  }) {
    if (!IdentityBindingV1.isValidSnowId(snowId)) {
      throw ArgumentError('registration proof: snowId format');
    }
    if (registeredAtMs < 0) throw ArgumentError('registration proof: time');
    for (var i = 0; i < nickname.length; i++) {
      final u = nickname.codeUnitAt(i);
      final high = u >= 0xD800 && u <= 0xDBFF;
      final low = u >= 0xDC00 && u <= 0xDFFF;
      if (high) {
        final next = i + 1 < nickname.length ? nickname.codeUnitAt(i + 1) : 0;
        if (next < 0xDC00 || next > 0xDFFF) throw ArgumentError('registration proof: lone surrogate');
        i++;
      } else if (low) {
        throw ArgumentError('registration proof: lone surrogate');
      }
    }
    final nick = utf8.encode(nickname);
    if (nick.length > 0xFFFF) throw ArgumentError('registration proof: nickname too long');
    final time = ByteData(8)..setUint64(0, registeredAtMs, Endian.big);
    final len = ByteData(2)..setUint16(0, nick.length, Endian.big);
    return (BytesBuilder(copy: false)
          ..addByte(domainPrefix)
          ..add(ascii.encode(label))
          ..add(ascii.encode(snowId))
          ..add(time.buffer.asUint8List())
          ..add(len.buffer.asUint8List())
          ..add(nick))
        .takeBytes();
  }
}

class RegistrationProofV2 {
  RegistrationProofV2._();

  static const String label = 'SnowChat_Register_v2';
  static const int enrollInvite = 1;
  static const int enrollDirect = 2;

  /// Throws [ArgumentError] like v1, and on an orgId or enrolment key that is not 32 bytes, an unknown kind or
  /// a direct enrolment whose key is not all zero.
  static Uint8List buildMessage({
    required String snowId,
    required int registeredAtMs,
    required Uint8List orgId,
    required int enrollKind,
    required Uint8List enrollKey,
    required String nickname,
  }) {
    if (orgId.length != 32 || enrollKey.length != 32) throw ArgumentError('registration proof v2: key length');
    if (enrollKind != enrollInvite && enrollKind != enrollDirect) throw ArgumentError('registration proof v2: kind');
    if (enrollKind == enrollDirect && enrollKey.any((b) => b != 0)) {
      throw ArgumentError('registration proof v2: direct key not zero');
    }
    // v1 checks the snowId, time and nickname and lays out the shared tail.
    final v1 = RegistrationProofV1.buildMessage(snowId: snowId, registeredAtMs: registeredAtMs, nickname: nickname);
    final head = 1 + RegistrationProofV1.label.length + 36 + 8;
    return (BytesBuilder(copy: false)
          ..addByte(RegistrationProofV1.domainPrefix)
          ..add(ascii.encode(label))
          ..add(v1.sublist(1 + RegistrationProofV1.label.length, head))
          ..add(orgId)
          ..addByte(enrollKind)
          ..add(enrollKey)
          ..add(v1.sublist(head)))
        .takeBytes();
  }
}

/// A signed registration proof as the request carries it.
class RegistrationProof {
  const RegistrationProof({required this.registeredAtMs, required this.signature});

  final int registeredAtMs;
  final Uint8List signature;

  Map<String, dynamic> toWireJson() => {
        'registeredAtMs': registeredAtMs,
        'sig': base64Encode(signature),
      };
}
