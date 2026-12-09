/// @file        org_enrollment.dart
/// @description Sign-up on an organisation's server (design 2026-12-08-enterprise-admin-hidden-communities §6.3,
///              stage 3-2): an invite scanned (0xF6, checked against the build's organisation keys BEFORE it is
///              kept) or a direct enrolment (this account's key shown as 0xF7, the admin tool's 0xF8 answer checked
///              against it), kept on the device until the sign-up is done; then the enrolment part of the
///              registration request, and the organisation account proof the device keeps afterwards.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-09
/// @lastUpdated 2026-12-09 (OrgPins.current(): the keys in force after key statements; replaceAccountProof() — stage
///              3-5). Earlier 2026-12-09 (the "revoked" refusal — an invite the organisation withdrew, stage 3-4)
///
/// @functions
///  - OrgPins / OrgPins.current(): the organisation of this build — its id and the keys in force (null on a public build)
///  - parseInviteCode(): an invite code that holds for this organisation now, or the reason it does not
///  - directRequestCode(): the code an employee shows for a direct enrolment
///  - parseDirectReply(): the organisation's signature over this account from the admin tool's answer, or null
///  - PendingEnrollment (PendingInvite / PendingDirect): what is kept until the sign-up
///  - PendingEnrollment.request(): the registration's enroll object, kind and key, and the account proof
///  - OrgEnrollmentStore: keep the pending enrolment (secure storage), finish it — the invite key goes, the proof
///    stays; replaceAccountProof() for a carry-over proof
///
/// Notes:
///  - An invite's QR IS the invite key (enrollSeed). It is kept only until the server took the sign-up, then deleted.
///  - Codes are base64url without padding (the admin tool's, and what the QR codes carry).
///  - Nothing here logs: codes are secrets, accounts are identities.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:pinenacl/ed25519.dart' as ed;

import '../config/server_profile.dart';
import '../crypto/ed25519_strict.dart';
import '../storage/secure_storage.dart';
import 'org_formats.dart';
import 'org_key_state.dart';

/// The sign-up of an organisation build needs an enrolment first (none is kept).
class OrgEnrollmentRequired implements Exception {
  const OrgEnrollmentRequired();
}

/// The organisation's server refused the enrolment: [reason] is the server's (organisation, invite, expired, used,
/// revoked, account, version). The pending enrolment was dropped when it cannot succeed again.
class OrgEnrollmentRefused implements Exception {
  final String reason;
  const OrgEnrollmentRefused(this.reason);

  /// What the user is told.
  String get message => switch (reason) {
        'used' => 'This invite was used already. Ask your administrator for a new one.',
        'expired' => 'This invite has expired. Ask your administrator for a new one.',
        'revoked' => 'This invite was withdrawn. Ask your administrator for a new one.',
        'account' =>
          'This account cannot join again. Create a new account (a new recovery phrase) with a new invite.',
        'organisation' || 'invite' => 'This invite is not one of this organisation. Ask your administrator.',
        _ => 'The server refused the enrolment. Ask your administrator.',
      };

  @override
  String toString() => 'OrgEnrollmentRefused($reason)';
}

/// The organisation this build pins.
class OrgPins {
  final Uint8List orgId;
  final List<Uint8List> activeKeys;

  const OrgPins({required this.orgId, required this.activeKeys});

  /// The organisation of this build with the keys in force on this device — the pinned keys with the key
  /// statements applied (org_key_state.dart, stage 3-5) — or null on a public build.
  static Future<OrgPins?> current(SecureStorageService storage, {ServerProfile? profile}) async {
    final pins = OrgKeyPins.ofProfile(profile ?? activeServerProfile);
    if (pins == null) return null;
    final state = await OrgKeyStateStore(storage).load(pins);
    return OrgPins(orgId: pins.orgId, activeKeys: state.activeKeys);
  }
}

/// Why an invite code is refused.
enum InviteCodeProblem { notACode, otherOrganisation, expired }

Uint8List? _fromBase64Url(String text) {
  final t = text.trim();
  if (t.isEmpty || !RegExp(r'^[A-Za-z0-9_-]+$').hasMatch(t) || t.length % 4 == 1) return null;
  try {
    final bytes = base64Url.decode(t.padRight(t.length + (4 - t.length % 4) % 4, '='));
    return base64Url.encode(bytes).replaceAll('=', '') == t ? bytes : null;
  } on FormatException {
    return null;
  }
}

String _toBase64Url(Uint8List bytes) => base64Url.encode(bytes).replaceAll('=', '');

/// The invite in [code] when it holds for [pins] at [nowMs]; else the problem.
({OrgInviteQr? invite, InviteCodeProblem? problem}) parseInviteCode(String code, OrgPins pins, int nowMs) {
  final raw = _fromBase64Url(code);
  final invite = raw == null ? null : OrgInviteQr.parse(raw);
  if (invite == null) return (invite: null, problem: InviteCodeProblem.notACode);
  if (invite.expiresAtMs < nowMs) return (invite: null, problem: InviteCodeProblem.expired);
  if (!invite.isValid(orgId: pins.orgId, activeOrgKeys: pins.activeKeys, nowMs: nowMs)) {
    return (invite: null, problem: InviteCodeProblem.otherOrganisation);
  }
  return (invite: invite, problem: null);
}

/// The code this account shows for a direct enrolment (0xF7 ‖ 0x01 ‖ accountPub).
String directRequestCode(Uint8List accountPub) => _toBase64Url(OrgDirectQr.encodeRequest(accountPub));

/// The organisation's signature over [accountPub] from the admin tool's answer [code], or null when the code is no
/// answer or does not hold for this account and organisation.
Uint8List? parseDirectReply(String code, Uint8List accountPub, OrgPins pins) {
  final raw = _fromBase64Url(code);
  final sig = raw == null ? null : OrgDirectQr.parseReply(raw);
  if (sig == null) return null;
  final message = orgEnrollDirectMessage(pins.orgId, accountPub);
  return pins.activeKeys.any((k) => verifyEd25519Strict(k, message, sig)) ? sig : null;
}

/// The enrolment part of a sign-up: the registration's enroll object, the kind and key its proof signs, and the
/// organisation account proof the device keeps once the server took it.
typedef EnrollmentRequest = ({Map<String, Object> enroll, int kind, Uint8List enrollKey, OrgAccountProof proof});

/// An enrolment kept until the sign-up.
sealed class PendingEnrollment {
  const PendingEnrollment();

  EnrollmentRequest request(OrgPins pins, Uint8List accountPub);

  Map<String, Object> toJson();

  static PendingEnrollment? fromJson(Map<String, dynamic> json) {
    try {
      switch (json['kind']) {
        case 1:
          final invite = OrgInviteQr.parse(base64Decode(json['qr'] as String));
          return invite == null ? null : PendingInvite(invite);
        case 2:
          final sig = base64Decode(json['directSig'] as String);
          return sig.length == 64 ? PendingDirect(sig) : null;
      }
    } on Object {
      return null;
    }
    return null;
  }
}

class PendingInvite extends PendingEnrollment {
  final OrgInviteQr invite;
  const PendingInvite(this.invite);

  @override
  EnrollmentRequest request(OrgPins pins, Uint8List accountPub) {
    final enrollKey = ed.SigningKey(seed: invite.enrollSeed);
    final enrollSig = Uint8List.fromList(enrollKey.sign(orgEnrollMessage(pins.orgId, accountPub)).signature.asTypedList);
    final enrollPub = invite.enrollPub;
    return (
      enroll: {
        'kind': 1,
        'enrollPub': base64Encode(enrollPub),
        'expiresAtMs': invite.expiresAtMs,
        'orgSig': base64Encode(invite.orgSig),
        'enrollSig': base64Encode(enrollSig),
      },
      kind: 1,
      enrollKey: enrollPub,
      proof: OrgInviteProof(enrollPub: enrollPub, expiresAtMs: invite.expiresAtMs, orgSig: invite.orgSig, enrollSig: enrollSig),
    );
  }

  @override
  Map<String, Object> toJson() => {'kind': 1, 'qr': base64Encode(invite.encode())};
}

class PendingDirect extends PendingEnrollment {
  final Uint8List directSig;
  const PendingDirect(this.directSig);

  @override
  EnrollmentRequest request(OrgPins pins, Uint8List accountPub) => (
        enroll: {'kind': 2, 'directSig': base64Encode(directSig)},
        kind: 2,
        enrollKey: Uint8List(32),
        proof: OrgDirectProof(directSig: directSig),
      );

  @override
  Map<String, Object> toJson() => {'kind': 2, 'directSig': base64Encode(directSig)};
}

/// The pending enrolment and, after the sign-up, the organisation account proof — in secure storage.
class OrgEnrollmentStore {
  static const String _pendingKey = 'org_enrollment_pending';
  static const String _proofKey = 'org_account_proof';

  final SecureStorageService _storage;
  OrgEnrollmentStore(this._storage);

  Future<void> keep(PendingEnrollment enrollment) => _storage.write(_pendingKey, jsonEncode(enrollment.toJson()));

  Future<PendingEnrollment?> pending() async {
    final raw = await _storage.read(_pendingKey);
    if (raw == null) return null;
    try {
      return PendingEnrollment.fromJson(jsonDecode(raw) as Map<String, dynamic>);
    } on Object {
      return null;
    }
  }

  /// The server took the sign-up: the invite key goes, the account proof stays.
  Future<void> finish(OrgAccountProof proof) async {
    await _storage.write(_proofKey, base64Encode(proof.encode()));
    await _storage.delete(_pendingKey);
  }

  /// Forget a pending enrolment (the user chose another, or it was refused).
  Future<void> discard() => _storage.delete(_pendingKey);

  /// Replace the account proof (a carry-over proof after the organisation revoked a key — org_keys_sync.dart).
  Future<void> replaceAccountProof(OrgAccountProof proof) => _storage.write(_proofKey, base64Encode(proof.encode()));

  /// This account's organisation account proof, or null.
  Future<OrgAccountProof?> accountProof() async {
    final raw = await _storage.read(_proofKey);
    if (raw == null) return null;
    try {
      return OrgAccountProof.parse(base64Decode(raw));
    } on Object {
      return null;
    }
  }
}
