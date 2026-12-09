/// @file        org_formats.dart
/// @description Organisation (enterprise) signed formats — design 2026-12-08-enterprise-admin-hidden-communities §6
///              and appendix A.6-A.8 (the only source of truth for the bytes). The same messages as the server's
///              org/orgFormats.ts, tested against the shared golden vectors test/fixtures/org_v1.json: message
///              builders, the organisation id, the account proof (OrgAccountProof v1) and its verification, and the
///              enrolment QR codes. Pure Dart; not wired to any screen yet (stages 3-4).
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-08
/// @lastUpdated 2026-12-08
///
/// @functions
///  - orgIdOf(firstOrgPub): SHA-256("SnowChat_OrgId_v1" ‖ first organisation public key)
///  - orgInviteMessage / orgEnrollMessage / orgEnrollDirectMessage / orgCarryOverMessage / orgRotateMessage /
///    orgRevokeMessage: the signed messages (94 / 86 / 92 / 101 / 130 / 138 bytes)
///  - OrgAccountProof (+ Invite / Direct / CarryOver): encode(), OrgAccountProof.parse()
///  - verifyOrgAccountProof(): the proof for a given account against the active organisation keys
///  - OrgInviteQr / OrgDirectQr: the enrolment QR codes (0xF6 / 0xF7 / 0xF8)
///
/// Notes:
///  - Every signed message: 0xFF ‖ "SnowChat_" + name + "_v1" ‖ fixed-length fields; integers big-endian; times Unix ms
///    (u64); keys are the raw 32 bytes. Signatures are verified strictly (ed25519_strict.dart).
///  - A proof carries neither the account key nor the organisation id: the verifier puts in the peer's key (the
///    one its session is bound to) and the pinned organisation id, so a proof cannot be moved to another account.
///  - activeOrgKeys: keys in state "active" (design §6.8). A revoked key verifies nothing.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as hash;
import 'package:pinenacl/ed25519.dart' as ed;

import '../crypto/ed25519_strict.dart';

const int orgProofVersion = 0x01;
const int orgProofInvite = 0x01;
const int orgProofDirect = 0x02;
const int orgProofCarryOver = 0x03;

Uint8List _label(String text) => ascii.encode(text);

Uint8List _k32(Uint8List value, String what) {
  if (value.length != 32) throw ArgumentError('org formats: $what must be 32 bytes');
  return value;
}

Uint8List _sig(Uint8List value, String what) {
  if (value.length != 64) throw ArgumentError('org formats: $what must be 64 bytes');
  return value;
}

Uint8List _u64(int value, String what) {
  if (value < 0) throw ArgumentError('org formats: $what must be >= 0');
  return (ByteData(8)..setUint64(0, value, Endian.big)).buffer.asUint8List();
}

Uint8List _u32(int value, String what) {
  if (value < 0 || value > 0xffffffff) throw ArgumentError('org formats: $what must be a u32');
  return (ByteData(4)..setUint32(0, value, Endian.big)).buffer.asUint8List();
}

Uint8List _message(String label, List<Uint8List> fields, int length) {
  final b = BytesBuilder(copy: false)
    ..addByte(0xff)
    ..add(_label(label));
  for (final f in fields) {
    b.add(f);
  }
  final out = b.takeBytes();
  assert(out.length == length);
  return out;
}

Uint8List orgIdOf(Uint8List firstOrgPub) =>
    Uint8List.fromList(hash.sha256.convert([..._label('SnowChat_OrgId_v1'), ..._k32(firstOrgPub, 'firstOrgPub')]).bytes);

Uint8List orgInviteMessage(Uint8List orgId, Uint8List enrollPub, int expiresAtMs) => _message(
    'SnowChat_OrgInvite_v1', [_k32(orgId, 'orgId'), _k32(enrollPub, 'enrollPub'), _u64(expiresAtMs, 'expiresAtMs')], 94);

Uint8List orgEnrollMessage(Uint8List orgId, Uint8List accountPub) =>
    _message('SnowChat_OrgEnroll_v1', [_k32(orgId, 'orgId'), _k32(accountPub, 'accountPub')], 86);

Uint8List orgEnrollDirectMessage(Uint8List orgId, Uint8List accountPub) =>
    _message('SnowChat_OrgEnrollDirect_v1', [_k32(orgId, 'orgId'), _k32(accountPub, 'accountPub')], 92);

Uint8List orgCarryOverMessage(Uint8List orgId, int seq, Uint8List accountPub, int issuedAtMs) => _message(
    'SnowChat_OrgCarryOver_v1',
    [_k32(orgId, 'orgId'), _u32(seq, 'seq'), _k32(accountPub, 'accountPub'), _u64(issuedAtMs, 'issuedAtMs')],
    101);

Uint8List orgRotateMessage(Uint8List orgId, int seq, Uint8List oldPub, Uint8List newPub, int atMs) => _message(
    'SnowChat_OrgRotate_v1',
    [_k32(orgId, 'orgId'), _u32(seq, 'seq'), _k32(oldPub, 'oldPub'), _k32(newPub, 'newPub'), _u64(atMs, 'atMs')],
    130);

Uint8List orgRevokeMessage(
  Uint8List orgId,
  int seq,
  Uint8List revokedPub,
  Uint8List newPub,
  int compromisedSinceMs,
  int atMs,
) =>
    _message(
        'SnowChat_OrgRevoke_v1',
        [
          _k32(orgId, 'orgId'),
          _u32(seq, 'seq'),
          _k32(revokedPub, 'revokedPub'),
          _k32(newPub, 'newPub'),
          _u64(compromisedSinceMs, 'compromisedSinceMs'),
          _u64(atMs, 'atMs'),
        ],
        138);

/// An organisation account proof (appendix A.6).
sealed class OrgAccountProof {
  const OrgAccountProof();

  Uint8List encode();

  /// Exactly one encoded proof (170 / 66 / 78 bytes), or null.
  static OrgAccountProof? parse(Uint8List raw) {
    if (raw.length < 2 || raw[0] != orgProofVersion) return null;
    final view = ByteData.sublistView(raw);
    switch (raw[1]) {
      case orgProofInvite:
        if (raw.length != 170 || raw[34] & 0x80 != 0) return null;
        return OrgInviteProof(
          enrollPub: Uint8List.fromList(raw.sublist(2, 34)),
          expiresAtMs: view.getUint64(34, Endian.big),
          orgSig: Uint8List.fromList(raw.sublist(42, 106)),
          enrollSig: Uint8List.fromList(raw.sublist(106, 170)),
        );
      case orgProofDirect:
        if (raw.length != 66) return null;
        return OrgDirectProof(directSig: Uint8List.fromList(raw.sublist(2, 66)));
      case orgProofCarryOver:
        if (raw.length != 78 || raw[6] & 0x80 != 0) return null;
        return OrgCarryOverProof(
          seq: view.getUint32(2, Endian.big),
          issuedAtMs: view.getUint64(6, Endian.big),
          carrySig: Uint8List.fromList(raw.sublist(14, 78)),
        );
      default:
        return null;
    }
  }
}

class OrgInviteProof extends OrgAccountProof {
  final Uint8List enrollPub;
  final int expiresAtMs;
  final Uint8List orgSig;
  final Uint8List enrollSig;

  const OrgInviteProof({required this.enrollPub, required this.expiresAtMs, required this.orgSig, required this.enrollSig});

  @override
  Uint8List encode() => (BytesBuilder(copy: false)
        ..add([orgProofVersion, orgProofInvite])
        ..add(_k32(enrollPub, 'enrollPub'))
        ..add(_u64(expiresAtMs, 'expiresAtMs'))
        ..add(_sig(orgSig, 'orgSig'))
        ..add(_sig(enrollSig, 'enrollSig')))
      .takeBytes();
}

class OrgDirectProof extends OrgAccountProof {
  final Uint8List directSig;

  const OrgDirectProof({required this.directSig});

  @override
  Uint8List encode() => (BytesBuilder(copy: false)
        ..add([orgProofVersion, orgProofDirect])
        ..add(_sig(directSig, 'directSig')))
      .takeBytes();
}

class OrgCarryOverProof extends OrgAccountProof {
  final int seq;
  final int issuedAtMs;
  final Uint8List carrySig;

  const OrgCarryOverProof({required this.seq, required this.issuedAtMs, required this.carrySig});

  @override
  Uint8List encode() => (BytesBuilder(copy: false)
        ..add([orgProofVersion, orgProofCarryOver])
        ..add(_u32(seq, 'seq'))
        ..add(_u64(issuedAtMs, 'issuedAtMs'))
        ..add(_sig(carrySig, 'carrySig')))
      .takeBytes();
}

bool _anyKey(List<Uint8List> keys, Uint8List message, Uint8List signature) =>
    keys.any((k) => k.length == 32 && verifyEd25519Strict(k, message, signature));

/// True only when [proof] shows that [accountPub] was enrolled by the organisation [orgId]. An invite proof is not
/// judged by its expiry (the expiry bounds registration, not the life of an account). Never throws.
bool verifyOrgAccountProof({
  required OrgAccountProof proof,
  required Uint8List orgId,
  required Uint8List accountPub,
  required List<Uint8List> activeOrgKeys,
}) {
  try {
    return switch (proof) {
      OrgInviteProof p => _anyKey(activeOrgKeys, orgInviteMessage(orgId, p.enrollPub, p.expiresAtMs), p.orgSig) &&
          verifyEd25519Strict(p.enrollPub, orgEnrollMessage(orgId, accountPub), p.enrollSig),
      OrgDirectProof p => _anyKey(activeOrgKeys, orgEnrollDirectMessage(orgId, accountPub), p.directSig),
      OrgCarryOverProof p =>
        _anyKey(activeOrgKeys, orgCarryOverMessage(orgId, p.seq, accountPub, p.issuedAtMs), p.carrySig),
    };
  } catch (_) {
    return false;
  }
}

/// The invite QR (0xF6, 106 bytes): the enrolment seed, its expiry and the organisation's signature. The enrolment
/// public key is derived from the seed, so the two can never disagree. Key material: never log it.
class OrgInviteQr {
  final Uint8List enrollSeed;
  final int expiresAtMs;
  final Uint8List orgSig;

  const OrgInviteQr({required this.enrollSeed, required this.expiresAtMs, required this.orgSig});

  Uint8List get enrollPub => Uint8List.fromList(ed.SigningKey(seed: enrollSeed).verifyKey.asTypedList);

  Uint8List encode() => (BytesBuilder(copy: false)
        ..add([0xf6, 0x01])
        ..add(_k32(enrollSeed, 'enrollSeed'))
        ..add(_u64(expiresAtMs, 'expiresAtMs'))
        ..add(_sig(orgSig, 'orgSig')))
      .takeBytes();

  static OrgInviteQr? parse(Uint8List raw) {
    if (raw.length != 106 || raw[0] != 0xf6 || raw[1] != 0x01 || raw[34] & 0x80 != 0) return null;
    return OrgInviteQr(
      enrollSeed: Uint8List.fromList(raw.sublist(2, 34)),
      expiresAtMs: ByteData.sublistView(raw).getUint64(34, Endian.big),
      orgSig: Uint8List.fromList(raw.sublist(42, 106)),
    );
  }

  /// The organisation signature with the active keys and the expiry — checked BEFORE the app keeps the invite.
  bool isValid({required Uint8List orgId, required List<Uint8List> activeOrgKeys, required int nowMs}) {
    if (expiresAtMs < nowMs) return false;
    try {
      return _anyKey(activeOrgKeys, orgInviteMessage(orgId, enrollPub, expiresAtMs), orgSig);
    } catch (_) {
      return false;
    }
  }
}

/// The direct-enrolment QR codes: the employee shows 0xF7 (its account key), the admin tool answers 0xF8.
class OrgDirectQr {
  OrgDirectQr._();

  static Uint8List encodeRequest(Uint8List accountPub) =>
      (BytesBuilder(copy: false)..add([0xf7, 0x01])..add(_k32(accountPub, 'accountPub'))).takeBytes();

  static Uint8List? parseRequest(Uint8List raw) =>
      raw.length == 34 && raw[0] == 0xf7 && raw[1] == 0x01 ? Uint8List.fromList(raw.sublist(2)) : null;

  static Uint8List encodeReply(Uint8List directSig) =>
      (BytesBuilder(copy: false)..add([0xf8, 0x01])..add(_sig(directSig, 'directSig'))).takeBytes();

  static Uint8List? parseReply(Uint8List raw) =>
      raw.length == 66 && raw[0] == 0xf8 && raw[1] == 0x01 ? Uint8List.fromList(raw.sublist(2)) : null;
}
