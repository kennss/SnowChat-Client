/// @file        app_lock_gate.dart
/// @description The app lock — the only one (SC-37). It covers every route
///              when the app starts with a passcode set (startup decides
///              before anything else), when the app comes back from the
///              background after the user's auto-lock delay (Settings →
///              Auto-lock, default one minute; "immediately" locks on the way
///              out), and when a call puts the app over the locked Android
///              keyguard. The screen underneath (an open chat, a draft) stays
///              mounted but unreachable. A call does not lift it: the call
///              screen the app draws is shown above the lock, and everything
///              else stays locked until the passcode is entered (SC-19).
///              "Forgot passcode?" runs inside the lock (recovery phrase, new
///              passcode) — the lock never opens for it.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-11-22
/// @lastUpdated 2026-12-30 (F-34: a hardware keyboard, Back and the predictive back gesture stop at the lock too). Earlier 2026-12-20 (the call layer above the lock never blocks it: when the call provider cannot be read
///              (it failed to build), _CallAboveLock draws nothing — before, the ErrorWidget it got took every touch
///              meant for the keypad and the lock could not be opened; found with no session, where the idle call
///              notifier threw — fixed in UnavailableCallService).
///              Earlier 2026-12-14 (DR-3: with "Require PIN for calls" on, the app's own incoming screen (V3, iOS when no
///              CallKit window came up) is not drawn above the lock — only the lock shows, and the incoming screen
///              comes up once the passcode is entered; its Accept answered without the passcode before).
///              Earlier 2026-12-01 (SC-37: the single lock — the cold start too (no /pin-login); the resume
///              decision is synchronous (the passcode's presence cached in AppLockController);
///              the lock area has its own Navigator (lock screen first, reset pushed — the reset's
///              "Passcode options" sheet needs one) and its own ScaffoldMessenger (no SnackBar of the
///              screen underneath shows over the lock); unlocking marks seen chats read and clears the
///              notification shade; the four mark-read triggers' unlock / resume / keyguard part).
///              Earlier 2026-11-22 (SC-19: the lock stays up during a call — before, any call state but
///              idle removed it, and while CallKit / ConnectionService rang (no in-app screen) the whole
///              app was usable under the system banner; _CallAboveLock)
///
/// @functions
///  - AppLockGate: MaterialApp.builder wrapper; lifecycle → AppLockController; Back while locked
///  - _LockArea: the lock's own Navigator + ScaffoldMessenger (lock screen, in-gate reset)
///  - _CallAboveLock: the app's own call screen, drawn above the lock (not the incoming one with "Require PIN for calls" on — DR-3)
///
/// Notes:
///  - Nothing the user does on the lock reaches the app underneath (F-34):
///    touches (IgnorePointer), screen readers (ExcludeSemantics), a hardware
///    keyboard (ExcludeFocus), Back (didPopRoute — this gate's observer is
///    older than the router's, so it is asked first), and Android's predictive
///    back gesture, which each page listens to itself: under the lock the
///    pages use a transition without that listener.
///  - The router is not touched: the lock is not a route and the router
///    never redirects for it (a redirect would turn push('/call') under the
///    lock into a copy of the current screen and break SC-19).
///  - The overlay is a fresh Overlay above the router's Navigator: entry one
///    is the lock area (its Navigator brings its own Overlay for the
///    letters passcode's text field and the options sheet), entry two the
///    call screen (its buttons' tooltips need an Overlay).
///  - Which call screen: the one the /call route would show
///    (appDrawnCallScreen). While CallKit or ConnectionService owns the
///    incoming UI (CallState.inAppIncoming false) the app draws none, so only
///    the lock shows; answering there moves the call to `connecting`, and
///    the call screen comes up above the lock.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/security/app_lock.dart';
import '../core/security/keyguard_overlay.dart';
import '../features/call/providers/call_provider.dart' show CallStatus;
import '../features/call/screens/call_screen_for.dart';
import '../features/chat/providers/mark_read_helper.dart';
import '../features/onboarding/screens/pin_login_screen.dart';
import '../features/onboarding/screens/pin_reset_screen.dart';
import '../features/settings/settings_provider.dart';
import 'keyboard_behavior.dart';
import 'providers.dart';

class AppLockGate extends ConsumerStatefulWidget {
  const AppLockGate({super.key, required this.child});

  final Widget child;

  @override
  ConsumerState<AppLockGate> createState() => _AppLockGateState();
}

class _AppLockGateState extends ConsumerState<AppLockGate>
    with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  /// The lock's own Navigator (_LockArea): what Back moves while locked.
  final _lockNavigator = GlobalKey<NavigatorState>();

  @override
  Future<bool> didPopRoute() async {
    if (!ref.read(appLockProvider).locked) return false;
    if (await _lockNavigator.currentState?.maybePop() ?? false) return true;
    // Nothing of the lock to close: leave the app, as Back does on a first
    // screen — but not from a call that shows above the lock.
    if (!_callRunning()) await KeyguardOverlayChannel.moveTaskToBack();
    return true;
  }

  bool _callRunning() {
    try {
      return ref.read(callProvider).status != CallStatus.idle;
    } catch (_) {
      return false; // no call layer: no call
    }
  }

  Duration get _delay =>
      Duration(seconds: ref.read(settingsProvider).autoLockSeconds);

  @override
  void didChangeAppLifecycleState(AppLifecycleState lifecycle) {
    final lock = ref.read(appLockProvider.notifier);
    switch (lifecycle) {
      case AppLifecycleState.hidden:
      case AppLifecycleState.paused:
        lock.wentToBackground(delay: _delay);
      case AppLifecycleState.resumed:
        // Synchronous: decided before the first frame after the resume.
        lock.cameBack(delay: _delay);
        if (ref.read(appLockProvider).locked) {
          dismissKeyboard();
        } else {
          // Mark-read trigger: back in the foreground with a chat on screen.
          MarkReadHelper.markViewingAsRead();
        }
      case AppLifecycleState.inactive:
      case AppLifecycleState.detached:
        break;
    }
  }

  void _unlocked() {
    // Leaving the lock: what the lock held back is shown now.
    ref.read(appLockProvider.notifier).unlock();
  }

  @override
  Widget build(BuildContext context) {
    // Content became visible (the lock opened, or the keyguard overlay
    // ended): seen chats are read now, and the notifications the lock let
    // through are cleared. Queued navigation drains itself
    // (pendingNavigationProvider).
    ref.listen<bool>(appLockProvider.select((s) => s.contentHidden),
        (prev, hidden) {
      if (prev == true && !hidden) {
        MarkReadHelper.markViewingAsRead();
        ref.read(pushServiceProvider).clearNotificationShade();
      }
      if (hidden) dismissKeyboard();
    });
    final locked = ref.watch(appLockProvider.select((s) => s.locked));
    if (!locked) return widget.child;
    return Stack(
      children: [
        // Underneath: kept mounted (state kept), not reachable.
        Theme(
          data: Theme.of(context).copyWith(pageTransitionsTheme: _noBackGesture),
          child: ExcludeFocus(child: ExcludeSemantics(child: IgnorePointer(child: widget.child))),
        ),
        Positioned.fill(
          child: Overlay(
            initialEntries: [
              OverlayEntry(builder: (_) => _LockArea(navigator: _lockNavigator, onUnlocked: _unlocked)),
              OverlayEntry(builder: (_) => const _CallAboveLock()),
            ],
          ),
        ),
      ],
    );
  }
}

/// Android pages without the predictive back listener (iOS pages take their
/// swipe from touches, which do not arrive).
const PageTransitionsTheme _noBackGesture = PageTransitionsTheme(
  builders: {TargetPlatform.android: ZoomPageTransitionsBuilder()},
);

/// The lock's own Navigator and ScaffoldMessenger: the lock screen is the
/// first route, the passcode reset (recovery phrase) is pushed on it. Done
/// = the new passcode is stored and the app unlocks; cancel = back to the
/// lock screen. No GoRouter here — this sits outside the router's
/// Navigator.
class _LockArea extends StatefulWidget {
  const _LockArea({required this.navigator, required this.onUnlocked});

  final GlobalKey<NavigatorState> navigator;
  final VoidCallback onUnlocked;

  @override
  State<_LockArea> createState() => _LockAreaState();
}

class _LockAreaState extends State<_LockArea> {
  void _openReset() {
    widget.navigator.currentState?.push(MaterialPageRoute<void>(
      builder: (_) => PinResetScreen(
        onDone: widget.onUnlocked,
        onCancel: () => widget.navigator.currentState?.maybePop(),
      ),
    ));
  }

  @override
  Widget build(BuildContext context) {
    // The app's HeroController belongs to the router's Navigator; a second
    // Navigator may not share it.
    return ScaffoldMessenger(
      child: HeroControllerScope.none(
        child: Navigator(
          key: widget.navigator,
          onGenerateInitialRoutes: (_, _) => [
            MaterialPageRoute<void>(
              builder: (_) => PasscodeLockView(
                onUnlocked: widget.onUnlocked,
                onForgot: _openReset,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// The call screen the app draws, above the lock: the rest of the app stays
/// locked while a call rings or runs. Nothing (and nothing to hit — the lock
/// below takes the taps) when there is no call, or while CallKit /
/// ConnectionService shows the incoming call itself.
class _CallAboveLock extends ConsumerWidget {
  const _CallAboveLock();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // The lock must stay usable whatever the call layer does: a call provider
    // that failed to build draws nothing here (an ErrorWidget would take the
    // keypad's touches). The watch is registered before it throws, so a later
    // provider that builds rebuilds this widget.
    final CallStatus status;
    final bool inAppIncoming;
    try {
      (status, inAppIncoming) = ref.watch(
        callProvider.select((s) => (s.status, s.inAppIncoming)),
      );
    } catch (e) {
      debugPrint('[AppLockGate] call layer unavailable above the lock: ${e.runtimeType}');
      return const SizedBox.shrink();
    }
    // DR-3: "Require PIN for calls" — a call is answered only after the
    // passcode, so the app's own incoming screen (and its Accept) is not
    // drawn above the lock; it shows once the lock opens. Unknown = on.
    ref.watch(settingsProvider.select((s) => s.callRequirePin));
    if (status == CallStatus.incoming &&
        ref.read(settingsProvider.notifier).callRequirePinNow) {
      return const SizedBox.shrink();
    }
    final screen = appDrawnCallScreen(status, inAppIncoming: inAppIncoming);
    if (screen == null) return const SizedBox.shrink();
    // The call screens paint a translucent black (black87): on the /call
    // route nothing is painted under them, here the lock is. An opaque ground
    // keeps the lock's keypad from showing through.
    return ColoredBox(color: Colors.black, child: screen);
  }
}
