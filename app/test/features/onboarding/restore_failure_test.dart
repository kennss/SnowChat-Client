/// @file        restore_failure_test.dart
/// @description QA-30: a restore that stops after it wrote the identity (the account is in use on another device —
///              403 — or a later failure) takes that identity off this device again, so "Create New Identity"
///              does not log in to the other account; a restore that fails before writing anything (the words
///              are not a phrase) leaves the identity this device held alone. DR-4: a login that fails for
///              any reason takes the identity off again (it went on as a new account before); the restore is
///              marked until its first login succeeds; "Create New Identity" removes a marked identity.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-11
/// @lastUpdated 2026-12-14 (DR-4: every failed login undoes the restore; the RestorePending mark). Earlier 2026-12-11 (QA-4: the "account in use" wording)
///
/// @functions
///  - _Identity / _Auth / _Tokens: the restore's collaborators
///  - main(): the cases
library;

import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:snowchat/app/providers.dart';
import 'package:snowchat/core/crypto/identity_manager.dart';
import 'package:snowchat/core/crypto/restore_pending.dart';
import 'package:snowchat/core/network/auth_service.dart';
import 'package:snowchat/core/network/token_manager.dart';
import 'package:snowchat/features/onboarding/onboarding_provider.dart';

import '../../core/crypto/identity_test_support.dart';

const _snowId = 'snow0123456789abcdef0123456789abcdef';

class _Identity extends Fake implements IdentityManager {
  /// Whether this device holds an identity (an earlier sign-up attempt).
  bool held = false;
  int deletes = 0;

  @override
  Future<String> restoreIdentity(List<String> mnemonic) async {
    if (mnemonic.length != 24) {
      throw ArgumentError('Invalid mnemonic: must be 12 or 24 valid BIP39 words');
    }
    held = true;
    return _snowId;
  }

  @override
  Future<void> deleteIdentity() async {
    deletes++;
    held = false;
  }
}

class _Auth extends Fake implements AuthService {
  Object? registered = true;
  Object? login;

  @override
  Future<bool> isRegistered() async {
    final r = registered;
    if (r is Exception) throw r;
    return r as bool;
  }

  @override
  Future<TokenSnapshot> authenticate() async {
    final l = login;
    if (l is Exception) throw l;
    return TokenSnapshot(access: 'a', refresh: 'r', accessExpAt: DateTime(2100), version: 1);
  }
}

class _Tokens extends Fake implements TokenManager {
  @override
  Future<void> setFromLogin(TokenSnapshot s) async {}
}

DioException _inUse() {
  final options = RequestOptions(path: '/auth/verify');
  return DioException(
    requestOptions: options,
    response: Response(
      requestOptions: options,
      statusCode: 403,
      data: {
        'error': {'message': 'Another device is already logged in'},
      },
    ),
    type: DioExceptionType.badResponse,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const paths = MethodChannel('plugins.flutter.io/path_provider');
  late Directory docs;
  setUpAll(() {
    docs = Directory.systemTemp.createTempSync('restore_docs');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(paths, (_) async => docs.path);
  });
  tearDownAll(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(paths, null);
    docs.deleteSync(recursive: true);
  });

  late _Identity identity;
  late _Auth auth;
  late InMemorySecureStorage storage;
  late ProviderContainer container;
  final words = List.filled(24, 'abandon');

  setUp(() {
    identity = _Identity();
    auth = _Auth();
    storage = InMemorySecureStorage();
    container = ProviderContainer(overrides: [
      identityManagerProvider.overrideWithValue(identity),
      authServiceProvider.overrideWithValue(auth),
      tokenManagerProvider.overrideWithValue(_Tokens()),
      secureStorageProvider.overrideWithValue(storage),
      onboardingProvider.overrideWith((ref) => OnboardingNotifier(ref)),
    ]);
  });
  tearDown(() => container.dispose());

  OnboardingNotifier notifier() => container.read(onboardingProvider.notifier);
  OnboardingState state() => container.read(onboardingProvider);

  test('the account is in use elsewhere (403): the restored identity goes', () async {
    auth.login = _inUse();
    await notifier().restoreIdentity(words);
    expect(state().error, contains('Another phone is using this account right now'));
    expect(state().error, isNot(contains('Log out')), reason: 'QA-4: there is no Log out to point to');
    expect(state().errorKind, OnboardingErrorKind.stop);
    expect(identity.deletes, 1);
    expect(identity.held, isFalse);
  });

  test('a later failure (the server cannot be asked): the restored identity goes', () async {
    auth.registered = const SocketException('offline');
    await notifier().restoreIdentity(words);
    expect(state().error, startsWith('Failed to restore identity'));
    expect(identity.deletes, 1);
    expect(identity.held, isFalse);
  });

  test('words that are not a phrase: nothing was written, nothing is removed', () async {
    identity.held = true; // an earlier sign-up attempt's identity
    await notifier().restoreIdentity(List.filled(5, 'abandon'));
    expect(state().error, startsWith('Failed to restore identity'));
    expect(identity.deletes, 0);
    expect(identity.held, isTrue);
    expect(await RestorePending.isMarked(storage), isFalse);
  });

  group('DR-4', () {
    test('a login that fails on the network: the restored identity goes, try again', () async {
      auth.login = DioException(
        requestOptions: RequestOptions(path: '/auth/verify'),
        type: DioExceptionType.connectionTimeout,
      );
      await notifier().restoreIdentity(words);
      expect(state().isNewUserFromRestore, isFalse, reason: 'not a new account');
      expect(state().errorKind, OnboardingErrorKind.retry);
      expect(identity.held, isFalse);
      expect(await RestorePending.isMarked(storage), isFalse);
    });

    test('a login refused for another reason (403): the restored identity goes, stop', () async {
      final options = RequestOptions(path: '/auth/verify');
      auth.login = DioException(
        requestOptions: options,
        response: Response(requestOptions: options, statusCode: 403, data: {
          'error': {'message': 'Refused'},
        }),
        type: DioExceptionType.badResponse,
      );
      await notifier().restoreIdentity(words);
      expect(state().errorKind, OnboardingErrorKind.stop);
      expect(identity.held, isFalse);
      expect(await RestorePending.isMarked(storage), isFalse);
    });

    test('a login that succeeds: the identity stays and the mark is gone', () async {
      await notifier().restoreIdentity(words);
      expect(state().error, isNull);
      expect(identity.held, isTrue);
      expect(await RestorePending.isMarked(storage), isFalse);
    });

    test('an account the server does not know: marked until it registers and logs in', () async {
      auth.registered = false;
      await notifier().restoreIdentity(words);
      expect(state().isNewUserFromRestore, isTrue);
      expect(identity.held, isTrue);
      expect(await RestorePending.isMarked(storage), isTrue);
    });
  });
}
