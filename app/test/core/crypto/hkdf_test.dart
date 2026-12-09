/// @file        hkdf_test.dart
/// @description HKDF-SHA256 against RFC 5869 test cases 1 and 3, HMAC-SHA256 against RFC 4231 test case 2, and
///              SHA-256 against FIPS 180-4 "abc" — after the buffers that held key material are wiped
///              (Sealed Sender v3 design §3.2), the outputs must not change; hkdfExpand returns exactly [length]
///              bytes of its own (not a view of a longer buffer).
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-09
/// @lastUpdated 2026-12-09 (the wiped buffers are zero at return, through hkdfDebugOnWipe). Earlier 2026-12-09
///
/// @functions
///  - main(): the vectors.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:snowchat/core/crypto/hkdf.dart';

Uint8List _hex(String s) =>
    Uint8List.fromList([for (var i = 0; i < s.length; i += 2) int.parse(s.substring(i, i + 2), radix: 16)]);
String _toHex(List<int> b) => b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();

void main() {
  test('SHA-256 "abc" (FIPS 180-4)', () {
    expect(_toHex(sha256(Uint8List.fromList(ascii.encode('abc')))),
        'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad');
  });

  test('HMAC-SHA256 RFC 4231 case 2', () {
    expect(
        _toHex(hmacSha256(Uint8List.fromList(ascii.encode('Jefe')),
            Uint8List.fromList(ascii.encode('what do ya want for nothing?')))),
        '5bdcc146bf60754e6a042426089575c75a003f089d2739839dec58b964ec3843');
  });

  test('HMAC-SHA256 with a key longer than the block (RFC 4231 case 6)', () {
    final key = Uint8List(131)..fillRange(0, 131, 0xaa);
    expect(_toHex(hmacSha256(key, Uint8List.fromList(ascii.encode('Test Using Larger Than Block-Size Key - Hash Key First')))),
        '60e431591ee0b67f0d8a26aacbf5b77f8e0bc6213728c5140546040f0ee37f54');
    expect(key.every((b) => b == 0xaa), isTrue, reason: "the caller's key is left alone");
  });

  test('HKDF RFC 5869 case 1', () {
    final ikm = Uint8List(22)..fillRange(0, 22, 0x0b);
    final okm = hkdfDerive(
      ikm: ikm,
      salt: _hex('000102030405060708090a0b0c'),
      info: _hex('f0f1f2f3f4f5f6f7f8f9'),
      length: 42,
    );
    expect(_toHex(okm), '3cb25f25faacd57a90434f64d0362f2a2d2d0a90cf1a5a4c5db02d56ecc4c5bf34007208d5b887185865');
    expect(okm.lengthInBytes, 42);
    expect(okm.buffer.lengthInBytes, 42, reason: 'its own buffer, not a view of the 64-byte block');
  });

  test('HKDF RFC 5869 case 3 (empty salt and info)', () {
    final ikm = Uint8List(22)..fillRange(0, 22, 0x0b);
    final okm = hkdfDerive(ikm: ikm, salt: Uint8List(0), info: Uint8List(0), length: 42);
    expect(_toHex(okm), '8da4e775a563c18f715f802a063c5a31b8a11f5c5ee1879ec3454e5f3c738d2d9d201395faa4b61a96c8');
  });

  group('the buffers that held key material are zero when the function returns (design §3.2, §11)', () {
    late List<Uint8List> wiped;
    setUp(() {
      wiped = [];
      hkdfDebugOnWipe = wiped.add;
    });
    tearDown(() => hkdfDebugOnWipe = null);

    void allZero() {
      expect(wiped, isNotEmpty);
      for (final b in wiped) {
        expect(b.every((x) => x == 0), isTrue, reason: 'a buffer of ${b.length} bytes');
      }
    }

    test('hmacSha256 with a short and a long key', () {
      final short = hmacSha256(Uint8List(20)..fillRange(0, 20, 0x0b), Uint8List.fromList('Hi There'.codeUnits));
      allZero();
      expect(short.any((x) => x != 0), isTrue, reason: 'the result is not a wiped buffer');
      final before = wiped.length;
      hmacSha256(Uint8List(131)..fillRange(0, 131, 0xaa), Uint8List.fromList('data'.codeUnits));
      expect(wiped.length - before, greaterThan(7), reason: 'the hashed key is wiped as well');
      allZero();
    });

    test('hkdfDerive: PRK, T(i), inputs and the expanded block — and the result survives', () {
      final okm = hkdfDerive(
        ikm: Uint8List(22)..fillRange(0, 22, 0x0b),
        salt: Uint8List.fromList(List.generate(13, (i) => i)),
        info: Uint8List.fromList(List.generate(10, (i) => 0xf0 + i)),
        length: 42,
      );
      allZero();
      expect(okm, hasLength(42));
      expect(okm.any((x) => x != 0), isTrue);
      expect(wiped.where((b) => b.length == 32), isNotEmpty, reason: 'the PRK');
    });
  });
}
