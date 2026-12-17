/// @file        pin_reset_test.dart
/// @description A forgotten PIN is replaced after the account's recovery
///              phrase is proven on the device: IdentityManager
///              .matchesRecoveryPhrase() and the PinResetScreen flow — a
///              wrong or foreign phrase never reaches the new-PIN step and
///              never changes the PIN; the right one sets it and unlocks.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-11-20
/// @lastUpdated 2026-12-17 (the CallService fake gives reconnectingEvents). Earlier 2026-12-01 (the CallService fake has an empty unboundEnds — SC-36). Earlier 2026-12-01 (SC-37: the reset runs inside AppLockGate — opened from its lock screen,
///              done = stored + the lock opens, cancel = back to the lock screen; "Passcode options"
///              opens inside the lock; no routes, no isLockedProvider). Earlier 2026-11-22 (the new
///              passcode goes through PasscodeStore (kind + passcode; six digits by default); wording
///              "passcode")
///
/// @functions
///  - main(): the cases above
///  - _Store: a PasscodeStore that records the passcodes set
///  - _Storage / _Push / _NoCalls: what the lock's providers read
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:snowchat/app/app_lock_gate.dart';
import 'package:snowchat/app/providers.dart';
import 'package:snowchat/core/call/call_service.dart';
import 'package:snowchat/core/crypto/identity_manager.dart';
import 'package:snowchat/core/crypto/key_derivation.dart';
import 'package:snowchat/core/notifications/push_service.dart';
import 'package:snowchat/core/security/app_lock.dart';
import 'package:snowchat/core/security/passcode.dart';

import '../../core/crypto/identity_test_support.dart';

/// Records the passcodes set (the real store keeps a salted Argon2id record).
class _Store extends PasscodeStore {
  _Store() : super(InMemorySecureStorage());
  final List<String> storedPins = [];
  int resets = 0;

  @override
  Future<void> set(PasscodeKind kind, String passcode) async =>
      storedPins.add('${kind.name}:$passcode');

  @override
  Future<void> clearForReset() async => resets++;

  @override
  Future<PasscodeKind?> kind() async => PasscodeKind.numeric6;

  @override
  Future<Duration> lockedFor() async => Duration.zero;
}

/// In-memory storage with the settings the lock screen reads.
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
  Future<String?> getDisplayName() async => 'x1alice';
}

class _Push extends Fake implements PushService {
  @override
  void clearNotificationShade() {}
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

void main() {
  group('IdentityManager.matchesRecoveryPhrase', () {
    late InMemorySecureStorage storage;
    late IdentityManager identity;
    late List<String> phrase;

    setUp(() async {
      storage = InMemorySecureStorage();
      identity = IdentityManager(storage);
      phrase = await identity.createIdentity();
    });

    test('the account\'s own phrase matches', () async {
      expect(await identity.matchesRecoveryPhrase(phrase), isTrue);
    });

    test('a valid phrase of another account does not', () async {
      final other = KeyDerivation.generateMnemonic();
      expect(KeyDerivation.isValidMnemonic(other), isTrue);
      expect(await identity.matchesRecoveryPhrase(other), isFalse);
    });

    test('a phrase with one word changed, or the wrong length, does not',
        () async {
      final changed = [...phrase]..[0] = phrase[0] == 'abandon' ? 'ability' : 'abandon';
      expect(await identity.matchesRecoveryPhrase(changed), isFalse);
      expect(await identity.matchesRecoveryPhrase(phrase.sublist(0, 23)), isFalse);
      expect(await identity.matchesRecoveryPhrase(const []), isFalse);
    });

    test('a device without an account key matches nothing', () async {
      final empty = IdentityManager(InMemorySecureStorage());
      expect(await empty.matchesRecoveryPhrase(phrase), isFalse);
    });

    test('checking stores nothing', () async {
      final before = Map.of(storage.data);
      await identity.matchesRecoveryPhrase(phrase);
      await identity.matchesRecoveryPhrase(KeyDerivation.generateMnemonic());
      expect(storage.data, before);
    });
  });

  group('PinResetScreen inside the app lock', () {
    late _Store store;
    late _Storage storage;
    late IdentityManager identity;
    late List<String> phrase;

    setUp(() async {
      store = _Store();
      storage = _Storage();
      identity = IdentityManager(storage);
      phrase = await identity.createIdentity();
    });

    /// The app lock over a chat list, as at a cold start with a passcode;
    /// "Forgot passcode?" opens the reset inside the lock.
    Future<ProviderContainer> open(WidgetTester tester) async {
      final container = ProviderContainer(overrides: [
        secureStorageProvider.overrideWithValue(storage),
        identityManagerProvider.overrideWithValue(identity),
        passcodeStoreProvider.overrideWithValue(store),
        pushServiceProvider.overrideWithValue(_Push()),
        callProvider
            .overrideWith((ref) => CallNotifier(callService: _NoCalls())),
      ]);
      addTearDown(container.dispose);
      container.read(appLockProvider.notifier).decideAtStartup(hasPasscode: true);
      await tester.pumpWidget(UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          home: const Scaffold(body: Text('CHATS')),
          builder: (_, child) => AppLockGate(child: child ?? const SizedBox()),
        ),
      ));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Forgot passcode?'));
      await tester.pumpAndSettle();
      expect(find.text('Reset passcode'), findsOneWidget);
      return container;
    }

    Future<void> enterPhrase(WidgetTester tester, List<String> words) async {
      await tester.enterText(find.byType(TextField), words.join(' '));
      await tester.pump();
      await tester.runAsync(() async {
        await tester.tap(find.text('Continue'));
        // The check derives the key (PBKDF2 + SLIP-0010) for real.
        await Future<void>.delayed(const Duration(seconds: 2));
      });
      await tester.pumpAndSettle();
    }

    bool locked(ProviderContainer c) => c.read(appLockProvider).locked;

    testWidgets('a phrase of another account is refused and the PIN is kept',
        (tester) async {
      final container = await open(tester);
      await enterPhrase(tester, KeyDerivation.generateMnemonic());
      expect(find.text('This recovery phrase belongs to a different account.'),
          findsOneWidget);
      expect(find.text('Choose a new passcode'), findsNothing);
      expect(store.storedPins, isEmpty);
      expect(locked(container), isTrue);
    });

    testWidgets('words that are not a recovery phrase are refused',
        (tester) async {
      await open(tester);
      final wrong = List.filled(12, 'snow');
      await enterPhrase(tester, wrong);
      expect(find.textContaining('not a valid recovery phrase'), findsOneWidget);
      expect(store.storedPins, isEmpty);
    });

    testWidgets('the right phrase leads to a new PIN, which unlocks the app '
        '(done = stored + unlocked); "Passcode options" opens in the lock',
        (tester) async {
      final container = await open(tester);
      await enterPhrase(tester, phrase);
      expect(find.text('Choose a new passcode'), findsOneWidget);
      expect(locked(container), isTrue, reason: 'the lock never opens for the reset');

      // The options sheet needs a Navigator: the lock has its own.
      await tester.tap(find.text('Passcode options'));
      await tester.pumpAndSettle();
      expect(find.text(PasscodeKind.alphanumeric.label), findsOneWidget);
      await tester.tap(find.text(PasscodeKind.numeric6.label));
      await tester.pumpAndSettle();

      final fields = find.byType(TextField);
      await tester.enterText(fields.at(0), '246810');
      await tester.enterText(fields.at(1), '246800');
      await tester.pump();
      expect(find.text('Passcodes do not match'), findsOneWidget);
      await tester.tap(find.text('Set passcode'));
      await tester.pump();
      expect(store.storedPins, isEmpty);

      // Four digits are not a six-digit code.
      await tester.enterText(fields.at(0), '2468');
      await tester.enterText(fields.at(1), '2468');
      await tester.pump();
      await tester.tap(find.text('Set passcode'));
      await tester.pump();
      expect(store.storedPins, isEmpty);

      await tester.enterText(fields.at(0), '246810');
      await tester.enterText(fields.at(1), '246810');
      await tester.pump();
      await tester.tap(find.text('Set passcode'));
      await tester.pumpAndSettle();
      expect(store.storedPins, ['numeric6:246810']);
      expect(store.resets, 1);
      expect(locked(container), isFalse);
      expect(find.text('Reset passcode'), findsNothing);
      expect(find.text('CHATS').hitTestable(), findsOneWidget);
    });

    testWidgets('back (cancel) returns to the lock screen without changing '
        'anything', (tester) async {
      final container = await open(tester);
      await tester.tap(find.byIcon(Icons.arrow_back_rounded));
      await tester.pumpAndSettle();
      expect(find.text('Enter your passcode'), findsOneWidget);
      expect(store.storedPins, isEmpty);
      expect(locked(container), isTrue);
      expect(find.text('CHATS').hitTestable(), findsNothing);
    });
  });
}
