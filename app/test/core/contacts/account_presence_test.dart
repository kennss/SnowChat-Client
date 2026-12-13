/// @file        account_presence_test.dart
/// @description QA-31: AccountPresenceCheck — a 404 from the identity directory is "not found" (and marked
///              on the friend list), an answer is "exists", any other failure is thrown (not taken for gone);
///              answers are kept for [AccountPresenceCheck.keep] and asked again after; two asks at once
///              share one lookup.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-11
/// @lastUpdated 2026-12-11 (QA-25: only 404 USER_NOT_FOUND is gone; check(fresh:))
///
/// @functions
///  - main(): the cases
library;

import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:snowchat/core/contacts/account_presence.dart';

DioException _status(int code, [String? errorCode]) {
  final options = RequestOptions(path: '/keys/identity/fetch');
  return DioException(
    requestOptions: options,
    response: Response(
      requestOptions: options,
      statusCode: code,
      data: errorCode == null
          ? null
          : {
              'error': {'code': errorCode, 'message': 'x'},
            },
    ),
    type: DioExceptionType.badResponse,
  );
}

void main() {
  const gone = 'snow00000000000000000000000000000001';
  const here = 'snow00000000000000000000000000000002';
  var now = 0;
  late List<String> asked;
  late List<String> marked;
  late Object? Function(String) answer;
  late AccountPresenceCheck check;

  setUp(() {
    now = 0;
    asked = [];
    marked = [];
    answer = (id) => id == gone ? throw _status(404, 'USER_NOT_FOUND') : {'devices': []};
    check = AccountPresenceCheck(
      lookup: (id) async {
        asked.add(id);
        return answer(id);
      },
      onNotFound: (id) async => marked.add(id),
      nowMs: () => now,
    );
  });

  test('QA-25: a 404 that is not USER_NOT_FOUND (an account with no device keys yet, a 404 with no body) '
      'is thrown, not taken for gone', () async {
    answer = (_) => throw _status(404, 'DEVICE_NOT_FOUND');
    await expectLater(check.check(here), throwsA(isA<DioException>()));
    answer = (_) => throw _status(404);
    await expectLater(check.check(here), throwsA(isA<DioException>()));
    expect(marked, isEmpty);
  });

  test('a kept answer is used, unless asked fresh', () async {
    await check.check(here);
    await check.check(here, fresh: true);
    expect(asked, [here, here]);
  });

  test('404 USER_NOT_FOUND is not found, and marked; an answer is exists', () async {
    expect(await check.check(gone), AccountPresence.notFound);
    expect(await check.check(here), AccountPresence.exists);
    expect(marked, [gone]);
  });

  test('another failure is thrown, not taken for gone', () async {
    answer = (_) => throw _status(500);
    await expectLater(check.check(here), throwsA(isA<DioException>()));
    answer = (_) => throw DioException(
          requestOptions: RequestOptions(path: '/'),
          type: DioExceptionType.connectionError,
        );
    await expectLater(check.check(here), throwsA(isA<DioException>()));
    expect(marked, isEmpty);
  });

  test('answers are kept for a while, then asked again', () async {
    await check.check(here);
    await check.check(here);
    expect(asked, [here]);
    now += check.keep.inMilliseconds;
    await check.check(here);
    expect(asked, [here, here]);
  });

  test('two asks at once share one lookup', () async {
    final gate = Completer<void>();
    check = AccountPresenceCheck(
      lookup: (id) async {
        asked.add(id);
        await gate.future;
        return const {};
      },
      nowMs: () => now,
    );
    final a = check.check(here);
    final b = check.check(here);
    gate.complete();
    expect(await a, AccountPresence.exists);
    expect(await b, AccountPresence.exists);
    expect(asked, [here]);
  });
}
