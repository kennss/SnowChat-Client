/// @file        pending_navigation.dart
/// @description One queue for every move into the app from outside (SC-37):
///              a notification tap (local notifications, their launch payload
///              included), an FCM / APNs tap (onMessageOpenedApp,
///              getInitialMessage), an in-app banner tap and a deeplink. The
///              queue opens its item only while the app may show content —
///              set up (onboarded, no passcode setup pending), the app lock
///              open, and not over the Android keyguard — and otherwise holds
///              the last one until that is true again. It never decides the
///              lock; the lock (AppLockGate) never routes.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-01
/// @lastUpdated 2026-12-01
///
/// @functions
///  - PendingNavItem / PendingNavMode: a path and how to open it (banner: push, push tap: go)
///  - PendingNavigation.submit(): queue (the last one wins) and open when allowed
///  - PendingNavigation.submitExternal(): the same from process-wide code (DeeplinkHandler,
///    MessageBannerService, push listeners) — held until a ProviderScope binds its queue
///  - PendingNavigation.drain(): open the held item when allowed
///  - PendingNavigation.discard(): drop the held item (the Activity finishes over the keyguard)
///  - pendingNavigationProvider: the queue of this ProviderScope; drains on unlock, the end of
///    onboarding, the end of passcode setup and the end of the keyguard overlay
///
/// Notes:
///  - The navigation runs after the next frame, on the router of that moment:
///    the drain points change providers the router is built from
///    (routerProvider is rebuilt when onboarding ends).
///  - While the router still shows an onboarding screen the item stays held;
///    it opens when the router moves on.
///  - RestartWidget makes a new ProviderScope: the new queue binds itself as
///    the target of submitExternal; the old one unbinds on dispose.
library;

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../core/security/app_lock.dart';
import 'providers.dart';
import 'router.dart';

/// How an item is opened.
enum PendingNavMode {
  /// On top of the current screen (banner, deeplink).
  push,

  /// Replacing the current location (notification tap).
  go,
}

/// A path to open.
@immutable
class PendingNavItem {
  const PendingNavItem({required this.path, required this.mode});

  final String path;
  final PendingNavMode mode;
}

/// Routes of the sign-up / restore flow: an item waits until the router has
/// left them.
const Set<String> _onboardingPaths = {
  '/welcome',
  '/setup-profile',
  '/create-identity',
  '/backup-phrase',
  '/verify-phrase',
  '/restore',
};

class PendingNavigation {
  PendingNavigation(this._ref);

  final Ref _ref;
  PendingNavItem? _pending;
  bool _drainScheduled = false;
  bool _disposed = false;
  GoRouter? _waitingOn;

  // --- the queue process-wide code reaches ---
  static PendingNavigation? _current;
  static PendingNavItem? _heldBeforeBind;

  /// Queue [item] from code outside the ProviderScope. Held until a scope
  /// binds its queue (a launch link can come before the first scope).
  static void submitExternal(PendingNavItem item) {
    final queue = _current;
    if (queue == null) {
      _heldBeforeBind = item;
      return;
    }
    queue.submit(item);
  }

  void _bind() {
    _current = this;
    final held = _heldBeforeBind;
    _heldBeforeBind = null;
    if (held != null) submit(held);
  }

  void _unbind() {
    _disposed = true;
    _detachRouterWait();
    if (identical(_current, this)) _current = null;
  }

  /// Whether the app may show what an item opens now.
  bool get canOpen =>
      _ref.read(isOnboardedProvider) &&
      !_ref.read(requiresPinSetupProvider) &&
      !_ref.read(appLockProvider).contentHidden;

  /// The held item, for tests.
  @visibleForTesting
  PendingNavItem? get pending => _pending;

  /// Queue [item] — it replaces any held one (the last tap wins) — and open
  /// it when allowed.
  void submit(PendingNavItem item) {
    if (_disposed) return;
    _pending = item;
    drain();
  }

  /// Drop the held item: the Activity finishes over the keyguard after a
  /// call and the next start is a cold, locked one.
  void discard() {
    _pending = null;
    _detachRouterWait();
  }

  /// Open the held item when allowed (after the next frame).
  void drain() {
    if (_disposed || _pending == null || !canOpen || _drainScheduled) return;
    _drainScheduled = true;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      _drainScheduled = false;
      _open();
    });
    SchedulerBinding.instance.scheduleFrame();
  }

  void _open() {
    final item = _pending;
    if (_disposed || item == null || !canOpen) return;
    final router = _ref.read(routerProvider);
    final location = router.routerDelegate.currentConfiguration.uri.path;
    if (_onboardingPaths.contains(location)) {
      // The sign-up flow is still on screen: wait for the router to move.
      _waitForRouter(router);
      return;
    }
    _pending = null;
    _detachRouterWait();
    switch (item.mode) {
      case PendingNavMode.push:
        router.push(item.path);
      case PendingNavMode.go:
        router.go(item.path);
    }
  }

  void _waitForRouter(GoRouter router) {
    if (identical(_waitingOn, router)) return;
    _detachRouterWait();
    _waitingOn = router;
    router.routerDelegate.addListener(drain);
  }

  void _detachRouterWait() {
    _waitingOn?.routerDelegate.removeListener(drain);
    _waitingOn = null;
  }
}

/// The queue of this ProviderScope.
final pendingNavigationProvider = Provider<PendingNavigation>((ref) {
  final queue = PendingNavigation(ref);
  // The drain points: the lock opened or the keyguard overlay ended
  // (contentHidden → false), onboarding finished, passcode setup finished.
  ref.listen<bool>(
    appLockProvider.select((s) => s.contentHidden),
    (_, hidden) {
      if (!hidden) queue.drain();
    },
  );
  ref.listen<bool>(isOnboardedProvider, (_, onboarded) {
    if (onboarded) queue.drain();
  });
  ref.listen<bool>(requiresPinSetupProvider, (_, required) {
    if (!required) queue.drain();
  });
  // The router is rebuilt when onboarding state changes; an item waiting on
  // the old one waits on the new one.
  ref.listen<GoRouter>(routerProvider, (_, _) => queue.drain());
  queue._bind();
  ref.onDispose(queue._unbind);
  return queue;
});
