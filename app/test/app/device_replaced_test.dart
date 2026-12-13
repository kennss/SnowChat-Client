/// @file        device_replaced_test.dart
/// @description QA-5: a phone another one signed out (403 DEVICE_REPLACED). The answer is told apart from other refusals;
///              the fact is kept and read back; the screen covers the app, logs in only when the user asks and
///              confirms, says why a refused login was refused, and goes away after a login.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-11
/// @lastUpdated 2026-12-11
///
/// @functions
///  - _Auth / _Tokens: the login and the token store
///  - main(): the cases
library;

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:snowchat/app/device_replaced_gate.dart';
import 'package:snowchat/app/providers.dart';
import 'package:snowchat/core/network/auth_service.dart';
import 'package:snowchat/core/network/device_replacement.dart';
import 'package:snowchat/core/network/token_manager.dart';

import '../core/crypto/identity_test_support.dart';

DioException _refused(int status, String code) {
  final options = RequestOptions(path: '/auth');
  return DioException(
    requestOptions: options,
    response: Response(
      requestOptions: options,
      statusCode: status,
      data: {
        'error': {'code': code, 'message': 'refused'},
      },
    ),
    type: DioExceptionType.badResponse,
  );
}

class _Auth extends Fake implements AuthService {
  Object? answer;
  int logins = 0;

  @override
  Future<TokenSnapshot> authenticate() async {
    logins++;
    final a = answer;
    if (a is Exception) throw a;
    return TokenSnapshot(access: 'a', refresh: 'r', accessExpAt: DateTime(2100), version: 1);
  }
}

class _Tokens extends Fake implements TokenManager {
  int stored = 0;

  @override
  Future<void> setFromLogin(TokenSnapshot s) async => stored++;
}

void main() {
  late InMemorySecureStorage storage;
  late _Auth auth;
  late _Tokens tokens;

  setUp(() {
    storage = InMemorySecureStorage();
    auth = _Auth();
    tokens = _Tokens();
    deviceReplaced.value = false;
  });
  tearDown(() => deviceReplaced.value = false);

  test('only a 403 DEVICE_REPLACED is a replacement', () {
    expect(isDeviceReplacedResponse(_refused(403, 'DEVICE_REPLACED')), isTrue);
    expect(isDeviceReplacedResponse(_refused(403, 'FORBIDDEN')), isFalse, reason: 'an older server: the old way');
    expect(isDeviceReplacedResponse(_refused(401, 'DEVICE_REPLACED')), isFalse);
  });

  test('the fact is kept, read back after a restart, and cleared', () async {
    await noteDeviceReplaced(storage);
    expect(deviceReplaced.value, isTrue);
    deviceReplaced.value = false; // a restart
    expect(await loadDeviceReplaced(storage), isTrue);
    expect(deviceReplaced.value, isTrue);
    await clearDeviceReplaced(storage);
    expect(deviceReplaced.value, isFalse);
    expect(await loadDeviceReplaced(storage), isFalse);
  });

  Future<void> pumpGate(WidgetTester tester) => tester.pumpWidget(ProviderScope(
        overrides: [
          authServiceProvider.overrideWithValue(auth),
          tokenManagerProvider.overrideWithValue(tokens),
          secureStorageProvider.overrideWithValue(storage),
        ],
        child: const MaterialApp(home: DeviceReplacedGate(child: Text('the app'))),
      ));

  testWidgets('nothing covers the app until the phone is replaced', (tester) async {
    await pumpGate(tester);
    expect(find.text('This account is now on another phone'), findsNothing);
    deviceReplaced.value = true;
    await tester.pump();
    expect(find.text('This account is now on another phone'), findsOneWidget);
    expect(auth.logins, 0, reason: 'nothing logs in by itself');
  });

  testWidgets('"Sign in here again" asks first; the other phone still connected: refused, and said so',
      (tester) async {
    await noteDeviceReplaced(storage);
    auth.answer = _refused(403, 'FORBIDDEN');
    await pumpGate(tester);
    await tester.tap(find.byKey(const Key('replaced_sign_in')));
    await tester.pump();
    expect(auth.logins, 0, reason: 'a confirmation comes first');
    expect(find.byKey(const Key('replaced_confirm_text')), findsOneWidget);
    await tester.tap(find.byKey(const Key('replaced_cancel')));
    await tester.pump();
    expect(find.byKey(const Key('replaced_confirm_text')), findsNothing);
    await tester.tap(find.byKey(const Key('replaced_sign_in')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('replaced_confirm')));
    await tester.pumpAndSettle();
    expect(auth.logins, 1);
    expect(find.textContaining('The other phone is still signed in'), findsOneWidget);
    expect(deviceReplaced.value, isTrue);
    expect(await storage.read(deviceReplacedStorageKey), '1');
  });

  testWidgets('a login that goes through stores the tokens and lifts the screen for good', (tester) async {
    await noteDeviceReplaced(storage);
    await pumpGate(tester);
    await tester.tap(find.byKey(const Key('replaced_sign_in')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('replaced_confirm')));
    await tester.pumpAndSettle();
    expect(tokens.stored, 1);
    expect(deviceReplaced.value, isFalse);
    expect(await storage.read(deviceReplacedStorageKey), isNull);
    expect(find.text('This account is now on another phone'), findsNothing);
    expect(find.text('the app'), findsOneWidget);
  });
}
