/// @file        app.dart
/// @description Root widget of the SnowChat app + Material theme + notification tap routing
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-03-29
/// @lastUpdated 2026-12-30 (F-07: the databaseDamaged outcome shows DatabaseDamagedScreen; F-01: on Android the waiting screen says the key store did not answer). Earlier 2026-12-20 (account-switch isolation, design Documentation/TO-DO/2026-12-19-account-switch-isolation-design.md:
///              WipeIncompleteGate covers the app — the app lock included — while a wipe that did not finish waits for
///              Try again; start-up's wipeIncomplete outcome shows only that screen; the phone's account data is
///              computed once per container once the database opens, for the app lock (§4.2, §4.4, §4.7)).
///              Earlier 2026-12-19 (device test P4, review round 9: the token event handler catches up a deviceReplaced
///              refusal of the start-up through TokenManager.deviceReplacedRefused, as it does hardExpired — the event
///              reached no listener, so neither DeviceReplacedGate nor the kept fact followed, and the next cold start
///              logged in by itself (R9-D1); the expiredHard recovery runs no fallback (SnackBar + /welcome,
///              SystemNavigator.pop) once the manager is closed or the container gone — a login refused by the
///              closed manager, or one failed while the reset ran, is not a failed re-auth (R9-D2)).
///              Earlier 2026-12-19 (review round 8: the socket's security alert is securityAlertListenerProvider, one
///              subscription per provider container cancelled on dispose — SnowChatApp listened in build before, one
///              more subscription and one more dialog per alert on every rebuild).
///              Earlier 2026-12-19 (device test P4, review round 8, R8-1: the token event handling — the expiredHard recovery and
///              QA-5's deviceReplaced fact — is tokenEventHandlerProvider, one per provider container: it subscribes to
///              that container's TokenManager and cancels on dispose, the re-auth dedup goes with it. A container
///              restarted by RestartWidget (Reset App, every account change) handled none of its manager's events
///              before: the process-wide flags _tokenEventListenerRegistered / _autoReauthInflight are gone).
///              Earlier 2026-12-19 (the VoIP native bridge is gone — CallKitManager, the call plugin's one listener in this
///              engine, is built at start instead: design Documentation/TO-DO/2026-12-18-native-callkit-design.md §8.1).
///              Earlier 2026-12-15 (in-app AI removed — the note on the AI model download is gone). Earlier 2026-12-11 (QA-5: DeviceReplacedGate under the app lock; a deviceReplaced token event is kept (noteDeviceReplaced) and the expiredHard recovery never logs in while it stands). Earlier 2026-12-10 (watches gv2JoinRequestNotifierProvider — a join request that starts waiting is notified to
///              this admin). Earlier 2026-12-09 (AccountSuspendedGate under UpdateRequiredGate; an expiredHard whose re-auth finds the
///              account suspended navigates nowhere — stage 3-3; an expiredHard of the start-up, emitted before the
///              listener existed, is caught up through TokenManager.hardExpired). Earlier 2026-12-09 (no sealed sender auto-init watch — the service is derived from the token, B-1). Earlier 2026-12-06 (SC-61: the expiredHard listener does nothing once the TokenManager is
///              closed — the app reset — so no login starts while the reset runs). Earlier 2026-12-01 (comments translated to English). Earlier 2026-12-01 (SC-08: no diagLog — the diagnostic channel is gone; SC-48: no native base-URL push). Earlier 2026-12-01 (SC-37: a startup that cannot read the keychain (BFU) shows a content-free
///              waiting screen and runs again on protected-data-available / resume only; notification
///              taps, FCM taps and deeplinks go through the navigation queue (push_tap_routing.dart,
///              pending_navigation.dart) — nothing routes past the lock; DeeplinkHandler is started
///              once in main(), not per build; the call notifier is made by startup; a call that ends
///              over the locked keyguard drops the queued navigation before the Activity finishes).
///              Earlier 2026-11-30 (UpdateRequiredGate above AppLockGate: the update screen once the server refuses this build). Earlier 2026-11-27 (wallet removed: the security alert no longer speaks of assets; comments
///              no longer name wallet routes or the wallet's toasts). Earlier 2026-11-22 (no account or conversation id in a log line — logRef; a tap on a push
///              whose row is no message opens the Friends tab when it was a contact notice the queue
///              just handled, else the chat list). Earlier 2026-11-22 (watches contactSyncProvider — the contact backup's restore, block-tag
///              replace and periodic write while signed in; a friend notification's tap opens the
///              Friends tab — NotificationService.onRouteTap). Earlier 2026-11-22 (watches gv2InviteNotifierProvider — an invite arriving while the app is open is notified). Earlier 2026-11-21 (starts the 1:1 outbox with the global router). Earlier 2026-11-21 (/call is pushed for an incoming call when CallState.inAppIncoming is set —
///              iOS with no CallKit window, the in-app screen is the only incoming UI). Earlier
///              2026-11-20 (comment: no v1 group pushes). Earlier 2026-11-20 (a tapped push whose message id is a row of the group queue opens that group's chat — Gv2Runtime.conversationOfPush). Earlier 2026-11-13 (watches gv2RuntimeProvider — group protocol v2, behind a flag).
///              Earlier 2026-08-07 (metadata-min Batch 2: 1:1 push deep-link restored
///              WITHOUT re-exposing sender identity. The push no longer carries a
///              conversationId (masked), only the opaque per-row messageId, so
///              openChatFromPush() resolves the local room on-device via
///              MessageDao.getMessageById (fetchPending fallback on a cold tap) —
///              no Notification Service Extension / Swift crypto duplication. Local
///              notifications + group pushes still take the conversationId fast
///              path. Earlier 2026-08-03 (notification tap fires convergeRoom()
///              before /chat navigation).
///              Earlier 2026-05-07 (expiredHard listener now attempts silent
///              challenge-response re-auth via local identity
///              (Keystore/Keychain) before falling back to SnackBar +
///              /welcome nav. 2026-05-07 server-side
///              publish-before-subscribe race occasionally bounced
///              both iPhone + Galaxy users to onboarding screen even
///              though their identity was intact; this client-side
///              guard recovers silently when the server is healthy.
///              Earlier 2026-05-06: cold-launch auto-download of the
///              Gemma 4 E2B AI model removed — single-point gating now
///              lives on the SnowChat AI tile (ai_chat_tile.dart);
///              iPhone 13 (4 GB) testing showed the eager 2.9 GB fetch
///              made the whole app unusable for low-RAM devices that
///              could never load the model in the first place. Earlier
///              same-day option 1 hardening: idle listener queries
///              snowchat/keyguard and runs SystemNavigator.pop()
///              instead of router.pop() when the keyguard is still
///              locked, so the chat / wallet route underneath /call
///              does not become visible on the lock screen via
///              MainActivity's showWhenLocked manifest flag.
///              Earlier 2026-05-03 (Phase 11): TokenManager.events
///              expiredHard listener — SnackBar + nav to /welcome.)
///
/// @functions
///  - SnowChatApp: app root ConsumerWidget, configures MaterialApp.router
///  - snowTheme(): factory for Material ThemeData based on dark mode
///  - rootScaffoldMessengerKey: global ScaffoldMessenger handle (app-level SnackBars)
///  - tokenEventHandlerProvider: one container's TokenManager events — the expiredHard recovery, QA-5's deviceReplaced
///  - securityAlertListenerProvider: one container's socket security alert (unauthorized login attempt) dialog
///  - _showSecurityAlert(): the security alert dialog on the root navigator

import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show SystemNavigator;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../core/security/keyguard_overlay.dart';
import '../core/storage/encrypted_database.dart' show EncryptedDatabasePaths, startWithEmptyDatabase;
import '../core/storage/secure_storage.dart';
import 'database_damaged_screen.dart';
import 'device_account.dart' show accountDataProbeAtStartProvider;
import 'app_lock_gate.dart';
import 'update_required_gate.dart';
import 'account_suspended_gate.dart';
import 'device_replaced_gate.dart';
import '../core/network/device_replacement.dart';
import '../core/network/account_suspension.dart';
import 'keyboard_behavior.dart';
import '../core/network/token_manager.dart';
import '../features/group/providers/gv2_group_provider.dart' show gv2InviteNotifierProvider, gv2JoinRequestNotifierProvider;
import '../shared/constants/colors.dart';

import 'pending_navigation.dart';
import 'providers.dart';
import 'push_tap_routing.dart';
import 'router.dart';
import 'startup_waiting_screen.dart';
import 'wipe_incomplete_gate.dart';

/// At /call → idle transition, finish the Activity if the keyguard is
/// still locked; otherwise just pop /call.
///
/// Why finish on locked: the call was shown over the keyguard (MainActivity
/// lets only a call do that — SC-37 / D7, D15); once it is over, the app
/// goes back behind the lock screen. Navigation queued meanwhile is dropped:
/// the next start is a cold, locked one.
Future<void> _maybeFinishOnKeyguardElsePop(PendingNavigation queue) async {
  if (await KeyguardOverlayChannel.isKeyguardLocked()) {
    queue.discard();
    await SystemNavigator.pop();
    return;
  }
  // Unlocked path: do nothing here. _CallRouteHost (router.dart) already
  // popped /call synchronously the moment status flipped to idle; the user
  // is now on the underlying chat route they had open before the
  // call, which is the desired UX when the device was already unlocked.
}

/// Backwards compat alias — router.dart's rootNavigatorKey points at GoRouter's
/// main navigator, so global dialog display reuses it.
final securityAlertNavigatorKey = rootNavigatorKey;

/// Global ScaffoldMessenger handle: SnackBars that do not belong to one
/// screen (the hard token expiry notice below) regardless of screen
/// lifecycle. Wired to MaterialApp.scaffoldMessengerKey.
final rootScaffoldMessengerKey = GlobalKey<ScaffoldMessengerState>();

/// Device test P4, review round 8 (R8-1): the token event handling of ONE
/// provider container — the expiredHard recovery (2026-05-07: a silent
/// challenge-response re-auth first, else the SnackBar and /welcome, or
/// SystemNavigator.pop() in the background) and QA-5's deviceReplaced fact.
///
/// It subscribes to THIS container's TokenManager and cancels in onDispose.
/// Before, the subscription was made once per process (a top-level flag set by
/// the first SnowChatApp build), so a container started by
/// RestartWidget.restartRoot — Reset App since 2026-08-04, and since review 7
/// every restore or sign-up of another account — never had one: its
/// TokenManager's expiredHard and deviceReplaced reached nobody, while the one
/// subscription left pointed at the disposed container's manager. Watched by
/// SnowChatApp once start-up is done (2026-05-07 +267: one subscription per
/// container, not one per build — a build-time listen had piled up ~40).
final tokenEventHandlerProvider = Provider<void>((ref) {
  final tokenManager = ref.watch(tokenManagerProvider);
  final secureStorage = ref.read(secureStorageProvider);
  var disposed = false;

  // 2026-05-07 auto re-auth dedup, per container: several expiredHard events
  // in one window (simultaneous API calls all hitting 401) would otherwise
  // start parallel authenticate() calls — only the first runs; the rest do
  // nothing until it settles.
  var autoReauthInflight = false;

  // 2026-05-07 (refresh-race recovery) — a server-side false-positive family
  // revoke (publish-before-subscribe race, fixed in RefreshTokenManager
  // 2026-05-07) used to bounce both iPhone and Galaxy users all the way to
  // the onboarding screen even though the local identity (Keystore/Keychain)
  // was intact; only a manual swipe-restart recovered.
  //
  // The right way — try challenge-response re-auth FIRST, before the
  // SnackBar / /welcome. The local identity outlives a token wipe (it lives
  // in secure storage, not in TokenManager state), so any 3x refresh failure
  // recovers silently as long as the server is reachable and the user has
  // not actually logged out. Fallback (no local identity, or the re-auth
  // fails): SnackBar + /welcome, where the user restores from the recovery
  // phrase or creates a fresh identity.
  //
  // TokenManager cleared its snapshot before emitting expiredHard, so
  // authenticate() goes through the auth-exempt /auth/challenge +
  // /auth/verify pair (api_client.dart) — no recursive ensureFresh deadlock.
  Future<void> recoverSession() async {
    // SC-61: the app reset closed the manager — no login now.
    if (disposed || tokenManager.isClosed) return;
    // QA-5: another phone took the account — logging in here by itself
    // would take it back or warn that phone; the user decides on the screen
    // that says so (DeviceReplacedGate).
    if (deviceReplaced.value) return;
    if (autoReauthInflight) {
      debugPrint('[TokenManager:expiredHard] auto re-auth already '
          'in-flight — second event suppressed');
      return;
    }
    autoReauthInflight = true;
    try {
      // (1) Local identity check. SnowChat's identity persists in the
      // Keystore/Keychain, unaffected by TokenManager.clear(). If it is
      // there, automatic re-auth via challenge-response is possible.
      final hasLocal = await ref.read(identityManagerProvider).hasIdentity();

      // SC-61: closed while the identity was being checked; or the
      // container went (a restart) — its successor handles its own manager.
      if (disposed || tokenManager.isClosed) return;
      if (hasLocal) {
        try {
          final snapshot = await ref.read(authServiceProvider).authenticate();
          // The container went while the login ran: its manager takes no
          // login — closed, it logs that session out on the server (R-08)
          // and refuses it, so nothing is stored for the next container.
          if (disposed) tokenManager.close();
          await tokenManager.setFromLogin(snapshot);
          debugPrint('[TokenManager:expiredHard] auto re-auth '
              'succeeded — staying on current route, no UI change');
          return;
        } on TokenManagerClosed {
          // R9-D2: the reset closed the manager (SC-61) or the container went
          // while the login ran — the login was refused (and ended, R-08).
          // The reset or the next container owns what happens next: no
          // SnackBar, no /welcome, no SystemNavigator.pop.
          debugPrint('[TokenManager:expiredHard] auto re-auth refused — '
              'manager closed, no fallback');
          return;
        } on AccountSuspended {
          // Stage 3-3: AccountSuspendedGate covers the app; nothing is
          // navigated or closed — the account may be resumed.
          debugPrint('[TokenManager:expiredHard] account suspended');
          return;
        } catch (e) {
          debugPrint('[TokenManager:expiredHard] auto re-auth '
              'failed: ${e.runtimeType} — falling back');
          // fall through to fallback flow
        }
      } else {
        debugPrint('[TokenManager:expiredHard] no local identity — '
            'going to /welcome');
      }
      // R9-D2: the reset closed the manager while the login ran (it failed
      // offline, say) — the reset owns what happens next (SC-61); a gone
      // container's successor handles its own manager.
      if (disposed || tokenManager.isClosed) return;

      // Fallback. Behavior depends on app lifecycle:
      //
      // FG (resumed):
      //   SnackBar + router.go('/welcome'). User sees the message and the
      //   welcome screen takes them through Restore-from-Backup or fresh
      //   identity creation.
      //
      // BG (paused/inactive/hidden/detached):
      //   router.go() is silently dropped because the framework is not
      //   painting frames; the user would resume to a /chat screen with
      //   broken auth state and the SnackBar already gone (Galaxy field
      //   report 2026-05-07). Instead SystemNavigator.pop() exits the app
      //   cleanly. The next launch goes through cold start, which always
      //   tries challenge re-auth via the secure-storage identity, and
      //   recovers transparently when the original failure was transient
      //   (a network blip during the BG proactive refresh).
      final lifecycle = WidgetsBinding.instance.lifecycleState;
      final isResumed = lifecycle == AppLifecycleState.resumed;
      if (!isResumed) {
        debugPrint('[TokenManager:expiredHard] app in $lifecycle — '
            'SystemNavigator.pop() so cold-start recovers');
        try {
          await SystemNavigator.pop();
        } catch (e) {
          debugPrint('[TokenManager:expiredHard] pop failed: $e');
        }
        return;
      }
      final messenger = rootScaffoldMessengerKey.currentState;
      messenger?.showSnackBar(
        const SnackBar(
          content: Text('Session expired. Please log in again.'),
          behavior: SnackBarBehavior.floating,
        ),
      );
      // This container's router, read now (it is rebuilt when the onboarded
      // state changes). Deferred so the SnackBar gets a frame before the
      // route change.
      final router = ref.read(routerProvider);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (disposed) return;
        try {
          router.go('/welcome');
        } catch (e) {
          debugPrint('[TokenManager:expiredHard] nav failed: $e');
        }
      });
    } finally {
      autoReauthInflight = false;
    }
  }

  final sub = tokenManager.events.listen((event) async {
    if (event.type == TokenEventType.deviceReplaced) {
      // QA-5: kept, so a restart does not log in by itself either.
      await noteDeviceReplaced(secureStorage);
      return;
    }
    if (event.type != TokenEventType.expiredHard) return;
    await recoverSession();
  });
  ref.onDispose(() {
    disposed = true;
    sub.cancel();
  });

  // R9-D1 (QA-5): a deviceReplaced emitted during start-up — another phone
  // took the account while this one was closed, and start-up's first
  // authenticated request was refused — reached no listener. Caught up here,
  // once per container, BEFORE the expiredHard catch-up: noteDeviceReplaced
  // raises deviceReplaced at once (before its first await), so a recovery
  // started below logs nothing in by itself.
  if (tokenManager.deviceReplacedRefused) unawaited(noteDeviceReplaced(secureStorage));

  // An expiredHard emitted during start-up — a refresh the server refused
  // before this handler existed (a session ended while the app was closed,
  // an account suspended) — was lost: the app sat with no tokens and never
  // logged in again. Caught up here, once per container.
  if (tokenManager.hardExpired) unawaited(recoverSession());
});

/// The socket's unauthorized_login_attempt alert of ONE provider container:
/// a dialog that tells the user another device tried to sign in to the
/// account. It subscribes to THIS container's SocketManager and cancels in
/// onDispose, so a container restarted by RestartWidget.restartRoot listens to
/// its own socket and the disposed one's subscription goes with it. Before
/// (found in review 8), SnowChatApp listened in build — one more subscription
/// on every rebuild, never cancelled, and one more dialog per alert for each.
/// Watched by SnowChatApp once start-up is done.
final securityAlertListenerProvider = Provider<void>((ref) {
  final socketManager = ref.watch(socketManagerProvider);
  final sub = socketManager.onUnauthorizedLoginAttempt.listen((_) {
    _showSecurityAlert();
  });
  ref.onDispose(sub.cancel);
});

/// Shows the security alert dialog on the root navigator, when one is mounted.
void _showSecurityAlert() {
  final ctx = securityAlertNavigatorKey.currentContext;
  if (ctx == null) return;
  showDialog(
    context: ctx,
    barrierDismissible: false,
    builder: (_) => AlertDialog(
      backgroundColor: SnowColors.surface,
      title: const Row(
        children: [
          Icon(Icons.warning_amber_rounded, color: SnowColors.error, size: 28),
          SizedBox(width: 10),
          Expanded(
            child: Text('Security Alert',
                style: TextStyle(color: SnowColors.error, fontSize: 18)),
          ),
        ],
      ),
      content: const Text(
        'Another device attempted to access your account.\n\n'
        'If this wasn\'t you, your recovery phrase may be compromised. '
        'Consider creating a new identity.',
        style: TextStyle(color: SnowColors.textSecondary, height: 1.5),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(ctx).pop(),
          child: const Text('Dismiss'),
        ),
      ],
    ),
  );
}

class SnowChatApp extends ConsumerWidget {
  const SnowChatApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // [+248 reverted 2026-05-05] Removed prior eager `ref.read(callProvider)`.
    // It was meant to kick the dependency chain before appStartupProvider
    // gates the tree, racing the cold-launch DECLINE 3s window. But it bound
    // ref.listen<CallState>(callProvider, ...) to a freshly-built _IdleCallNotifier
    // instance whose underlying _UnavailableCallService throws on acceptCall —
    // resulting in iOS FG/BG receive flow: CallKit accept fires (green capsule)
    // but the listener attached to _IdleCallNotifier never sees the
    // incoming → connecting/active transition (real CallNotifier rebuild
    // creates a fresh state stream). Symptom: green CallKit indicator
    // appears, ActiveCallScreen never pushes. Decline race is handled by
    // the BG isolate D-2 pipeline once that lands, not here.

    // Wait for app startup initialization (secure storage check) before routing
    final startup = ref.watch(appStartupProvider);
    // One startup at a time: the waiting screen stays while it runs again, and
    // its timer, its button or a resume must not start a second one beside it.
    void runStartupAgain() {
      if (!ref.read(appStartupProvider).isLoading) ref.invalidate(appStartupProvider);
    }

    return startup.when(
      data: (outcome) {
        // A screen that asks the user something goes as soon as startup runs
        // again: its buttons are about what the run before found ("start with
        // no messages" would set the new message store aside).
        if (startup.isLoading &&
            (outcome == AppStartupOutcome.wipeIncomplete || outcome == AppStartupOutcome.databaseDamaged)) {
          return _starting();
        }
        if (outcome == AppStartupOutcome.wipeIncomplete) {
          // Account-switch isolation §4.4: start-up could not finish a wipe
          // a dead process left. Nothing is read or wired; Try again runs
          // start-up again (the marker stays, so it retries the wipe).
          return MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: snowTheme(),
            home: WipeIncompleteScreen(onRetry: () async {
              runStartupAgain();
              return true;
            }),
          );
        }
        if (outcome == AppStartupOutcome.waitingForUnlock) {
          // BFU, or an Android key store that does not answer: nothing is
          // read, nothing is wired — a content-free screen that runs startup
          // again once secure storage can be read.
          return MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: snowTheme(),
            home: StartupWaitingScreen(
              protectedDataAvailable: SecureStorageService
                  .protectedDataAvailabilityChanges(),
              keyStoreFailed: Platform.isAndroid,
              onRetry: runStartupAgain,
            ),
          );
        }
        if (outcome == AppStartupOutcome.databaseDamaged) {
          // F-07: the user decides what happens to a message store that does
          // not open; nothing of the account is read or wired before.
          return MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: snowTheme(),
            home: DatabaseDamagedScreen(
              onRetry: runStartupAgain,
              onStartEmpty: () async {
                startWithEmptyDatabase(await EncryptedDatabasePaths.resolve());
                runStartupAgain();
              },
            ),
          );
        }
        final router = ref.watch(routerProvider);

        // Eagerly initialize services that must run at app start
        final db = ref.read(snowDatabaseProvider); // DB persistence

        // Perf: Pre-warm drift — trigger LazyDatabase.resolve + onCreate/onUpgrade
        // in background so first real query (from chat screens / restoreIdentity)
        // doesn't block PIN setup UI. Saves ~1.9s on iOS fresh install where
        // CREATE TABLE ×10 + indexes runs inside drift.
        unawaited(db.customStatement('SELECT 1').catchError((e) {
          debugPrint('[AppStartup] drift pre-warm failed: $e');
        }));
        // Account-switch isolation §4.2 / §4.7: whether this phone holds an
        // account's data, computed once per container now that the database
        // opens — the app lock reads it synchronously.
        ref.read(accountDataProbeAtStartProvider);

        ref.read(pushServiceProvider);  // Push notification listener
        ref.read(voipPushServiceProvider);  // iOS PushKit (Phase E-2)
        // The call plugin's listener in this engine (CallKitManager) from the
        // start, whatever the route: the plugin replays to a new engine what
        // it did not get (an answer or a decline made before the engine ran),
        // and the call notifier reads the rest from the records (design
        // 2026-12-18 §8.1).
        ref.read(callKitManagerProvider);

        // Group protocol v2: kept alive here so that it is built — and
        // rebuilt — as soon as an account is signed in and the sealed sender
        // service is up. Null where this build pins no server keys.
        ref.watch(gv2RuntimeProvider);

        // FCM push token auto-sync — watches authToken changes. The fresh-signup
        // path (onboarding → register → authenticate) sets authToken without
        // restarting the app, so PushService.initialize()'s inline register call
        // (which ran at boot before device_id existed) is the only attempt
        // unless this watcher kicks. Keeping it alive here ensures the
        // null→non-null transition triggers retryTokenRegistration().
        ref.watch(pushTokenAutoSyncProvider);

        // App icon badge updater — keeps the launcher count in sync with
        // drift's unread sum (Samsung One UI via ShortcutBadger / Pixel via
        // notification dot / iOS via APNs + this fallback while the app is
        // alive). Watching here keeps the underlying stream subscription
        // alive for the lifetime of the root widget.
        ref.watch(appBadgeUpdaterProvider);

        // A group invite that arrives while the app is open gets a local
        // notification (an open app shows no push).
        ref.watch(gv2InviteNotifierProvider);
        // A community join request that starts waiting for this admin gets a
        // local notification (before, it waited silently in the info screen).
        ref.watch(gv2JoinRequestNotifierProvider);

        // The friend list's backup on the server: restored once on a new
        // install, the block tags replaced, written on its own period.
        ref.watch(contactSyncProvider);

        // SC-37: every move from outside (notification and push taps,
        // banner taps, deeplinks) goes through the navigation queue, which
        // opens it only while the app is set up and unlocked.
        final pendingNavigation = ref.read(pendingNavigationProvider);
        ref.read(pushTapRoutingProvider);

        // Phase 6: Single global router that drains all incoming messages
        // through the MessageQueue. ChatNotifier no longer subscribes to
        // socket events for messages — it only watches drift.
        ref.read(globalMessageRouterProvider).start();

        // The 1:1 outbox: sends what was written while offline (also in an
        // earlier run of the app) and keeps sending on every reconnect.
        ref.read(directOutboxProvider).start();

        // Phase 8.2 VoIP — the CallNotifier is made by appStartupProvider at
        // its end (SC-37: not here — a build needs a frame, and behind the
        // keyguard none comes). The listeners below keep it alive.

        // Phase 8.2 VoIP — receiver-side auto-navigation to /call.
        // chat_screen pushes /call manually for the caller after startCall(),
        // but the callee path has no UI handler — without this the receiver
        // stays on the chat list while WebRTC negotiates in the background.
        //
        // [2026-04-19 root cause] Prior attempt: yield a frame via
        // addPostFrameCallback → on iPhone receiver the callback itself never fired.
        // Cause: when the incoming signal arrives, no widget watches callProvider
        // (/call not mounted, no other watchers) → Riverpod doesn't schedule a frame
        // → it sits in the postFrame queue forever. Android worked by accident
        // because the native CallKit ACCEPT intent forcibly triggered a foreground frame.
        // Fix: call router.push directly — push triggers navigator markNeedsBuild →
        // frame is scheduled.
        ref.listen<CallState>(callProvider, (prev, next) {
          // outgoing/incoming/connecting/active — every stage of the call lifecycle.
          // If outgoing is missed, on the caller side chat_screen's `await startCall()`
          // blocks until WebRTC setup completes (~5-6s) before pushing → UI shows late.
          final isInCall = next.status == CallStatus.outgoing ||
              next.status == CallStatus.incoming ||
              next.status == CallStatus.connecting ||
              next.status == CallStatus.active;
          if (!isInCall) return;
          // V3: the in-app incoming screen (iOS, no CallKit window) is
          // entered by a flag change within `incoming`, not a status change.
          final enteringInAppIncoming = next.status == CallStatus.incoming &&
              next.inAppIncoming &&
              !(prev?.inAppIncoming ?? false);
          if (prev?.status == next.status && !enteringInAppIncoming) return;
          // 2026-05-05 — v211 revert, WhatsApp/Signal policy adopted. The incoming UI
          // is owned solely by OS-level CallKit (iOS) / ConnectionService (Android).
          // Dart auto-push blocked so the in-app IncomingCallScreen is not shown.
          //
          // Branches:
          //  - every platform/lifecycle: incoming → no /call route push
          //
          // Reasons:
          //  - WhatsApp/Signal pattern — banner only. Users have learned the banner.
          //  - v211's dual-UI (banner + in-app full screen at the same time on iOS FG)
          //    caused UX confusion (user report: "both the incoming banner and the incoming screen").
          //  - it was v207's original intent, and the PushKit native CallKit display is reliable.
          //  - the risk of missing the small top banner is solved by learning. Clarity comes before dual-UI.
          //
          // Impact: on iOS FG incoming, the user sees only the CallKit small banner.
          // On accept, CallKit accept event → CallNotifier acceptCall path as is.
          // The existing IncomingCallScreen widget is unreachable by route (the router's
          // `case CallStatus.incoming` branch is dead code but is kept for router
          // simplicity — can be cleaned up later).
          //
          // V3 (2026-11-21): except when no CallKit window came up for the
          // call (iOS, VoIP push not delivered) — then CallNotifier sets
          // inAppIncoming and the in-app IncomingCallScreen is the only
          // incoming UI. Design: TO-DO/2026-11-21-voip-ring-end-design.md.
          if (next.status == CallStatus.incoming && !next.inAppIncoming) {
            return;
          }
          // GoRouter doesn't dedupe if /call is already on the stack, so check
          // currentConfiguration before pushing (prevents duplicate stack entries).
          final currentPath = router.routerDelegate.currentConfiguration.uri.path;
          if (currentPath == '/call') {
            return;
          }
          router.push('/call');
        });

        // 2026-05-04 fix: BG-resilient auto-pop for /call when status returns
        // to idle. The widget-tree level `ref.listen` inside `_CallRouteHost`
        // (router.dart:585) only fires when the widget actually rebuilds —
        // when the app is backgrounded during a call and the call ends in
        // BG, that listener may not fire (Flutter pauses non-essential
        // rebuilds). This global listener fires regardless.
        //
        // 2026-05-06 keyguard branch: when the keyguard is still locked at
        // call end, finish the Activity instead of popping into the
        // underlying route. MainActivity shows over the keyguard only for a
        // call (SC-37 — a proven accept or a call Dart started) and the app
        // lock covers everything but the call screen; once the call is over
        // SystemNavigator.pop() finishes the Activity, returning the user to
        // the lock screen.
        ref.listen<CallState>(callProvider, (prev, next) {
          if (next.status == CallStatus.idle &&
              prev?.status != CallStatus.idle) {
            // The keyguard finish must NOT gate on the current route. Other
            // listeners (router.dart's _CallRouteHost listener + post-frame
            // callback) pop /call synchronously the moment status becomes
            // idle, so by the time this async-aware listener fires the route
            // is already on /chat (or whatever was underneath). The lock
            // screen exposure is the same regardless of which route is on
            // top — query the keyguard and finish the Activity if locked.
            _maybeFinishOnKeyguardElsePop(pendingNavigation);
          }
        });

        // Phase 11 — the TokenManager's expiredHard / deviceReplaced events:
        // handled by this container's tokenEventHandlerProvider (review 8,
        // R8-1 — one subscription per provider container, so a container
        // RestartWidget restarted handles its own manager's events too).
        ref.listen<TokenSnapshot?>(tokenSnapshotProvider, (_, __) {});
        ref.watch(tokenEventHandlerProvider);

        // Security alerts via socket: this container's
        // securityAlertListenerProvider — one subscription per provider
        // container, not one per build (review 8).
        ref.watch(securityAlertListenerProvider);

        // [2026-04-19] Removed outer Navigator wrapper — root cause of the
        // receiver-side symptom where GoRouter push reached /call but _CallRouteHost
        // never mounted. The outer Navigator wrapped GoRouter's RouterDelegate output
        // a second time and blocked route-change propagation. securityAlert dialog
        // can produce the same effect via GoRouter's _rootNavigatorKey
        // (router.dart's rootNavigatorKey).
        return MaterialApp.router(
          title: 'SnowChat',
          debugShowCheckedModeBanner: false,
          theme: snowTheme(),
          routerConfig: router,
          scaffoldMessengerKey: rootScaffoldMessengerKey,
          // A tap outside the focused text field closes the keyboard, on
          // iOS too (keyboard_behavior.dart); the app locks again after the
          // auto-lock delay in the background (app_lock_gate.dart).
          builder: (context, child) => DismissKeyboardOnTapOutside(
            // Account-switch isolation §4.4: a wipe that did not finish covers
            // everything, the app lock included (the wipe removed the passcode).
            child: WipeIncompleteGate(
              child: UpdateRequiredGate(
                child: AccountSuspendedGate(
                  child: AppLockGate(
                    // QA-5: under the app lock — its "Reset this phone" wipes the phone.
                    child: DeviceReplacedGate(child: child ?? const SizedBox()),
                  ),
                ),
              ),
            ),
          ),
        );
      },
      loading: _starting,
      error: (_, __) {
        // On error, still show router (will go to welcome)
        final router = ref.watch(routerProvider);
        return MaterialApp.router(
          title: 'SnowChat',
          debugShowCheckedModeBanner: false,
          theme: snowTheme(),
          routerConfig: router,
          scaffoldMessengerKey: rootScaffoldMessengerKey,
          // A tap outside the focused text field closes the keyboard, on
          // iOS too (keyboard_behavior.dart); the app locks again after the
          // auto-lock delay in the background (app_lock_gate.dart).
          builder: (context, child) => DismissKeyboardOnTapOutside(
            // Account-switch isolation §4.4: a wipe that did not finish covers
            // everything, the app lock included (the wipe removed the passcode).
            child: WipeIncompleteGate(
              child: UpdateRequiredGate(
                child: AccountSuspendedGate(
                  child: AppLockGate(
                    // QA-5: under the app lock — its "Reset this phone" wipes the phone.
                    child: DeviceReplacedGate(child: child ?? const SizedBox()),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  /// Startup is running: nothing of the app is known yet.
  static Widget _starting() => MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: snowTheme(),
        home: const Scaffold(
          backgroundColor: SnowColors.background,
          body: Center(
            child: CircularProgressIndicator(color: SnowColors.primary),
          ),
        ),
      );
}

ThemeData snowTheme() => ThemeData(
      brightness: Brightness.dark,
      scaffoldBackgroundColor: SnowColors.background,
      colorScheme: const ColorScheme.dark(
        primary: SnowColors.primary,
        surface: SnowColors.surface,
        error: SnowColors.error,
      ),
      appBarTheme: const AppBarTheme(
        backgroundColor: SnowColors.background,
        elevation: 0,
        centerTitle: true,
        titleTextStyle: TextStyle(
          color: SnowColors.textPrimary,
          fontSize: 18,
          fontWeight: FontWeight.w600,
        ),
        iconTheme: IconThemeData(color: SnowColors.primary),
      ),
      bottomNavigationBarTheme: const BottomNavigationBarThemeData(
        backgroundColor: SnowColors.surface,
        selectedItemColor: SnowColors.primary,
        unselectedItemColor: SnowColors.textTertiary,
        type: BottomNavigationBarType.fixed,
        elevation: 0,
      ),
      cardTheme: const CardThemeData(
        color: SnowColors.surface,
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.all(Radius.circular(16)),
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: SnowColors.surfaceVariant,
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(24),
          borderSide: BorderSide.none,
        ),
        hintStyle: const TextStyle(color: SnowColors.textTertiary),
        contentPadding:
            const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
      ),
      textTheme: const TextTheme(
        headlineLarge: TextStyle(
          color: SnowColors.textPrimary,
          fontSize: 28,
          fontWeight: FontWeight.bold,
        ),
        headlineMedium: TextStyle(
          color: SnowColors.textPrimary,
          fontSize: 22,
          fontWeight: FontWeight.w600,
        ),
        bodyLarge: TextStyle(color: SnowColors.textPrimary, fontSize: 16),
        bodyMedium: TextStyle(color: SnowColors.textSecondary, fontSize: 14),
        bodySmall: TextStyle(color: SnowColors.textTertiary, fontSize: 12),
      ),
      dividerTheme: const DividerThemeData(
        color: SnowColors.divider,
        thickness: 0.5,
        space: 0,
      ),
      elevatedButtonTheme: ElevatedButtonThemeData(
        style: ElevatedButton.styleFrom(
          backgroundColor: SnowColors.primary,
          foregroundColor: SnowColors.background,
          minimumSize: const Size(double.infinity, 48),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(24),
          ),
          textStyle: const TextStyle(
            fontSize: 16,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: SnowColors.primary,
          side: const BorderSide(color: SnowColors.primary),
          minimumSize: const Size(double.infinity, 48),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(24),
          ),
          textStyle: const TextStyle(
            fontSize: 16,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
    );

