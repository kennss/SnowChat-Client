/// @file        gv2_roster_link.dart
/// @description Roster request link v1 — design 2026-12-08-enterprise-admin-hidden-communities §3.5 and appendix
///              A.4 (the only source of truth for the bytes). A link carries a plain header (format, link id,
///              expiry, mode, the admins to ask) and, sealed with K_link, the link epoch, the signing admin's member
///              key and that admin's signature over the header. Authority comes from the signature; the master key
///              only hides it, so a link plus the server's data cannot be matched to a group.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-08
/// @lastUpdated 2026-12-08 (the link as text and as a snowchat://join/ link)
///
/// @functions
///  - Gv2LinkMode / Gv2RosterLinkHeader / Gv2RosterLinkSealed: the parts of a link
///  - gv2EncodeLinkHeader / gv2ParseRosterLink: the plain header and a whole link
///  - gv2RosterLinkSignatureMessage: what the admin's member key signs
///  - gv2CreateRosterLink: header + sealed inner, signed with a member key
///  - gv2OpenRosterLink: the sealed inner with one group's K_link, or null
///  - gv2VerifyRosterLinkSignature: the signature, strictly, with the signer's key
///  - gv2RosterLinkText / gv2RosterLinkFromText: a link as base64url without padding, and back (strictly)
///  - gv2RosterLinkUri: the link as snowchat://join/<text>
///  - gv2JoinRequestInner: the roster_join_request control (appendix A.9)
///
/// Notes:
///  - Header: format 0x01 ‖ linkId (12) ‖ expiresAtMs (u64) ‖ mode (u8) ‖ n (u8, 1..3) ‖ n × admin account id
///    (16 = account public key [0..16], ascending, distinct). Then nonce (24) ‖ SecretBox(K_link, linkEpoch (u32)
///    ‖ signer member key (32) ‖ signature (64)). Total 163 + 16n bytes.
///  - Signed: 0xFF ‖ "SnowChat_GV2_RosterLink_v1" ‖ groupId (32) ‖ linkEpoch (u32) ‖ the header bytes as sent, so
///    every header field is covered (SecretBox has no associated data).
///  - An unknown mode reads as approval. An unknown format is refused ("update needed" is the caller's text).
///  - Whether the signer is an admin NOW, whether the epoch matches the effective title and whether the link is
///    revoked or expired are the processing rules of §3.5, not this file's.
library;

import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:pinenacl/x25519.dart' as nacl;

import '../crypto/ed25519_strict.dart';
import 'gv2_codec.dart';
import 'gv2_keys.dart';
import 'gv2_payloads_v2.dart' show gv2LinkIdLen;

const int gv2RosterLinkFormat = 0x01;
const int gv2AdminIdLen = 16;
const int gv2RosterLinkMaxAdmins = 3;

const int _headerFixed = 23;
const int _nonceLen = 24;
const int _innerLen = 100;
const int _sealedInnerLen = _nonceLen + _innerLen + 16;
final Uint8List _labelLink = ascii.encode('SnowChat_GV2_RosterLink_v1');

enum Gv2LinkMode { approval, automatic }

class Gv2RosterLinkHeader {
  final Uint8List linkId;
  final int expiresAtMs;
  final Gv2LinkMode mode;

  /// Ascending, distinct, 16 bytes each.
  final List<Uint8List> adminAccountIds;

  const Gv2RosterLinkHeader({
    required this.linkId,
    required this.expiresAtMs,
    required this.mode,
    required this.adminAccountIds,
  });
}

/// A parsed link: its header, the exact header bytes and the sealed inner part.
class Gv2RosterLinkSealed {
  final Gv2RosterLinkHeader header;
  final Uint8List headerBytes;
  final Uint8List sealedInner;

  const Gv2RosterLinkSealed({required this.header, required this.headerBytes, required this.sealedInner});
}

/// The opened inner part.
class Gv2RosterLinkInner {
  final int linkEpoch;
  final Uint8List signerMemberPub;
  final Uint8List signature;

  const Gv2RosterLinkInner({required this.linkEpoch, required this.signerMemberPub, required this.signature});
}

int _compare(Uint8List a, Uint8List b) {
  for (var i = 0; i < a.length && i < b.length; i++) {
    if (a[i] != b[i]) return a[i] - b[i];
  }
  return a.length - b.length;
}

/// The plain header. Throws [ArgumentError] on anything that does not fit.
Uint8List gv2EncodeLinkHeader(Gv2RosterLinkHeader header) {
  if (header.linkId.length != gv2LinkIdLen) throw ArgumentError('roster link: linkId');
  if (header.expiresAtMs < 0) throw ArgumentError('roster link: expiresAtMs');
  final admins = [...header.adminAccountIds]..sort(_compare);
  if (admins.isEmpty || admins.length > gv2RosterLinkMaxAdmins) throw ArgumentError('roster link: admins');
  for (var i = 0; i < admins.length; i++) {
    if (admins[i].length != gv2AdminIdLen) throw ArgumentError('roster link: admin id');
    if (i > 0 && _compare(admins[i - 1], admins[i]) == 0) throw ArgumentError('roster link: admin twice');
  }
  final out = Uint8List(_headerFixed + gv2AdminIdLen * admins.length);
  final view = ByteData.sublistView(out);
  out[0] = gv2RosterLinkFormat;
  out.setAll(1, header.linkId);
  view.setUint64(13, header.expiresAtMs, Endian.big);
  out[21] = header.mode == Gv2LinkMode.automatic ? 0x02 : 0x01;
  out[22] = admins.length;
  for (var i = 0; i < admins.length; i++) {
    out.setAll(_headerFixed + i * gv2AdminIdLen, admins[i]);
  }
  return out;
}

/// The bytes a link's admin signs.
Uint8List gv2RosterLinkSignatureMessage({
  required Uint8List groupId,
  required int linkEpoch,
  required Uint8List headerBytes,
}) {
  if (groupId.length != gv2GroupIdLen) throw ArgumentError('roster link: groupId');
  if (linkEpoch < 0 || linkEpoch > 0xffffffff) throw ArgumentError('roster link: linkEpoch');
  final epoch = ByteData(4)..setUint32(0, linkEpoch, Endian.big);
  return (BytesBuilder(copy: false)
        ..addByte(0xff)
        ..add(_labelLink)
        ..add(groupId)
        ..add(epoch.buffer.asUint8List())
        ..add(headerBytes))
      .takeBytes();
}

Uint8List _randomNonce() {
  final random = Random.secure();
  return Uint8List.fromList(List<int>.generate(_nonceLen, (_) => random.nextInt(256)));
}

/// A whole link, signed by [signer] (the admin's member key in [groupId]) and sealed with K_link.
Uint8List gv2CreateRosterLink({
  required Gv2RosterLinkHeader header,
  required Uint8List groupId,
  required Uint8List linkKey,
  required int linkEpoch,
  required Gv2SigningKey signer,
}) {
  final headerBytes = gv2EncodeLinkHeader(header);
  final signature = signer.sign(gv2RosterLinkSignatureMessage(groupId: groupId, linkEpoch: linkEpoch, headerBytes: headerBytes));
  final inner = Uint8List(_innerLen);
  ByteData.sublistView(inner).setUint32(0, linkEpoch, Endian.big);
  inner.setAll(4, signer.publicKey);
  inner.setAll(36, signature);
  final nonce = _randomNonce();
  if (linkKey.length != gv2SymmetricKeyLen) throw ArgumentError('roster link: linkKey');
  final box = nacl.SecretBox(linkKey).encrypt(inner, nonce: nonce);
  return (BytesBuilder(copy: false)
        ..add(headerBytes)
        ..add(nonce)
        ..add(box.cipherText))
      .takeBytes();
}

/// Exactly one encoded link, or null (unknown format, wrong length, unsorted or repeated admins).
Gv2RosterLinkSealed? gv2ParseRosterLink(Uint8List link) {
  if (link.length < _headerFixed || link[0] != gv2RosterLinkFormat) return null;
  final n = link[22];
  if (n < 1 || n > gv2RosterLinkMaxAdmins) return null;
  final headerLen = _headerFixed + gv2AdminIdLen * n;
  if (link.length != headerLen + _sealedInnerLen) return null;
  if (link[13] & 0x80 != 0) return null;
  final admins = <Uint8List>[];
  for (var i = 0; i < n; i++) {
    final id = Uint8List.fromList(link.sublist(_headerFixed + i * gv2AdminIdLen, _headerFixed + (i + 1) * gv2AdminIdLen));
    if (admins.isNotEmpty && _compare(admins.last, id) >= 0) return null;
    admins.add(id);
  }
  final view = ByteData.sublistView(link);
  return Gv2RosterLinkSealed(
    header: Gv2RosterLinkHeader(
      linkId: Uint8List.fromList(link.sublist(1, 13)),
      expiresAtMs: view.getUint64(13, Endian.big),
      mode: link[21] == 0x02 ? Gv2LinkMode.automatic : Gv2LinkMode.approval,
      adminAccountIds: admins,
    ),
    headerBytes: Uint8List.fromList(link.sublist(0, headerLen)),
    sealedInner: Uint8List.fromList(link.sublist(headerLen)),
  );
}

/// The inner part opened with one group's K_link; null when it is another group's link or altered.
Gv2RosterLinkInner? gv2OpenRosterLink(Gv2RosterLinkSealed link, Uint8List linkKey) {
  if (linkKey.length != gv2SymmetricKeyLen || link.sealedInner.length != _sealedInnerLen) return null;
  final Uint8List inner;
  try {
    inner = Uint8List.fromList(nacl.SecretBox(linkKey).decrypt(nacl.EncryptedMessage(
      nonce: Uint8List.fromList(link.sealedInner.sublist(0, _nonceLen)),
      cipherText: Uint8List.fromList(link.sealedInner.sublist(_nonceLen)),
    )));
  } catch (_) {
    return null;
  }
  if (inner.length != _innerLen) return null;
  return Gv2RosterLinkInner(
    linkEpoch: ByteData.sublistView(inner).getUint32(0, Endian.big),
    signerMemberPub: Uint8List.fromList(inner.sublist(4, 36)),
    signature: Uint8List.fromList(inner.sublist(36, 100)),
  );
}

/// True only when the inner signature is the signer's strict Ed25519 signature over this header in [groupId].
bool gv2VerifyRosterLinkSignature({
  required Gv2RosterLinkSealed link,
  required Gv2RosterLinkInner inner,
  required Uint8List groupId,
}) {
  try {
    final message = gv2RosterLinkSignatureMessage(groupId: groupId, linkEpoch: inner.linkEpoch, headerBytes: link.headerBytes);
    return verifyEd25519Strict(inner.signerMemberPub, message, inner.signature);
  } catch (_) {
    return false;
  }
}

/// The inner type of a community join request (appendix A.9), sent over the sealed 1:1 path.
const String gv2JoinRequestInnerType = 'roster_join_request';
const int gv2JoinRequestVersion = 1;

/// The sealed control a requester sends to each admin a link names (appendix A.9).
Map<String, Object?> gv2JoinRequestInner(Uint8List link) => {
      'type': gv2JoinRequestInnerType,
      'v': gv2JoinRequestVersion,
      'link': gv2RosterLinkText(link),
    };

/// [link] as base64url without padding (appendix A.4).
String gv2RosterLinkText(Uint8List link) => base64Url.encode(link).replaceAll('=', '');

/// The link in [text] — base64url without padding, exactly one encoded link (gv2ParseRosterLink) — or null.
/// Anything else (another alphabet, padding, a link that does not parse) is no link.
Uint8List? gv2RosterLinkFromText(String text) {
  if (text.isEmpty || text.length > 400 || !RegExp(r'^[A-Za-z0-9_-]+$').hasMatch(text)) return null;
  if (text.length % 4 == 1) return null;
  final Uint8List bytes;
  try {
    bytes = base64Url.decode(text.padRight(text.length + (4 - text.length % 4) % 4, '='));
  } on FormatException {
    return null;
  }
  // One spelling only: the bytes must give back the same text.
  if (gv2RosterLinkText(bytes) != text) return null;
  return gv2ParseRosterLink(bytes) == null ? null : bytes;
}

/// The link as the deep link the app opens: snowchat://join/<text>.
String gv2RosterLinkUri(Uint8List link) => 'snowchat://join/${gv2RosterLinkText(link)}';
