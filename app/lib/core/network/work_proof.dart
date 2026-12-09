/// @file        work_proof.dart
/// @description The app's side of work past a prefix ceiling (R-06, server utils/workProof.ts). When a carrier's
///              /48 (or a /24) has spent its sign-up or login ceiling, the server answers 429 WORK_REQUIRED with a
///              puzzle instead of refusing: SHA-256(seed ‖ nonce) with [bits] leading zero bits. The interceptor
///              solves it off the main isolate and sends the request once more with the X-SnowChat-Work header.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-09
/// @lastUpdated 2026-12-09
///
/// @functions
///  - solveWork(seedB64, bits): the header value `<seed>.<nonce>` for a puzzle (pure; runs in an isolate).
///  - leadingZeroBits(digest): the leading zero bits of a digest.
///  - workPuzzleOf(response): the puzzle of a WORK_REQUIRED answer, or null.
///  - WorkProofInterceptor: solves a WORK_REQUIRED answer and sends the request again, once.
///
/// Notes:
///  - The difficulty the app accepts is capped at [kMaxWorkBits] (the server's cap): a server asking for more is
///    answered with the original error, not with minutes of work.
///  - The nonce is an 8-byte counter; the expected work is 2^bits hashes (18 bits: ~260,000, about a second).
library;

import 'dart:convert';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';

const String kWorkHeader = 'X-SnowChat-Work';
const int kMaxWorkBits = 26;
const String _workedKey = '_workSolved';

int leadingZeroBits(List<int> digest) {
  var n = 0;
  for (final byte in digest) {
    if (byte == 0) {
      n += 8;
      continue;
    }
    var b = byte;
    while (b & 0x80 == 0) {
      n++;
      b <<= 1;
    }
    return n;
  }
  return n;
}

/// The X-SnowChat-Work value solving the puzzle [seedB64] at [bits].
String solveWork(String seedB64, int bits) {
  final seed = base64Decode(seedB64);
  final input = Uint8List(seed.length + 8)..setAll(0, seed);
  final counter = ByteData.sublistView(input, seed.length);
  for (var i = 0;; i++) {
    counter.setUint64(0, i);
    if (leadingZeroBits(sha256.convert(input).bytes) >= bits) {
      return '$seedB64.${base64Encode(input.sublist(seed.length))}';
    }
  }
}

/// The puzzle of a 429 WORK_REQUIRED answer; null for any other answer or a puzzle outside what the app does.
({String seed, int bits})? workPuzzleOf(Response<dynamic>? response) {
  if (response?.statusCode != 429) return null;
  final data = response?.data;
  if (data is! Map) return null;
  final error = data['error'];
  if (error is! Map || error['code'] != 'WORK_REQUIRED') return null;
  final seed = error['workSeed'];
  final bits = error['workBits'];
  if (seed is! String || bits is! int || bits < 1 || bits > kMaxWorkBits) return null;
  return (seed: seed, bits: bits);
}

/// Solves a WORK_REQUIRED answer off the main isolate and sends the request again with the solution — once per
/// request (a second WORK_REQUIRED goes to the caller as the error it is).
class WorkProofInterceptor extends Interceptor {
  WorkProofInterceptor(this._dio);

  final Dio _dio;

  @override
  Future<void> onError(DioException err, ErrorInterceptorHandler handler) async {
    final puzzle = workPuzzleOf(err.response);
    final options = err.requestOptions;
    if (puzzle == null || options.extra[_workedKey] == true) return handler.next(err);
    try {
      final answer = await Isolate.run(() => solveWork(puzzle.seed, puzzle.bits));
      options.headers[kWorkHeader] = answer;
      options.extra[_workedKey] = true;
      handler.resolve(await _dio.fetch<dynamic>(options));
    } on DioException catch (e) {
      handler.next(e);
    } catch (_) {
      handler.next(err);
    }
  }
}
