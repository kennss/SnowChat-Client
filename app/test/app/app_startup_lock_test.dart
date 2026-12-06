/// @file        app_startup_lock_test.dart
/// @description SC-37: app startup decides the app lock before anything else.
///              A start with a passcode is locked even when the server then
///              refuses the login (404 / 403 → /welcome under the lock); a
///              keychain that cannot be read (BFU) makes startup wait —
///              locked, not onboarded, never /welcome — and a later run that
///              can read it starts normally.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-01
/// @lastUpdated 2026-12-01
///
/// @functions
///  - _Store: a PasscodeStore whose has() fails until told otherwise
///  - _Identity / _Auth: an identity on the device; a server that answers 404
///  - main(): the cases

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:snowchat/app/providers.dart';
import 'package:snowchat/core/crypto/identity_manager.dart';
import 'package:snowchat/core/network/auth_service.dart';
import 'package:snowchat/core/network/token_manager.dart';
import 'package:snowchat/core/security/app_lock.dart';
import 'package:snowchat/core/security/passcode.dart';

import '../core/crypto/identity_test_support.dart';

class _Store extends PasscodeStore {
  _Store() : super(InMemorySecureStorage());
  bool readable = true;
  bool passcode = true;
  int reads = 0;

  @override
  Future<bool> has() async {
    reads++;
    if (!readable) throw StateError('keychain locked');
    return passcode;
  }

  @override
  Future<void> discardOldRecords() async {}
}

class _Identity extends Fake implements IdentityManager {
  bool readable = true;

  @override
  Future<bool> hasIdentity() async {
    if (!readable) throw StateError('keychain locked');
    return true;
  }

  @override
  Future<String?> getSnowChatId() async => 'snow00000000000000000000000000000001';
}

class _Auth extends Fake implements AuthService {
  int calls = 0;

  @override
  Future<TokenSnapshot> authenticate() async {
    calls++;
    final request = RequestOptions(path: '/auth/verify');
    throw DioException(
      requestOptions: request,
      response: Response<dynamic>(requestOptions: request, statusCode: 404),
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _Store store;
  late _Identity identity;
  late _Auth auth;
  late ProviderContainer container;

  setUp(() {
    store = _Store();
    identity = _Identity();
    auth = _Auth();
    final storage = InMemorySecureStorage();
    container = ProviderContainer(overrides: [
      secureStorageProvider.overrideWithValue(storage),
      passcodeStoreProvider.overrideWithValue(store),
      identityManagerProvider.overrideWithValue(identity),
      authServiceProvider.overrideWithValue(auth),
      tokenManagerProvider.overrideWithValue(TokenManager(
        storage: storage,
        refreshFn: (_, _) async => throw StateError('no refresh in tests'),
      )),
    ]);
    addTearDown(container.dispose);
  });

  test('locked before anything is read; a 404 start stays locked over /welcome',
      () async {
    final lock = container.read(appLockProvider);
    expect(lock.locked, isTrue, reason: 'locked until startup decides');
    final outcome = await container.read(appStartupProvider.future);
    expect(outcome, AppStartupOutcome.ready);
    expect(auth.calls, 1);
    expect(container.read(isOnboardedProvider), isFalse); // → /welcome
    expect(container.read(appLockProvider).locked, isTrue);
  });

  test('no passcode: open', () async {
    store.passcode = false;
    await container.read(appStartupProvider.future);
    expect(container.read(appLockProvider).locked, isFalse);
  });

  test('BFU: an unreadable passcode store waits — locked, not /welcome — and '
      'a later run starts', () async {
    store.readable = false;
    expect(await container.read(appStartupProvider.future),
        AppStartupOutcome.waitingForUnlock);
    expect(container.read(appLockProvider).locked, isTrue);
    expect(container.read(isOnboardedProvider), isFalse);
    expect(auth.calls, 0, reason: 'nothing after the lock decision ran');

    store.readable = true;
    container.invalidate(appStartupProvider);
    expect(await container.read(appStartupProvider.future),
        AppStartupOutcome.ready);
    expect(container.read(appLockProvider).locked, isTrue);
  });

  test('BFU: an unreadable identity waits too (it is not "no account")',
      () async {
    identity.readable = false;
    expect(await container.read(appStartupProvider.future),
        AppStartupOutcome.waitingForUnlock);
    expect(container.read(appLockProvider).locked, isTrue);
    expect(auth.calls, 0);
  });
}
