/// @file        app_lock_test.dart
/// @description AppLockController (SC-37): locked from creation until startup
///              decides (fail closed); startup locks when a passcode is set —
///              also when the account is not set up (a 404 / 403 start); the
///              app locks again only when it was in the background for at
///              least the auto-lock delay and the lock applies (passcode set,
///              account set up), synchronously; "immediately" locks on the way
///              out; wouldLockIfResumedNow answers before the resume; the
///              keyguard overlay locks on its rising edge only; an "inactive"
///              spell that never reached the background does not count.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-11-22
/// @lastUpdated 2026-12-30 (F-45: the boot clock). Earlier 2026-12-01 (SC-37: the single lock — startup decision, cached passcode presence,
///              lock on hidden/paused at delay 0, wouldLockIfResumedNow, keyguard overlay edge,
///              AppLockView fail-closed)
///
/// @functions
///  - main(): the cases

import 'package:flutter_test/flutter_test.dart';
import 'package:snowchat/core/security/app_lock.dart';
import 'package:snowchat/features/settings/settings_provider.dart';

void main() {
  var now = DateTime.utc(2026, 11, 22, 12);
  var accountReady = true;
  AppLockController controller({bool hasPasscode = true}) {
    accountReady = true;
    return AppLockController(bootMillis: () => now.millisecondsSinceEpoch, accountReady: () => accountReady)
      ..decideAtStartup(hasPasscode: hasPasscode)
      ..unlock();
  }

  const minute = Duration(minutes: 1);

  test('the default delay is one minute', () {
    expect(kDefaultAutoLockSeconds, 60);
    expect(kAutoLockChoices, [0, 60, 300, 900, 3600]);
  });

  test('locked from creation until startup decides (fail closed)', () {
    final lock = AppLockController(bootMillis: () => now.millisecondsSinceEpoch);
    expect(lock.state.locked, isTrue);
    expect(lock.state.contentHidden, isTrue);
    lock.decideAtStartup(hasPasscode: false);
    expect(lock.state.locked, isFalse);
  });

  test('startup with a passcode locks, also before the account is set up '
      '(server refused the login: 404 / 403)', () {
    accountReady = false;
    final lock = AppLockController(bootMillis: () => now.millisecondsSinceEpoch, accountReady: () => false)
      ..decideAtStartup(hasPasscode: true);
    expect(lock.state.locked, isTrue);
  });

  test('locks after the delay in the background, not before', () {
    final lock = controller();
    lock.wentToBackground(delay: minute);
    now = now.add(const Duration(seconds: 59));
    lock.cameBack(delay: minute);
    expect(lock.state.locked, isFalse);

    lock.wentToBackground(delay: minute);
    now = now.add(const Duration(seconds: 60));
    lock.cameBack(delay: minute);
    expect(lock.state.locked, isTrue);

    lock.unlock();
    expect(lock.state.locked, isFalse);
  });

  test('"immediately" locks on the way out — no frame on the way back', () {
    final lock = controller();
    lock.wentToBackground(delay: Duration.zero);
    expect(lock.state.locked, isTrue);
  });

  test('no lock without a background spell', () {
    final lock = controller();
    now = now.add(const Duration(hours: 2));
    lock.cameBack(delay: Duration.zero);
    expect(lock.state.locked, isFalse);
  });

  test('no lock when it does not apply (no passcode / account not set up)',
      () {
    final noPasscode = controller(hasPasscode: false);
    noPasscode.wentToBackground(delay: minute);
    now = now.add(const Duration(minutes: 10));
    noPasscode.cameBack(delay: minute);
    expect(noPasscode.state.locked, isFalse);

    final notSetUp = controller();
    accountReady = false;
    notSetUp.wentToBackground(delay: minute);
    now = now.add(const Duration(minutes: 10));
    notSetUp.cameBack(delay: minute);
    expect(notSetUp.state.locked, isFalse);
  });

  test('a passcode set later is known at once (cached presence)', () {
    final lock = controller(hasPasscode: false);
    lock.passcodeChanged(hasPasscode: true);
    lock.wentToBackground(delay: Duration.zero);
    expect(lock.state.locked, isTrue);
  });

  test('the time counts from the first background event', () {
    final lock = controller();
    lock.wentToBackground(delay: minute); // paused
    now = now.add(const Duration(seconds: 40));
    lock.wentToBackground(delay: minute); // hidden, later — must not restart the clock
    now = now.add(const Duration(seconds: 30));
    lock.cameBack(delay: minute);
    expect(lock.state.locked, isTrue);
  });

  test('wouldLockIfResumedNow: "open" state, but the app would lock at resume',
      () {
    final lock = controller();
    expect(lock.wouldLockIfResumedNow(delay: minute), isFalse);
    lock.wentToBackground(delay: minute);
    now = now.add(const Duration(minutes: 5));
    // Still open before the resume — the gate decides then.
    expect(lock.state.locked, isFalse);
    expect(lock.wouldLockIfResumedNow(delay: minute), isTrue);
    lock.cameBack(delay: minute);
    expect(lock.state.locked, isTrue);
    expect(lock.wouldLockIfResumedNow(delay: minute), isTrue);
  });

  test('the phone restarted its boot clock, or the clock cannot be read: long away (F-45)', () {
    final lock = controller();
    lock.wentToBackground(delay: minute);
    now = now.subtract(const Duration(days: 1));
    lock.cameBack(delay: minute);
    expect(lock.state.locked, isTrue);

    for (final failsAtLeaving in [true, false]) {
      var fails = failsAtLeaving;
      final broken = AppLockController(bootMillis: () => fails ? throw StateError('no clock') : 1000)
        ..decideAtStartup(hasPasscode: true)
        ..unlock();
      broken.wentToBackground(delay: minute);
      fails = !fails;
      expect(broken.wouldLockIfResumedNow(delay: minute), isTrue);
      broken.cameBack(delay: minute);
      expect(broken.state.locked, isTrue);
    }
  });

  test('keyguard overlay: locks on false → true only; the end of the overlay '
      'does not unlock', () {
    final lock = controller();
    lock.setKeyguardOverlay(true);
    expect(lock.state.locked, isTrue);
    expect(lock.state.keyguardOverlay, isTrue);
    lock.unlock();
    // Unlocked over the keyguard: content is still hidden until the device
    // itself is unlocked.
    expect(lock.state.contentHidden, isTrue);
    lock.setKeyguardOverlay(true); // repeat: no edge, no lock
    expect(lock.state.locked, isFalse);
    lock.setKeyguardOverlay(false);
    expect(lock.state.locked, isFalse);
    expect(lock.state.contentHidden, isFalse);
  });

  test('keyguard overlay without a passcode hides content but shows no lock',
      () {
    final lock = controller(hasPasscode: false);
    lock.setKeyguardOverlay(true);
    expect(lock.state.locked, isFalse);
    expect(lock.state.contentHidden, isTrue);
  });

  test('AppLockView reads hidden while nothing is bound', () {
    final lock = controller();
    AppLockView.unbind(lock);
    expect(AppLockView.contentHidden, isTrue);
    AppLockView.bind(lock);
    expect(AppLockView.contentHidden, isFalse);
    AppLockView.unbind(lock);
    expect(AppLockView.contentHidden, isTrue);
  });
}
