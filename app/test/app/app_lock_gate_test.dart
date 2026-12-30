/// @file        app_lock_gate_test.dart
/// @description SC-37 widget tests of the single app lock and what hangs on
///              it: the first frame of a start with a passcode is locked;
///              notification / banner / link navigation queued under the lock
///              stays queued and opens after the unlock (the last one wins);
///              the end of the keyguard overlay drains the queue; onboarding
///              and passcode setup hold it; no banner under the lock; a
///              conversation counts as seen only when it is uncovered (popups
///              do not cover it, a page route does), the app is resumed and
///              the lock is open — and it is marked read again when the
///              covering route is popped; a link handed over again (tapped
///              again) opens again;
///              the BFU waiting screen asks for a new start on resume and on
///              the protected-data event, and on nothing else. DR-3: with "Require PIN for calls" on, the
///              app's own incoming screen is not drawn above the lock.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-01
/// @lastUpdated 2026-12-30 (F-34: the keyboard, Back and the predictive back gesture stop at the lock). Earlier 2026-12-20 (a call provider that fails to build draws nothing above the lock: the keypad takes the
///              passcode and the lock opens — before, an ErrorWidget took the touches; the same with the real idle
///              stand-in UnavailableCallService). Earlier 2026-12-17 (the CallService fake gives reconnectingEvents). Earlier 2026-12-14 (DR-3: the in-app incoming screen stays off the lock when the passcode is required).
///              Earlier 2026-12-13 (the lock screen draws only its background until the passcode kind is read: the prompt is
///              looked for after that read, the first frame checks that the app underneath is covered). Earlier 2026-12-09 (a link tapped again opens again — app_links hands each system delivery on once
///              per engine; the re-created Activity's old link is dropped in MainActivity). Earlier 2026-12-01 (the CallService fake has an empty unboundEnds — SC-36)
///
/// @functions
///  - _Input: a screen with a text field and buttons
///  - _Harness: a ProviderContainer + router + AppLockGate around a small route table
///  - _ViewingProbe: a chat stand-in that registers its route like ChatScreen does
///  - main(): the cases

import 'dart:async';

import 'package:flutter/foundation.dart' show debugDefaultTargetPlatformOverride;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:snowchat/app/app_lock_gate.dart';
import 'package:snowchat/app/deeplink_handler.dart';
import 'package:snowchat/app/pending_navigation.dart';
import 'package:snowchat/app/providers.dart';
import 'package:snowchat/app/router.dart';
import 'package:snowchat/app/startup_waiting_screen.dart';
import 'package:snowchat/app/viewing_route_observer.dart';
import 'package:snowchat/core/call/call_service.dart';
import 'package:snowchat/core/call/unavailable_call_service.dart';
import 'package:snowchat/core/notifications/push_service.dart';
import 'package:snowchat/core/security/app_lock.dart';
import 'package:snowchat/core/security/passcode.dart';
import 'package:snowchat/core/storage/daos/message_dao.dart';
import 'package:snowchat/core/storage/database.dart';
import 'package:snowchat/features/call/screens/call_screen_for.dart';
import 'package:snowchat/features/call/screens/incoming_call_screen.dart';
import 'package:snowchat/features/chat/providers/mark_read_helper.dart';
import 'package:snowchat/features/onboarding/screens/pin_login_screen.dart';
import 'package:snowchat/features/onboarding/screens/pin_reset_screen.dart';
import 'package:snowchat/shared/services/message_banner_service.dart';
import 'package:snowchat/shared/widgets/message_banner.dart';

import '../core/crypto/identity_test_support.dart';

/// A screen with something to type into and to press (F-34).
class _Input extends StatelessWidget {
  const _Input();

  static final typed = TextEditingController();
  static int pressed = 0;

  @override
  Widget build(BuildContext context) => Scaffold(
        body: Column(children: [
          TextField(controller: typed, onSubmitted: (_) => pressed++),
          ElevatedButton(onPressed: () => pressed++, child: const Text('SEND')),
          ListTile(title: const Text('open'), onTap: () => pressed++),
        ]),
      );
}

class _Storage extends InMemorySecureStorage {
  _Storage({this.requirePin = false});

  /// The stored "Require PIN for calls".
  final bool requirePin;

  @override
  Future<String?> getPreferredLanguage() async => null;
  @override
  Future<bool> getCallAlwaysRelay() async => false;
  @override
  Future<bool> getCallRequirePin() async => requirePin;
  @override
  Future<bool> getCallShowCallerName() async => true;
  @override
  Future<bool> getBiometricLock() async => false;
  @override
  Future<int?> getAutoLockSeconds() async => null;
  @override
  Future<String?> getDisplayName() async => 'x1alice';
}

/// Six digits, 123456; no KDF.
class _Store extends PasscodeStore {
  _Store() : super(InMemorySecureStorage());

  @override
  Future<bool> has() async => true;
  @override
  Future<PasscodeKind?> kind() async => PasscodeKind.numeric6;
  @override
  Future<Duration> lockedFor() async => Duration.zero;
  @override
  Future<PasscodeCheck> check(String entry) async => entry == '123456'
      ? const PasscodeAccepted()
      : const PasscodeRejected(wait: Duration.zero, attemptsLeft: 4);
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

class _Push extends Fake implements PushService {
  int cleared = 0;
  @override
  void clearNotificationShade() => cleared++;
}

class _Dao extends Fake implements MessageDao {
  int marks = 0;
  @override
  Future<List<LocalMessage>> markAsRead({
    required String conversationId,
    required int upToTimestamp,
  }) async {
    marks++;
    return const [];
  }
}

/// A chat stand-in: a MarkReadHelper with its route registered the way
/// ChatScreen registers it.
class _ViewingProbe extends StatefulWidget {
  const _ViewingProbe(this.id, this.dao);
  final String id;
  final MessageDao dao;

  @override
  State<_ViewingProbe> createState() => _ViewingProbeState();
}

class _ViewingProbeState extends State<_ViewingProbe> with RouteAware {
  late final MarkReadHelper helper;
  ModalRoute<dynamic>? route;

  @override
  void initState() {
    super.initState();
    helper = MarkReadHelper(
        conversationId: widget.id, messageDao: widget.dao, myId: 'me')
      ..activate();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final r = ModalRoute.of(context);
    if (r != null && !identical(r, route)) {
      route = r;
      viewingRouteObserver.subscribe(this, r);
      helper.attachRoute(() => viewingRouteObserver.isUncovered(r));
    }
  }

  @override
  void didPopNext() => helper.markIfViewing();

  @override
  void dispose() {
    viewingRouteObserver.unsubscribe(this);
    helper.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(body: Text('CHAT ${widget.id}'));
}

class _Harness {
  _Harness._(this.container, this.router, this.push, this.dao);

  final ProviderContainer container;
  final GoRouter router;
  final _Push push;
  final _Dao dao;

  static Future<_Harness> pump(
    WidgetTester tester, {
    bool hasPasscode = true,
    bool onboarded = true,
    CallNotifier Function()? callNotifier,
  }) async {
    final push = _Push();
    final dao = _Dao();
    final router = GoRouter(
      navigatorKey: rootNavigatorKey,
      initialLocation: '/chat',
      observers: [viewingRouteObserver],
      routes: [
        GoRoute(
          path: '/chat',
          builder: (_, _) => const Scaffold(body: Text('CHATS')),
          routes: [
            GoRoute(
              path: ':id',
              builder: (_, s) => _ViewingProbe(s.pathParameters['id']!, dao),
            ),
          ],
        ),
        GoRoute(
            path: '/full',
            builder: (_, _) => const Scaffold(body: Text('FULL SCREEN'))),
        GoRoute(path: '/input', builder: (_, _) => const _Input()),
        GoRoute(
            path: '/friends',
            builder: (_, _) => const Scaffold(body: Text('FRIENDS'))),
      ],
    );
    final container = ProviderContainer(overrides: [
      secureStorageProvider.overrideWithValue(_Storage()),
      passcodeStoreProvider.overrideWithValue(_Store()),
      pushServiceProvider.overrideWithValue(push),
      routerProvider.overrideWithValue(router),
      callProvider.overrideWith((ref) => (callNotifier ?? () => CallNotifier(callService: _NoCalls()))()),
    ]);
    addTearDown(container.dispose);
    container.read(isOnboardedProvider.notifier).state = onboarded;
    container
        .read(appLockProvider.notifier)
        .decideAtStartup(hasPasscode: hasPasscode);
    container.read(pendingNavigationProvider);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: MaterialApp.router(
        routerConfig: router,
        builder: (_, child) => AppLockGate(child: child ?? const SizedBox()),
      ),
    ));
    await tester.pump();
    return _Harness._(container, router, push, dao);
  }

  AppLockController get lock => container.read(appLockProvider.notifier);
  PendingNavigation get queue => container.read(pendingNavigationProvider);
  String get location => router.routerDelegate.currentConfiguration.uri.path;

  Future<void> typePasscode(WidgetTester tester) async {
    await tester.pumpAndSettle(); // the lock screen reads the passcode kind
    for (final d in '123456'.split('')) {
      await tester.tap(find.text(d).last);
      await tester.pump();
    }
    await tester.pumpAndSettle();
  }
}

/// A call notifier that holds [initial] (the app's own incoming screen, V3).
class _RingingInApp extends CallNotifier {
  _RingingInApp(CallState initial) : super(callService: _NoCalls()) {
    state = initial;
  }
}

void main() {
  testWidgets('a call provider that fails to build does not block the lock: the passcode opens it', (tester) async {
    final h = await _Harness.pump(tester,
        callNotifier: () => throw StateError('VoIP not initialized — SealedSender service unavailable'));
    expect(h.lock.state.locked, isTrue);
    await h.typePasscode(tester);
    expect(h.lock.state.locked, isFalse);
    expect(find.text('CHATS'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('no session: the idle stand-in (UnavailableCallService) builds and the passcode opens the lock',
      (tester) async {
    final h = await _Harness.pump(tester, callNotifier: () => CallNotifier(callService: UnavailableCallService()));
    expect(h.lock.state.locked, isTrue);
    await h.typePasscode(tester);
    expect(h.lock.state.locked, isFalse);
    expect(find.text('CHATS'), findsOneWidget);
  });

  testWidgets('DR-3: the passcode is required — the in-app incoming screen is not drawn over the lock',
      (tester) async {
    const ringing = CallState(
      status: CallStatus.incoming,
      callId: 'c1',
      remoteSnowchatId: 'snow0123456789abcdef0123456789abcdef',
      inAppIncoming: true,
    );
    // The screen the lock would otherwise draw above itself.
    expect(appDrawnCallScreen(ringing.status, inAppIncoming: true), isA<IncomingCallScreen>());
    final container = ProviderContainer(overrides: [
      secureStorageProvider.overrideWithValue(_Storage(requirePin: true)),
      passcodeStoreProvider.overrideWithValue(_Store()),
      callProvider.overrideWith((ref) => _RingingInApp(ringing)),
    ]);
    addTearDown(container.dispose);
    container.read(appLockProvider.notifier).decideAtStartup(hasPasscode: true);
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: const MaterialApp(home: AppLockGate(child: Text('CHATS'))),
    ));
    await tester.pumpAndSettle();
    expect(find.byType(IncomingCallScreen), findsNothing);
    expect(find.text('Enter your passcode'), findsOneWidget);
  });

  testWidgets('a start with a passcode is locked from the first frame',
      (tester) async {
    final container = ProviderContainer(overrides: [
      secureStorageProvider.overrideWithValue(_Storage()),
      passcodeStoreProvider.overrideWithValue(_Store()),
      callProvider.overrideWith((ref) => CallNotifier(callService: _NoCalls())),
    ]);
    addTearDown(container.dispose);
    // Nothing decided yet: the controller starts locked.
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: const MaterialApp(home: AppLockGate(child: Text('CHATS'))),
    ));
    // First frame: the lock covers the app (its prompt follows the read of
    // the passcode kind).
    expect(find.byType(PasscodeLockView), findsOneWidget);
    expect(find.text('CHATS').hitTestable(), findsNothing);
    await tester.pump();
    expect(find.text('Enter your passcode'), findsOneWidget);
    expect(find.text('CHATS').hitTestable(), findsNothing);
  });

  testWidgets('navigation queued under the lock opens after the unlock '
      '(the last one wins, with its own mode)', (tester) async {
    final h = await _Harness.pump(tester);
    expect(find.text('Enter your passcode'), findsOneWidget);

    PendingNavigation.submitExternal(const PendingNavItem(
        path: '/friends', mode: PendingNavMode.go)); // a notification tap
    PendingNavigation.submitExternal(const PendingNavItem(
        path: '/chat/abc', mode: PendingNavMode.push)); // a banner tap
    await tester.pumpAndSettle();
    expect(h.location, '/chat');
    expect(find.text('Enter your passcode'), findsOneWidget);
    expect(h.queue.pending?.path, '/chat/abc');

    await h.typePasscode(tester);
    expect(find.text('Enter your passcode'), findsNothing);
    // Pushed (the banner's mode) over the chat list.
    expect(find.text('CHAT abc'), findsOneWidget);
    expect(h.queue.pending, isNull);
    // The notifications the lock let through are cleared on unlock.
    expect(h.push.cleared, 1);
  });

  testWidgets('the end of the keyguard overlay drains the queue',
      (tester) async {
    final h = await _Harness.pump(tester);
    await h.typePasscode(tester);
    h.lock.setKeyguardOverlay(true); // a call over the locked keyguard
    await tester.pumpAndSettle();
    expect(find.text('Enter your passcode'), findsOneWidget);
    await h.typePasscode(tester); // the passcode works over the keyguard
    h.queue.submit(const PendingNavItem(path: '/friends', mode: PendingNavMode.go));
    await tester.pumpAndSettle();
    expect(h.location, '/chat', reason: 'still over the keyguard');
    h.lock.setKeyguardOverlay(false); // the device was unlocked
    await tester.pumpAndSettle();
    expect(h.location, '/friends');
  });

  testWidgets('onboarding and passcode setup hold the queue', (tester) async {
    final h = await _Harness.pump(tester, hasPasscode: false, onboarded: false);
    h.queue.submit(const PendingNavItem(path: '/friends', mode: PendingNavMode.go));
    await tester.pumpAndSettle();
    expect(h.location, '/chat');
    h.container.read(requiresPinSetupProvider.notifier).state = true;
    h.container.read(isOnboardedProvider.notifier).state = true;
    await tester.pumpAndSettle();
    expect(h.location, '/chat', reason: 'passcode setup still pending');
    h.container.read(requiresPinSetupProvider.notifier).state = false;
    await tester.pumpAndSettle();
    expect(h.location, '/friends');
  });

  testWidgets('no in-app banner under the lock', (tester) async {
    final h = await _Harness.pump(tester);
    const data = BannerMessageData(
      conversationId: 'peer',
      senderName: 'Bob',
      preview: 'hello',
      snowId: 'snow0000000000000000000000000000beef',
    );
    MessageBannerService.instance.maybeShow(data);
    await tester.pump();
    expect(find.byType(MessageBanner), findsNothing);

    await h.typePasscode(tester);
    MessageBannerService.instance.maybeShow(data);
    await tester.pump();
    expect(find.byType(MessageBanner), findsOneWidget);
    await tester.pump(const Duration(seconds: 5)); // auto-dismiss
    await tester.pumpAndSettle();
  });

  testWidgets('a chat counts as seen only uncovered, resumed and unlocked; '
      'it is read again when the covering route is popped', (tester) async {
    final h = await _Harness.pump(tester);
    await h.typePasscode(tester);
    h.router.push('/chat/c1');
    await tester.pumpAndSettle();
    expect(MarkReadHelper.isConversationActive('c1'), isTrue);

    // Locked over it (back from the background).
    h.lock.wentToBackground(delay: Duration.zero);
    await tester.pump();
    expect(MarkReadHelper.isConversationActive('c1'), isFalse);
    await h.typePasscode(tester);
    expect(MarkReadHelper.isConversationActive('c1'), isTrue);

    // Not resumed.
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    expect(MarkReadHelper.isConversationActive('c1'), isFalse);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    expect(MarkReadHelper.isConversationActive('c1'), isTrue);

    // A dialog or menu does not cover the chat.
    final ctx = rootNavigatorKey.currentContext!;
    unawaited(showDialog<void>(
        context: ctx, builder: (_) => const AlertDialog(title: Text('menu'))));
    await tester.pumpAndSettle();
    expect(MarkReadHelper.isConversationActive('c1'), isTrue);
    rootNavigatorKey.currentState!.pop();
    await tester.pumpAndSettle();

    // A page route (/call, the image viewer) does.
    h.router.push('/full');
    await tester.pumpAndSettle();
    expect(MarkReadHelper.isConversationActive('c1'), isFalse);
    final before = h.dao.marks;
    h.router.pop();
    await tester.pumpAndSettle();
    expect(MarkReadHelper.isConversationActive('c1'), isTrue);
    expect(h.dao.marks, greaterThan(before),
        reason: 'what came while covered is read now (didPopNext)');

    // Over the keyguard: never seen.
    h.lock.setKeyguardOverlay(true);
    await tester.pump();
    expect(MarkReadHelper.isConversationActive('c1'), isFalse);
  });

  for (final wasFocused in [false, true]) {
    testWidgets('F-34: a hardware keyboard on the locked app reaches nothing below (field focused before: $wasFocused)',
        (tester) async {
      _Input.typed.clear();
      _Input.pressed = 0;
      final h = await _Harness.pump(tester);
      await h.typePasscode(tester);
      h.router.go('/input');
      await tester.pumpAndSettle();
      if (wasFocused) {
        await tester.tap(find.byType(TextField));
        await tester.pump();
      }
      h.lock.wentToBackground(delay: Duration.zero);
      await tester.pumpAndSettle();
      expect(h.lock.state.locked, isTrue);

      bool below() => FocusManager.instance.primaryFocus?.context?.findAncestorWidgetOfExactType<_Input>() != null;
      for (var i = 0; i < 40; i++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();
        expect(below(), isFalse, reason: 'after $i tabs');
      }
      for (final k in [
        LogicalKeyboardKey.arrowDown,
        LogicalKeyboardKey.arrowUp,
        LogicalKeyboardKey.enter,
        LogicalKeyboardKey.space,
      ]) {
        await tester.sendKeyEvent(k);
        await tester.pump();
        expect(below(), isFalse);
      }
      expect(_Input.pressed, 0);

      // Unlocked, the screen below takes the keyboard again. (Enter may have
      // opened the lock's own "Forgot passcode?" page.)
      await tester.pumpAndSettle();
      if (find.byType(PinResetScreen).evaluate().isNotEmpty) await tester.binding.handlePopRoute();
      await h.typePasscode(tester);
      expect(h.lock.state.locked, isFalse);
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      expect(below(), isTrue);
    });
  }

  testWidgets('F-34: Back on the lock moves the lock only, not the app below', (tester) async {
    final h = await _Harness.pump(tester);
    await h.typePasscode(tester);
    h.router.push('/chat/abc');
    await tester.pumpAndSettle();
    h.lock.wentToBackground(delay: Duration.zero);
    await tester.pumpAndSettle();

    expect(await tester.binding.handlePopRoute(), isTrue);
    await tester.pumpAndSettle();
    expect(find.text('CHAT abc', skipOffstage: false), findsOneWidget);
    expect(h.lock.state.locked, isTrue);

    // The reset page inside the lock closes; the lock stays.
    await tester.tap(find.textContaining('Forgot'));
    await tester.pumpAndSettle();
    expect(find.byType(PinResetScreen), findsOneWidget);
    expect(await tester.binding.handlePopRoute(), isTrue);
    await tester.pumpAndSettle();
    expect(find.byType(PinResetScreen), findsNothing);
    expect(h.lock.state.locked, isTrue);
    expect(find.text('CHAT abc', skipOffstage: false), findsOneWidget);

    // Unlocked, Back is the app's again.
    await h.typePasscode(tester);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('CHAT abc', skipOffstage: false), findsNothing);
  });

  testWidgets('F-34: the predictive back gesture does not reach a page below the lock', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    Future<void> gesture(String method, [Object? arguments]) =>
        tester.binding.defaultBinaryMessenger.handlePlatformMessage(
          SystemChannels.backGesture.name,
          SystemChannels.backGesture.codec.encodeMethodCall(MethodCall(method, arguments)),
          (_) {},
        );
    Future<void> swipeBack() async {
      const at = {'touchOffset': [5.0, 300.0], 'progress': 0.0, 'swipeEdge': 0};
      await gesture('startBackGesture', at);
      await tester.pump();
      await gesture('updateBackGestureProgress', {...at, 'progress': 0.5});
      await tester.pump();
      await gesture('commitBackGesture');
      await tester.pumpAndSettle();
    }

    try {
      final h = await _Harness.pump(tester);
      await h.typePasscode(tester);
      h.router.push('/full');
      await tester.pumpAndSettle();
      h.lock.wentToBackground(delay: Duration.zero);
      await tester.pumpAndSettle();
      await swipeBack();
      expect(find.text('FULL SCREEN', skipOffstage: false), findsOneWidget);
      expect(h.lock.state.locked, isTrue);

      await h.typePasscode(tester);
      await swipeBack();
      expect(find.text('FULL SCREEN', skipOffstage: false), findsNothing, reason: 'the gesture works again');
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets('a link handed over again (the user tapped it again) opens '
      'again', (tester) async {
    final h = await _Harness.pump(tester);
    final link = Uri.parse(
        'snowchat://user/snow00000000000000000000000000000abc');
    DeeplinkHandler.instance.handleForTest(link);
    expect(h.queue.pending?.path, startsWith('/add-friend?id='));
    h.queue.discard();
    DeeplinkHandler.instance.handleForTest(link);
    expect(h.queue.pending?.path, startsWith('/add-friend?id='));
  });

  testWidgets('the waiting screen asks for a new start on resume and on the '
      'protected-data event only', (tester) async {
    final events = StreamController<bool>();
    addTearDown(events.close);
    var retries = 0;
    await tester.pumpWidget(MaterialApp(
      home: StartupWaitingScreen(
        protectedDataAvailable: events.stream,
        onRetry: () => retries++,
      ),
    ));
    expect(find.textContaining('Unlock your device'), findsOneWidget);
    expect(retries, 0);
    events.add(false);
    await tester.pump();
    expect(retries, 0);
    events.add(true);
    await tester.pump();
    expect(retries, 1);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(retries, 2);
  });
}
