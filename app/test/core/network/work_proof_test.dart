/// @file        work_proof_test.dart
/// @description R-06 work past a prefix ceiling, the app side: the hash input is the server's (a golden vector from
///              server utils/workProof.ts's convention — SHA-256(seed ‖ 8-byte big-endian counter)); a solution has the
///              asked leading zero bits; only a 429 WORK_REQUIRED with a puzzle the app does is taken.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-09
/// @lastUpdated 2026-12-09
///
/// @functions
///  - main(): the cases.
library;

import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:snowchat/core/network/work_proof.dart';

Response<dynamic> _answer(int status, Object? data) =>
    Response<dynamic>(requestOptions: RequestOptions(path: '/auth/challenge'), statusCode: status, data: data);

void main() {
  test('the hash input matches the server (golden vector, computed with Node crypto)', () {
    final seed = base64Decode('AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8gISIjJCUmJyg=');
    final nonce = base64Decode('AAAAAAAAAAU=');
    expect(sha256.convert([...seed, ...nonce]).toString(),
        'a4155a9f25fb8196b67a16c178a5d87b270aa03cabaf901631b6c44fb73a223a');
  });

  test('leading zero bits', () {
    expect(leadingZeroBits([0x00, 0x0f]), 12);
    expect(leadingZeroBits([0x80]), 0);
    expect(leadingZeroBits([0x01]), 7);
  });

  test('a solution has the bits asked for', () {
    const seedB64 = 'AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8gISIjJCUmJyg=';
    final answer = solveWork(seedB64, 12);
    final parts = answer.split('.');
    expect(parts.first, seedB64);
    final digest = sha256.convert([...base64Decode(parts[0]), ...base64Decode(parts[1])]).bytes;
    expect(leadingZeroBits(digest), greaterThanOrEqualTo(12));
  });

  test('only a WORK_REQUIRED answer with a puzzle the app does is taken', () {
    final ok = {
      'error': {'code': 'WORK_REQUIRED', 'workSeed': 'AAAA', 'workBits': 18},
    };
    expect(workPuzzleOf(_answer(429, ok)), (seed: 'AAAA', bits: 18));
    expect(workPuzzleOf(_answer(429, {'error': {'code': 'RATE_LIMITED'}})), isNull);
    expect(workPuzzleOf(_answer(400, ok)), isNull);
    expect(
        workPuzzleOf(_answer(429, {
          'error': {'code': 'WORK_REQUIRED', 'workSeed': 'AAAA', 'workBits': kMaxWorkBits + 1},
        })),
        isNull,
        reason: 'more than the cap is not attempted');
    expect(workPuzzleOf(_answer(429, 'text')), isNull);
  });
}
