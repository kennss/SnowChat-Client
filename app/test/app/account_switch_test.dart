/// @file        account_switch_test.dart
/// @description Account-switch isolation (Documentation/TO-DO/2026-12-19-account-switch-isolation-design.md §8):
///              the six rows of the Welcome decision (§4.3) and Cancel changing nothing; another account's data erased
///              (silently when there is none — AS-9) before the restored identity, its owner record and its hand-over
///              are written; the wipe (§4.4) keeping the device-level keys, joining a second call, stopping on a failed
///              step with nothing of the next account written (WipeIncomplete, the error screen, Try again, no lock
///              after a background spell); a process that died after any step finished by the next start before any
///              service runs — no login as the old account, no lock with its passcode, the next account's restore
///              works in that container; the owner back-fill after the DR-4 check; the sign-up / enrolment start
///              routes; the app lock rule of §4.7; the restore screen and Welcome asking before they erase.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-20
/// @lastUpdated 2026-12-30 (the wipe takes the attachments of a message store that was set aside). Earlier 2026-12-20 (row 5 needs the unfinished sign-up mark; row 5b and "a restored account, Back to Welcome,
///              Create" — another account). Earlier 2026-12-20 (code re-review R2-2 / N4: Try again after a root restart runs on the root container mounted
///              then, the restore's continuation included; the root container record; a start-up that finishes the wipe
///              clears the stored Try again; a storage that cannot be read before the marker shows the error screen —
///              also from "Reset this phone", with no spinner left). Earlier the same day (code review F1 / F3: Try again after a wipe that a real screen started under the error
///              screen — the restore screen and "Reset this phone" — works, the restore's continuation included; the
///              restore's words are dropped when the error screen goes away without it; an unexpected exception after
///              the marker shows the error screen)
///
/// @functions
///  - _Identity: an identity store on the in-memory secure storage (a phrase maps to its account)
///  - _Auth / _Tokens / _Session / _Api / _Socket: the services the wipe and the onboarding use, counting
///  - _Probe: an AccountDataProbe whose answer the case sets
///  - _Phone: one phone — its storage and files — and containers on it
///  - main(): the cases
library;

import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:snowchat/app/account_switch.dart';
import 'package:snowchat/app/app_reset.dart';
import 'package:snowchat/app/device_account.dart';
import 'package:snowchat/app/device_replaced_gate.dart';
import 'package:snowchat/app/providers.dart';
import 'package:snowchat/app/root_container.dart';
import 'package:snowchat/app/router.dart';
import 'package:snowchat/app/wipe_incomplete_gate.dart';
import 'package:snowchat/core/crypto/identity_manager.dart';
import 'package:snowchat/core/crypto/key_derivation.dart';
import 'package:snowchat/core/crypto/restore_pending.dart';
import 'package:snowchat/core/crypto/signal_session_manager.dart';
import 'package:snowchat/core/network/api_client.dart';
import 'package:snowchat/core/network/auth_service.dart';
import 'package:snowchat/core/network/device_replacement.dart';
import 'package:snowchat/core/network/socket_manager.dart';
import 'package:snowchat/core/network/token_manager.dart';
import 'package:snowchat/core/security/app_lock.dart';
import 'package:snowchat/core/security/passcode.dart';
import 'package:snowchat/core/storage/account_data_probe.dart';
import 'package:snowchat/core/storage/account_storage_wipe.dart';
import 'package:snowchat/core/storage/database.dart';
import 'package:snowchat/core/storage/database_key_manager.dart';
import 'package:snowchat/core/storage/device_data_owner.dart';
import 'package:snowchat/core/storage/secure_storage.dart';
import 'package:snowchat/core/storage/secure_storage_keys.dart';
import 'package:go_router/go_router.dart';
import 'package:snowchat/features/onboarding/onboarding_provider.dart';
import 'package:snowchat/features/onboarding/screens/restore_screen.dart';
import 'package:snowchat/features/onboarding/screens/welcome_screen.dart';

import '../core/crypto/identity_test_support.dart';
import '../features/call/fake_call_kit.dart';
import 'package:snowchat/features/onboarding/signup_pending.dart';

const _accountA = 'snow0123456789abcdef0123456789abcdef';
const _accountB = 'snowfedcba9876543210fedcba9876543210';
const _peer = 'snowaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
final _phraseA = List.filled(24, 'abandon');
final _phraseB = List.filled(24, 'zoo');

/// The device-level keys a phone holds (§4.6) — every wipe leaves them.
const _deviceLevel = {
  'org_key_chain': 'chain',
  'org_key_revoked_carried': '1',
  'terms_agreed_version': '3',
  'voip_fsi_prompt_dismissed': '1',
};

class _Identity extends Fake implements IdentityManager {
  _Identity(this.storage);
  final InMemorySecureStorage storage;
  int restores = 0;

  /// [_phraseA] is A's; any other phrase is B's.
  static String _accountOf(List<String> words) => words.first == 'abandon' ? _accountA : _accountB;

  @override
  Future<String> snowIdForRecoveryPhrase(List<String> words) async => _accountOf(words);

  @override
  Future<String> restoreIdentity(List<String> mnemonic) async {
    restores++;
    final id = await snowIdForRecoveryPhrase(mnemonic);
    await storage.write('snow_chat_id', id);
    await storage.write('identity_private_key', 'k');
    await storage.write('identity_mnemonic', mnemonic.join(' '));
    return id;
  }

  @override
  Future<bool> hasIdentity() async => storage.data.containsKey('snow_chat_id');

  @override
  Future<String?> getSnowChatId() async => storage.data['snow_chat_id'];

  @override
  Future<List<String>?> getMnemonic() async => storage.data['identity_mnemonic']?.split(' ');

  @override
  Future<void> deleteIdentity() async {
    for (final key in ['snow_chat_id', 'identity_private_key', 'identity_mnemonic']) {
      await storage.delete(key);
    }
  }
}

class _Auth extends Fake implements AuthService {
  int logins = 0;
  int registeredChecks = 0;

  /// What a login answers: a session, or the server's 404 (an account it does
  /// not know — start-up goes on to Welcome).
  bool known = true;

  @override
  Future<bool> isRegistered() async {
    registeredChecks++;
    return known;
  }

  @override
  Future<TokenSnapshot> authenticate() async {
    logins++;
    if (!known) {
      final request = RequestOptions(path: '/auth/verify');
      throw DioException(
          requestOptions: request, response: Response<dynamic>(requestOptions: request, statusCode: 404));
    }
    return TokenSnapshot(access: 'a', refresh: 'r', accessExpAt: DateTime(2100), version: 1);
  }
}

class _Tokens extends TokenManager {
  _Tokens(SecureStorageService storage)
      : super(storage: storage, refreshFn: (_, _) async => throw StateError('no refresh in tests'));
  int sets = 0;

  @override
  Future<void> setFromLogin(TokenSnapshot s) async => sets++;
}

class _Session extends Fake implements SignalSessionManager {
  int uploads = 0;
  int stops = 0;

  /// Stopping throws something unexpected (code review F3).
  bool stopThrows = false;

  @override
  Future<bool> uploadPreKeys() async {
    uploads++;
    return true;
  }

  @override
  Future<void> stopForAccountWipe({Duration wait = const Duration(seconds: 5)}) async {
    stops++;
    if (stopThrows) throw StateError('unexpected');
  }
}

class _Api extends Fake implements ApiClient {
  int logouts = 0;

  @override
  Future<Response<T>> postWithAccessToken<T>(String path, {required String accessToken, dynamic data}) async {
    logouts++;
    return Response<T>(requestOptions: RequestOptions(path: path), statusCode: 200);
  }
}

class _Socket extends Fake implements SocketManager {
  int disconnects = 0;

  @override
  void disconnect() => disconnects++;
}

class _Probe extends AccountDataProbe {
  _Probe(SecureStorageService storage) : super(storage: storage, database: () => throw StateError('unused'));
  bool data = false;

  @override
  Future<bool> hasAccountData() async => data;
}

/// One phone: secure storage and a documents folder that outlive every
/// container on it (the process dies, a new one starts).
class _Phone {
  _Phone(this.docs) : storage = InMemorySecureStorage() {
    identity = _Identity(storage);
    probe = _Probe(storage);
    // Not a fresh install: start-up's keychain purge leaves the storage.
    File('${docs.path}/install_marker').writeAsStringSync('1');
    storage.data.addAll(_deviceLevel);
  }

  final Directory docs;
  final InMemorySecureStorage storage;
  late final _Identity identity;
  late final _Probe probe;
  final auth = _Auth();
  final session = _Session();
  final api = _Api();
  final socket = _Socket();
  final callKit = FakeCallKitManager();
  int restarts = 0;
  int notificationCancels = 0;
  int erasures = 0;

  /// Steps that fail (WipeIncomplete) until cleared.
  bool identityStepFails = false;

  Directory get attachments => Directory('${docs.path}/snowchat_attachments');
  /// Those of a message store the user gave up.
  Directory get setAsideAttachments => Directory('${docs.path}/snowchat_attachments.aside-1');
  File get sessionStore => File('${docs.path}/$sessionStoreFileName');
  File get databaseFile => File('${docs.path}/snowchat_db/snowchat.db');

  /// Account A on this phone: its identity, passcode, settings, a peer's
  /// record, its owner record, its database key and files.
  Future<void> holdAccountA() async {
    await identity.restoreIdentity(_phraseA);
    identity.restores = 0;
    storage.data.addAll({
      PasscodeStore.recordKey: 'record',
      'display_name': 'alice',
      'identity_vouched:$_peer': '1',
      'voip_policy_acknowledged': '1',
      'device_id': 'device-a',
      DatabaseKeyManager.keyName: 'ab' * 32,
      deviceDataOwnerStorageKey: _accountA,
    });
    attachments.createSync(recursive: true);
    File('${attachments.path}/photo.jpg').writeAsStringSync('plaintext');
    setAsideAttachments.createSync(recursive: true);
    File('${setAsideAttachments.path}/old.jpg').writeAsStringSync('plaintext');
    sessionStore.writeAsStringSync('sessions');
    databaseFile.parent.createSync(recursive: true);
    databaseFile.writeAsStringSync('ciphertext');
    probe.data = true;
  }

  AccountStorageWipe get storageWipe => AccountStorageWipe(
        storage: storage,
        documentsDirectory: () async => docs,
        deleteIdentity: () async {
          if (identityStepFails) throw StateError('keychain refused');
          erasures++;
          await identity.deleteIdentity();
        },
        purgeTemporaryFiles: () async {},
        cancelNotifications: () async => notificationCancels++,
        deleteMessagingToken: () async {},
      );

  ProviderContainer container() {
    final c = ProviderContainer(overrides: [
      secureStorageProvider.overrideWithValue(storage),
      identityManagerProvider.overrideWithValue(identity),
      authServiceProvider.overrideWithValue(auth),
      tokenManagerProvider.overrideWithValue(_Tokens(storage)),
      signalSessionManagerProvider.overrideWithValue(session),
      apiClientProvider.overrideWithValue(api),
      socketManagerProvider.overrideWithValue(socket),
      callKitManagerProvider.overrideWithValue(callKit),
      snowDatabaseProvider.overrideWithValue(SnowDatabase(NativeDatabase.memory())),
      accountStorageWipeProvider.overrideWithValue(storageWipe),
      accountDataProbeProvider.overrideWithValue(probe),
      passcodeStoreProvider.overrideWithValue(PasscodeStore(storage)),
      onboardingProvider.overrideWith((ref) => OnboardingNotifier(ref, restartApp: () {
            restarts++;
            return true;
          })),
    ]);
    addTearDown(c.dispose);
    return c;
  }

  bool restart() {
    restarts++;
    return true;
  }

  /// Only the device-level keys are left (and nothing of the files).
  void expectErased() {
    expect(storage.data, _deviceLevel, reason: 'every account-level key gone, the device-level ones kept');
    expect(attachments.existsSync() && attachments.listSync().isNotEmpty, isFalse);
    expect(setAsideAttachments.existsSync() && setAsideAttachments.listSync().isNotEmpty, isFalse);
    expect(sessionStore.existsSync(), isFalse);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  // Each container has its own in-memory database.
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  const paths = MethodChannel('plugins.flutter.io/path_provider');
  late Directory docs;
  late _Phone phone;

  setUp(() {
    docs = Directory.systemTemp.createTempSync('account_switch_docs');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(paths, (_) async => docs.path);
    phone = _Phone(docs);
  });
  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(paths, null);
    docs.deleteSync(recursive: true);
    // Nothing a case handed over or left on screen is the next case's.
    takeOnboardingResume(_accountA);
    takeOnboardingResume(_accountB);
    takeOnboardingStart();
    accountWipeIncomplete.value = null;
  });

  group('§4.3 the decision, first matching row', () {
    const restore = AccountSwitchIntent.restore;
    const signUp = AccountSwitchIntent.signUp;
    const org = AccountSwitchIntent.orgEnroll;

    test('row 1: no owner, no identity, no data — a new device (any intent)', () {
      for (final intent in AccountSwitchIntent.values) {
        expect(
            decideAccountSwitch(
                intent: intent, restoring: intent == restore ? _accountB : null, hasData: false),
            AccountSwitchVerdict.newDevice);
      }
    });

    test('row 2: restore X onto owner X, or no owner and identity X — the same account', () {
      expect(decideAccountSwitch(intent: restore, restoring: _accountA, owner: _accountA, hasData: true),
          AccountSwitchVerdict.sameAccount);
      expect(decideAccountSwitch(intent: restore, restoring: _accountA, identity: _accountA, hasData: true),
          AccountSwitchVerdict.sameAccount);
      expect(
          decideAccountSwitch(
              intent: restore, restoring: _accountA, owner: _accountA, identity: _accountB, hasData: true),
          AccountSwitchVerdict.sameAccount,
          reason: 'the owner decides before the identity');
    });

    test('row 3: restore X onto owner Y, or no owner and identity Y — another account', () {
      expect(decideAccountSwitch(intent: restore, restoring: _accountB, owner: _accountA, hasData: false),
          AccountSwitchVerdict.otherAccount);
      expect(decideAccountSwitch(intent: restore, restoring: _accountB, identity: _accountA, hasData: false),
          AccountSwitchVerdict.otherAccount);
    });

    test('row 4: restore with no owner, no identity, but data — whose is unknown: another account', () {
      expect(decideAccountSwitch(intent: restore, restoring: _accountB, hasData: true),
          AccountSwitchVerdict.otherAccount);
    });

    test('row 5: sign-up or enrolment with an unfinished sign-up\'s identity — it is used again', () {
      for (final intent in [signUp, org]) {
        expect(
            decideAccountSwitch(
                intent: intent, identity: _accountA, owner: _accountA, hasData: true, signupPending: true),
            AccountSwitchVerdict.reuseIdentity);
      }
    });

    test('row 5b: sign-up or enrolment with a restored or finished account\'s identity — another account', () {
      for (final intent in [signUp, org]) {
        expect(decideAccountSwitch(intent: intent, identity: _accountA, owner: _accountA, hasData: true),
            AccountSwitchVerdict.otherAccount);
        expect(decideAccountSwitch(intent: intent, identity: _accountA, hasData: false),
            AccountSwitchVerdict.otherAccount);
      }
    });

    test('row 6: sign-up or enrolment with no identity but an owner or data — another account', () {
      for (final intent in [signUp, org]) {
        expect(decideAccountSwitch(intent: intent, owner: _accountA, hasData: false),
            AccountSwitchVerdict.otherAccount);
        expect(decideAccountSwitch(intent: intent, hasData: true), AccountSwitchVerdict.otherAccount);
      }
    });
  });

  test('IdentityManager.snowIdForRecoveryPhrase: the account a restore writes, nothing stored', () async {
    final storage = InMemorySecureStorage();
    final manager = IdentityManager(storage);
    final phrase = KeyDerivation.generateMnemonic();
    final snowId = await manager.snowIdForRecoveryPhrase(phrase);
    expect(storage.data, isEmpty, reason: 'no key kept while the confirmation shows (§11 L9)');
    expect(await manager.restoreIdentity(phrase), snowId);
    expect(() => manager.snowIdForRecoveryPhrase(List.filled(24, 'abandon')), throwsArgumentError);
  });

  group('checkAccountSwitch', () {
    test('Cancel changes nothing', () async {
      await phone.holdAccountA();
      final before = Map<String, String>.of(phone.storage.data);
      final c = phone.container();
      var asked = 0;
      final outcome = await checkAccountSwitch(c,
          intent: AccountSwitchIntent.restore, phrase: _phraseB, confirm: () async {
        asked++;
        return false;
      }, restart: phone.restart);
      expect(outcome, AccountGateOutcome.cancelled);
      expect(asked, 1);
      expect(phone.storage.data, before);
      expect(phone.sessionStore.existsSync(), isTrue);
      expect(phone.attachments.listSync(), isNotEmpty);
      expect(phone.identity.restores, 0);
      expect(phone.restarts, 0);
      expect(phone.socket.disconnects, 0, reason: 'no service was stopped');
    });

    test('restore of another account, confirmed: A erased, then B written, owned and handed over', () async {
      await phone.holdAccountA();
      final c = phone.container();
      final lock = c.read(appLockProvider.notifier)
        ..decideAtStartup(hasPasscode: true) // A's start-up
        ..unlock();
      final outcome = await checkAccountSwitch(c,
          intent: AccountSwitchIntent.restore, phrase: _phraseB, confirm: () async => true, restart: phone.restart);
      expect(outcome, AccountGateOutcome.switching);
      expect(phone.restarts, 1, reason: 'always restarted (§4.4 step 9)');
      expect(phone.callKit.closes, 1);
      expect(phone.socket.disconnects, 1);
      expect(phone.session.stops, 1);
      expect(phone.notificationCancels, 1);
      expect(phone.identity.restores, 1);
      expect(await phone.identity.getSnowChatId(), _accountB);
      expect(await DeviceDataOwner.read(phone.storage), _accountB);
      expect(await RestorePending.isMarked(phone.storage), isTrue, reason: 'DR-4 until B logs in');
      expect(await AccountStorageWipe.isPending(phone.storage), isFalse);
      for (final key in _deviceLevel.keys) {
        expect(phone.storage.data[key], _deviceLevel[key], reason: 'device-level key kept');
      }
      for (final key in [PasscodeStore.recordKey, 'display_name', 'identity_vouched:$_peer', 'device_id',
        'voip_policy_acknowledged', DatabaseKeyManager.keyName]) {
        expect(phone.storage.data.containsKey(key), isFalse, reason: 'A\'s key erased');
      }
      expect(phone.attachments.listSync(), isEmpty);
      expect(phone.sessionStore.existsSync(), isFalse);
      lock.wentToBackground(delay: Duration.zero);
      expect(c.read(appLockProvider).locked, isFalse, reason: 'A\'s passcode went with it');
      expect(takeOnboardingResume(_accountB)?.kind, OnboardingResumeKind.restore);
    });

    test('another account with no data: erased without asking (AS-9)', () async {
      phone.storage.data[deviceDataOwnerStorageKey] = _accountA;
      phone.storage.data['device_id'] = 'device-a';
      var asked = 0;
      final c = phone.container();
      final outcome = await checkAccountSwitch(c, intent: AccountSwitchIntent.signUp, confirm: () async {
        asked++;
        return false;
      }, restart: phone.restart);
      expect(outcome, AccountGateOutcome.switching);
      expect(asked, 0);
      phone.expectErased();
      expect(takeOnboardingStart()?.kind, OnboardingResumeKind.startSignUp);
    });

    test('enrolment with data and no identity: asked, erased, started after the restart', () async {
      await phone.holdAccountA();
      await phone.identity.deleteIdentity();
      final c = phone.container();
      expect(
          await checkAccountSwitch(c,
              intent: AccountSwitchIntent.orgEnroll, confirm: () async => true, restart: phone.restart),
          AccountGateOutcome.switching);
      phone.expectErased();
      expect(takeOnboardingStart()?.kind, OnboardingResumeKind.startOrgEnroll);
    });

    test('the same account, a new device, an identity to reuse: go on, nothing erased', () async {
      await phone.holdAccountA();
      final c = phone.container();
      Future<bool> never() async => fail('not asked');
      expect(
          await checkAccountSwitch(c,
              intent: AccountSwitchIntent.restore, phrase: _phraseA, confirm: never, restart: phone.restart),
          AccountGateOutcome.proceed);
      // An unfinished sign-up of this identity: Create takes it up.
      await SignupPending.mark(phone.storage);
      expect(
          await checkAccountSwitch(c,
              intent: AccountSwitchIntent.signUp, confirm: never, restart: phone.restart),
          AccountGateOutcome.proceed);
      await SignupPending.clear(phone.storage);
      expect(phone.storage.data[PasscodeStore.recordKey], 'record');

      final fresh = _Phone(Directory.systemTemp.createTempSync('account_switch_fresh'));
      addTearDown(() => fresh.docs.deleteSync(recursive: true));
      final fc = fresh.container();
      expect(
          await checkAccountSwitch(fc,
              intent: AccountSwitchIntent.restore, phrase: _phraseB, confirm: never, restart: fresh.restart),
          AccountGateOutcome.proceed);
      expect(phone.restarts + fresh.restarts, 0);
    });

    test('a restored account, Back to Welcome, Create: asked, erased, a new sign-up after the restart', () async {
      // 2026-12-20, iPad: Create used the restored identity again — it logged
      // in to that account and renamed it. Without the sign-up mark the
      // identity is a finished account's: another account.
      await phone.holdAccountA();
      expect(await SignupPending.isMarked(phone.storage), isFalse);
      final c = phone.container();
      var asked = 0;
      expect(
          await checkAccountSwitch(c,
              intent: AccountSwitchIntent.signUp,
              confirm: () async {
                asked++;
                return true;
              },
              restart: phone.restart),
          AccountGateOutcome.switching);
      expect(asked, 1);
      phone.expectErased();
      expect(takeOnboardingStart()?.kind, OnboardingResumeKind.startSignUp);
    });
  });

  group('the wipe (§4.4)', () {
    test('a failed step: WipeIncomplete — the marker stays, nothing of B, no restart; Try again finishes',
        () async {
      await phone.holdAccountA();
      phone.identityStepFails = true;
      final c = phone.container();
      final lock = c.read(appLockProvider.notifier)
        ..decideAtStartup(hasPasscode: true) // A's start-up
        ..unlock();
      expect(
          await checkAccountSwitch(c,
              intent: AccountSwitchIntent.restore, phrase: _phraseB, confirm: () async => true, restart: phone.restart),
          AccountGateOutcome.switching);
      expect(phone.identity.restores, 0, reason: 'no new identity on an unfinished wipe');
      expect(phone.restarts, 0);
      expect(await AccountStorageWipe.isPending(phone.storage), isTrue);
      expect(accountWipeIncomplete.value, isNotNull, reason: 'the error screen covers the app');
      for (final key in _deviceLevel.keys) {
        expect(phone.storage.data.containsKey(key), isTrue);
      }
      // §11.2 M3: no lock behind a passcode that is gone.
      lock.wentToBackground(delay: Duration.zero);
      lock.cameBack(delay: Duration.zero);
      expect(c.read(appLockProvider).locked, isFalse);

      phone.identityStepFails = false;
      expect(await accountWipeIncomplete.value!.run(), isTrue);
      expect(accountWipeIncomplete.value, isNull);
      expect(phone.identity.restores, 1, reason: 'Try again ran the same continuation');
      expect(phone.restarts, 1);
      expect(await AccountStorageWipe.isPending(phone.storage), isFalse);
      expect(takeOnboardingResume(_accountB)?.kind, OnboardingResumeKind.restore);
    });

    test('two calls: one wipe', () async {
      await phone.holdAccountA();
      final c = phone.container();
      final first = wipeAccountData(c, restart: phone.restart);
      final second = wipeAccountData(c, restart: phone.restart);
      expect(accountWipeRunning, isTrue);
      await Future.wait([first, second]);
      expect(accountWipeRunning, isFalse);
      expect(phone.erasures, 1);
      expect(phone.restarts, 1);
      phone.expectErased();
    });

    test('a dead process: after every step, the next start finishes the wipe before any service', () async {
      // What a death after each step leaves: the marker from step 1, then
      // less and less of A (steps 2–4 erase nothing on the phone).
      final states = <String, Future<void> Function()>{
        'after steps 1-4': () async {},
        'after step 5': () => phone.identity.deleteIdentity(),
        'after step 6': () async {
          await phone.identity.deleteIdentity();
          await phone.storage.delete(DatabaseKeyManager.keyName);
          phone.attachments.deleteSync(recursive: true);
          phone.sessionStore.deleteSync();
          phone.databaseFile.deleteSync();
        },
        'after steps 7-8': () async {
          phone.storage.data.removeWhere((k, _) => !SecureStorageKeys.isDeviceLevel(k));
          phone.attachments.deleteSync(recursive: true);
          phone.sessionStore.deleteSync();
        },
      };
      for (final state in states.entries) {
        phone = _Phone(docs);
        await phone.holdAccountA();
        await AccountStorageWipe.markPending(phone.storage);
        await state.value();

        final next = phone.container();
        expect(await next.read(appStartupProvider.future), AppStartupOutcome.ready, reason: state.key);
        expect(phone.auth.logins, 0, reason: '${state.key}: no login as A');
        expect(phone.socket.disconnects + phone.session.stops + phone.callKit.closes, 0,
            reason: '${state.key}: no service was read and closed');
        expect(next.read(appLockProvider).locked, isFalse, reason: '${state.key}: A\'s passcode does not lock');
        expect(next.read(currentSnowIdProvider), isNull);
        expect(next.read(deviceAccountProvider).identityPresent, isFalse);
        phone.expectErased();

        // B's restore works in that container.
        await next.read(onboardingProvider.notifier).restoreIdentity(_phraseB);
        expect(phone.auth.logins, 1, reason: '${state.key}: B logged in');
        expect(phone.restarts, 0);
        expect(next.read(hostedAccountProvider).id, _accountB);
        expect(await DeviceDataOwner.read(phone.storage), _accountB, reason: 'B owns the data now');
        next.dispose();
      }
    });

    test('a start that cannot finish the wipe shows the error, not Welcome', () async {
      await phone.holdAccountA();
      await AccountStorageWipe.markPending(phone.storage);
      phone.identityStepFails = true;
      final next = phone.container();
      expect(await next.read(appStartupProvider.future), AppStartupOutcome.wipeIncomplete);
      expect(phone.auth.logins, 0);
      expect(await AccountStorageWipe.isPending(phone.storage), isTrue);
    });
  });

  group('the start of an existing phone', () {
    test('the owner is filled in after the DR-4 check', () async {
      await phone.holdAccountA();
      phone.storage.data.remove(deviceDataOwnerStorageKey); // a phone from a build before this one
      phone.auth.known = false; // the login stops at a 404 — start-up goes on
      final c = phone.container();
      expect(await c.read(appStartupProvider.future), AppStartupOutcome.ready);
      expect(await DeviceDataOwner.read(phone.storage), _accountA);
      expect(c.read(deviceAccountProvider).identityPresent, isTrue);
    });

    test('a marked restore is not made the owner — its identity is removed (DR-4)', () async {
      phone.storage.data[deviceDataOwnerStorageKey] = _accountA;
      await phone.identity.restoreIdentity(_phraseB);
      await RestorePending.mark(phone.storage);
      final c = phone.container();
      expect(await c.read(appStartupProvider.future), AppStartupOutcome.ready);
      expect(await DeviceDataOwner.read(phone.storage), _accountA);
      expect(await phone.identity.hasIdentity(), isFalse);
      expect(c.read(deviceAccountProvider).identityPresent, isFalse);
      expect(phone.auth.logins, 0);
    });

    test('a sign-up or enrolment started by the wipe opens Set Up Profile / enrolment', () async {
      for (final (start, route) in [
        (const OnboardingResume.startSignUp(), '/setup-profile'),
        (const OnboardingResume.startOrgEnroll(), '/org-enroll'),
      ]) {
        handOverOnboarding(start);
        final c = phone.container();
        expect(await c.read(appStartupProvider.future), AppStartupOutcome.ready);
        expect(c.read(onboardingResumeProvider)?.kind, start.kind);
        final router = c.read(routerProvider);
        expect(router.routeInformationProvider.value.uri.path, route);
        expect(takeOnboardingStart(), isNull, reason: 'consumed by that start');
        c.dispose();
      }
    });
  });

  group('§4.7 the app lock', () {
    AppLockController lockWith({required bool Function() present}) => AppLockController(
          accountReady: () => false, // not onboarded: Welcome, a 404 start, a sign-up in progress
          accountPresent: present,
        )
          ..decideAtStartup(hasPasscode: true)
          ..unlock();

    bool locksOnReturn(AppLockController lock) {
      lock.wentToBackground(delay: Duration.zero);
      return lock.state.locked;
    }

    test('passcode + data, no identity: locks on return', () {
      const account = DeviceAccount(identityPresent: false, hasAccountData: true);
      expect(locksOnReturn(lockWith(present: () => account.present)), isTrue);
    });

    test('passcode + an identity, no data (a 404 / 403 start): locks on return', () {
      const account = DeviceAccount(identityPresent: true, hasAccountData: false);
      expect(locksOnReturn(lockWith(present: () => account.present)), isTrue);
    });

    test('passcode during a new sign-up (no identity, no data): no lock', () {
      const account = DeviceAccount(identityPresent: false, hasAccountData: false);
      expect(locksOnReturn(lockWith(present: () => account.present)), isFalse);
    });

    test('not known yet counts as present (fail closed)', () {
      expect(const DeviceAccount().present, isTrue);
      expect(const DeviceAccount(identityPresent: false).present, isTrue);
    });
  });

  testWidgets('the restore screen asks before it erases; Cancel: nothing tried, nothing changed', (tester) async {
    await tester.runAsync(phone.holdAccountA);
    final before = Map<String, String>.of(phone.storage.data);
    final c = phone.container();
    await tester.pumpWidget(UncontrolledProviderScope(container: c, child: const MaterialApp(home: RestoreScreen())));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('restore-phrase')), KeyDerivation.generateMnemonic().join(' '));
    await tester.pump();
    await tester.tap(find.text('Restore'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('account_switch_text')), findsOneWidget);
    expect(find.text('Erase and continue'), findsOneWidget);
    await tester.tap(find.byKey(const Key('account_switch_cancel')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('account_switch_text')), findsNothing);
    expect(phone.identity.restores, 0);
    expect(phone.auth.registeredChecks, 0, reason: 'the onboarding\'s restore never ran');
    expect(phone.storage.data, before);
    expect(phone.restarts, 0);
  });

  testWidgets('Welcome → Create on a phone with data and no identity asks first; Cancel stays', (tester) async {
    await tester.runAsync(() async {
      await phone.holdAccountA();
      await phone.identity.deleteIdentity();
    });
    final before = Map<String, String>.of(phone.storage.data);
    final c = phone.container();
    final router = GoRouter(initialLocation: '/welcome', routes: [
      GoRoute(path: '/welcome', builder: (_, _) => const WelcomeScreen()),
      GoRoute(path: '/setup-profile', builder: (_, _) => const Text('setup')),
      GoRoute(path: '/org-enroll', builder: (_, _) => const Text('enroll')),
      GoRoute(path: '/restore', builder: (_, _) => const Text('restore')),
    ]);
    await tester.pumpWidget(UncontrolledProviderScope(container: c, child: MaterialApp.router(routerConfig: router)));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('terms:checkbox')));
    await tester.pump();
    await tester.tap(find.text('Create New Identity'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('account_switch_text')), findsOneWidget);
    await tester.tap(find.byKey(const Key('account_switch_cancel')));
    await tester.pumpAndSettle();
    expect(find.text('setup'), findsNothing);
    // Only the terms agreement (device-level) was written.
    expect(Map.of(phone.storage.data)..remove('terms_agreed_version'),
        Map.of(before)..remove('terms_agreed_version'));
    expect(phone.restarts, 0);
  });

  testWidgets('the error screen: shown over the app while the wipe is incomplete; Try again', (tester) async {
    var tries = 0;
    await tester.pumpWidget(const MaterialApp(home: WipeIncompleteGate(child: Text('app'))));
    expect(find.text('app'), findsOneWidget);
    accountWipeIncomplete.value = WipeRetry(run: () async {
      tries++;
      accountWipeIncomplete.value = null; // what runAccountWipe does on success
      return true;
    });
    await tester.pump();
    expect(find.byKey(const Key('wipe_incomplete_text')), findsOneWidget);
    expect(find.text('app'), findsNothing);
    await tester.tap(find.byKey(const Key('wipe_incomplete_retry')));
    await tester.pumpAndSettle();
    expect(tries, 1);
    expect(find.text('app'), findsOneWidget);
  });
  test('a retry\'s onLeave runs when the retry is dropped, not when it is replaced by one with the same onLeave', () {
    var left = 0;
    void leave() => left++;
    accountWipeIncomplete.value = WipeRetry(run: () async => false, onLeave: leave);
    accountWipeIncomplete.value = WipeRetry(run: () async => false, onLeave: leave); // a Try again that failed again
    expect(left, 0);
    accountWipeIncomplete.value = WipeRetry(run: () async => false); // another wipe's retry
    expect(left, 1);
    accountWipeIncomplete.value = WipeRetry(run: () async => false, onLeave: leave);
    accountWipeIncomplete.value = null;
    expect(left, 2);
  });

  group('code review F1 / F3: the wipe and its Try again outlive the screen that started them', () {
    /// Lets the wipe's file and storage work run (real async) and its timers
    /// fire (fake time) until [done].
    Future<void> waitFor(WidgetTester tester, bool Function() done) async {
      for (var i = 0; i < 200 && !done(); i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 5)));
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(done(), isTrue, reason: 'the wipe did not get there');
      await tester.pump();
    }

    /// A valid phrase of account B (the fake maps every phrase but A's to B).
    String phraseOfB() {
      while (true) {
        final words = KeyDerivation.generateMnemonic();
        if (words.first != 'abandon') return words.join(' ');
      }
    }

    /// The restore screen under the error screen, as in the app
    /// (MaterialApp.builder), its restore of B confirmed — with A's
    /// identity step failing, so the error screen replaces it.
    Future<void> restoreUntilTheErrorScreen(WidgetTester tester) async {
      await tester.runAsync(phone.holdAccountA);
      phone.identityStepFails = true;
      final c = phone.container();
      await tester.pumpWidget(UncontrolledProviderScope(
        container: c,
        child: MaterialApp(
          builder: (_, child) => WipeIncompleteGate(child: child ?? const SizedBox()),
          home: const RestoreScreen(),
        ),
      ));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const ValueKey('restore-phrase')), phraseOfB());
      await tester.pump();
      await tester.tap(find.text('Restore'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('account_switch_erase')));
      await waitFor(tester, () => accountWipeIncomplete.value != null);
      expect(find.byKey(const Key('wipe_incomplete_text')), findsOneWidget);
      expect(find.byType(RestoreScreen), findsNothing, reason: 'the error screen replaced the screen that started it');
      expect(phone.identity.restores, 0);
      expect(await AccountStorageWipe.isPending(phone.storage), isTrue);
    }

    testWidgets('restore screen: Try again finishes the wipe and runs the restore continuation', (tester) async {
      await restoreUntilTheErrorScreen(tester);
      phone.identityStepFails = false;
      await tester.tap(find.byKey(const Key('wipe_incomplete_retry')));
      await waitFor(tester, () => accountWipeIncomplete.value == null);
      expect(find.byKey(const Key('wipe_incomplete_text')), findsNothing);
      expect(phone.identity.restores, 1, reason: 'the continuation ran');
      expect(await phone.identity.getSnowChatId(), _accountB);
      expect(await DeviceDataOwner.read(phone.storage), _accountB);
      expect(await AccountStorageWipe.isPending(phone.storage), isFalse);
      expect(takeOnboardingResume(_accountB)?.kind, OnboardingResumeKind.restore);
    });

    testWidgets("restore screen: the words are dropped when the error screen goes away without the continuation",
        (tester) async {
      await restoreUntilTheErrorScreen(tester);
      final retry = accountWipeIncomplete.value!;
      accountWipeIncomplete.value = null; // the error screen goes away, the wipe unfinished
      await tester.pump();
      phone.identityStepFails = false;
      bool? finished;
      unawaited(retry.run().then((v) => finished = v));
      await waitFor(tester, () => finished != null);
      expect(finished, isTrue, reason: 'the wipe itself still finishes');
      expect(phone.identity.restores, 0, reason: 'no words were left to restore with');
      expect(takeOnboardingResume(_accountB), isNull);
      phone.expectErased();
    });

    testWidgets('"Reset this phone": Try again finishes the wipe', (tester) async {
      await tester.runAsync(phone.holdAccountA);
      phone.identityStepFails = true;
      final c = phone.container();
      deviceReplaced.value = true;
      addTearDown(() => deviceReplaced.value = false);
      await tester.pumpWidget(UncontrolledProviderScope(
        container: c,
        child: MaterialApp(
          builder: (_, child) => WipeIncompleteGate(child: DeviceReplacedGate(child: child ?? const SizedBox())),
          home: const Text('app'),
        ),
      ));
      await tester.pump();
      await tester.tap(find.byKey(const Key('replaced_reset')));
      await tester.pump();
      await tester.tap(find.byKey(const Key('replaced_confirm')));
      await waitFor(tester, () => accountWipeIncomplete.value != null);
      expect(find.byType(DeviceReplacedScreen), findsNothing);
      expect(find.byKey(const Key('wipe_incomplete_text')), findsOneWidget);

      phone.identityStepFails = false;
      await tester.tap(find.byKey(const Key('wipe_incomplete_retry')));
      await waitFor(tester, () => accountWipeIncomplete.value == null);
      expect(find.text('app'), findsOneWidget);
      expect(phone.erasures, 1);
      phone.expectErased();
    });

    test('an unexpected exception after the marker: the error screen, the marker stays (F3)', () async {
      await phone.holdAccountA();
      phone.session.stopThrows = true;
      final c = phone.container();
      expect(await runAccountWipe(c, restart: phone.restart), isFalse);
      expect(accountWipeIncomplete.value, isNotNull, reason: 'the error screen, not an escaped exception');
      expect(await AccountStorageWipe.isPending(phone.storage), isTrue);
      expect(phone.restarts, 0);
      expect(phone.erasures, 0, reason: 'nothing after the failing step ran');

      phone.session.stopThrows = false;
      expect(await accountWipeIncomplete.value!.run(), isTrue);
      expect(accountWipeIncomplete.value, isNull);
      expect(phone.restarts, 1);
      phone.expectErased();
    });

    testWidgets('a root restart while the error screen shows: Try again runs on the root container mounted now '
        '(re-review R2-2)', (tester) async {
      await tester.runAsync(phone.holdAccountA);
      phone.identityStepFails = true;
      Widget app(ProviderContainer c) => UncontrolledProviderScope(
            key: ObjectKey(c),
            container: c,
            child: RootContainerScope(
              child: MaterialApp(
                builder: (_, child) => WipeIncompleteGate(child: child ?? const SizedBox()),
                home: const Text('app'),
              ),
            ),
          );
      final first = phone.container();
      await tester.pumpWidget(app(first));
      expect(rootProviderContainer(), same(first));
      AccountGateOutcome? outcome;
      unawaited(checkAccountSwitch(first,
              intent: AccountSwitchIntent.restore,
              phrase: _phraseB,
              confirm: () async => true,
              restart: phone.restart)
          .then((o) => outcome = o));
      await waitFor(tester, () => outcome != null);
      expect(outcome, AccountGateOutcome.switching);
      expect(find.byKey(const Key('wipe_incomplete_text')), findsOneWidget);

      // The root restarts (a new container, the first one disposed) while the
      // error screen shows: the screen stays — it is process-wide.
      final second = phone.container();
      await tester.pumpWidget(app(second));
      first.dispose();
      await tester.pump();
      expect(rootProviderContainer(), same(second));
      expect(find.byKey(const Key('wipe_incomplete_text')), findsOneWidget);

      phone.identityStepFails = false;
      await tester.tap(find.byKey(const Key('wipe_incomplete_retry')));
      await waitFor(tester, () => accountWipeIncomplete.value == null);
      expect(phone.erasures, 1);
      expect(phone.restarts, 1);
      expect(phone.identity.restores, 1, reason: 'the continuation ran, on the container the wipe ran on');
      expect(await DeviceDataOwner.read(phone.storage), _accountB);
      expect(await AccountStorageWipe.isPending(phone.storage), isFalse);
      expect(takeOnboardingResume(_accountB)?.kind, OnboardingResumeKind.restore);
    });

    testWidgets('the root container record follows the mounted scope and clears with it', (tester) async {
      final c = phone.container();
      await tester.pumpWidget(UncontrolledProviderScope(container: c, child: const RootContainerScope(child: SizedBox())));
      expect(rootProviderContainer(), same(c));
      await tester.pumpWidget(const SizedBox());
      expect(rootProviderContainer(), isNull);
    });

    test('a start-up that finishes the wipe clears the stored Try again (re-review R2-2)', () async {
      await phone.holdAccountA();
      phone.identityStepFails = true;
      final c = phone.container();
      expect(await runAccountWipe(c, restart: phone.restart), isFalse);
      expect(accountWipeIncomplete.value, isNotNull);

      phone.identityStepFails = false;
      final next = phone.container();
      expect(await next.read(appStartupProvider.future), AppStartupOutcome.ready);
      expect(accountWipeIncomplete.value, isNull, reason: 'nothing is left for Try again to do');
      expect(phone.auth.logins, 0);
      phone.expectErased();
    });

    test('a storage that cannot be read before the marker: the error screen, nothing escapes (re-review N4)', () async {
      final c = ProviderContainer(overrides: [
        secureStorageProvider.overrideWith((ref) => throw StateError('unavailable')),
      ]);
      addTearDown(c.dispose);
      expect(await runAccountWipe(c, restart: phone.restart), isFalse);
      expect(accountWipeIncomplete.value, isNotNull);
      expect(phone.restarts, 0);
    });

    testWidgets('"Reset this phone" that fails before the marker: the error screen, no spinner left (re-review N4)',
        (tester) async {
      final c = ProviderContainer(overrides: [
        secureStorageProvider.overrideWith((ref) => throw StateError('unavailable')),
      ]);
      addTearDown(c.dispose);
      deviceReplaced.value = true;
      addTearDown(() => deviceReplaced.value = false);
      await tester.pumpWidget(UncontrolledProviderScope(
        container: c,
        child: MaterialApp(
          builder: (_, child) => WipeIncompleteGate(child: DeviceReplacedGate(child: child ?? const SizedBox())),
          home: const Text('app'),
        ),
      ));
      await tester.pump();
      await tester.tap(find.byKey(const Key('replaced_reset')));
      await tester.pump();
      await tester.tap(find.byKey(const Key('replaced_confirm')));
      await waitFor(tester, () => accountWipeIncomplete.value != null);
      expect(find.byKey(const Key('wipe_incomplete_text')), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(tester.widget<ElevatedButton>(find.byKey(const Key('wipe_incomplete_retry'))).onPressed, isNotNull);
    });
  });
}
