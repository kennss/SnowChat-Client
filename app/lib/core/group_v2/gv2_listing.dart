/// @file        gv2_listing.dart
/// @description Public listing record v1 — design 2026-12-08-enterprise-admin-hidden-communities §3.10 (2-4d) and
///              appendix A.12 (the only source of truth for the bytes). A listing is what a community admin chose to
///              make public — name, description, category and one request link (appendix A.4) — signed with the
///              listing key (gv2DeriveListingSeed: the account seed and the group id), so the server cannot tie it
///              to a group. A withdrawal is the same header with nothing after the version.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-09
/// @lastUpdated 2026-12-09
///
/// @functions
///  - Gv2ListingRecord: a parsed record
///  - Gv2PublicListing: a record a viewer may show — format, signature, server and link all checked
///  - gv2EncodeListingBody(): the body of a record (refuses, never truncates)
///  - gv2ListingSignedMessage(): 0xFF ‖ "SnowChat_Listing_Record_v1" ‖ body
///  - gv2SignListing(): body ‖ the listing key's signature
///  - gv2ParseListingRecord(): body ‖ signature → the record, or null
///  - gv2VerifyListingRecord(): the signature, strictly
///  - gv2CheckListing(): what a viewer shows of a record the server returned, or null
///
/// Notes:
///  - Integers big-endian; text canonical UTF-8 with no byte-order mark; the lengths must add up to the whole record.
///    The server parses the same bytes (server/src/listings/listingRecord.ts); test/fixtures/listing_v1.json holds
///    the vectors both sides read.
///  - The link must also be one encoded request link (gv2ParseRosterLink — admins sorted and distinct), a little
///    stricter than the server, which reads only the link's plain header.
///  - A viewer never trusts the server's copy: gv2CheckListing checks the signature, this server's key hash and the
///    link's expiry itself.
library;

import 'dart:convert';
import 'dart:typed_data';

import '../crypto/ed25519_strict.dart';
import 'gv2_codec.dart';
import 'gv2_keys.dart';
import 'gv2_roster_link.dart';

const int gv2ListingFormat = 0x01;
const int gv2ListingOpPublish = 0x01;
const int gv2ListingOpWithdraw = 0x02;
const int gv2ListingKeyLen = 32;
const int gv2ListingNameBytes = 256;
const int gv2ListingDescriptionBytes = 384;

/// The header of every record (format, op, listing key, server key hash, version); a withdrawal is exactly this.
const int gv2ListingHeaderLen = 74;
const int _signatureLen = 64;
final Uint8List _label = ascii.encode('SnowChat_Listing_Record_v1');

/// A parsed record (signature not yet checked).
class Gv2ListingRecord {
  final int op;
  final Uint8List listingPub;
  final Uint8List serverKeyHash;

  /// u64 below 2^63.
  final int version;
  final int category;
  final String name;
  final String description;

  /// The request link, appendix A.4 (empty for a withdrawal).
  final Uint8List link;

  /// What the signature covers (after the label), and the signature.
  final Uint8List body;
  final Uint8List signature;

  const Gv2ListingRecord({
    required this.op,
    required this.listingPub,
    required this.serverKeyHash,
    required this.version,
    required this.category,
    required this.name,
    required this.description,
    required this.link,
    required this.body,
    required this.signature,
  });
}

/// A published record a viewer may show: well formed, signed by its own key, made for this server, with a link
/// that has not expired.
class Gv2PublicListing {
  final Uint8List listingPub;
  final int version;
  final int category;
  final String name;
  final String description;
  final Uint8List link;
  final Gv2RosterLinkHeader linkHeader;

  const Gv2PublicListing({
    required this.listingPub,
    required this.version,
    required this.category,
    required this.name,
    required this.description,
    required this.link,
    required this.linkHeader,
  });
}

Uint8List _text(String text, int maxBytes, String what) {
  final bytes = utf8.encode(text);
  if (bytes.length > maxBytes) throw ArgumentError('listing: $what longer than $maxBytes bytes');
  if (utf8.decode(bytes) != text || text.startsWith(String.fromCharCode(0xfeff))) {
    throw ArgumentError('listing: $what is not well-formed text');
  }
  return Uint8List.fromList(bytes);
}

String? _readText(Uint8List bytes) {
  final String text;
  try {
    text = utf8.decode(bytes);
  } on FormatException {
    return null;
  }
  // utf8.decode drops a leading byte-order mark: only canonical bytes count.
  final canonical = utf8.encode(text);
  if (canonical.length != bytes.length) return null;
  for (var i = 0; i < bytes.length; i++) {
    if (canonical[i] != bytes[i]) return null;
  }
  return text;
}

/// The body of a record. Throws [ArgumentError] on anything that does not fit (a publish needs a name of 1..256
/// bytes, a description of at most 384 and one encoded request link).
Uint8List gv2EncodeListingBody({
  required int op,
  required Uint8List listingPub,
  required Uint8List serverKeyHash,
  required int version,
  int category = 0,
  String name = '',
  String description = '',
  Uint8List? link,
}) {
  if (op != gv2ListingOpPublish && op != gv2ListingOpWithdraw) throw ArgumentError('listing: op');
  if (listingPub.length != gv2ListingKeyLen) throw ArgumentError('listing: listing key');
  if (serverKeyHash.length != gv2HashLen) throw ArgumentError('listing: server key hash');
  if (version < 1) throw ArgumentError('listing: version');
  final b = BytesBuilder(copy: false);
  final head = Uint8List(gv2ListingHeaderLen);
  head[0] = gv2ListingFormat;
  head[1] = op;
  head.setAll(2, listingPub);
  head.setAll(34, serverKeyHash);
  ByteData.sublistView(head).setUint64(66, version, Endian.big);
  b.add(head);
  if (op == gv2ListingOpWithdraw) return b.takeBytes();

  if (category < 0 || category > 255) throw ArgumentError('listing: category');
  final nameBytes = _text(name, gv2ListingNameBytes, 'name');
  if (nameBytes.isEmpty) throw ArgumentError('listing: name');
  final descBytes = _text(description, gv2ListingDescriptionBytes, 'description');
  if (link == null || gv2ParseRosterLink(link) == null) throw ArgumentError('listing: link');
  Uint8List u16(int n) => Uint8List(2)..buffer.asByteData().setUint16(0, n, Endian.big);
  b
    ..addByte(category)
    ..add(u16(nameBytes.length))
    ..add(nameBytes)
    ..add(u16(descBytes.length))
    ..add(descBytes)
    ..add(u16(link.length))
    ..add(link);
  return b.takeBytes();
}

/// What the listing key signs: 0xFF ‖ "SnowChat_Listing_Record_v1" ‖ [body].
Uint8List gv2ListingSignedMessage(Uint8List body) => (BytesBuilder(copy: false)
      ..addByte(0xff)
      ..add(_label)
      ..add(body))
    .takeBytes();

/// [body] ‖ the signature of [key] — a record as sent.
Uint8List gv2SignListing(Gv2SigningKey key, Uint8List body) => (BytesBuilder(copy: false)
      ..add(body)
      ..add(key.sign(gv2ListingSignedMessage(body))))
    .takeBytes();

/// Exactly one encoded record, or null. Does not check the signature.
Gv2ListingRecord? gv2ParseListingRecord(Uint8List bytes) {
  if (bytes.length < gv2ListingHeaderLen + _signatureLen) return null;
  final body = Uint8List.fromList(bytes.sublist(0, bytes.length - _signatureLen));
  final signature = Uint8List.fromList(bytes.sublist(bytes.length - _signatureLen));
  if (body[0] != gv2ListingFormat) return null;
  final op = body[1];
  if (op != gv2ListingOpPublish && op != gv2ListingOpWithdraw) return null;
  final view = ByteData.sublistView(body);
  // The top bit set reads as a negative int here: refused like a zero.
  final version = view.getUint64(66, Endian.big);
  if (version < 1) return null;
  final listingPub = Uint8List.fromList(body.sublist(2, 34));
  final serverKeyHash = Uint8List.fromList(body.sublist(34, 66));
  if (op == gv2ListingOpWithdraw) {
    if (body.length != gv2ListingHeaderLen) return null;
    return Gv2ListingRecord(
      op: op,
      listingPub: listingPub,
      serverKeyHash: serverKeyHash,
      version: version,
      category: 0,
      name: '',
      description: '',
      link: Uint8List(0),
      body: body,
      signature: signature,
    );
  }
  var at = gv2ListingHeaderLen;
  if (at + 1 > body.length) return null;
  final category = body[at];
  at += 1;
  Uint8List? field(int min, int max) {
    if (at + 2 > body.length) return null;
    final length = view.getUint16(at, Endian.big);
    at += 2;
    if (length < min || length > max || at + length > body.length) return null;
    final out = Uint8List.fromList(body.sublist(at, at + length));
    at += length;
    return out;
  }

  final nameBytes = field(1, gv2ListingNameBytes);
  if (nameBytes == null) return null;
  final descBytes = field(0, gv2ListingDescriptionBytes);
  if (descBytes == null) return null;
  final link = field(0, 0xffff);
  if (link == null || at != body.length) return null;
  final name = _readText(nameBytes);
  final description = _readText(descBytes);
  if (name == null || description == null || gv2ParseRosterLink(link) == null) return null;
  return Gv2ListingRecord(
    op: op,
    listingPub: listingPub,
    serverKeyHash: serverKeyHash,
    version: version,
    category: category,
    name: name,
    description: description,
    link: link,
    body: body,
    signature: signature,
  );
}

/// The record's signature with its own listing key, strictly.
bool gv2VerifyListingRecord(Gv2ListingRecord record) {
  try {
    return verifyEd25519Strict(record.listingPub, gv2ListingSignedMessage(record.body), record.signature);
  } catch (_) {
    return false;
  }
}

bool _same(Uint8List a, Uint8List b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

/// What a viewer may show of [bytes], a record the server returned: a publish that parses, is signed by its own key,
/// names [serverKeyHash] and carries a link that has not expired at [nowMs]. Null otherwise. Never throws.
Gv2PublicListing? gv2CheckListing(Uint8List bytes, {required Uint8List serverKeyHash, required int nowMs}) {
  final record = gv2ParseListingRecord(bytes);
  if (record == null || record.op != gv2ListingOpPublish) return null;
  if (!_same(record.serverKeyHash, serverKeyHash) || !gv2VerifyListingRecord(record)) return null;
  final link = gv2ParseRosterLink(record.link);
  if (link == null || link.header.expiresAtMs <= nowMs) return null;
  return Gv2PublicListing(
    listingPub: record.listingPub,
    version: record.version,
    category: record.category,
    name: record.name,
    description: record.description,
    link: record.link,
    linkHeader: link.header,
  );
}
