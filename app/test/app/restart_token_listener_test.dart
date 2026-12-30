/// @file        restart_token_listener_test.dart
/// @description Device test P4, review round 8 (R8-1): SnowChatApp's token event handling — the expiredHard recovery
///              and QA-5's deviceReplaced fact (tokenEventHandlerProvider) — belongs to each provider container. A
///              container started by RestartWidget.restartRoot (Reset App since 2026-08-04, and since review 7 every
///              restore or sign-up of another account) handles its own TokenManager's events, the disposed
///              container's subscription is cancelled, and each container subscribes once. Before the fix the
///              handling was registered once per process (a top-level flag in app.dart) on the TokenManager of the
///              FIRST container, so a restarted one's expiredHard and deviceReplaced reached nobody.
///              Review round 9, on a REAL TokenManager: a refresh in flight when the container is disposed writes
///              nothing and arms no timer (R9-1); a deviceReplaced refusal of the start-up — before the handler
///              existed — is caught up: DeviceReplacedGate shows and the fact is kept for the next cold start (R9-D1);
///              an expiredHard recovery whose login lands, or fails, after the app reset closed the manager runs no
///              fallback (R9-D2).
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-19
/// @lastUpdated 2026-12-30 (app 1033: one start at a time behind the waiting screen; a question about the message store goes while startup runs). Earlier 2026-12-19 (review 9: R9-1, R9-D1 and R9-D2 — merged from token_handler_review9_test.dart, with the
///              R9-1 case and the failed-login variant of R9-D2 added).
///              Earlier 2026-12-19 (review 8: the socket's security alert (securityAlertListenerProvider) — one subscription
///              per container however many builds, cancelled by a restart; each container has its own SocketManager and
///              the router uses the root navigator key, as the app's does, so the alert's dialog shows).
///              Earlier 2026-12-19 (renamed from restart_token_listener_review8_test.dart; the Reset App case, the cancelled
///              subscription and one subscription per container added)
///
/// @functions
///  - _Tokens: a TokenManager whose events the test emits (counts its subscriptions; closed as by the app reset)
///  - _Socket: a SocketManager whose security alerts the test emits (counts its subscriptions)
///  - _Auth: the recovery's challenge-response login, held until the test lets it land (or fail)
///  - _commonOverrides(): the start-up dependencies both pumps fake
///  - _pump(): SnowChatApp under the root RestartWidget, every start-up dependency faked
///  - _pumpReal(): the same with a REAL TokenManager; the faked start-up does what appStartupProvider does on a cold
///    start with a stored session: hydrate it, then (when it has expired) make an authenticated request — Step 4's
///    E2EE init → ApiClient pre-flight ensureFresh, awaited, so the refresh's outcome lands before start-up returns
///  - main(): the cases
library;

import 'dart:async';
import 'dart:io';

import 'package:fake_async/fake_async.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:snowchat/app/app.dart';
import 'package:snowchat/app/database_damaged_screen.dart';
import 'package:snowchat/app/pending_navigation.dart';
import 'package:snowchat/app/providers.dart';
import 'package:snowchat/app/restart_widget.dart';
import 'package:snowchat/app/router.dart';
import 'package:snowchat/app/startup_waiting_screen.dart';
import 'package:snowchat/core/call/call_service.dart';
import 'package:snowchat/core/call/voip_push_service.dart';
import 'package:snowchat/core/crypto/identity_manager.dart';
import 'package:snowchat/core/messaging/direct_outbox.dart';
import 'package:snowchat/core/messaging/global_message_router.dart';
import 'package:snowchat/core/network/auth_service.dart';
import 'package:snowchat/core/network/device_replacement.dart';
import 'package:snowchat/core/network/socket_manager.dart';
import 'package:snowchat/core/network/token_manager.dart';
import 'package:snowchat/core/notifications/push_service.dart';
import 'package:snowchat/core/security/passcode.dart';
import 'package:snowchat/core/storage/database.dart';
import 'package:snowchat/features/group/providers/gv2_group_provider.dart';
import 'package:snowchat/app/push_tap_routing.dart';

import '../core/crypto/identity_test_support.dart';
import '../core/storage/documents_directory.dart';
import '../features/call/fake_call_kit.dart';

/// The TokenManager of one container: the test emits its events.
class _Tokens extends Fake implements TokenManager {
  final controller = StreamController<TokenEvent>.broadcast();

  /// How many times the events were asked for (one subscription each).
  int subscriptions = 0;

  /// Closed by the app reset (SC-61).
  bool closed = false;

  @override
  Stream<TokenEvent> get events {
    subscriptions++;
    return controller.stream;
  }

  @override
  bool get isClosed => closed;
  @override
  bool get hardExpired => false;
  @override
  bool get deviceReplacedRefused => false;
  @override
  TokenSnapshot? get snapshot => null;
  @override
  void dispose() {}
}

/// The identity store: counts the expiredHard recovery's look-up.
class _Identity extends Fake implements IdentityManager {
  int checks = 0;

  /// Whether a local identity is on the device (the recovery then logs in).
  bool present = false;
  @override
  Future<bool> hasIdentity() async {
    checks++;
    return present;
  }
}

/// The challenge-response login of the recovery: held until the test lets it
/// land (or fail).
class _Auth extends Fake implements AuthService {
  final gate = Completer<TokenSnapshot>();
  int logins = 0;
  @override
  Future<TokenSnapshot> authenticate() {
    logins++;
    return gate.future;
  }
}

/// A session good for an hour.
TokenSnapshot _freshSession(String access) => TokenSnapshot(
      access: access,
      refresh: 'refresh-$access',
      accessExpAt: DateTime.now().toUtc().add(const Duration(hours: 1)),
      version: 1,
    );

/// A stored session whose access token has expired (the app was closed for
/// more than its lifetime) — what hydrateFromStorage loads on a cold start.
TokenSnapshot _expiredSession() => TokenSnapshot(
      access: 'stored-access',
      refresh: 'stored-refresh',
      accessExpAt: DateTime.now().toUtc().subtract(const Duration(minutes: 10)),
      version: 1,
    );

/// The settings reads of the gates.
class _Storage extends InMemorySecureStorage {
  @override
  Future<String?> getPreferredLanguage() async => null;
  @override
  Future<bool> getCallAlwaysRelay() async => false;
  @override
  Future<bool> getCallRequirePin() async => false;
  @override
  Future<bool> getCallShowCallerName() async => true;
  @override
  Future<bool> getBiometricLock() async => false;
  @override
  Future<int?> getAutoLockSeconds() async => null;
  @override
  Future<String?> getDisplayName() async => null;
}

/// No passcode on the device.
class _NoPasscode extends PasscodeStore {
  _NoPasscode() : super(InMemorySecureStorage());
  @override
  Future<bool> has() async => false;
}

class _NoCalls extends Fake implements CallService {
  @override
  Stream<CallServiceEvent> get events => const Stream.empty();
  @override
  Stream<CallSasEvent> get sasEvents => const Stream.empty();
  @override
  Stream<bool> get reconnectingEvents => const Stream.empty();
  @override
  Stream<UnboundCallEnd> get unboundEnds => const Stream.empty();
}

class _Db extends Fake implements SnowDatabase {
  @override
  Future<void> customStatement(String statement, [List<dynamic>? args]) async {}
}

class _Push extends Fake implements PushService {
  @override
  void clearNotificationShade() {}
}

class _VoipPush extends Fake implements VoipPushService {}

class _Router extends Fake implements GlobalMessageRouter {
  @override
  void start() {}
}

class _Outbox extends Fake implements DirectOutbox {
  @override
  void start() {}
}

/// The SocketManager of one container: the test emits its security alerts.
class _Socket extends Fake implements SocketManager {
  final controller = StreamController<Map<String, dynamic>>.broadcast();

  /// How many times the alerts were asked for (one subscription each).
  int subscriptions = 0;

  @override
  Stream<Map<String, dynamic>> get onUnauthorizedLoginAttempt {
    subscriptions++;
    return controller.stream;
  }
}

class _Nav extends Fake implements PendingNavigation {}

/// The start-up dependencies both pumps fake (everything but start-up itself,
/// the TokenManager and the login).
List<Override> _commonOverrides(_Identity identity, _Storage storage, [List<_Socket>? sockets]) => [
      identityManagerProvider.overrideWithValue(identity),
      secureStorageProvider.overrideWithValue(storage),
      passcodeStoreProvider.overrideWithValue(_NoPasscode()),
      routerProvider.overrideWith((ref) => GoRouter(navigatorKey: rootNavigatorKey, initialLocation: '/', routes: [
            GoRoute(path: '/', builder: (_, _) => const SizedBox()),
            GoRoute(path: '/welcome', builder: (_, _) => const SizedBox()),
          ])),
      snowDatabaseProvider.overrideWithValue(_Db()),
      pushServiceProvider.overrideWithValue(_Push()),
      voipPushServiceProvider.overrideWithValue(_VoipPush()),
      callKitManagerProvider.overrideWith((ref) => FakeCallKitManager()),
      gv2RuntimeProvider.overrideWith((ref) => null),
      pushTokenAutoSyncProvider.overrideWith((ref) {}),
      appBadgeUpdaterProvider.overrideWith((ref) {}),
      gv2InviteNotifierProvider.overrideWith((ref) {}),
      gv2JoinRequestNotifierProvider.overrideWith((ref) {}),
      contactSyncProvider.overrideWith((ref) {}),
      pushTapRoutingProvider.overrideWith((ref) {}),
      pendingNavigationProvider.overrideWithValue(_Nav()),
      globalMessageRouterProvider.overrideWithValue(_Router()),
      directOutboxProvider.overrideWithValue(_Outbox()),
      socketManagerProvider.overrideWith((ref) {
        final s = _Socket();
        sockets?.add(s);
        return s;
      }),
      callProvider.overrideWith((ref) => CallNotifier(callService: _NoCalls())),
    ];

/// SnowChatApp under the root RestartWidget with every start-up dependency
/// faked; each provider container's TokenManager is added to [tokens], its
/// SocketManager to [sockets] when given.
Future<void> _pump(WidgetTester tester, List<_Tokens> tokens, _Identity identity, _Storage storage,
    [List<_Socket>? sockets]) async {
  await tester.pumpWidget(RestartWidget(
    child: ProviderScope(
      overrides: [
        // Start-up reads the container's TokenManager (hydrate / login), as appStartupProvider does.
        appStartupProvider.overrideWith((ref) async {
          ref.read(tokenManagerProvider);
          return AppStartupOutcome.ready;
        }),
        tokenManagerProvider.overrideWith((ref) {
          final t = _Tokens();
          tokens.add(t);
          return t;
        }),
        ..._commonOverrides(identity, storage, sockets),
      ],
      child: const SnowChatApp(),
    ),
  ));
  await tester.pumpAndSettle();
}

/// SnowChatApp with a REAL TokenManager per container (added to [tokens]),
/// disposed with its container as tokenManagerProvider's onDispose does.
/// Start-up hydrates [stored] (here: setFromLogin, the same snapshot in
/// memory); with no [stored] it hydrates an expired session and then makes an
/// authenticated request — Step 4's E2EE init (signalSessionManager.initialize
/// → checkPreKeyCount) → ApiClient's pre-flight ensureFresh, which AWAITS the
/// refresh — so the refresh's outcome lands before start-up returns.
Future<void> _pumpReal(WidgetTester tester, List<TokenManager> tokens, _Identity identity, _Storage storage,
    RefreshFn refreshFn, {TokenSnapshot? stored, _Auth? auth}) async {
  await tester.pumpWidget(RestartWidget(
    child: ProviderScope(
      overrides: [
        appStartupProvider.overrideWith((ref) async {
          final tm = ref.read(tokenManagerProvider);
          await tm.setFromLogin(stored ?? _expiredSession());
          if (stored != null) return AppStartupOutcome.ready;
          try {
            await tm.ensureFresh(reason: 'pre-flight');
          } catch (_) {
            // signalSessionManager.initialize(): "E2EE init failed (non-fatal)".
          }
          return AppStartupOutcome.ready;
        }),
        tokenManagerProvider.overrideWith((ref) {
          final t = TokenManager(storage: storage, refreshFn: refreshFn);
          tokens.add(t);
          ref.onDispose(t.dispose);
          return t;
        }),
        if (auth != null) authServiceProvider.overrideWithValue(auth),
        ..._commonOverrides(identity, storage),
      ],
      child: const SnowChatApp(),
    ),
  ));
  // The hard-reject backoff (1 s, 2 s) runs on the test clock.
  for (var i = 0; i < 10; i++) {
    await tester.pump(const Duration(seconds: 1));
  }
  await tester.pumpAndSettle();
}

void main() {
  late List<_Tokens> tokens;
  late _Identity identity;
  late _Storage storage;
  late List<_Socket> sockets;

  setUp(() {
    // ensureFresh refuses outside the main isolate's owner (the real TokenManager cases).
    TokenManager.registerMainIsolateOwner();
    tokens = <_Tokens>[];
    identity = _Identity();
    storage = _Storage();
    sockets = <_Socket>[];
    deviceReplaced.value = false;
    addTearDown(() => deviceReplaced.value = false);
  });

  testWidgets(
      'a container restarted by RestartWidget handles its TokenManager\'s deviceReplaced and expiredHard',
      (tester) async {
    await _pump(tester, tokens, identity, storage);
    expect(tokens, hasLength(1));
    expect(tokens.first.subscriptions, 1, reason: 'one subscription per container, not one per build');

    // Control: the first container's deviceReplaced is kept (QA-5).
    tokens.first.controller.add(TokenEvent.deviceReplaced());
    await tester.pumpAndSettle();
    expect(deviceReplaced.value, isTrue, reason: 'control: the first container handles it');
    deviceReplaced.value = false;
    await tester.pumpAndSettle();

    // The account-change restart (review 7) — the same restart as Reset App's.
    expect(RestartWidget.restartRoot(), isTrue);
    await tester.pumpAndSettle();
    expect(tokens, hasLength(2), reason: 'a new container with its own TokenManager');
    expect(tokens.first.controller.hasListener, isFalse, reason: 'the disposed container\'s subscription is cancelled');
    expect(tokens.last.subscriptions, 1);

    // The new account's session ends: the recovery (re-auth, else Welcome) must run.
    final before = identity.checks;
    tokens.last.controller.add(TokenEvent.expiredHard(reason: 'review 8'));
    await tester.pumpAndSettle();
    final recovered = identity.checks > before;

    // Another phone takes the new account: the fact must be kept here too.
    // (Emitted second: while it stands, an expiredHard recovers nothing — QA-5.)
    tokens.last.controller.add(TokenEvent.deviceReplaced());
    await tester.pumpAndSettle();
    final keptHere = deviceReplaced.value;
    expect({'deviceReplaced kept (QA-5)': keptHere, 'expiredHard recovery ran': recovered},
        {'deviceReplaced kept (QA-5)': true, 'expiredHard recovery ran': true},
        reason: 'the restarted container handles its own TokenManager\'s events');

    // QA-5: with the fact kept, an expiredHard does not log in by itself.
    final checks = identity.checks;
    tokens.last.controller.add(TokenEvent.expiredHard(reason: 'after the replacement'));
    await tester.pumpAndSettle();
    expect(identity.checks, checks, reason: 'no recovery while another phone holds the account');
  });

  testWidgets('a start that runs again is not started a second time beside it (app 1033)', (tester) async {
    var starts = 0;
    final slow = Completer<AppStartupOutcome>();
    await tester.pumpWidget(ProviderScope(
      overrides: [
        appStartupProvider.overrideWith((ref) async {
          starts++;
          return starts == 1 ? AppStartupOutcome.waitingForUnlock : slow.future;
        }),
        tokenManagerProvider.overrideWith((ref) => _Tokens()),
        ..._commonOverrides(identity, storage),
      ],
      child: const SnowChatApp(),
    ));
    await tester.pumpAndSettle();
    expect(find.byType(StartupWaitingScreen), findsOneWidget);

    Future<void> comeBack() async {
      for (final s in [AppLifecycleState.inactive, AppLifecycleState.resumed]) {
        tester.binding.handleAppLifecycleStateChanged(s);
        await tester.pump();
      }
      await tester.pump(); // the provider is read again in the next frame
    }

    await comeBack();
    expect(starts, 2);
    expect(find.byType(StartupWaitingScreen), findsOneWidget);
    await comeBack();
    await comeBack();
    expect(starts, 2, reason: 'the second one is still reading');

    slow.complete(AppStartupOutcome.waitingForUnlock);
    await tester.pumpAndSettle();
    await comeBack();
    expect(starts, 3, reason: 'it ended: the next cue reads again');
  });

  testWidgets('starting with no messages: the question goes while startup runs, so it cannot be answered twice',
      (tester) async {
    final docs = useScratchDocuments();
    final store = File('${docs.path}/snowchat_db/snowchat.db')..createSync(recursive: true);
    var starts = 0;
    final slow = Completer<AppStartupOutcome>();
    await tester.pumpWidget(ProviderScope(
      overrides: [
        appStartupProvider.overrideWith((ref) async {
          starts++;
          return starts == 1 ? AppStartupOutcome.databaseDamaged : slow.future;
        }),
        tokenManagerProvider.overrideWith((ref) => _Tokens()),
        ..._commonOverrides(identity, storage),
      ],
      child: const SnowChatApp(),
    ));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('database_damaged_start_empty')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('database_damaged_confirm')));
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(starts, 2);
    expect(store.existsSync(), isFalse, reason: 'set aside');
    expect(find.byType(DatabaseDamagedScreen), findsNothing);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);

    slow.complete(AppStartupOutcome.databaseDamaged);
    await tester.pumpAndSettle();
    expect(find.byType(DatabaseDamagedScreen), findsOneWidget, reason: 'asked anew about the new run');
  });

  testWidgets('Reset App: the closed container recovers nothing; the restarted one handles its own expiredHard',
      (tester) async {
    await _pump(tester, tokens, identity, storage);
    expect(tokens, hasLength(1));

    // resetThisDevice closes the manager (SC-61) before it wipes anything:
    // an expiredHard then starts no login.
    tokens.first.closed = true;
    tokens.first.controller.add(TokenEvent.expiredHard(reason: 'reset'));
    await tester.pumpAndSettle();
    expect(identity.checks, 0, reason: 'a closed manager: no recovery (SC-61)');

    // The reset's last step restarts the root (RestartWidget.restartRoot).
    expect(RestartWidget.restartRoot(), isTrue);
    await tester.pumpAndSettle();
    expect(tokens, hasLength(2));
    expect(tokens.first.controller.hasListener, isFalse);

    // The account signed up after the reset: its session ends, and the
    // recovery runs in this container.
    tokens.last.controller.add(TokenEvent.expiredHard(reason: 'after reset'));
    await tester.pumpAndSettle();
    expect(identity.checks, 1, reason: 'the restarted container recovers its own session');

    // And its deviceReplaced is kept (QA-5).
    tokens.last.controller.add(TokenEvent.deviceReplaced());
    await tester.pumpAndSettle();
    expect(deviceReplaced.value, isTrue);
  });
  testWidgets('the security alert: one subscription per container however many builds; a restart cancels the old one',
      (tester) async {
    await _pump(tester, tokens, identity, storage, sockets);
    expect(sockets, hasLength(1));

    // Rebuild SnowChatApp many times: before, each build listened again.
    for (var i = 0; i < 5; i++) {
      tester.element(find.byType(SnowChatApp)).markNeedsBuild();
      await tester.pump();
    }
    expect(sockets.first.subscriptions, 1, reason: 'one subscription per container, not one per build');
    expect(sockets.first.controller.hasListener, isTrue);
    expect(tokens.first.subscriptions, 1, reason: 'the token handler stays one per container too');

    // One alert shows one dialog.
    sockets.first.controller.add(const {});
    await tester.pumpAndSettle();
    expect(find.text('Security Alert'), findsOneWidget);
    // Dismissed as its button does (the gates' layers sit above the dialog
    // in this test's tree, so a tap would not reach it).
    Navigator.of(tester.element(find.text('Dismiss'))).pop();
    await tester.pumpAndSettle();
    expect(find.text('Security Alert'), findsNothing);

    // The restart: the disposed container's subscription is cancelled, the
    // new container subscribes once to its own socket.
    expect(RestartWidget.restartRoot(), isTrue);
    await tester.pumpAndSettle();
    expect(sockets, hasLength(2), reason: 'a new container with its own SocketManager');
    expect(sockets.first.controller.hasListener, isFalse, reason: 'the disposed container\'s subscription is cancelled');
    expect(sockets.last.subscriptions, 1);

    // The new container's alert shows one dialog.
    sockets.last.controller.add(const {});
    await tester.pumpAndSettle();
    expect(find.text('Security Alert'), findsOneWidget);
  });

  group('review 9, on a real TokenManager', () {
    late List<TokenManager> managers;
    setUp(() => managers = <TokenManager>[]);

    test(
        'R9-1: a refresh of the old account in flight when its container is disposed (an account-change restart) '
        'writes nothing over the new account\'s session, arms no timer and refreshes nothing again', () {
      fakeAsync((async) {
        final shared = _Storage();
        final gate = Completer<TokenSnapshot>();
        var refreshes = 0;
        // Each container's TokenManager on the one device store, disposed with
        // its container as tokenManagerProvider's onDispose does.
        ProviderContainer containerOf(RefreshFn refreshFn) => ProviderContainer(overrides: [
              tokenManagerProvider.overrideWith((ref) {
                final t = TokenManager(storage: shared, refreshFn: refreshFn);
                ref.onDispose(t.dispose);
                return t;
              }),
            ]);

        // Account A's container: signed in, a request refused (401) forces a
        // refresh, which is still out when the container goes.
        final a = containerOf((_, _) {
          refreshes++;
          return gate.future;
        });
        final tmA = a.read(tokenManagerProvider);
        unawaited(tmA.setFromLogin(_freshSession('account-a-1')));
        async.flushMicrotasks();
        Object? outcome;
        tmA.ensureFresh(reason: 'on-401', rejectedAccess: 'account-a-1').then((_) {
          outcome = 'stored';
        }, onError: (Object e) {
          outcome = e;
        });
        async.flushMicrotasks();
        expect(refreshes, 1, reason: 'the refresh is out');

        // restartForAccountChange: A's container is disposed (not closed), and
        // B's container signs B in on the same store.
        a.dispose();
        final b = containerOf((_, _) async => throw StateError('B is not refreshed here'));
        unawaited(b.read(tokenManagerProvider).setFromLogin(_freshSession('account-b-1')));
        async.flushMicrotasks();
        final bStored = shared.data['auth_tokens_v2'];
        expect(bStored, contains('account-b-1'));
        // B's own proactive timer goes with its container; what is left is A's.
        b.dispose();

        // A's refresh lands now.
        gate.complete(_freshSession('account-a-2'));
        async.flushMicrotasks();
        expect(outcome, isA<TokenManagerClosed>(), reason: 'the result is dropped');
        expect(shared.data['auth_tokens_v2'], bStored, reason: 'nothing written over B\'s session');
        expect(tmA.snapshot?.access, isNot('account-a-2'));
        expect(async.pendingTimers, isEmpty, reason: 'no proactive timer re-armed on the disposed manager');

        // Nothing refreshes A again, however long the process lives.
        async.elapse(const Duration(hours: 3));
        expect(refreshes, 1);
        expect(shared.data['auth_tokens_v2'], bStored);
        Object? late;
        tmA.ensureFresh(reason: 'late').then((_) {}, onError: (Object e) {
          late = e;
        });
        async.flushMicrotasks();
        expect(late, isA<TokenManagerClosed>());
        expect(tmA.isClosed, isTrue, reason: 'a disposed manager is terminal');
      });
    });

    testWidgets('control: an expiredHard raised during start-up is caught up by the container\'s handler',
        (tester) async {
      await _pumpReal(tester, managers, identity, storage,
          (_, _) async => throw RefreshHardReject(StateError('family revoked'), statusCode: 401));
      expect(managers, hasLength(1));
      expect(managers.single.snapshot, isNull, reason: 'the refused session was cleared');
      expect(identity.checks, 1, reason: 'the hardExpired catch-up ran the recovery once');
    });

    testWidgets(
        'R9-D1: a deviceReplaced raised during start-up (another phone took the account while this one was closed) '
        'is caught up — DeviceReplacedGate covers the app and the next cold start does not log in by itself',
        (tester) async {
      await _pumpReal(tester, managers, identity, storage, (_, _) async => throw const RefreshDeviceReplaced());
      expect(managers, hasLength(1));
      expect(managers.single.snapshot, isNull, reason: 'the manager cleared the session (QA-5)');
      expect(managers.single.deviceReplacedRefused, isTrue);
      expect(identity.checks, 0, reason: 'no automatic login');

      // In memory for DeviceReplacedGate (read before loadDeviceReplaced,
      // which itself raises the notifier) ...
      final gateShown = deviceReplaced.value;
      deviceReplaced.value = false;
      // ... and in storage, so the next cold start (loadDeviceReplaced) does not log in.
      final keptForNextStart = await loadDeviceReplaced(storage);
      expect({'gate shown': gateShown, 'kept for the next start': keptForNextStart},
          {'gate shown': true, 'kept for the next start': true});
    });

    for (final failed in [false, true]) {
      testWidgets(
          'R9-D2: an expiredHard recovery whose login ${failed ? 'fails' : 'lands'} after the app reset closed the '
          'manager (SC-61) runs no fallback — no SystemNavigator.pop, no "Session expired" + /welcome',
          (tester) async {
        var pops = 0;
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
          if (call.method == 'SystemNavigator.pop') pops++;
          return null;
        });
        addTearDown(
            () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
        identity.present = true;
        final auth = _Auth();
        await _pumpReal(tester, managers, identity, storage,
            (_, _) async => throw RefreshHardReject(StateError('family revoked'), statusCode: 401),
            stored: _freshSession('a1'), auth: auth);
        final tm = managers.single;

        // A request is refused (401): the forced refresh is hard-rejected 3x →
        // expiredHard → the handler's recovery starts the silent login.
        unawaited(tm.ensureFresh(reason: 'on-401', rejectedAccess: 'a1').then((_) {}, onError: (Object _) {}));
        for (var i = 0; i < 10; i++) {
          await tester.pump(const Duration(seconds: 1));
        }
        expect(auth.logins, 1, reason: 'the recovery is logging in');

        // Reset App now: resetThisDevice step 1 closes the manager (SC-61), and
        // the reset goes on wiping (it restarts the root only at its end).
        tm.close();
        if (failed) {
          // Offline: the login fails while the reset runs.
          auth.gate.completeError(StateError('offline'));
        } else {
          // The login lands: refused by the closed manager (R-08).
          auth.gate.complete(_freshSession('late'));
        }
        await tester.pump();
        await tester.pump(const Duration(seconds: 1));

        expect(tm.snapshot, isNull, reason: 'the closed manager stored nothing (SC-61)');
        expect(pops, 0, reason: 'the reset owns what happens next (SC-61)');
        expect(find.text('Session expired. Please log in again.'), findsNothing);
      });
    }
  });
}
