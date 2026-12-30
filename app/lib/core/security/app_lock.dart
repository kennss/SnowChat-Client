/// @file        app_lock.dart
/// @description The app lock's state: whether the lock screen covers the app,
///              and whether the app is shown over the Android keyguard for a
///              call (keyguardOverlay). One lock for every case (SC-37): the
///              cold start (decided by app startup before anything else, and
///              locked until it is decided), the return from the background
///              after the user's auto-lock delay, and the moment a call puts
///              the app over a locked keyguard. AppLockGate
///              (app/app_lock_gate.dart) feeds it the lifecycle and draws the
///              lock; code outside the ProviderScope reads it through
///              AppLockView.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-11-22
/// @lastUpdated 2026-12-30 (F-45: the time away is measured with the boot clock). Earlier 2026-12-20 (AS-7, account-switch isolation §4.7: the lock also applies when this phone holds an
///              account's data or an identity, whatever the onboarding state — accountPresent: a start whose login
///              was refused (404 / 403) left the identity and its recovery phrase, and the data of an account whose
///              session ended stays; a fresh sign-up in progress (no data, no identity) still does not lock).
///              Earlier 2026-12-01 (SC-37: the single lock — locked from creation until startup decides
///              (fail closed), the passcode's presence cached so the resume decision is
///              synchronous, "immediately" locks on hidden/paused, wouldLockIfResumedNow() for the
///              call path, keyguardOverlay with a lock on its false→true edge, AppLockView for
///              code outside the ProviderScope). Earlier 2026-11-22
///
/// @functions
///  - AppLockState: locked / keyguardOverlay / contentHidden
///  - AppLockController.decideAtStartup(): the cold-start decision (passcode set → locked)
///  - AppLockController.passcodeChanged(): the cached "a passcode is set"
///  - AppLockController.wentToBackground(): remember when the app left (lock now when the delay is 0)
///  - AppLockController.cameBack(): lock when it was away long enough (synchronous)
///  - AppLockController.wouldLockIfResumedNow(): what cameBack would decide now
///  - AppLockController.setKeyguardOverlay(): the native keyguard value; locks on its rising edge
///  - AppLockController.unlock(): the passcode (or biometrics) was right
///  - AppLockView: the lock for code outside the ProviderScope (fail closed when unbound)
///  - appLockProvider: the controller
///
/// Notes:
///  - The lock applies (resume, keyguard edge) only when a passcode is set
///    and the account is set up ([accountReady]: onboarded and no passcode
///    setup pending) or the phone holds an account ([accountPresent]: an
///    identity or account data — DeviceAccount; unknown counts as present). The cold-start decision needs the passcode only: a
///    device whose server login was refused (404 / 403) stays locked too.
///  - The time away is measured with the boot clock (F-45): the phone's own
///    clock can be set back in Settings while the app is open but locked out
///    of sight. The boot clock starts again at every boot, so a value smaller
///    than the one kept, or one that cannot be read, counts as "long away".
///  - keyguardOverlay is Android only: true while the native side lets the
///    call show over the keyguard AND the keyguard is locked
///    (MainActivity.kt). It is never set on iOS.
library;

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/device_account.dart' show deviceAccountProvider;
import '../../app/providers.dart'
    show isOnboardedProvider, requiresPinSetupProvider;
import 'boot_clock.dart';

/// What the lock shows.
@immutable
class AppLockState {
  const AppLockState({required this.locked, required this.keyguardOverlay});

  /// The lock screen covers the app.
  final bool locked;

  /// Android: the app is shown over the locked keyguard for a call.
  final bool keyguardOverlay;

  /// No conversation content may be on screen or treated as seen: the lock
  /// covers the app, or the app sits over the keyguard for a call.
  bool get contentHidden => locked || keyguardOverlay;

  AppLockState copyWith({bool? locked, bool? keyguardOverlay}) => AppLockState(
        locked: locked ?? this.locked,
        keyguardOverlay: keyguardOverlay ?? this.keyguardOverlay,
      );

  @override
  bool operator ==(Object other) =>
      other is AppLockState &&
      other.locked == locked &&
      other.keyguardOverlay == keyguardOverlay;

  @override
  int get hashCode => Object.hash(locked, keyguardOverlay);
}

/// The lock. Starts locked: until startup has read whether a passcode is
/// set, nothing may show (fail closed).
class AppLockController extends StateNotifier<AppLockState> {
  AppLockController({
    int Function()? bootMillis,
    bool Function()? accountReady,
    bool Function()? accountPresent,
  })  : _bootMillis = bootMillis ?? bootClockMillis,
        _accountReady = accountReady ?? (() => true),
        _accountPresent = accountPresent ?? (() => false),
        super(const AppLockState(locked: true, keyguardOverlay: false));

  final int Function() _bootMillis;
  final bool Function() _accountReady;

  /// AS-7: this phone holds an identity or an account's data — read
  /// synchronously from memory (DeviceAccount), refreshed at start-up, at
  /// the onboarding's identity writes and by the wipe.
  final bool Function() _accountPresent;

  /// When the app left, on the boot clock (milliseconds; null: the clock
  /// could not be read). Null while the app is in the foreground.
  ({int? millis})? _left;

  int? _clock() {
    try {
      return _bootMillis();
    } catch (e) {
      debugPrint('[AppLock] boot clock not read (${e.runtimeType})');
      return null;
    }
  }

  /// Whether a passcode is set. Null until startup read it.
  bool? _hasPasscode;

  bool get _lockApplies => _hasPasscode == true && (_accountReady() || _accountPresent());

  /// Startup read the passcode store: lock when a passcode is set, open
  /// when none is. Runs before identity and server login (SC-37).
  void decideAtStartup({required bool hasPasscode}) {
    _hasPasscode = hasPasscode;
    if (state.locked != hasPasscode) {
      state = state.copyWith(locked: hasPasscode);
    }
  }

  /// A passcode was set, replaced or reset ([hasPasscode] true), or removed.
  void passcodeChanged({required bool hasPasscode}) {
    _hasPasscode = hasPasscode;
  }

  /// The app went to the background (hidden / paused — not a mere
  /// "inactive": a system sheet or the CallKit banner makes it inactive
  /// without leaving). With a delay of zero the app locks now, so no frame
  /// of the app is shown on the way back.
  void wentToBackground({required Duration delay}) {
    _left ??= (millis: _clock());
    if (delay <= Duration.zero && _lockApplies && !state.locked) {
      state = state.copyWith(locked: true);
    }
  }

  /// The app is in the foreground again. Locks when it was away for at
  /// least [delay] and the lock applies. Synchronous: decided before the
  /// first frame after the resume is drawn.
  void cameBack({required Duration delay}) {
    final lock = wouldLockIfResumedNow(delay: delay);
    _left = null;
    if (lock && !state.locked) state = state.copyWith(locked: true);
  }

  /// Whether the app is locked, or would be locked if it came back now. The
  /// gate decides at resume; before that the state still says "open" for an
  /// app that has been in the background longer than the delay.
  bool wouldLockIfResumedNow({required Duration delay}) {
    if (state.locked) return true;
    final left = _left;
    if (left == null || !_lockApplies) return false;
    final from = left.millis;
    final now = _clock();
    if (from == null || now == null || now < from) return true;
    return now - from >= delay.inMilliseconds;
  }

  /// The native keyguard value (Android). The lock comes down only when it
  /// turns true: a call accepted over the locked keyguard, or the device
  /// locked during a call (SC-19 — the call screen stays above the lock).
  void setKeyguardOverlay(bool overKeyguard) {
    if (overKeyguard == state.keyguardOverlay) return;
    final lockNow = overKeyguard && _lockApplies;
    state = state.copyWith(
      keyguardOverlay: overKeyguard,
      locked: lockNow ? true : state.locked,
    );
  }

  /// Whether no conversation content may show now (for AppLockView).
  bool get contentHidden => state.contentHidden;

  /// Unlocked by the passcode or biometrics.
  void unlock() {
    if (state.locked) state = state.copyWith(locked: false);
  }
}

/// The lock as read by code outside the ProviderScope (the message queue's
/// notification choice, the banner service, MarkReadHelper). The scope's
/// controller binds itself when it is made and unbinds when it is disposed
/// (RestartWidget makes a new scope). Unbound reads as hidden: fail closed.
abstract final class AppLockView {
  static AppLockController? _bound;

  /// True while no conversation content may be on screen.
  static bool get contentHidden {
    final controller = _bound;
    if (controller == null || !controller.mounted) return true;
    return controller.contentHidden;
  }

  static void bind(AppLockController controller) => _bound = controller;

  static void unbind(AppLockController controller) {
    if (identical(_bound, controller)) _bound = null;
  }
}

final appLockProvider = StateNotifierProvider<AppLockController, AppLockState>(
  (ref) {
    final controller = AppLockController(
      accountReady: () =>
          ref.read(isOnboardedProvider) && !ref.read(requiresPinSetupProvider),
      accountPresent: () => ref.read(deviceAccountProvider).present,
    );
    AppLockView.bind(controller);
    ref.onDispose(() => AppLockView.unbind(controller));
    return controller;
  },
);
