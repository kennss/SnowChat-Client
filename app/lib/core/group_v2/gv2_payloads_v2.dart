/// @file        gv2_payloads_v2.dart
/// @description Group protocol v2 — format v2 of the two sealed parts of a change-log entry: the title payload
///              (984 bytes, both group kinds: name, description, category, avatar hash, link epoch, revoked links)
///              and the member payload (472 bytes: account key, member certificate, the member's name certificate
///              and organisation account proof). Design 2026-12-08-enterprise-admin-hidden-communities §3.2-3.3 and
///              appendix A.2-A.3 (the only source of truth for the bytes). Both are SecretBox(K_state); the server
///              stores them as opaque bytes within its unchanged limits (1,024 / 512). The only format
///              the group code reads and writes (format v1 was removed with the stage-2 wiring).
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-08
/// @lastUpdated 2026-12-08 (stage 2: the format the group code uses — gv2OpenValidTitle, gv2NewLinkEpoch; the category table — gv2Categories)
///
/// @functions
///  - Gv2PayloadStatus / Gv2Opened: the outcome of opening (ok, unsupportedVersion, corrupt)
///  - Gv2TitleV2 / Gv2RevokedLink: the decoded title
///  - gv2EncodeTitleV2 / gv2DecodeTitleV2 / gv2SealTitleV2 / gv2OpenTitleV2
///  - Gv2MemberPayloadV2: the decoded member payload
///  - gv2EncodeMemberPayloadV2 / gv2DecodeMemberPayloadV2 / gv2SealMemberPayloadV2 / gv2OpenMemberPayloadV2
///  - gv2OpenValidTitle: a title that opens, decodes and names the group kind fixed by the master key
///  - gv2NewLinkEpoch: a random link epoch for a fresh title
///  - gv2Categories / gv2CategoryName: the category values of a title
///
/// Notes:
///  - Integers big-endian, times Unix milliseconds (u64, top bit 0), text UTF-8 canonical (no BOM), every pad,
///    reserved and unused byte zero. Exactly one encoding of each value: the encoders refuse (never truncate)
///    what does not fit, the decoders refuse anything else.
///  - Bytes 0..2 of a title (payload kind, version, group kind) sit at the same place in every version, so an
///    older build can still tell a roster from a chat group and say "update needed" instead of "corrupt".
///  - A member payload whose name-certificate or org-proof slot is malformed keeps its member certificate: the
///    slot alone reads as empty, so a bad name never costs the member confirmation.
///  - Nothing here judges the name certificate or the org proof — gv2_member_check does, with pinned keys.
library;

import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:pinenacl/x25519.dart' as nacl;

import 'gv2_codec.dart';
import 'gv2_keys.dart';

const int _kindMember = 0x01;
const int _kindTitle = 0x02;
const int _formatVersion = 0x02;
const int _nonceLen = 24;
const int _macLen = 16;

/// Title plaintext length (every version).
const int gv2TitleV2PlainLen = 984;

/// Member payload plaintext length (every version).
const int gv2MemberV2PlainLen = 472;

/// Longest group name / description, in UTF-8 bytes.
const int gv2TitleV2NameBytes = 256;
const int gv2TitleV2DescriptionBytes = 384;

/// Revoked-link slots in a title, and the length of a link id.
const int gv2TitleV2RevokedSlots = 8;
const int gv2LinkIdLen = 12;

/// Name certificate slot: 0 or 112..192 bytes (the server's nickname limit of 80 UTF-8 bytes).
const int gv2NameCertMinLen = 112;
const int gv2NameCertMaxLen = 192;

/// Organisation account proof slot and the lengths a proof may have (appendix A.6).
const int gv2OrgProofSlotLen = 170;
const Set<int> _orgProofLengths = {170, 66, 78};

// Offsets (appendix A.2).
const int _tServerKeyHash = 3;
const int _tNameLen = 35;
const int _tName = 37;
const int _tDescLen = 293;
const int _tDesc = 295;
const int _tCategory = 679;
const int _tAvatarHash = 680;
const int _tLinkEpoch = 712;
const int _tRevCount = 716;
const int _tRevoked = 717;
const int _tRevEntry = 20;
const int _tReserved = 877;

// Offsets (appendix A.3).
const int _mAccountPub = 2;
const int _mIssuedAt = 34;
const int _mCertSig = 42;
const int _mNameCertLen = 106;
const int _mNameCert = 108;
const int _mOrgProof = 300;

enum Gv2PayloadStatus { ok, unsupportedVersion, corrupt }

/// What opening or decoding a payload gave. [value] is set only for [Gv2PayloadStatus.ok].
class Gv2Opened<T> {
  final Gv2PayloadStatus status;
  final T? value;

  const Gv2Opened.ok(T this.value) : status = Gv2PayloadStatus.ok;
  const Gv2Opened.unsupported()
      : status = Gv2PayloadStatus.unsupportedVersion,
        value = null;
  const Gv2Opened.corrupt()
      : status = Gv2PayloadStatus.corrupt,
        value = null;
}

/// A link that no longer admits anyone, until it would have expired anyway.
class Gv2RevokedLink {
  final Uint8List linkId;
  final int expiresAtMs;

  const Gv2RevokedLink({required this.linkId, required this.expiresAtMs});
}

/// The title of a group (both kinds). [avatarHash] all zero means no avatar.
class Gv2TitleV2 {
  final Gv2GroupKind groupKind;
  final Uint8List serverKeyHash;
  final String name;
  final String description;
  final int category;
  final Uint8List avatarHash;
  final int linkEpoch;

  /// Sorted by link id, as stored.
  final List<Gv2RevokedLink> revoked;

  const Gv2TitleV2({
    required this.groupKind,
    required this.serverKeyHash,
    required this.name,
    required this.description,
    required this.category,
    required this.avatarHash,
    required this.linkEpoch,
    required this.revoked,
  });
}

/// What a member says about itself when it joins.
class Gv2MemberPayloadV2 {
  final Uint8List accountPublicKey;
  final int issuedAtMs;
  final Uint8List certSignature;

  /// The member's name certificate as the server issued it, or null.
  final Uint8List? nameCertificate;

  /// The member's organisation account proof (appendix A.6), or null.
  final Uint8List? orgProof;

  const Gv2MemberPayloadV2({
    required this.accountPublicKey,
    required this.issuedAtMs,
    required this.certSignature,
    this.nameCertificate,
    this.orgProof,
  });
}

Uint8List _exact(Uint8List bytes, int length, String what) {
  if (bytes.length != length) throw ArgumentError('gv2 payload v2: $what must be $length bytes');
  return bytes;
}

Uint8List _canonicalText(String text, int maxBytes, String what) {
  final bytes = utf8.encode(text);
  if (bytes.length > maxBytes) throw ArgumentError('gv2 payload v2: $what longer than $maxBytes bytes');
  if (utf8.decode(bytes) != text) throw ArgumentError('gv2 payload v2: $what is not well-formed text');
  return Uint8List.fromList(bytes);
}

String? _readText(Uint8List plain, int lenAt, int at, int slot) {
  final length = ByteData.sublistView(plain).getUint16(lenAt, Endian.big);
  if (length > slot) return null;
  for (var i = at + length; i < at + slot; i++) {
    if (plain[i] != 0) return null;
  }
  final String text;
  try {
    text = utf8.decode(plain.sublist(at, at + length));
  } on FormatException {
    return null;
  }
  // utf8.decode drops a leading byte-order mark: only canonical bytes count.
  final canonical = utf8.encode(text);
  if (canonical.length != length) return null;
  for (var i = 0; i < length; i++) {
    if (canonical[i] != plain[at + i]) return null;
  }
  return text;
}

int _compareBytes(Uint8List a, Uint8List b) {
  for (var i = 0; i < a.length && i < b.length; i++) {
    if (a[i] != b[i]) return a[i] - b[i];
  }
  return a.length - b.length;
}

bool _allZero(Uint8List bytes, int from, int to) {
  for (var i = from; i < to; i++) {
    if (bytes[i] != 0) return false;
  }
  return true;
}

void _setU64(ByteData view, int at, int value, String what) {
  if (value < 0) throw ArgumentError('gv2 payload v2: $what must be >= 0');
  view.setUint64(at, value, Endian.big);
}

/// Plaintext of a title (984 bytes). Throws [ArgumentError] on anything that does not fit.
Uint8List gv2EncodeTitleV2(Gv2TitleV2 title) {
  final name = _canonicalText(title.name, gv2TitleV2NameBytes, 'name');
  final description = _canonicalText(title.description, gv2TitleV2DescriptionBytes, 'description');
  if (title.category < 0 || title.category > 0xff) throw ArgumentError('gv2 payload v2: category');
  if (title.linkEpoch < 0 || title.linkEpoch > 0xffffffff) throw ArgumentError('gv2 payload v2: linkEpoch');
  if (title.revoked.length > gv2TitleV2RevokedSlots) throw ArgumentError('gv2 payload v2: too many revoked links');
  final revoked = [...title.revoked]..sort((a, b) => _compareBytes(a.linkId, b.linkId));
  for (var i = 0; i < revoked.length; i++) {
    _exact(revoked[i].linkId, gv2LinkIdLen, 'linkId');
    if (i > 0 && _compareBytes(revoked[i - 1].linkId, revoked[i].linkId) == 0) {
      throw ArgumentError('gv2 payload v2: a link revoked twice');
    }
  }
  final out = Uint8List(gv2TitleV2PlainLen);
  final view = ByteData.sublistView(out);
  out[0] = _kindTitle;
  out[1] = _formatVersion;
  out[2] = title.groupKind == Gv2GroupKind.chat ? 0x01 : 0x02;
  out.setAll(_tServerKeyHash, _exact(title.serverKeyHash, gv2HashLen, 'serverKeyHash'));
  view.setUint16(_tNameLen, name.length, Endian.big);
  out.setAll(_tName, name);
  view.setUint16(_tDescLen, description.length, Endian.big);
  out.setAll(_tDesc, description);
  out[_tCategory] = title.category;
  out.setAll(_tAvatarHash, _exact(title.avatarHash, gv2HashLen, 'avatarHash'));
  view.setUint32(_tLinkEpoch, title.linkEpoch, Endian.big);
  out[_tRevCount] = revoked.length;
  for (var i = 0; i < revoked.length; i++) {
    final at = _tRevoked + i * _tRevEntry;
    out.setAll(at, revoked[i].linkId);
    _setU64(view, at + gv2LinkIdLen, revoked[i].expiresAtMs, 'expiresAtMs');
  }
  return out;
}

/// The title in [plain]: ok, unsupportedVersion (a newer format) or corrupt.
Gv2Opened<Gv2TitleV2> gv2DecodeTitleV2(Uint8List plain) {
  if (plain.length >= 2 && plain[0] == _kindTitle && plain[1] != _formatVersion) {
    return const Gv2Opened.unsupported();
  }
  if (plain.length != gv2TitleV2PlainLen || plain[0] != _kindTitle) return const Gv2Opened.corrupt();
  final Gv2GroupKind kind;
  switch (plain[2]) {
    case 0x01:
      kind = Gv2GroupKind.chat;
    case 0x02:
      kind = Gv2GroupKind.roster;
    default:
      return const Gv2Opened.corrupt();
  }
  final name = _readText(plain, _tNameLen, _tName, gv2TitleV2NameBytes);
  final description = _readText(plain, _tDescLen, _tDesc, gv2TitleV2DescriptionBytes);
  if (name == null || description == null) return const Gv2Opened.corrupt();
  final view = ByteData.sublistView(plain);
  final count = plain[_tRevCount];
  if (count > gv2TitleV2RevokedSlots) return const Gv2Opened.corrupt();
  final revoked = <Gv2RevokedLink>[];
  for (var i = 0; i < count; i++) {
    final at = _tRevoked + i * _tRevEntry;
    final linkId = Uint8List.fromList(plain.sublist(at, at + gv2LinkIdLen));
    if (plain[at + gv2LinkIdLen] & 0x80 != 0) return const Gv2Opened.corrupt();
    if (revoked.isNotEmpty && _compareBytes(revoked.last.linkId, linkId) >= 0) {
      return const Gv2Opened.corrupt();
    }
    revoked.add(Gv2RevokedLink(linkId: linkId, expiresAtMs: view.getUint64(at + gv2LinkIdLen, Endian.big)));
  }
  if (!_allZero(plain, _tRevoked + count * _tRevEntry, _tReserved)) return const Gv2Opened.corrupt();
  if (!_allZero(plain, _tReserved, gv2TitleV2PlainLen)) return const Gv2Opened.corrupt();
  return Gv2Opened.ok(Gv2TitleV2(
    groupKind: kind,
    serverKeyHash: Uint8List.fromList(plain.sublist(_tServerKeyHash, _tServerKeyHash + gv2HashLen)),
    name: name,
    description: description,
    category: plain[_tCategory],
    avatarHash: Uint8List.fromList(plain.sublist(_tAvatarHash, _tAvatarHash + gv2HashLen)),
    linkEpoch: view.getUint32(_tLinkEpoch, Endian.big),
    revoked: revoked,
  ));
}

/// Plaintext of a member payload (472 bytes). Throws [ArgumentError] on anything that does not fit.
Uint8List gv2EncodeMemberPayloadV2(Gv2MemberPayloadV2 payload) {
  final out = Uint8List(gv2MemberV2PlainLen);
  final view = ByteData.sublistView(out);
  out[0] = _kindMember;
  out[1] = _formatVersion;
  out.setAll(_mAccountPub, _exact(payload.accountPublicKey, gv2PublicKeyLen, 'accountPublicKey'));
  _setU64(view, _mIssuedAt, payload.issuedAtMs, 'issuedAtMs');
  out.setAll(_mCertSig, _exact(payload.certSignature, gv2SignatureLen, 'certSignature'));
  final cert = payload.nameCertificate;
  if (cert != null) {
    if (cert.length < gv2NameCertMinLen || cert.length > gv2NameCertMaxLen) {
      throw ArgumentError('gv2 payload v2: name certificate length');
    }
    view.setUint16(_mNameCertLen, cert.length, Endian.big);
    out.setAll(_mNameCert, cert);
  }
  final proof = payload.orgProof;
  if (proof != null) {
    if (!_orgProofLengths.contains(proof.length) || proof[0] != 0x01) {
      throw ArgumentError('gv2 payload v2: organisation proof');
    }
    out.setAll(_mOrgProof, proof);
  }
  return out;
}

Uint8List? _readNameCert(Uint8List plain) {
  final length = ByteData.sublistView(plain).getUint16(_mNameCertLen, Endian.big);
  if (length == 0) return null;
  if (length < gv2NameCertMinLen || length > gv2NameCertMaxLen) return null;
  if (!_allZero(plain, _mNameCert + length, _mNameCert + gv2NameCertMaxLen)) return null;
  return Uint8List.fromList(plain.sublist(_mNameCert, _mNameCert + length));
}

Uint8List? _readOrgProof(Uint8List plain) {
  if (_allZero(plain, _mOrgProof, _mOrgProof + gv2OrgProofSlotLen)) return null;
  if (plain[_mOrgProof] != 0x01) return null;
  final int length;
  switch (plain[_mOrgProof + 1]) {
    case 0x01:
      length = 170;
    case 0x02:
      length = 66;
    case 0x03:
      length = 78;
    default:
      return null;
  }
  if (!_allZero(plain, _mOrgProof + length, _mOrgProof + gv2OrgProofSlotLen)) return null;
  return Uint8List.fromList(plain.sublist(_mOrgProof, _mOrgProof + length));
}

/// The member payload in [plain]. A malformed name-certificate or org-proof slot reads as empty.
Gv2Opened<Gv2MemberPayloadV2> gv2DecodeMemberPayloadV2(Uint8List plain) {
  if (plain.length >= 2 && plain[0] == _kindMember && plain[1] != _formatVersion) {
    return const Gv2Opened.unsupported();
  }
  if (plain.length != gv2MemberV2PlainLen || plain[0] != _kindMember) return const Gv2Opened.corrupt();
  // A time with the top bit set does not fit a Dart int and is no real time.
  if (plain[_mIssuedAt] & 0x80 != 0) return const Gv2Opened.corrupt();
  return Gv2Opened.ok(Gv2MemberPayloadV2(
    accountPublicKey: Uint8List.fromList(plain.sublist(_mAccountPub, _mAccountPub + gv2PublicKeyLen)),
    issuedAtMs: ByteData.sublistView(plain).getUint64(_mIssuedAt, Endian.big),
    certSignature: Uint8List.fromList(plain.sublist(_mCertSig, _mCertSig + gv2SignatureLen)),
    nameCertificate: _readNameCert(plain),
    orgProof: _readOrgProof(plain),
  ));
}

Uint8List _seal(Uint8List key, Uint8List plain) {
  final random = Random.secure();
  final nonce = Uint8List(_nonceLen);
  for (var i = 0; i < _nonceLen; i++) {
    nonce[i] = random.nextInt(256);
  }
  final sealed = nacl.SecretBox(_exact(key, gv2SymmetricKeyLen, 'stateKey')).encrypt(plain, nonce: nonce);
  return Uint8List(_nonceLen + sealed.cipherText.length)
    ..setAll(0, nonce)
    ..setAll(_nonceLen, sealed.cipherText);
}

/// Decrypts [sealed] when it fits [maxSealed]; null when the key is wrong or the bytes were altered.
Uint8List? _open(Uint8List key, Uint8List sealed, int maxSealed) {
  if (key.length != gv2SymmetricKeyLen) return null;
  if (sealed.length < _nonceLen + _macLen || sealed.length > maxSealed) return null;
  try {
    return Uint8List.fromList(nacl.SecretBox(key).decrypt(nacl.EncryptedMessage(
      nonce: Uint8List.fromList(sealed.sublist(0, _nonceLen)),
      cipherText: Uint8List.fromList(sealed.sublist(_nonceLen)),
    )));
  } catch (_) {
    return null;
  }
}

/// SecretBox(K_state) of [title] with a fresh random nonce — 1,024 bytes.
Uint8List gv2SealTitleV2(Uint8List stateKey, Gv2TitleV2 title) => _seal(stateKey, gv2EncodeTitleV2(title));

/// The title inside [sealed]. Never throws.
Gv2Opened<Gv2TitleV2> gv2OpenTitleV2(Uint8List stateKey, Uint8List sealed) {
  final plain = _open(stateKey, sealed, gv2MaxTitlePayload);
  return plain == null ? const Gv2Opened.corrupt() : gv2DecodeTitleV2(plain);
}

/// The community categories of a title (appendix A.2, offset 679): value = index + 1; 0 = none. Fixed
/// with the format — a value is never renumbered; new ones go at the end. A value this build does not
/// know is shown as "Other" (gv2CategoryName), never refused.
const List<String> gv2Categories = [
  'Gaming',
  'Business',
  'Technology',
  'Art & Design',
  'Education',
  'Finance',
  'Health',
  'Entertainment',
  'Social',
  'Sports',
  'Food & Drink',
  'Travel',
  'Music',
  'Other',
];

/// The name of [category] (gv2Categories), null for 0 (none), "Other" for a value this build does not know.
String? gv2CategoryName(int category) {
  if (category == 0) return null;
  if (category < 1 || category > gv2Categories.length) return 'Other';
  return gv2Categories[category - 1];
}

/// A random link epoch (u32) for a fresh title: links carry it and hold only while the group's valid
/// title has the same value (design §3.2 — compared for equality, never ordered).
int gv2NewLinkEpoch() => Random.secure().nextInt(1 << 32);

/// The title in [sealed] when it opens with K_state, decodes, and names the kind the master key fixes
/// (gv2GroupKindOf) — the only titles a device accepts as the group's "valid title" (design §3.2). Null
/// otherwise. Never throws.
Gv2TitleV2? gv2OpenValidTitle(Uint8List masterKey, Uint8List groupId, Uint8List sealed) {
  try {
    final opened = gv2OpenTitleV2(gv2DeriveStateKey(masterKey, groupId), sealed);
    final title = opened.value;
    if (title == null || title.groupKind != gv2GroupKindOf(masterKey, groupId)) return null;
    return title;
  } catch (_) {
    return null;
  }
}

/// SecretBox(K_state) of [payload] with a fresh random nonce — 512 bytes.
Uint8List gv2SealMemberPayloadV2(Uint8List stateKey, Gv2MemberPayloadV2 payload) =>
    _seal(stateKey, gv2EncodeMemberPayloadV2(payload));

/// The member payload inside [sealed]. Never throws.
Gv2Opened<Gv2MemberPayloadV2> gv2OpenMemberPayloadV2(Uint8List stateKey, Uint8List sealed) {
  final plain = _open(stateKey, sealed, gv2MaxMemberPayload);
  return plain == null ? const Gv2Opened.corrupt() : gv2DecodeMemberPayloadV2(plain);
}
