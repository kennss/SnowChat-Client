/// @file        app_reset.dart
/// @description Erase this phone's SnowChat account — wipeAccountData(), the one wipe Reset App, Delete Account (its last
///              step), the "signed out by another phone" screen (QA-5, DeviceReplacedGate) and the account switch at
///              Welcome use (design Documentation/TO-DO/2026-12-19-account-switch-isolation-design.md §4.4): a marker,
///              the account's calls closed, the services stopped, the server session logged out, then the storage
///              erased and checked (AccountStorageWipe), the marker cleared and the root provider container
///              restarted. A step that fails ends in WipeIncomplete and the error screen (WipeIncompleteGate) — the
///              marker stays, so Try again or the next start finishes the wipe. Also the onboarding hand-over to a
///              restarted container (review round 7).
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-11
/// @lastUpdated 2026-12-20 (code re-review R2-2 / N4: Try again resolves the root ProviderContainer mounted when it is
///              tapped (root_container.dart rootProviderContainer) — a restart while the error screen shows no longer
///              leaves it bound to a disposed container — and afterWipe receives the container the wipe ran on (it reads
///              its storage there, not from the container of the first attempt); a provider that cannot be read before
///              the marker is a WipeIncomplete('marker') too, so runAccountWipe always ends in the error screen or a
///              restart, never in an escaped exception; onLeave runs when the stored retry is dropped, not when the
///              error screen's widget is rebuilt). Earlier the same day (code review F1 / F3: the wipe, its Try again and the account switch run on the root
///              ProviderContainer — not on the WidgetRef of the screen that started them, which the error screen
///              disposes; resetThisDevice(container); any exception after the marker is a WipeIncomplete (the error
///              screen), never an escape with the marker standing; the error screen's onLeave reaches the caller
///              (the restore drops its words). Earlier the same day: account-switch isolation §4.4: resetThisDevice became wipeAccountData — one function, one
///              wipe at a time; the logout moved before the identity is deleted (the TokenManager is closed first,
///              so nothing logs in again); the session manager stops for good before the identity goes; every step
///              reports its failure and the result is checked (WipeIncomplete → WipeIncompleteGate); device-level
///              secure-storage keys stay; every notification is cancelled and Android's FCM token deleted; the
///              account_wipe_pending marker makes the next start finish a wipe a dead process left. The hand-over
///              gained OnboardingResume.startSignUp / startOrgEnroll — a sign-up or organisation enrolment that
///              erased another account starts in the new container (takeOnboardingStart)). Earlier 2026-12-19 (device test P4, review round 7 — one provider container hosts one account for its whole
///              life: a restore or sign-up of another identity closes the container's calls and restarts it BEFORE
///              anything of the new account runs, handing the onboarding over to the new container (OnboardingResume,
///              takeOnboardingResume — process memory only); isAccountChange compares with the container's account
///              (hostedAccountProvider). Review 6, R6-1 (b): the reset closes the account's system calls with nothing
///              sent before its restart)
///
/// @functions
///  - wipeAccountData(container, afterWipe:, restart:): the wipe, steps 1–9 (single flight); throws WipeIncomplete
///    only (afterWipe(container) runs after the marker is cleared, on the container the wipe ran on)
///  - runAccountWipe(container, afterWipe:, onLeave:): wipeAccountData, a failure shown by the error screen (Try again
///    runs it again on the root container mounted when it is tapped)
///  - resetThisDevice(container): Reset App / Delete Account / DeviceReplacedGate — runAccountWipe, Welcome after
///  - closeCallsForAccountChange(callKit): close the container's system calls for good, nothing sent (review 6 / 7)
///  - isAccountChange(hosted, snowId): whether an identity is another account than the container's
///  - restartForAccountChange(callKit, resume:, restart:): close those calls, hand [resume] over, restart the root
///    provider container (review 7)
///  - OnboardingResume / OnboardingResumeKind / takeOnboardingResume(snowId) / takeOnboardingStart() /
///    handOverOnboarding(resume): the onboarding hand-over to the restarted container (review 7, §4.4)
///
/// Notes:
///  - On a phone another one signed out (QA-5) there is no token: the wipe skips the logout — the server ended
///    that session already.
///  - The wipe takes the root ProviderContainer (ProviderScope.containerOf(context, listen: false), taken before
///    anything is awaited), never a WidgetRef: the error screen replaces the navigator, so the screen that started
///    the wipe is disposed and its ref can no longer read — Try again would fail on every tap (code review F1). Try
///    again does not keep that container either: it resolves the root container mounted when it is tapped
///    (rootProviderContainer), so a restart while the error screen shows cannot leave it on a disposed one (code
///    re-review R2-2). A start-up that finishes the wipe clears the stored Try again (providers.dart).
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/call/callkit_manager.dart';
import '../core/network/account_suspension.dart';
import '../core/network/api_endpoints.dart';
import '../core/network/device_replacement.dart';
import '../core/security/app_lock.dart';
import '../core/storage/account_storage_wipe.dart';
import '../core/storage/secure_storage.dart';
import 'providers.dart';
import 'restart_widget.dart';
import 'root_container.dart';
import 'wipe_incomplete_gate.dart';

/// Device test P4, review round 7: what onboarding still has to do for the
/// identity that a restart for another account brought in.
enum OnboardingResumeKind {
  /// A restore: the identity is written (and marked RestorePending) — its
  /// registration check, login, name and prekeys follow.
  restore,

  /// A sign-up: the new identity is written — its registration, login,
  /// prekeys and recovery-phrase steps follow.
  signUp,

  /// Account-switch isolation §4.4: a sign-up that erased another account's
  /// data first — nothing of it is written yet; it starts at Set Up Profile in
  /// the restarted container (the terms were agreed at Welcome and stay).
  startSignUp,

  /// The same for an organisation's enrolment: it starts at /org-enroll.
  startOrgEnroll,
}

/// Review round 7: the hand-over of an onboarding from the container it
/// started in (another account's) to the one restarted for its identity —
/// process memory only (no storage format): the restarted container's
/// start-up takes it ([takeOnboardingResume]). Never logged.
@immutable
class OnboardingResume {
  const OnboardingResume.restore(String this.snowId)
      : kind = OnboardingResumeKind.restore,
        displayName = null;

  const OnboardingResume.signUp(String this.snowId, {this.displayName}) : kind = OnboardingResumeKind.signUp;

  /// §4.4: a sign-up that starts in the restarted container (no identity yet).
  const OnboardingResume.startSignUp()
      : kind = OnboardingResumeKind.startSignUp,
        snowId = null,
        displayName = null;

  /// §4.4: an organisation enrolment that starts in the restarted container.
  const OnboardingResume.startOrgEnroll()
      : kind = OnboardingResumeKind.startOrgEnroll,
        snowId = null,
        displayName = null;

  final OnboardingResumeKind kind;

  /// The identity the onboarding wrote (the restarted container's account);
  /// null for the kinds that start with no identity ([isStart]).
  final String? snowId;

  /// Whether the onboarding starts in the new container (no identity written).
  bool get isStart =>
      kind == OnboardingResumeKind.startSignUp || kind == OnboardingResumeKind.startOrgEnroll;

  /// The nickname a sign-up registers with (setProfile's).
  final String? displayName;
}

/// The hand-over waiting for the restarted container (see [OnboardingResume]).
OnboardingResume? _pendingResume;

/// Review round 7: the restarted container's start-up takes the hand-over —
/// once, and only for the identity on the device ([snowId]); any other is
/// dropped.
OnboardingResume? takeOnboardingResume(String snowId) {
  final resume = _pendingResume;
  _pendingResume = null;
  return resume != null && !resume.isStart && resume.snowId == snowId ? resume : null;
}

/// §4.4: the restarted container's start-up with no identity on the device
/// takes a hand-over that starts there — once; any other is dropped.
OnboardingResume? takeOnboardingStart() {
  final resume = _pendingResume;
  _pendingResume = null;
  return resume != null && resume.isStart ? resume : null;
}

/// §4.4: leave [resume] for the container the wipe restarts (process memory
/// only). The next start-up takes it or drops it.
void handOverOnboarding(OnboardingResume resume) => _pendingResume = resume;

/// Device test P4, review rounds 6 and 7: the system calls of the account
/// this provider container hosts are closed with nothing sent — live records
/// ended as the app's end, unacknowledged ends acknowledged (each after the
/// call_end held for it settled), the facade's end state cleared and the
/// container closed for good (CallKitManager.closeForAccountChange) — and an
/// accept stashed for that account is dropped. Returns once that is done.
Future<void> closeCallsForAccountChange(CallKitManager callKit) async {
  CallNotifier.forgetPendingNonce();
  await callKit.closeForAccountChange();
}

/// Review round 7: whether [snowId] is another account than the one this
/// provider container hosts ([hosted], hostedAccountProvider) — null hosts
/// none yet (a fresh install's first sign-up or restore: no restart).
bool isAccountChange(String? hosted, String snowId) => hosted != null && hosted != snowId;

/// Review round 7 — the invariant: one provider container hosts one account
/// for its whole life. A restore or sign-up wrote an identity of another
/// account than the container's: before anything of it runs here (its
/// registration check, login, token, keys, notifier), the container's calls
/// are closed with nothing sent ([closeCallsForAccountChange]) and the root
/// provider container restarts ([restart], RestartWidget.restartRoot — the app
/// reset's restart) with [resume] handed over: the new container hosts the
/// written identity from its start-up, and the onboarding continues there.
/// The app lock applies again after the restart (a passcode on the device).
/// Returns whether the restart ran (false: no root to restart — the hand-over
/// is dropped and the caller stops).
Future<bool> restartForAccountChange(
  CallKitManager callKit, {
  required OnboardingResume resume,
  bool Function() restart = RestartWidget.restartRoot,
}) async {
  await closeCallsForAccountChange(callKit);
  _pendingResume = resume;
  final restarted = restart();
  if (!restarted) _pendingResume = null;
  return restarted;
}

/// The wipe running now — a second call joins it (§4.4: one at a time).
Future<void>? _wipeInFlight;

/// Whether a wipe is running (tests).
@visibleForTesting
bool get accountWipeRunning => _wipeInFlight != null;

/// The account wipe (design 2026-12-19-account-switch-isolation §4.4) — the
/// file comment. Services are read once, at the start, from [container] — the
/// root provider container, which outlives the screen that asked. Steps 1–9; [afterWipe] runs after the marker is
/// cleared and before the restart, with [container] (the account switch
/// writes the next account's start there — nothing of it before the wipe is
/// checked).
/// [restart] restarts the root provider container (RestartWidget.restartRoot):
/// always — the closed services cannot serve another login. Throws
/// [WipeIncomplete] when a step failed: then nothing runs after it, the marker
/// stays and the container is not restarted. A call while a wipe runs joins
/// that wipe (its own [afterWipe] is not run). Any other exception after the
/// marker is written becomes [WipeIncomplete] too (code review F3): the
/// marker stands, so the user must see the error screen, not a message that
/// the phone could not be read. Before the marker, a storage provider that
/// cannot be read is [WipeIncomplete] (['marker']) as well: nothing was
/// written, and the error screen's Try again is the way on (re-review N4).
Future<void> wipeAccountData(
  ProviderContainer container, {
  Future<void> Function(ProviderContainer container)? afterWipe,
  bool Function() restart = RestartWidget.restartRoot,
}) {
  final running = _wipeInFlight;
  if (running != null) return running;
  final wipe = _wipe(container, afterWipe, restart);
  _wipeInFlight = wipe;
  return wipe.whenComplete(() => _wipeInFlight = null);
}

Future<void> _wipe(
  ProviderContainer container,
  Future<void> Function(ProviderContainer container)? afterWipe,
  bool Function() restart,
) async {
  // 1. The marker: from here a process that dies mid-wipe has the next start
  //    finish it (steps 5–8, storage only) before anything reads the account.
  //    A storage provider that cannot be read (a disposed container) fails
  //    here the same way: nothing is written yet.
  final SecureStorageService storage;
  try {
    storage = container.read(secureStorageProvider);
    await AccountStorageWipe.markPending(storage);
  } catch (e) {
    debugPrint('[AccountWipe] marker not written (${e.runtimeType})');
    throw const WipeIncomplete(['marker']);
  }

  // Steps 2–9 (the marker stands from here): a step that throws something
  // other than WipeIncomplete — a provider that cannot be built, a service
  // that throws on stop — is a WipeIncomplete as well (code review F3).
  try {
    await _wipeAfterMarker(container, storage);
  } on WipeIncomplete {
    rethrow;
  } catch (e) {
    debugPrint('[AccountWipe] unexpected failure (${e.runtimeType})');
    throw const WipeIncomplete(['unexpected']);
  }

  if (afterWipe != null) {
    try {
      await afterWipe(container);
    } catch (e) {
      // The next account's start failed (a restore's identity is marked
      // RestorePending first: the next start removes it). The container is
      // closed either way — it restarts to Welcome.
      debugPrint('[AccountWipe] next account not started (${e.runtimeType})');
      _pendingResume = null;
    }
  }
  restart();
}

/// Steps 2–9 of [_wipe]: the marker is written.
Future<void> _wipeAfterMarker(ProviderContainer container, SecureStorageService storage) async {
  // Everything else the wipe uses, read once.
  final storageWipe = container.read(accountStorageWipeProvider);
  final tokenManager = container.read(tokenManagerProvider);
  final apiClient = container.read(apiClientProvider);
  final socketManager = container.read(socketManagerProvider);
  final sessionManager = container.read(signalSessionManagerProvider);
  final database = container.read(snowDatabaseProvider);
  final callKit = container.read(callKitManagerProvider);
  final appLock = container.read(appLockProvider.notifier);

  // 2. The account's system calls are closed with nothing sent (review 6
  //    R6-1 (b)) — nothing of them is written to storage.
  try {
    await closeCallsForAccountChange(callKit);
  } catch (e) {
    debugPrint('[AccountWipe] calls not closed (${e.runtimeType})');
  }

  // 3. The token to log out with (SC-61: ensureFresh for 3 s, else the one at
  //    hand — R-08), then the services stop: the TokenManager closes (no
  //    refresh, re-login or stored token from here), the socket disconnects,
  //    the session manager stops for good — so nothing makes a new Signal
  //    identity or prekey before the identity is deleted (§11.2 N4 / L3).
  String? logoutToken;
  try {
    final snap = await tokenManager
        .ensureFresh(reason: 'reset-logout')
        .timeout(const Duration(seconds: 3));
    logoutToken = snap.access;
  } catch (_) {
    logoutToken = tokenManager.snapshot?.access;
  }
  tokenManager.close();
  try {
    // Wipes its slots and emits logout so listeners (sealed sender, push)
    // tear down; step 7 erases whatever is left.
    await tokenManager.clear();
  } catch (e) {
    debugPrint('[AccountWipe] tokens not cleared (${e.runtimeType})');
  }
  socketManager.disconnect();
  await sessionManager.stopForAccountWipe();

  // 4. The server session ends (SC-45 §3.2) before the identity goes: the
  //    TokenManager is closed, so nothing logs in again meanwhile (the reason
  //    SC-61 kept it last), and a death after this step leaves no push token
  //    on the old account's device row (§11.2 L6). Best effort, 3 s; offline
  //    the server clears the token when the next account registers it.
  if (logoutToken != null) {
    try {
      await apiClient
          .postWithAccessToken<dynamic>(ApiEndpoints.authLogout, accessToken: logoutToken)
          .timeout(const Duration(seconds: 3));
    } catch (_) {}
  }

  // 6 (first part). The database connection closes before its files go.
  try {
    await database.close();
  } catch (e) {
    debugPrint('[AccountWipe] database not closed (${e.runtimeType})');
  }

  // 5–8. The identity, the storage and secure storage, then the check.
  await storageWipe.eraseAndVerify(afterSecureStorage: () {
    // The passcode is gone: the lock must not apply with it any more — the
    // error screen would otherwise lock behind a passcode no one can enter
    // (§11.2 M3). The process-wide marks go with the account (§11.2 N10).
    appLock.passcodeChanged(hasPasscode: false);
    accountSuspended.value = false;
    deviceReplaced.value = false;
  });

  // 9. Done and checked: the marker goes; then (in _wipe) the next account's
  //    start, then always the restart.
  try {
    await AccountStorageWipe.clearPending(storage);
  } catch (e) {
    debugPrint('[AccountWipe] marker not cleared (${e.runtimeType})');
    throw const WipeIncomplete(['marker']);
  }
}

/// [wipeAccountData] with its failure shown: on [WipeIncomplete] the error
/// screen (WipeIncompleteGate) covers the app, and its Try again runs the same
/// wipe, with the same [afterWipe], again — on the root container mounted
/// when it is tapped (rootProviderContainer; [container] only when no root
/// is mounted, as in tests that build their own): a restart while the screen
/// shows disposes [container] (code re-review R2-2).
/// [onLeave] runs when the retry is dropped (the wipe finished, or the stored
/// retry was cleared or replaced without it — WipeRetryNotifier), not when the
/// screen is merely rebuilt: the caller drops what it kept for the retry (the
/// restore's words). Returns whether the wipe finished.
Future<bool> runAccountWipe(
  ProviderContainer container, {
  Future<void> Function(ProviderContainer container)? afterWipe,
  void Function()? onLeave,
  bool Function() restart = RestartWidget.restartRoot,
}) async {
  try {
    await wipeAccountData(container, afterWipe: afterWipe, restart: restart);
    accountWipeIncomplete.value = null;
    onLeave?.call();
    return true;
  } on WipeIncomplete catch (e) {
    debugPrint('[AccountWipe] incomplete: $e');
    accountWipeIncomplete.value = WipeRetry(
      run: () => runAccountWipe(
        rootProviderContainer() ?? container,
        afterWipe: afterWipe,
        onLeave: onLeave,
        restart: restart,
      ),
      onLeave: onLeave,
    );
    return false;
  }
}

/// Reset App, the last step of Delete Account and the "signed out by another
/// phone" screen: the wipe, then Welcome in the restarted container. A failure
/// shows the error screen ([runAccountWipe]). [container] is the root provider
/// container — ProviderScope.containerOf(context, listen: false), taken while
/// the caller's screen is mounted.
Future<void> resetThisDevice(ProviderContainer container) => runAccountWipe(container);
