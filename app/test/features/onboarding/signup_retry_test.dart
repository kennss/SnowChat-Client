/// @file        signup_retry_test.dart
/// @description QA-26: sign-up on a slow phone. Making the keys has no time limit (160 s
///              finishes as a success); network failures are tried three times, then
///              the error is one to try again; "Try again" with the same identity goes
///              on as a login and still writes the new account's contact backup (no
///              false "No backup found"); an existing account is not treated as new;
///              an upload that did not run is a failure; a taken nickname says so. DR-4: an identity an
///              unfinished restore left (RestorePending) is removed, never reused — a new one is made.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-11
/// @lastUpdated 2026-12-14 (DR-4: a restore's unfinished identity is not reused)
///
/// @functions
///  - _Identity / _Auth / _Tokens / _Session / _Backup: the sign-up's collaborators
///  - _signUp(): run createIdentity() under fake time
///  - main(): the cases
library;

import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:snowchat/app/providers.dart';
import 'package:snowchat/core/contacts/contact_backup.dart';
import 'package:snowchat/core/crypto/identity_manager.dart';
import 'package:snowchat/core/crypto/restore_pending.dart';
import 'package:snowchat/core/crypto/signal_session_manager.dart';
import 'package:snowchat/core/network/auth_service.dart';
import 'package:snowchat/core/network/token_manager.dart';
import 'package:snowchat/features/onboarding/onboarding_provider.dart';

import '../../core/crypto/identity_test_support.dart';

const _snowId = 'snow0123456789abcdef0123456789abcdef';
const _words = ['w1', 'w2', 'w3', 'w4', 'w5', 'w6', 'w7', 'w8', 'w9', 'w10', 'w11', 'w12'];

class _Identity extends Fake implements IdentityManager {
  _Identity({this.has = false});
  bool has;
  int creates = 0;
  int deletes = 0;
  @override
  Future<bool> hasIdentity() async => has;
  @override
  Future<List<String>> createIdentity() async {
    if (has) throw const IdentityExistsException();
    creates++;
    has = true;
    return _words;
  }

  @override
  Future<void> deleteIdentity() async {
    deletes++;
    has = false;
  }

  @override
  Future<List<String>?> getMnemonic() async => has ? _words : null;
  @override
  Future<String?> getSnowChatId() async => _snowId;
}

DioException _serverSays(String body, {int status = 409}) {
  final options = RequestOptions(path: '/auth/register');
  return DioException(
    requestOptions: options,
    response: Response(requestOptions: options, statusCode: status, data: body),
  );
}

class _Auth extends Fake implements AuthService {
  /// What the next register calls do (null: succeed).
  final registerAnswers = <Object?>[];
  int registers = 0;
  @override
  Future<Map<String, dynamic>> register({String? displayName}) async {
    registers++;
    final answer = registerAnswers.isEmpty ? null : registerAnswers.removeAt(0);
    if (answer != null) throw answer;
    return {'snowchatId': _snowId};
  }

  @override
  Future<TokenSnapshot> authenticate() async => TokenSnapshot(
        access: 'a',
        refresh: 'r',
        accessExpAt: DateTime(2100),
        version: 1,
      );
}

class _Tokens extends Fake implements TokenManager {
  @override
  Future<void> setFromLogin(TokenSnapshot s) async {}
}

class _Session extends Fake implements SignalSessionManager {
  /// One entry per upload: a Duration (the time making the keys takes, then
  /// true), a bool (the answer at once) or an exception to throw.
  final uploads = <Object>[];
  int calls = 0;
  @override
  Future<bool> uploadPreKeys() async {
    calls++;
    final next = uploads.isEmpty ? true : uploads.removeAt(0);
    if (next is Duration) {
      await Future<void>.delayed(next);
      return true;
    }
    if (next is bool) return next;
    throw next;
  }
}

class _Backup extends Fake implements ContactBackup {
  int newAccounts = 0;
  @override
  Future<void> markNewAccount() async => newAccounts++;
}

class _Rig {
  _Rig({bool hasIdentity = false}) : identity = _Identity(has: hasIdentity);
  final _Identity identity;
  final auth = _Auth();
  final session = _Session();
  final backup = _Backup();
  final storage = InMemorySecureStorage();

  late final container = ProviderContainer(overrides: [
    identityManagerProvider.overrideWithValue(identity),
    authServiceProvider.overrideWithValue(auth),
    tokenManagerProvider.overrideWithValue(_Tokens()),
    signalSessionManagerProvider.overrideWithValue(session),
    contactBackupProvider.overrideWithValue(backup),
    secureStorageProvider.overrideWithValue(storage),
    onboardingProvider.overrideWith((ref) => OnboardingNotifier(ref)),
  ]);

  OnboardingState get state => container.read(onboardingProvider);

  Future<bool> remembersNewAccount() =>
      storage.containsKey(OnboardingNotifier.signupNewAccountKey);
}

/// No session store on disk: real file I/O would never complete under fake
/// time.
class _NoFile extends Fake implements File {
  @override
  Future<bool> exists() async => false;
}

/// createIdentity() under fake time: [elapse] covers key making and waits.
void _signUp(_Rig rig, {Duration elapse = const Duration(minutes: 5)}) {
  IOOverrides.runZoned(
    () => fakeAsync((async) {
      unawaited(rig.container
          .read(onboardingProvider.notifier)
          .createIdentity(displayName: 'qa'));
      async.elapse(elapse);
      async.flushMicrotasks();
    }),
    createFile: (_) => _NoFile(),
  );
}

DioException _offline() => DioException(
      requestOptions: RequestOptions(path: '/keys/prekeys'),
      type: DioExceptionType.connectionError,
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // Sign-up deletes a stale session store from the documents directory first.
  const paths = MethodChannel('plugins.flutter.io/path_provider');
  late Directory docs;
  setUpAll(() {
    docs = Directory.systemTemp.createTempSync('signup_docs');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(paths, (_) async => docs.path);
  });
  tearDownAll(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(paths, null);
    docs.deleteSync(recursive: true);
  });

  test('DR-4: an identity an unfinished restore left is removed and a new one made', () async {
    final rig = _Rig(hasIdentity: true);
    await RestorePending.mark(rig.storage);
    _signUp(rig);
    expect(rig.identity.deletes, 1);
    expect(rig.identity.creates, 1, reason: 'a new identity, not the restored one');
    expect(await RestorePending.isMarked(rig.storage), isFalse);
    expect(rig.state.step, OnboardingStep.backupPhrase);
  });

  test('160 s of key making is not a failure', () {
    final rig = _Rig();
    rig.session.uploads.add(const Duration(seconds: 160));
    _signUp(rig);
    expect(rig.state.error, isNull);
    expect(rig.state.step, OnboardingStep.backupPhrase);
    expect(rig.session.calls, 1, reason: 'one upload, not three overlapping');
    expect(rig.backup.newAccounts, 1);
  });

  test('network failures: three attempts, then an error to try again', () async {
    final rig = _Rig();
    rig.session.uploads.addAll([_offline(), _offline(), _offline()]);
    _signUp(rig);
    expect(rig.session.calls, 3);
    expect(rig.state.errorKind, OnboardingErrorKind.retry);
    expect(rig.state.error, contains('Could not register encryption keys'));
    expect(rig.backup.newAccounts, 0);
    expect(await rig.remembersNewAccount(), isTrue,
        reason: 'the server has the new account; the retry must know it');
  });

  test('try again after a failed upload: logs in, still a new account', () async {
    final rig = _Rig();
    rig.session.uploads.addAll([_offline(), _offline(), _offline()]);
    _signUp(rig);
    expect(rig.state.errorKind, OnboardingErrorKind.retry);

    // "Try again": the same identity; the server knows the account now.
    rig.auth.registerAnswers.add(_serverSays('{"error":"User already exists"}'));
    _signUp(rig);
    expect(rig.state.error, isNull);
    expect(rig.state.step, OnboardingStep.backupPhrase);
    expect(rig.backup.newAccounts, 1, reason: 'no false "No backup found"');
    expect(await rig.remembersNewAccount(), isFalse);
  });

  test('an existing account found again is not made new', () async {
    final rig = _Rig(hasIdentity: true);
    rig.auth.registerAnswers.add(_serverSays('{"error":"User already exists"}'));
    _signUp(rig);
    expect(rig.state.error, isNull);
    expect(rig.backup.newAccounts, 0, reason: 'it restores its backup instead');
  });

  test('an upload that did not run is a failure', () {
    final rig = _Rig();
    rig.session.uploads.addAll([false, false, false]);
    _signUp(rig);
    expect(rig.session.calls, 3);
    expect(rig.state.errorKind, OnboardingErrorKind.retry);
    expect(rig.state.step, isNot(OnboardingStep.backupPhrase));
  });

  test('a taken nickname asks for another', () {
    final rig = _Rig();
    rig.auth.registerAnswers.add(_serverSays('{"error":"Nickname already taken"}'));
    _signUp(rig);
    expect(rig.state.errorKind, OnboardingErrorKind.nickname);
    expect(rig.session.calls, 0);
  });
}
