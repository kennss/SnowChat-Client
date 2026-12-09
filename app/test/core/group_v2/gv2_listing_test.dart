/// @file        gv2_listing_test.dart
/// @description Public listing record v1 (design 2026-12-08-enterprise-admin-hidden-communities appendix A.12)
///              against test/fixtures/listing_v1.json, which the server's generator writes with the server's own code
///              (server/scripts/generate-listing-vectors.ts): the listing key's derivation, the server key hash, the
///              same bytes from the encoder, the same fields from the parser, the signatures, every refused record —
///              and what a viewer shows (gv2CheckListing).
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-09
/// @lastUpdated 2026-12-09
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:snowchat/core/group_v2/gv2_keys.dart';
import 'package:snowchat/core/group_v2/gv2_listing.dart';

Uint8List _unhex(String s) => Uint8List.fromList([for (var i = 0; i < s.length; i += 2) int.parse(s.substring(i, i + 2), radix: 16)]);
String _hex(List<int> b) => b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();

void main() {
  final v = jsonDecode(File('test/fixtures/listing_v1.json').readAsStringSync()) as Map<String, dynamic>;
  final d = v['derivation'] as Map<String, dynamic>;
  final s = v['serverKey'] as Map<String, dynamic>;
  final p = v['publish'] as Map<String, dynamic>;
  final w = v['withdraw'] as Map<String, dynamic>;
  final publishedAt = int.parse(p['linkExpiresAtMs'] as String) - 1000;

  test('the listing key derives as on the server', () {
    final seed = gv2DeriveListingSeed(_unhex(d['accountSeed'] as String), _unhex(d['groupId'] as String));
    expect(_hex(seed), d['listingSeed']);
    expect(_hex(Gv2SigningKey.fromSeed(seed).publicKey), d['listingPub']);
  });

  test('the server key hash is gv2ServerKeyHash', () {
    expect(
      _hex(gv2ServerKeyHash(
        serverPublicParams: _unhex(s['serverPublicParams'] as String),
        headPublicKey: _unhex(s['logVerifyKey'] as String),
      )),
      s['serverKeyHash'],
    );
  });

  test('a published record parses, verifies and encodes to the same bytes', () {
    final record = gv2ParseListingRecord(_unhex(p['record'] as String))!;
    expect(record.op, gv2ListingOpPublish);
    expect(record.version.toString(), p['version']);
    expect(record.category, p['category']);
    expect(record.name, p['name']);
    expect(record.description, p['description']);
    expect(_hex(record.link), p['link']);
    expect(_hex(record.listingPub), d['listingPub']);
    expect(gv2VerifyListingRecord(record), isTrue);
    final body = gv2EncodeListingBody(
      op: gv2ListingOpPublish,
      listingPub: _unhex(d['listingPub'] as String),
      serverKeyHash: _unhex(s['serverKeyHash'] as String),
      version: int.parse(p['version'] as String),
      category: p['category'] as int,
      name: p['name'] as String,
      description: p['description'] as String,
      link: _unhex(p['link'] as String),
    );
    expect(_hex(body), _hex(record.body));
    // The signing side gives the same record (Ed25519 is deterministic).
    final key = Gv2SigningKey.fromSeed(_unhex(d['listingSeed'] as String));
    expect(_hex(gv2SignListing(key, body)), p['record']);
  });

  test('a withdrawal parses and verifies', () {
    final record = gv2ParseListingRecord(_unhex(w['record'] as String))!;
    expect(record.op, gv2ListingOpWithdraw);
    expect(record.version.toString(), w['version']);
    expect(gv2VerifyListingRecord(record), isTrue);
    final key = Gv2SigningKey.fromSeed(_unhex(d['listingSeed'] as String));
    expect(
      _hex(gv2SignListing(
        key,
        gv2EncodeListingBody(
          op: gv2ListingOpWithdraw,
          listingPub: key.publicKey,
          serverKeyHash: _unhex(s['serverKeyHash'] as String),
          version: int.parse(w['version'] as String),
        ),
      )),
      w['record'],
    );
  });

  for (final r in (v['rejected'] as List).cast<Map<String, dynamic>>()) {
    test('refused: ${r['name']}', () {
      expect(gv2ParseListingRecord(_unhex(r['record'] as String)), isNull);
    });
  }

  test('a broken signature parses but does not verify', () {
    final record = gv2ParseListingRecord(_unhex(v['badSignature'] as String))!;
    expect(gv2VerifyListingRecord(record), isFalse);
  });

  group('what a viewer shows', () {
    final hash = _unhex(s['serverKeyHash'] as String);
    final bytes = _unhex(p['record'] as String);

    test('a good record', () {
      final listing = gv2CheckListing(bytes, serverKeyHash: hash, nowMs: publishedAt)!;
      expect(listing.name, p['name']);
      expect(listing.linkHeader.adminAccountIds, hasLength(2));
    });

    test('not after its link expired', () {
      expect(gv2CheckListing(bytes, serverKeyHash: hash, nowMs: publishedAt + 1000), isNull);
    });

    test('not one made for another server', () {
      expect(gv2CheckListing(bytes, serverKeyHash: Uint8List(32), nowMs: publishedAt), isNull);
    });

    test('not a broken signature', () {
      expect(gv2CheckListing(_unhex(v['badSignature'] as String), serverKeyHash: hash, nowMs: publishedAt), isNull);
    });

    test('not a withdrawal', () {
      expect(gv2CheckListing(_unhex(w['record'] as String), serverKeyHash: hash, nowMs: publishedAt), isNull);
    });
  });

  test('the encoder refuses what does not fit', () {
    final key = Uint8List(32);
    final hash = Uint8List(32);
    final link = _unhex(p['link'] as String);
    expect(() => gv2EncodeListingBody(op: gv2ListingOpPublish, listingPub: key, serverKeyHash: hash, version: 1, name: '', link: link), throwsArgumentError);
    expect(() => gv2EncodeListingBody(op: gv2ListingOpPublish, listingPub: key, serverKeyHash: hash, version: 1, name: 'x' * 257, link: link), throwsArgumentError);
    expect(() => gv2EncodeListingBody(op: gv2ListingOpPublish, listingPub: key, serverKeyHash: hash, version: 1, name: 'x', description: 'y' * 385, link: link), throwsArgumentError);
    expect(() => gv2EncodeListingBody(op: gv2ListingOpPublish, listingPub: key, serverKeyHash: hash, version: 0, name: 'x', link: link), throwsArgumentError);
    expect(() => gv2EncodeListingBody(op: gv2ListingOpPublish, listingPub: key, serverKeyHash: hash, version: 1, name: 'x', link: Uint8List(10)), throwsArgumentError);
  });
}
