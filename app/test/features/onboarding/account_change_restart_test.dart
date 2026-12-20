/// @file        account_change_restart_test.dart
/// @description Device test P4, review round 7 — one provider container hosts one account for its whole life. A
///              restore or sign-up that writes an identity of another account than the container's closes the
///              container's calls and restarts it BEFORE anything of the new account runs there: no registration
///              check, login, token, prekey upload or registration of the new account in the old container (the
///              restarted container's start-up takes the hand-over and the onboarding continues there —
///              resumeRestore). A fresh install's first sign-up or restore, and a restore of the container's own
///              account, do not restart.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-19
/// @lastUpdated 2026-12-19 (review round 8, R8-4: the restarted container's start-up holds a sign-up's stored display
///              name — setProfile set the in-memory one in the container the restart threw away; a restore's hand-over
///              does not take the previous account's stored name)
///
/// @functions
///  - _Identity / _Auth / _Tokens / _Session: the onboarding's collaborators, counting what runs
///  - _Rig: a provider container with them, a fake call facade and a counted restart
///  - _Storage: secure storage holding the stored display name
///  - _NoPasscode / startRestarted(): the restarted container's start-up (appStartupProvider) on the same device
///  - main(): the cases
library;

import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:snowchat/app/app_reset.dart'
    show OnboardingResume, OnboardingResumeKind, restartForAccountChange, takeOnboardingResume;
import 'package:snowchat/app/providers.dart';
import 'package:snowchat/core/crypto/identity_manager.dart';
import 'package:snowchat/core/crypto/restore_pending.dart';
import 'package:snowchat/core/crypto/signal_session_manager.dart';
import 'package:snowchat/core/network/auth_service.dart';
import 'package:snowchat/core/network/token_manager.dart';
import 'package:snowchat/core/security/passcode.dart';
import 'package:snowchat/features/onboarding/onboarding_provider.dart';

import '../../core/crypto/identity_test_support.dart';
import '../call/fake_call_kit.dart';

const _accountA = 'snow0123456789abcdef0123456789abcdef';
const _accountB = 'snowfedcba9876543210fedcba9876543210';
final _words = List.filled(24, 'abandon');

/// The identity store: [snowId] is the identity on the device (null: none).
class _Identity extends Fake implements IdentityManager {
  _Identity(this.snowId);
  String? snowId;

  /// The account a restore or a creation writes.
  String writes = _accountB;
  int deletes = 0;

  @override
  Future<String> restoreIdentity(List<String> mnemonic) async => snowId = writes;

  @override
  Future<bool> hasIdentity() async => snowId != null;

  @override
  Future<List<String>> createIdentity() async {
    if (snowId != null) throw const IdentityExistsException();
    snowId = writes;
    return _words;
  }

  @override
  Future<List<String>?> getMnemonic() async => snowId == null ? null : _words;

  @override
  Future<String?> getSnowChatId() async => snowId;

  @override
  Future<void> deleteIdentity() async {
    deletes++;
    snowId = null;
  }
}

/// Every request of the account (registration check, login, registration).
class _Auth extends Fake implements AuthService {
  int registeredChecks = 0;
  int logins = 0;
  int registers = 0;

  @override
  Future<bool> isRegistered() async {
    registeredChecks++;
    return true;
  }

  @override
  Future<TokenSnapshot> authenticate() async {
    logins++;
    return TokenSnapshot(access: 'a', refresh: 'r', accessExpAt: DateTime(2100), version: 1);
  }

  @override
  Future<Map<String, dynamic>> register({String? displayName}) async {
    registers++;
    throw StateError('stop after the registration');
  }
}

class _Tokens extends Fake implements TokenManager {
  int sets = 0;
  @override
  Future<void> setFromLogin(TokenSnapshot s) async => sets++;
}

/// The prekey upload (made and sent only after a login).
class _Session extends Fake implements SignalSessionManager {
  int uploads = 0;
  @override
  Future<bool> uploadPreKeys() async {
    uploads++;
    return true;
  }
}

/// Secure storage with the stored display name.
class _Storage extends InMemorySecureStorage {
  String? displayName;
  @override
  Future<void> storeDisplayName(String name) async => displayName = name;
  @override
  Future<String?> getDisplayName() async => displayName;
}

/// No passcode on the device (the sign-up's is set later in these cases).
class _NoPasscode extends PasscodeStore {
  _NoPasscode() : super(InMemorySecureStorage());
  @override
  Future<bool> has() async => false;
  @override
  Future<void> discardOldRecords() async {}
}

class _Rig {
  _Rig({String? hosted, String? onDevice}) : identity = _Identity(onDevice ?? hosted) {
    if (hosted != null) container.read(hostedAccountProvider).host(hosted);
  }

  final _Identity identity;
  final auth = _Auth();
  final tokens = _Tokens();
  final session = _Session();
  final callKit = FakeCallKitManager();
  final storage = _Storage();
  int restarts = 0;

  late final container = ProviderContainer(overrides: [
    identityManagerProvider.overrideWithValue(identity),
    authServiceProvider.overrideWithValue(auth),
    tokenManagerProvider.overrideWithValue(tokens),
    signalSessionManagerProvider.overrideWithValue(session),
    secureStorageProvider.overrideWithValue(storage),
    callKitManagerProvider.overrideWithValue(callKit),
    onboardingProvider.overrideWith((ref) => OnboardingNotifier(ref, restartApp: () {
          restarts++;
          return true;
        })),
  ]);

  OnboardingNotifier get notifier => container.read(onboardingProvider.notifier);
  OnboardingState get state => container.read(onboardingProvider);

  /// Nothing of the account ran in this container.
  void expectNothingOfTheAccountRan() {
    expect(auth.registeredChecks, 0, reason: 'no registration check');
    expect(auth.logins, 0, reason: 'no login');
    expect(auth.registers, 0, reason: 'no registration');
    expect(tokens.sets, 0, reason: 'no token');
    expect(session.uploads, 0, reason: 'no prekeys made or sent');
    expect(container.read(currentSnowIdProvider), isNull, reason: 'no account signed in here');
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const paths = MethodChannel('plugins.flutter.io/path_provider');
  late Directory docs;
  setUpAll(() {
    docs = Directory.systemTemp.createTempSync('account_change_docs');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(paths, (_) async => docs.path);
  });
  tearDownAll(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(paths, null);
    docs.deleteSync(recursive: true);
  });
  // A hand-over a case left behind is not the next case's.
  tearDown(() => takeOnboardingResume(_accountB));

  group('restore', () {
    test('another account than the container\'s: the container restarts before B\'s first request', () async {
      final rig = _Rig(hosted: _accountA);
      await rig.notifier.restoreIdentity(_words);
      expect(rig.restarts, 1);
      expect(rig.callKit.closes, 1, reason: 'A\'s calls closed (nothing sent) before the restart');
      rig.expectNothingOfTheAccountRan();
      expect(rig.state.restarting, isTrue, reason: 'the restore screen does nothing more here');
      expect(rig.state.error, isNull);
      expect(rig.identity.snowId, _accountB, reason: 'B\'s identity stays written for the new container');
      expect(await RestorePending.isMarked(rig.storage), isTrue, reason: 'marked until B\'s first login (DR-4)');
      expect(rig.container.read(hostedAccountProvider).id, _accountA, reason: 'this container stays A\'s');
      final resume = takeOnboardingResume(_accountB);
      expect(resume?.kind, OnboardingResumeKind.restore);
      rig.container.dispose();
    });

    test('first restore of a fresh install (no account hosted): no restart', () async {
      final rig = _Rig();
      await rig.notifier.restoreIdentity(_words);
      expect(rig.restarts, 0);
      expect(rig.callKit.closes, 0);
      expect(rig.auth.registeredChecks, 1);
      expect(rig.auth.logins, 1);
      expect(rig.container.read(hostedAccountProvider).id, _accountB);
      expect(takeOnboardingResume(_accountB), isNull);
      rig.container.dispose();
    });

    test('a restore of the container\'s own account: no restart', () async {
      final rig = _Rig(hosted: _accountB);
      await rig.notifier.restoreIdentity(_words);
      expect(rig.restarts, 0);
      expect(rig.callKit.closes, 0);
      expect(rig.auth.logins, 1);
      expect(rig.state.error, isNull);
      rig.container.dispose();
    });

    test('the restarted container continues the restore: B\'s login runs there, once', () async {
      final rig = _Rig(hosted: _accountB, onDevice: _accountB);
      await RestorePending.mark(rig.storage);
      rig.container.read(onboardingResumeProvider.notifier).state = const OnboardingResume.restore(_accountB);
      await rig.notifier.resumeRestore();
      expect(rig.restarts, 0);
      expect(rig.auth.registeredChecks, 1);
      expect(rig.auth.logins, 1);
      expect(rig.tokens.sets, 1);
      expect(rig.state.error, isNull);
      expect(await RestorePending.isMarked(rig.storage), isFalse, reason: 'the login succeeded');
      expect(rig.container.read(onboardingResumeProvider), isNull, reason: 'consumed');
      rig.container.dispose();
    });

    test('a hand-over for another identity than the one on the device continues nothing', () async {
      final rig = _Rig(hosted: _accountA, onDevice: _accountA);
      rig.container.read(onboardingResumeProvider.notifier).state = const OnboardingResume.restore(_accountB);
      await rig.notifier.resumeRestore();
      expect(rig.auth.logins, 0);
      expect(rig.state.errorKind, OnboardingErrorKind.retry);
      rig.container.dispose();
    });
  });

  group('sign-up', () {
    test('another account than the container\'s: the container restarts before B registers', () async {
      final rig = _Rig(hosted: _accountA);
      rig.identity.snowId = null; // A's identity went (Create New Identity after a reset of the identity)
      await rig.notifier.createIdentity(displayName: 'bob');
      expect(rig.restarts, 1);
      expect(rig.callKit.closes, 1);
      rig.expectNothingOfTheAccountRan();
      expect(rig.state.restarting, isTrue);
      final resume = takeOnboardingResume(_accountB);
      expect(resume?.kind, OnboardingResumeKind.signUp);
      expect(resume?.displayName, 'bob');
      rig.container.dispose();
    });

    test('first sign-up of a fresh install (no account hosted): no restart', () async {
      final rig = _Rig();
      await rig.notifier.createIdentity(displayName: 'bob');
      expect(rig.restarts, 0);
      expect(rig.callKit.closes, 0);
      expect(rig.auth.registers, 1, reason: 'registered in this container');
      expect(rig.container.read(hostedAccountProvider).id, _accountB);
      rig.container.dispose();
    });
  });

  group('the restarted container\'s start-up (review 8, R8-4)', () {
    /// The container RestartWidget makes next, on the same device ([rig]'s
    /// identity store and secure storage): its start-up takes the hand-over.
    Future<ProviderContainer> startRestarted(_Rig rig) async {
      // Not a fresh install: the start-up's keychain purge leaves the storage.
      File('${docs.path}/install_marker').writeAsStringSync('1');
      final container = ProviderContainer(overrides: [
        identityManagerProvider.overrideWithValue(rig.identity),
        authServiceProvider.overrideWithValue(rig.auth),
        secureStorageProvider.overrideWithValue(rig.storage),
        passcodeStoreProvider.overrideWithValue(_NoPasscode()),
        tokenManagerProvider.overrideWithValue(TokenManager(
          storage: rig.storage,
          refreshFn: (_, _) async => throw StateError('no refresh in tests'),
        )),
        callKitManagerProvider.overrideWithValue(FakeCallKitManager()),
      ]);
      expect(await container.read(appStartupProvider.future), AppStartupOutcome.ready);
      return container;
    }

    test('a sign-up handed over by the restart: the stored display name is shown, not empty', () async {
      final rig = _Rig(hosted: _accountA);
      rig.identity.snowId = null;
      // setProfile stored the nickname (and set the in-memory name) in A's container.
      await rig.storage.storeDisplayName('bob');
      rig.container.read(currentDisplayNameProvider.notifier).state = 'bob';
      await rig.notifier.createIdentity(displayName: 'bob');
      expect(rig.restarts, 1);
      rig.container.dispose();

      final next = await startRestarted(rig);
      expect(next.read(hostedAccountProvider).id, _accountB);
      expect(next.read(onboardingResumeProvider)?.kind, OnboardingResumeKind.signUp);
      expect(next.read(currentDisplayNameProvider), 'bob', reason: 'the stored name, read by this container');
      expect(rig.auth.logins, 0, reason: 'nothing of B logs in at start-up — the onboarding continues it');
      expect(next.read(currentSnowIdProvider), isNull);
      next.dispose();
    });

    test('a restore handed over by the restart: the previous account\'s stored name is not taken', () async {
      final rig = _Rig(hosted: _accountA, onDevice: _accountB);
      await rig.storage.storeDisplayName('alice'); // A's, still on the device
      expect(
          await restartForAccountChange(FakeCallKitManager(),
              resume: const OnboardingResume.restore(_accountB), restart: () => true),
          isTrue);
      rig.container.dispose();

      final next = await startRestarted(rig);
      expect(next.read(onboardingResumeProvider)?.kind, OnboardingResumeKind.restore);
      expect(next.read(currentDisplayNameProvider), isNull,
          reason: 'B\'s name comes from its own steps (setProfile or its name certificate)');
      next.dispose();
    });
  });

  test('HostedAccount: fixed once, another account refused', () {
    final hosted = HostedAccount();
    expect(hosted.id, isNull);
    expect(hosted.host(_accountA), isTrue);
    expect(hosted.host(_accountA), isTrue);
    expect(hosted.host(_accountB), isFalse);
    expect(hosted.id, _accountA);
  });
}
