/// @file        onboarding_provider.dart
/// @description Onboarding state-management Provider — manages identity creation, restore, server registration, authentication, prekey upload, and mnemonic backup/verification steps.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-03-29
/// @lastUpdated 2026-12-22 (the old session store goes through OldSignalStore, temporary files too). Earlier 2026-12-22 (the old session store goes through OldSignalStore, temporary files too). Earlier 2026-12-20 (the unfinished sign-up mark (SignupPending, the QA-26 key) is written before the sign-up
///              creates its identity, so the Welcome decision can tell this sign-up's identity from a restored or
///              finished account's). Earlier 2026-12-20 (account-switch isolation §4.1 / §4.7: an identity hosted here is recorded as the owner of
///              this phone's data (DeviceDataOwner, awaited) and as present for the app lock; the decision about
///              another account's data is taken at Welcome before any of this runs — account_switch.dart).
///              Earlier 2026-12-19 (device test P4, review round 7 — one provider container hosts one account for its whole
///              life: as soon as a restore or sign-up has written an identity of another account than the
///              container's (hostedAccountProvider), the container's calls are closed with nothing sent and it
///              restarts BEFORE anything of the new account runs in it (_hostIdentity → restartForAccountChange);
///              the new account's registration check, login, token, prekeys and call notifier run only in the new
///              container, where the onboarding continues (resumeRestore; a sign-up's screen runs createIdentity
///              again on the identity on the device). A fresh install's first sign-up / restore and the same account
///              do not restart. The late close-and-restart at completion (_completeAfterAccountChange) is gone.
///              Review 6, R6-1 (b): the first account-change restart). Earlier 2026-12-14 (DR-4, security delta review 2026-12-13: a restore marks the identity it writes as not
///              logged in yet (RestorePending) until its first login succeeds. A login that fails for any reason —
///              not only "already logged in" — takes the identity off this device again (it went on to Set Up
///              Profile as a new account before); a 403 in registerAndAuthenticate does too; createIdentity()
///              removes a marked identity and makes a new one instead of reusing it (it showed the restored
///              account's recovery phrase as a new one and logged in to it); app start removes it as well).
///              Earlier 2026-12-11 (QA-4: the "account in use" text names what the user can do — reset the other phone, or try again when it is offline (there is no Log out); QA-30: a restore that stops after it wrote the identity (the account is in use on
///              another device — 403 — or any later failure) takes the identity off this device again: "Create New
///              Identity" reused it and tried to log in to that other account. QA-26: the prekey upload has no time limit of its own — making 100 keys on a slow
///              phone took longer than the 30 s that covered it, sign-up said it failed and the upload
///              finished afterwards; only network errors and an upload that did not run are retried, and
///              uploadPreKeys() saying "not sent" is a failure. Errors have a kind (OnboardingErrorKind):
///              the screen offers "Try again" for one that may pass next time. A new account is
///              remembered (signupNewAccountKey) until its contact backup is written, so a retry the
///              server answers "already exists" is still a new account — no false "No backup found").
///              Earlier 2026-12-09 (an organisation's refused or missing enrolment is told as such in createIdentity()
///              and registerAndAuthenticate() — stage 3-2). Earlier 2026-12-07 (setProfile keeps the name the server answers for PUT /users/profile — as stored,
///              not as typed; a name claimed at registration is set from this account's own name
///              certificate — NameCertService.onOwnName; design 2026-12-07-nickname-rename-notice-alias
///              §2.2). Earlier 2026-12-06 (SC-60: _joinPendingInvite is gone — it read a 'pending_invite_code' key no
///              code writes, posted to a path the server does not have (/invite/<code>/join, the route
///              is /channels/invite/<code>/join) and logged the code; an invite link that arrives
///              before onboarding waits in the navigation queue and opens the invite preview after it).
///              Earlier 2026-12-01 (SC-37: setProfile tells the app lock a passcode is set — no
///              isLockedProvider). Earlier 2026-11-27 (wallet removed: sign-up, restore and register derive and register no
///              wallet — _deriveAndRegisterWallet / _deriveWalletLocally are gone). Earlier 2026-11-23 (no display name in a log line). Earlier 2026-11-22 (no account or conversation id in a log line — logRef). Earlier 2026-11-22 (setProfile: a nickname the server took drops this account's cached
///              name certificate — NameCertService.invalidateOwn). Earlier 2026-11-22 (friend graph off the server: sign-up never overwrites an identity on this
///              device — createIdentity() reuses the one an earlier attempt made (IdentityManager
///              refuses to overwrite) and an account the server already knows goes on to log in;
///              a new account writes its empty contact backup (ContactBackup.markNewAccount); the
///              restore reads its own name with POST /users/resolve). Earlier 2026-11-22 (a build with the wallet compiled out (AppConfig.enableWallet false) derives no wallet at sign-up or restore — no POST /wallet, no balance, price or token-list lookups (Solana RPC, CoinGecko, Jupiter: each told a third party this device's IP); _completeOnboarding logs neither the snowId nor a stack trace. Also: setProfile stores the passcode of a chosen kind through PasscodeStore —
///              salted Argon2id instead of an unsalted SHA-256). Earlier 2026-08-04 (setProfile now reflects the new nickname into currentDisplayNameProvider immediately, so a create-identity flow following an in-session reset shows the correct name without a cold start). Earlier 2026-04-26 (header English translation)
///
/// @functions
///  - OnboardingStep: onboarding-step enum (welcome, setupProfile, creating, backupPhrase, verifyPhrase, complete)
///  - OnboardingState: onboarding state data class (incl. displayName, pin)
///  - OnboardingNotifier: StateNotifier managing onboarding state
///  - onboardingProvider: StateNotifierProvider exposing onboarding state
///  - setProfile(nickname, kind, passcode): set the nickname and the app passcode (PasscodeStore)
///  - createIdentity(): create new identity, server register, authenticate, upload prekeys
///  - restoreIdentity(): restore identity from mnemonic, authenticate, upload prekeys
///  - proceedToVerify(): advance to verification step
///  - completeVerification(): finish verification and complete onboarding
///  - resumeRestore(): review 7 — the restore continues in the container restarted for its identity
///  - _restoreLogin(snowId, words, undo): the restore's registration check, login, name and prekeys
///  - _hostIdentity(snowId, resume): review 7 — host the identity here (recorded as the data's owner, §4.1), or
///    restart the container for it first
///  - _uploadPreKeysWithRetry(): upload prekeys (3 attempts on network errors; no time limit on making the keys)
///  - OnboardingErrorKind: what the user can do about an error (try again, change the nickname, nothing here)
///  - _restoreLoginFailure(e) / _restoreLoginFailureKind(e): DR-4 — the words and the kind of a restore whose login failed
///  - _undoUnfinishedRestore(): DR-4 — remove a restore's identity that never logged in (RestorePending)

import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';
import '../../app/device_account.dart' show deviceAccountProvider;
import '../../app/app_reset.dart' show OnboardingResume, OnboardingResumeKind, restartForAccountChange;
import '../../app/restart_widget.dart';
import '../../app/providers.dart';
import '../../core/security/app_lock.dart';
import '../../core/network/api_endpoints.dart';
import '../../core/security/passcode.dart';
import '../../core/diagnostics/log_ref.dart';
import '../../core/org/org_enrollment.dart';
import '../../core/crypto/old_signal_store.dart';
import '../../core/crypto/restore_pending.dart';
import '../../core/errors/device_failure.dart';
import '../../core/storage/device_data_owner.dart';
import '../../core/network/account_suspension.dart';
import 'signup_pending.dart';

// --- Onboarding state ---

/// What the user can do about an onboarding error.
enum OnboardingErrorKind {
  /// May pass when tried again (network, server, key registration).
  retry,

  /// The nickname is taken: choose another.
  nickname,

  /// Trying again changes nothing (an organisation refused the enrolment,
  /// another device holds the account, no recovery phrase on this device).
  stop,
}

/// The prekey upload did not succeed after its attempts (QA-26).
class PreKeyUploadFailed implements Exception {
  const PreKeyUploadFailed(this.reason);
  final String reason;
  @override
  String toString() => 'PreKeyUploadFailed: $reason';
}

enum OnboardingStep {
  welcome,
  setupProfile,
  creating,
  backupPhrase,
  verifyPhrase,
  complete,
}

class OnboardingState {
  final OnboardingStep step;
  final List<String>? mnemonic;
  final String? snowChatId;
  final String? displayName;
  final bool isLoading;
  final String? error;

  /// What the user can do about [error] (null when there is none).
  final OnboardingErrorKind? errorKind;

  /// True if restore created a new user on server (needs nickname setup).
  final bool isNewUserFromRestore;

  /// Review round 7: the identity written is another account than this
  /// provider container's — the container's calls close and it restarts; the
  /// screens that started the step do nothing more (the onboarding goes on in
  /// the new container).
  final bool restarting;

  const OnboardingState({
    this.step = OnboardingStep.welcome,
    this.mnemonic,
    this.snowChatId,
    this.displayName,
    this.isLoading = false,
    this.error,
    this.errorKind,
    this.isNewUserFromRestore = false,
    this.restarting = false,
  });

  OnboardingState copyWith({
    OnboardingStep? step,
    List<String>? mnemonic,
    String? snowChatId,
    String? displayName,
    bool? isLoading,
    String? error,
    OnboardingErrorKind? errorKind,
    bool? isNewUserFromRestore,
    bool? restarting,
  }) {
    return OnboardingState(
      step: step ?? this.step,
      mnemonic: mnemonic ?? this.mnemonic,
      snowChatId: snowChatId ?? this.snowChatId,
      displayName: displayName ?? this.displayName,
      isLoading: isLoading ?? this.isLoading,
      error: error,
      // Like [error], cleared unless given — and only kept with an error.
      errorKind: error == null ? null : (errorKind ?? OnboardingErrorKind.retry),
      isNewUserFromRestore:
          isNewUserFromRestore ?? this.isNewUserFromRestore,
      restarting: restarting ?? this.restarting,
    );
  }
}

/// Review round 7: where the identity a sign-up or restore wrote is served.
enum _Hosting {
  /// By this provider container (it hosted none yet, or this one).
  here,

  /// By a new container: this one restarted for it.
  restarted,

  /// Nowhere: the restart did not run.
  failed,
}

class OnboardingNotifier extends StateNotifier<OnboardingState> {
  final Ref _ref;

  /// [restartApp]: restarts the root provider container (review round 7 —
  /// another account's identity is served by a new container);
  /// RestartWidget.restartRoot unless a test gives its own. A sign-up handed
  /// over by such a restart (onboardingResumeProvider) starts with its
  /// nickname.
  OnboardingNotifier(
    this._ref, {
    Duration uploadRetryStep = const Duration(seconds: 2),
    bool Function()? restartApp,
  })  : _uploadRetryStep = uploadRetryStep,
        _restartApp = restartApp ?? RestartWidget.restartRoot,
        super(OnboardingState(displayName: _ref.read(onboardingResumeProvider)?.displayName));

  /// Restarts the root provider container (see the constructor).
  final bool Function() _restartApp;

  /// The wait before upload attempt n + 1 is n times this.
  final Duration _uploadRetryStep;

  /// Store the nickname and the app passcode ([kind], salted Argon2id —
  /// PasscodeStore; never the passcode itself), and keep displayName in
  /// state for use during identity creation.
  Future<void> setProfile({
    required String nickname,
    required PasscodeKind kind,
    required String passcode,
  }) async {
    final secureStorage = _ref.read(secureStorageProvider);

    await _ref.read(passcodeStoreProvider).set(kind, passcode);
    await secureStorage.storeDisplayName(nickname);
    // Reflect the new nickname into the in-memory provider immediately.
    // currentDisplayNameProvider is otherwise only hydrated from secure storage
    // at app startup, so without this a create-identity flow that follows an
    // in-session reset (no cold start) would keep showing the stale value.
    _ref.read(currentDisplayNameProvider.notifier).state = nickname;
    // Phase 8.7 round 5: PIN is now on disk → router can stop redirecting
    // to /setup-profile and let the user reach /chat. The app lock knows a
    // passcode is set now (it locks on the next return from the background
    // and every cold start — SC-37).
    _ref.read(appLockProvider.notifier).passcodeChanged(hasPasscode: true);
    _ref.read(requiresPinSetupProvider.notifier).state = false;

    // Update server with displayName (for restore→new user or normal signup)
    try {
      final token = _ref.read(authTokenProvider);
      if (token != null) {
        final apiClient = _ref.read(apiClientProvider);
        final res = await apiClient.put('/users/profile', data: {
          'displayName': nickname,
        });
        // A certificate cached under the old name is not carried any more.
        await _ref.read(nameCertServiceProvider).invalidateOwn();
        // The name as the server stored it is the one this device shows.
        final data = res.data;
        final stored = data is Map ? data['displayName'] : null;
        if (stored is String && stored.isNotEmpty && stored != nickname) {
          await secureStorage.storeDisplayName(stored);
          _ref.read(currentDisplayNameProvider.notifier).state = stored;
        }
      }
    } catch (e) {
      debugPrint('[Onboarding] Server profile update failed: $e');
    }

    state = state.copyWith(
      displayName: nickname,
      step: OnboardingStep.setupProfile,
    );
  }

  /// Delete the session store file a build up to 1031 left without its account.
  /// (What the database holds of another identity goes when this one is made —
  /// SignalProtocolService.bindIdentity.)
  Future<void> _deleteStaleSessionStore() async {
    try {
      final docs = await getApplicationDocumentsDirectory();
      await OldSignalStore(
        path: () async => '${docs.path}/${OldSignalStore.fileName}',
        identityPrivateKey: () async => null,
      ).deleteFiles();
    } catch (e) {
      debugPrint('[Onboarding] old session store not deleted: ${errorLabel(e)}');
    }
  }

  /// Stage 3-2: an organisation build signs up only with an enrolment kept on this device.
  static const String _enrollmentRequired =
      'Joining this organisation needs an invite from your administrator. Go back and scan it.';

  /// Create a new identity, register with the server, and authenticate.
  Future<void> createIdentity({String? displayName}) async {
    debugPrint('[Onboarding] createIdentity called, '
        'hasDisplayName=${displayName != null || state.displayName != null}');
    state = state.copyWith(isLoading: true, error: null);

    try {
      // Clear any leftover session data before fresh onboarding
      await _deleteStaleSessionStore();

      final identityManager = _ref.read(identityManagerProvider);
      final authService = _ref.read(authServiceProvider);

      // DR-4: an identity a restore wrote and never logged in with is not
      // this device's account — it is removed, never reused (its recovery
      // phrase would be shown as a new one, and its account logged in to).
      final storage = _ref.read(secureStorageProvider);
      if (await RestorePending.isMarked(storage)) {
        debugPrint('[Onboarding] unfinished restore on this device — its identity is removed');
        await identityManager.deleteIdentity();
        await RestorePending.clear(storage);
        _ref.read(deviceAccountProvider.notifier).setIdentityPresent(false);
      }

      // Step 1: Generate identity (BIP39 mnemonic + Ed25519 keypair) — only
      // when this device holds none. An identity already here is an earlier
      // attempt of this sign-up (stopped at a taken nickname or a network
      // failure — the Welcome decision lets nothing else through, SignupPending)
      // and is used as it is: its seed is never overwritten
      // (IdentityManager.createIdentity refuses).
      final hadIdentity = await identityManager.hasIdentity();
      final List<String> mnemonic;
      if (hadIdentity) {
        final stored = await identityManager.getMnemonic();
        if (stored == null) {
          state = state.copyWith(
            isLoading: false,
            error: 'This device holds an account without its recovery phrase. '
                'Restore it instead.',
            errorKind: OnboardingErrorKind.stop,
          );
          return;
        }
        mnemonic = stored;
      } else {
        // Marked before the identity exists: a sign-up stopped from here on
        // is taken up again by the next Create, never treated as a finished
        // account (a mark with no identity means nothing).
        await _rememberNewAccount();
        mnemonic = await identityManager.createIdentity();
      }
      final snowId = await identityManager.getSnowChatId();
      if (snowId == null) {
        state = state.copyWith(
          isLoading: false,
          error: 'This device\'s account could not be read. Try again.',
          errorKind: OnboardingErrorKind.retry,
        );
        return;
      }

      debugPrint('[Onboarding] Identity ready (existing=$hadIdentity)');

      // Review round 7: another account than this container's — the container
      // restarts before anything of it runs here (its registration, login and
      // keys run in the new one, where this screen opens again).
      final name = displayName ?? state.displayName;
      switch (await _hostIdentity(snowId, OnboardingResume.signUp(snowId, displayName: name))) {
        case _Hosting.here:
          break;
        case _Hosting.restarted:
        case _Hosting.failed:
          return;
      }
      // A sign-up handed over by a restart goes on here: nothing left to hand over.
      _ref.read(onboardingResumeProvider.notifier).state = null;

      // Step 2: Register with the server (use provided displayName or state)
      var newAccount = true;
      try {
        await authService.register(displayName: name);
        await _rememberNewAccount();
        debugPrint('[Onboarding] Server registration successful');
      } on OrgEnrollmentRefused catch (e) {
        state = state.copyWith(
            isLoading: false, error: e.message, errorKind: OnboardingErrorKind.stop);
        return;
      } on OrgEnrollmentRequired {
        state = state.copyWith(
            isLoading: false,
            error: _enrollmentRequired,
            errorKind: OnboardingErrorKind.stop);
        return;
      } catch (e) {
        // Extract error message from DioException response body
        String errMsg = e.toString().toLowerCase();
        if (e is DioException && e.response?.data != null) {
          errMsg = e.response!.data.toString().toLowerCase();
        }
        if (hadIdentity && errMsg.contains('already exists')) {
          // The identity on this device is an account the server knows:
          // log in with it (never a new one in its place). It is still a new
          // account when an earlier attempt on this device registered it and
          // stopped before its contact backup was written (QA-26).
          newAccount = await _isRememberedNewAccount();
          debugPrint('[Onboarding] Account exists, proceeding to auth '
              '(new account: $newAccount)');
        } else if (errMsg.contains('nickname') || errMsg.contains('already taken') ||
            errMsg.contains('displayname') || errMsg.contains('duplicate')) {
          state = state.copyWith(
            isLoading: false,
            error: 'This nickname is already taken. Please choose a different one.',
            errorKind: OnboardingErrorKind.nickname,
          );
          return;
        } else {
          debugPrint('[Onboarding] Server registration failed: $e');
          state = state.copyWith(
            isLoading: false,
            error: 'Registration failed. Check your connection and try again.',
            errorKind: OnboardingErrorKind.retry,
          );
          return;
        }
      }

      // Step 3: Authenticate (challenge-response) to get JWT pair
      try {
        final snap = await authService.authenticate();
        await _ref.read(tokenManagerProvider).setFromLogin(snap);
        debugPrint('[Onboarding] Authentication successful');

        // Step 4: Upload initial E2EE pre-key bundle to the server.
        // This must happen after auth so the API call is authenticated.
        // Phase 8.7 round 4: _uploadPreKeysWithRetry now throws StateError
        // on final failure. We MUST surface that to the user — letting
        // onboarding finish with a placeholder identity (the previous
        // 'will retry later' path) is what created the CCC bug.
        await _uploadPreKeysWithRetry();

        // Step 5: A new account writes its empty contact backup now (the
        // server learns a backup exists at sign-up, not with the first
        // contact). An existing account restores from its backup instead.
        if (newAccount) {
          await _ref.read(contactBackupProvider).markNewAccount();
        }
        await _forgetNewAccount();
      } on PreKeyUploadFailed catch (e) {
        // PreKey upload exhausted its attempts — placeholder identity would
        // remain on the server, breaking E2EE. Stop the flow and show a real
        // error; "Try again" runs createIdentity() again with the same
        // identity (the server already knows it: it logs in and uploads).
        debugPrint('[Onboarding] PreKey upload fatal: $e');
        state = state.copyWith(
          isLoading: false,
          error: 'Could not register encryption keys with the server. '
              'Please check your connection and try again.',
          errorKind: OnboardingErrorKind.retry,
        );
        return;
      } catch (e) {
        debugPrint('[Onboarding] Authentication failed: $e');
        state = state.copyWith(
          isLoading: false,
          error: 'Authentication failed. Please try again.',
          errorKind: OnboardingErrorKind.retry,
        );
        return;
      }

      state = state.copyWith(
        step: OnboardingStep.backupPhrase,
        mnemonic: mnemonic,
        snowChatId: snowId,
        isLoading: false,
      );
    } catch (e) {
      state = state.copyWith(
        isLoading: false,
        error: 'Failed to create identity: $e',
        errorKind: OnboardingErrorKind.retry,
      );
    }
  }

  /// Restore identity from mnemonic words, then authenticate with server.
  ///
  /// Device test P4, review round 7 — one provider container hosts one
  /// account for its whole life: the identity is written (marked
  /// RestorePending, as before), and when it is another account than the one
  /// this container hosts, the container's calls are closed and it restarts
  /// before anything of the restored account runs here — its registration
  /// check, login, token, keys and call notifier run only in the new
  /// container, where the restore screen continues ([resumeRestore]). The
  /// same account, or a container that hosts none yet (a fresh install), goes
  /// on here.
  Future<void> restoreIdentity(List<String> words) async {
    state = state.copyWith(isLoading: true, error: null);

    // QA-30: whether this restore wrote the identity — then a restore that
    // stops leaves nothing of that account on this device.
    var restoredHere = false;
    Future<void> undoRestore() async {
      if (restoredHere) {
        try {
          await _ref.read(identityManagerProvider).deleteIdentity();
          _ref.read(deviceAccountProvider.notifier).setIdentityPresent(false);
        } catch (e) {
          debugPrint('[Onboarding] restored identity not removed: ${e.runtimeType}');
          // DR-4: the mark stays — the next sign-up or start removes it.
          return;
        }
      }
      try {
        await RestorePending.clear(_ref.read(secureStorageProvider));
      } catch (e) {
        debugPrint('[Onboarding] restore mark not removed: ${e.runtimeType}');
      }
    }

    final swTotal = Stopwatch()..start();
    try {
      // Clear any leftover session data before restore onboarding
      await _deleteStaleSessionStore();

      final identityManager = _ref.read(identityManagerProvider);

      // Step 1: Restore keypair from mnemonic. DR-4: marked first — until
      // its first login succeeds the identity is not this device's account.
      await RestorePending.mark(_ref.read(secureStorageProvider));
      final snowId = await identityManager.restoreIdentity(words);
      restoredHere = true;
      // The identity on this device is the restored account's now: a mark
      // of an earlier sign-up attempt (QA-26) is not about it.
      await _forgetNewAccount();

      debugPrint('[Onboarding] Identity restored: ${logRef(snowId)}');

      // Review round 7: another account than this container's — the container
      // restarts before anything of it runs here (nothing more in this one).
      switch (await _hostIdentity(snowId, OnboardingResume.restore(snowId))) {
        case _Hosting.here:
          break;
        case _Hosting.restarted:
          return;
        case _Hosting.failed:
          await undoRestore();
          return;
      }

      await _restoreLogin(snowId, words, undoRestore);
      debugPrint('[Perf] ═══ restoreIdentity TOTAL: ${swTotal.elapsedMilliseconds}ms ═══');
    } catch (e) {
      await undoRestore();
      state = state.copyWith(
        isLoading: false,
        error: 'Failed to restore identity: $e',
        errorKind: OnboardingErrorKind.retry,
      );
    }
  }

  /// Review round 7: the restore continues in the container restarted for
  /// its identity (start-up took the hand-over — onboardingResumeProvider):
  /// the identity is on the device (still marked RestorePending) and this
  /// container hosts it; its registration check, login, name and prekeys run
  /// here, as [restoreIdentity] runs them for the same account. Consumes the
  /// hand-over. A failure removes the restored identity, as a restore does.
  Future<void> resumeRestore() async {
    final resume = _ref.read(onboardingResumeProvider);
    if (resume == null || resume.kind != OnboardingResumeKind.restore) return;
    _ref.read(onboardingResumeProvider.notifier).state = null;
    state = state.copyWith(isLoading: true, error: null);
    try {
      final identityManager = _ref.read(identityManagerProvider);
      final snowId = await identityManager.getSnowChatId();
      if (snowId == null || snowId != resume.snowId || _ref.read(hostedAccountProvider).id != snowId) {
        // Not the identity the restore wrote (nothing to continue).
        await _undoUnfinishedRestore();
        state = state.copyWith(
          isLoading: false,
          error: 'The restore did not finish. Enter your recovery phrase again.',
          errorKind: OnboardingErrorKind.retry,
        );
        return;
      }
      // Anything the previous container left of a session store goes before
      // this account's keys are made.
      await _deleteStaleSessionStore();
      final words = await identityManager.getMnemonic();
      await _restoreLogin(snowId, words, _undoUnfinishedRestore);
    } catch (e) {
      await _undoUnfinishedRestore();
      state = state.copyWith(
        isLoading: false,
        error: 'Failed to restore identity: $e',
        errorKind: OnboardingErrorKind.retry,
      );
    }
  }

  /// The restore's steps once its identity is written and this container
  /// hosts it ([restoreIdentity], [resumeRestore]): whether the server knows
  /// the account, its login, its name, and its prekeys (in the background).
  /// [undoRestore] takes the identity off again when the login fails (DR-4).
  Future<void> _restoreLogin(
    String snowId,
    List<String>? words,
    Future<void> Function() undoRestore,
  ) async {
    final authService = _ref.read(authServiceProvider);
    final swStep = Stopwatch()..start();
    void mark(String label) {
      debugPrint('[Perf] $label: ${swStep.elapsedMilliseconds}ms');
      swStep.reset();
    }

    // Step 2: Check if already registered, if not → new user (needs nickname)
    var isNewUser = false;
    final isRegistered = await authService.isRegistered();
    mark('authService.isRegistered (network)');
    if (!isRegistered) {
      // Server doesn't know this user → must go through setup-profile
      isNewUser = true;
      debugPrint('[Onboarding] User not registered on server — needs setup');
    }

    // Step 3: Authenticate (only if server knows this user)
    if (!isNewUser) {
      try {
        final snap = await authService.authenticate();
        mark('authService.authenticate (network)');
        await _ref.read(tokenManagerProvider).setFromLogin(snap);
        await RestorePending.clear(_ref.read(secureStorageProvider));
        debugPrint('[Onboarding] Authentication successful');

        // Step 3b: Check if existing user has displayName set.
        // Perf: Store the name in state so setup-profile doesn't have to
        // re-fetch (/users/$snowId was taking ~1.3s on iOS post-restore
        // due to concurrent network contention).
        if (!isNewUser) {
          try {
            final apiClient = _ref.read(apiClientProvider);
            final res = await apiClient.post(
              ApiEndpoints.resolveUser,
              data: {'snowchatId': snowId},
            );
            mark('POST /users/resolve (network)');
            final name = (res.data as Map?)?['displayName'] as String?;
            if (name == null || name.isEmpty) {
              isNewUser = true;
            } else {
              // Save for setup-profile to avoid duplicate fetch
              state = state.copyWith(displayName: name);
            }
          } catch (_) {}
        }

        // Step 4: Upload E2EE pre-key bundle — FIRE AND FORGET.
        //
        // Perf (Phase 10.x): This used to block restoreIdentity for ~8.6s
        // (100 × X25519 generation + 7 secure_storage writes + network).
        // The user saw a frozen screen for ~13s before reaching PIN entry.
        //
        // Deferred to background: user reaches the PIN screen within ~4s,
        // prekey upload runs concurrently while they type. Prekeys are only
        // consumed by incoming X3DH handshakes, which can't happen before
        // the user returns to foreground after PIN setup (~10+ seconds).
        //
        // Failure recovery: socket reconnect triggers checkPreKeyCount()
        // which calls uploadPreKeys() if server reports missing keys.
        unawaited(_uploadPreKeysWithRetry().catchError((e) {
          debugPrint('[Onboarding] Background prekey upload failed '
              '(will retry on next socket reconnect): $e');
        }));
        mark('uploadPreKeys SCHEDULED (background)');
      } catch (e) {
        debugPrint('[Onboarding] Authentication failed: ${e.runtimeType}');
        // DR-4: the server knows this account and the login failed — it is
        // not a new account. The restored identity goes; nothing here
        // continues without a login.
        await undoRestore();
        state = state.copyWith(
          isLoading: false,
          error: _restoreLoginFailure(e),
          errorKind: _restoreLoginFailureKind(e),
        );
        return;
      }
    }


    state = state.copyWith(
      snowChatId: snowId,
      mnemonic: words,
      isLoading: false,
      isNewUserFromRestore: isNewUser,
    );
  }

  /// Review round 7 — the invariant: one provider container hosts one account
  /// for its whole life. [snowId] is the identity a sign-up or restore just
  /// wrote: hosted here when this container hosts none yet or hosts it
  /// already ([_Hosting.here]); another account restarts the container with
  /// [resume] handed over, after its calls are closed with nothing sent
  /// ([_Hosting.restarted] — the caller stops: nothing of [snowId] runs in
  /// this container). [_Hosting.failed]: no root to restart (never in the
  /// app) — the onboarding stops with an error.
  Future<_Hosting> _hostIdentity(String snowId, OnboardingResume resume) async {
    if (_ref.read(hostedAccountProvider).host(snowId)) {
      // Account-switch isolation §4.1: the hosted identity owns this phone's
      // data — written, and awaited, before anything of it runs (§11.2 N12).
      // The Welcome decision (account_switch.dart) erased another account's
      // data before this identity was written.
      await DeviceDataOwner.write(_ref.read(secureStorageProvider), snowId);
      _ref.read(deviceAccountProvider.notifier).setIdentityPresent(true);
      return _Hosting.here;
    }
    debugPrint('[Onboarding] another account than this container\'s — its calls closed, the app restarts before it signs in');
    state = state.copyWith(isLoading: true, restarting: true);
    final restarted = await restartForAccountChange(
      _ref.read(callKitManagerProvider),
      resume: resume,
      restart: _restartApp,
    );
    if (restarted) return _Hosting.restarted;
    if (mounted) {
      state = state.copyWith(
        isLoading: false,
        restarting: false,
        error: 'SnowChat could not switch accounts. Close it and open it again.',
        errorKind: OnboardingErrorKind.stop,
      );
    }
    return _Hosting.failed;
  }

  /// DR-4: the words for a restore whose login failed.
  static String _restoreLoginFailure(Object e) {
    if (e is AccountSuspended) {
      return 'Your organisation has suspended this account. Contact your administrator.';
    }
    if (e is DioException && e.response?.statusCode == 403) {
      final data = e.response?.data;
      final error = data is Map ? data['error'] : null;
      final msg = error is Map ? (error['message'] as String? ?? '') : '';
      if (msg.contains('already logged in')) {
        return 'Another phone is using this account right now. Reset SnowChat '
            'on that phone first (Settings → Reset App), or try again when it is offline.';
      }
    }
    final status = e is DioException ? e.response?.statusCode : null;
    if (status != null && status >= 400 && status < 500) {
      return 'This account could not log in on this phone.';
    }
    return 'Could not log in to this account. Check your connection and try again.';
  }

  /// DR-4: whether trying the restore again may pass — a refusal by the
  /// server (4xx, a suspension) will not.
  static OnboardingErrorKind _restoreLoginFailureKind(Object e) {
    if (e is AccountSuspended) return OnboardingErrorKind.stop;
    final status = e is DioException ? e.response?.statusCode : null;
    if (status != null && status >= 400 && status < 500) return OnboardingErrorKind.stop;
    return OnboardingErrorKind.retry;
  }

  /// DR-4: the restore that sent the user here cannot finish (the login was
  /// refused): its identity goes, with its mark. Only a marked identity — a
  /// restore's — is removed.
  Future<void> _undoUnfinishedRestore() async {
    final storage = _ref.read(secureStorageProvider);
    try {
      if (!await RestorePending.isMarked(storage)) return;
      await _ref.read(identityManagerProvider).deleteIdentity();
      await RestorePending.clear(storage);
      _ref.read(deviceAccountProvider.notifier).setIdentityPresent(false);
    } catch (e) {
      debugPrint('[Onboarding] unfinished restore not removed: ${e.runtimeType}');
    }
  }

  /// Register on server and authenticate (for restore → new user flow).
  /// Called from SetupProfileScreen after nickname is entered.
  Future<bool> registerAndAuthenticate(String displayName) async {
    state = state.copyWith(isLoading: true, error: null);

    try {
      final authService = _ref.read(authServiceProvider);

      // Step 1: Register with displayName
      var newAccount = true;
      try {
        await authService.register(displayName: displayName);
        await _rememberNewAccount();
        debugPrint('[Onboarding] Server registration successful');
      } on OrgEnrollmentRefused catch (e) {
        state = state.copyWith(
            isLoading: false, error: e.message, errorKind: OnboardingErrorKind.stop);
        return false;
      } on OrgEnrollmentRequired {
        state = state.copyWith(
            isLoading: false,
            error: _enrollmentRequired,
            errorKind: OnboardingErrorKind.stop);
        return false;
      } catch (e) {
        String errMsg = e.toString().toLowerCase();
        if (e is DioException && e.response?.data != null) {
          errMsg = e.response!.data.toString().toLowerCase();
        }
        if (errMsg.contains('nickname') || errMsg.contains('already taken') ||
            errMsg.contains('displayname') || errMsg.contains('duplicate')) {
          state = state.copyWith(
            isLoading: false,
            error: 'This nickname is already taken. Please choose a different one.',
            errorKind: OnboardingErrorKind.nickname,
          );
          return false;
        }
        if (errMsg.contains('already exists')) {
          // Already registered — an earlier attempt on this device (then it
          // is still a new account, QA-26) or a race: skip to auth.
          newAccount = await _isRememberedNewAccount();
          debugPrint('[Onboarding] User already exists, proceeding to auth '
              '(new account: $newAccount)');
        } else {
          state = state.copyWith(
            isLoading: false,
            error: 'Registration failed. Check your connection and try again.',
            errorKind: OnboardingErrorKind.retry,
          );
          return false;
        }
      }

      // Step 2: Authenticate
      try {
        final snap = await authService.authenticate();
        await _ref.read(tokenManagerProvider).setFromLogin(snap);
        await RestorePending.clear(_ref.read(secureStorageProvider));
        debugPrint('[Onboarding] Authentication successful');
      } catch (e) {
        // Check if blocked by active session
        if (e is DioException && e.response?.statusCode == 403) {
          // DR-4: nothing here can continue — the restored identity goes.
          await _undoUnfinishedRestore();
          state = state.copyWith(
            isLoading: false,
            error: 'Another phone is using this account right now. Reset SnowChat '
                'on that phone first (Settings → Reset App), or try again when it is offline.',
            errorKind: OnboardingErrorKind.stop,
          );
          return false;
        }
        state = state.copyWith(
          isLoading: false,
          error: 'Authentication failed. Please try again.',
          errorKind: OnboardingErrorKind.retry,
        );
        return false;
      }

      // Step 3: Upload prekeys.
      // Phase 8.7 round 4: rethrow on final failure (was silent before).
      try {
        await _uploadPreKeysWithRetry();
      } on PreKeyUploadFailed catch (e) {
        debugPrint('[Onboarding] PreKey upload fatal during register: $e');
        state = state.copyWith(
          isLoading: false,
          error: 'Could not register encryption keys with the server. '
              'Please check your connection and try again.',
          errorKind: OnboardingErrorKind.retry,
        );
        return false;
      }
      // A new account: the empty contact backup (see createIdentity).
      if (newAccount) {
        await _ref.read(contactBackupProvider).markNewAccount();
      }
      await _forgetNewAccount();

      state = state.copyWith(isLoading: false);
      return true;
    } catch (e) {
      state = state.copyWith(
        isLoading: false,
        error: 'Failed: $e',
        errorKind: OnboardingErrorKind.retry,
      );
      return false;
    }
  }

  /// Mark backup phrase as viewed, proceed to verification.
  void proceedToVerify() {
    state = state.copyWith(step: OnboardingStep.verifyPhrase);
  }

  /// Complete the phrase verification and finish onboarding.
  void completeVerification() {
    if (state.snowChatId != null) {
      _completeOnboarding(state.snowChatId!);
    }
  }

  void _completeOnboarding(String snowId) {
    // Review round 7: the identity was hosted by this container when it was
    // written (another account restarted the container then) — nothing to
    // close or restart here any more. Should it not be this container's
    // account, nothing of it is finished here (fails closed).
    if (!_ref.read(hostedAccountProvider).host(snowId)) {
      debugPrint('[Onboarding] not this container\'s account — onboarding not finished here');
      return;
    }
    _finishOnboarding(snowId);
  }

  void _finishOnboarding(String snowId) {
    _ref.read(onboardingResumeProvider.notifier).state = null;
    _ref.read(currentSnowIdProvider.notifier).state = snowId;
    _ref.read(isOnboardedProvider.notifier).state = true;
    state = state.copyWith(step: OnboardingStep.complete);
  }

  /// Upload the initial E2EE pre-key bundle; throws [PreKeyUploadFailed]
  /// when it did not reach the server after [maxAttempts] attempts.
  ///
  /// QA-26 (2026-12-11): there is no time limit around the whole upload. It
  /// covered making the 100 one-time keys too (an isolate, CPU only) — 160 s
  /// on a slow phone — so sign-up said it failed while the upload went on
  /// and finished (Future.timeout does not stop it, and the next attempts
  /// only joined the same running upload). The network is bounded by the
  /// API client's own connect / receive timeouts.
  ///
  /// Tried again: a network error, and an upload that did not run because
  /// this device was not ready (uploadPreKeys() false). Anything else is a
  /// bug and is not hidden behind retries. Phase 8.7 round 4 still holds:
  /// the last failure is thrown, never swallowed — an account without keys
  /// must not finish sign-up.
  Future<void> _uploadPreKeysWithRetry({int maxAttempts = 3}) async {
    final sessionManager = _ref.read(signalSessionManagerProvider);
    var reason = 'not attempted';
    for (var attempt = 1; attempt <= maxAttempts; attempt++) {
      try {
        if (await sessionManager.uploadPreKeys()) {
          debugPrint('[Onboarding] PreKey upload successful (attempt $attempt)');
          return;
        }
        reason = 'device not ready';
      } on DioException catch (e) {
        reason = 'network: ${e.type.name}';
      }
      debugPrint('[Onboarding] PreKey upload attempt $attempt failed ($reason)');
      if (attempt < maxAttempts) {
        await Future<void>.delayed(_uploadRetryStep * attempt);
      }
    }
    throw PreKeyUploadFailed(reason);
  }

  /// QA-26: a sign-up on this device that has not finished (its contact
  /// backup not written yet) — SignupPending. Kept in secure storage so a
  /// retry — even after the app was closed — treats the account as new when
  /// the server answers "already exists", and so the Welcome decision lets
  /// Create take up only this sign-up's identity. App reset and account
  /// deletion clear all of secure storage.
  static const String signupNewAccountKey = SignupPending.key;

  Future<void> _rememberNewAccount() => SignupPending.mark(_ref.read(secureStorageProvider));

  Future<bool> _isRememberedNewAccount() => SignupPending.isMarked(_ref.read(secureStorageProvider));

  Future<void> _forgetNewAccount() => SignupPending.clear(_ref.read(secureStorageProvider));

  void clearError() {
    state = state.copyWith(error: null);
  }
}

final onboardingProvider =
    StateNotifierProvider<OnboardingNotifier, OnboardingState>((ref) {
  return OnboardingNotifier(ref);
});
