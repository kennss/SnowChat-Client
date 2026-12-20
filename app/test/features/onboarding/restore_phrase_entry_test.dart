/// @file        restore_phrase_entry_test.dart
/// @description QA-28 / QA-29. The restore screen's phrase field asks for no keyboard correction
///              (autocorrect and suggestions off, visible-password keyboard); a word that is not a
///              BIP39 word is named by its position and nothing is tried; a phrase of real words that
///              fails its checksum says to check the words and their order; a right phrase is tried.
///              The welcome screen clears an earlier flow's error before it opens the next one, and opens
///              none before the Terms of Use are agreed to (kept as agreed when it does).
///              KeyDerivation.isPhraseWord knows the BIP39 English list.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-11
/// @lastUpdated 2026-12-20 (both screens now take the account-switch decision first (account-switch isolation §4.3) —
///              the phone here holds nothing: a probe that finds no account data, an empty secure storage).
///              Earlier 2026-12-15 (the welcome screen waits for the terms agreement). Earlier 2026-12-11
///
/// @functions
///  - _Onboarding: an OnboardingNotifier that records restore attempts (nothing is restored)
///  - _NoAccountData: an AccountDataProbe that finds nothing (a new phone)
///  - main(): the cases
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:snowchat/app/device_account.dart';
import 'package:snowchat/core/config/server_profile.dart';
import 'package:snowchat/core/storage/account_data_probe.dart';
import 'package:snowchat/core/storage/secure_storage.dart';
import 'package:snowchat/core/crypto/key_derivation.dart';
import 'package:snowchat/features/legal/terms_agreement.dart';
import 'package:snowchat/features/onboarding/onboarding_provider.dart';
import 'package:snowchat/features/onboarding/screens/restore_screen.dart';
import 'package:snowchat/features/onboarding/screens/welcome_screen.dart';

class _Onboarding extends OnboardingNotifier {
  _Onboarding(super.ref, {String? error}) {
    if (error != null) state = state.copyWith(error: error, errorKind: OnboardingErrorKind.stop);
  }

  final tried = <List<String>>[];

  @override
  Future<void> restoreIdentity(List<String> words) async {
    tried.add(words);
    // Leave the screen where it is: the test checks only that it was tried.
    state = state.copyWith(error: 'stop here', errorKind: OnboardingErrorKind.stop);
  }
}

class _NoAccountData extends AccountDataProbe {
  _NoAccountData() : super(storage: SecureStorageService(), database: () => throw StateError('not opened'));

  @override
  Future<bool> hasAccountData() async => false;
}

void main() {
  // A valid 24-word phrase (made here, never an account's).
  final phrase = KeyDerivation.generateMnemonic();

  group('KeyDerivation.isPhraseWord', () {
    test('every word of a made phrase is a phrase word', () {
      expect(phrase.every(KeyDerivation.isPhraseWord), isTrue);
    });
    test('a keyboard correction of a phrase word is not one', () {
      expect(KeyDerivation.isPhraseWord('approve'), isTrue);
      expect(KeyDerivation.isPhraseWord('approved'), isFalse);
      expect(KeyDerivation.isPhraseWord('Approve'), isFalse, reason: 'the list is lower case');
      expect(KeyDerivation.isPhraseWord(''), isFalse);
    });
  });

  group('restore screen (QA-28)', () {
    late _Onboarding onboarding;

    Future<void> pump(WidgetTester tester) async {
      FlutterSecureStorage.setMockInitialValues({});
      await tester.pumpWidget(ProviderScope(
        overrides: [
          onboardingProvider.overrideWith((ref) => onboarding = _Onboarding(ref)),
          accountDataProbeProvider.overrideWithValue(_NoAccountData()),
        ],
        child: const MaterialApp(home: RestoreScreen()),
      ));
      await tester.pumpAndSettle();
    }

    Future<void> enter(WidgetTester tester, List<String> words) async {
      await tester.enterText(find.byKey(const ValueKey('restore-phrase')), words.join(' '));
      await tester.pump();
      await tester.tap(find.text('Restore'));
      await tester.pumpAndSettle();
    }

    testWidgets('the phrase field asks for no keyboard correction', (tester) async {
      await pump(tester);
      final field = tester.widget<TextField>(find.byKey(const ValueKey('restore-phrase')));
      expect(field.autocorrect, isFalse);
      expect(field.enableSuggestions, isFalse);
      expect(field.enableIMEPersonalizedLearning, isFalse);
      expect(field.keyboardType, TextInputType.visiblePassword);
    });

    testWidgets('a word that is not a phrase word is named, nothing is tried', (tester) async {
      await pump(tester);
      final words = [...phrase]..[5] = 'approved';
      await enter(tester, words);
      expect(find.text('Word 6 is not a recovery-phrase word. Check its spelling.'), findsOneWidget);
      expect(onboarding.tried, isEmpty);
    });

    testWidgets('two such words are both named', (tester) async {
      await pump(tester);
      final words = [...phrase]..[1] = 'zzzz'..[13] = 'qqqq';
      await enter(tester, words);
      expect(find.text('Words 2, 14 are not recovery-phrase words. Check their spelling.'), findsOneWidget);
      expect(onboarding.tried, isEmpty);
    });

    testWidgets('real words that fail the checksum: check the words and order', (tester) async {
      await pump(tester);
      // Swapping two neighbours keeps every word real; the first swap that
      // breaks the checksum (one in 256 keeps it) is the case.
      List<String> swapped(int k) {
        final w = [...phrase];
        final t = w[k];
        w[k] = w[k + 1];
        w[k + 1] = t;
        return w;
      }
      final words = List.generate(23, swapped).firstWhere((w) => !KeyDerivation.isValidMnemonic(w));
      await enter(tester, words);
      expect(
        find.text('These words are not a recovery phrase. Check that each word is right and in order.'),
        findsOneWidget,
      );
      expect(onboarding.tried, isEmpty);
    });

    testWidgets('a right phrase is tried', (tester) async {
      await pump(tester);
      await enter(tester, phrase);
      expect(onboarding.tried.single, phrase);
    });
  });

  testWidgets('welcome clears an earlier flow\'s error (QA-29)', (tester) async {
    FlutterSecureStorage.setMockInitialValues({});
    late _Onboarding onboarding;
    final router = GoRouter(initialLocation: '/welcome', routes: [
      GoRoute(path: '/welcome', builder: (_, _) => const WelcomeScreen()),
      GoRoute(path: '/setup-profile', builder: (_, _) => const Text('setup')),
      GoRoute(path: '/org-enroll', builder: (_, _) => const Text('enroll')),
      GoRoute(path: '/restore', builder: (_, _) => const Text('restore')),
    ]);
    final container = ProviderContainer(overrides: [
      onboardingProvider.overrideWith(
          (ref) => onboarding = _Onboarding(ref, error: 'Another device is already using this account.')),
      accountDataProbeProvider.overrideWithValue(_NoAccountData()),
    ]);
    addTearDown(container.dispose);
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: MaterialApp.router(routerConfig: router),
    ));
    await tester.pumpAndSettle();
    expect(container.read(onboardingProvider).error, isNotNull);
    // Nothing opens before the Terms of Use are agreed to.
    await tester.tap(find.text('Create New Identity'));
    await tester.pumpAndSettle();
    expect(find.text('setup'), findsNothing);
    expect(container.read(onboardingProvider).error, isNotNull);
    await tester.tap(find.byKey(const ValueKey('terms:checkbox')));
    await tester.pump();
    await tester.tap(find.text('Create New Identity'));
    await tester.pumpAndSettle();
    expect(await const FlutterSecureStorage().read(key: termsAgreedVersionKey), activeServerProfile.termsVersion);
    expect(container.read(onboardingProvider).error, isNull);
    expect(container.read(onboardingProvider).errorKind, isNull);
    expect(onboarding.tried, isEmpty);
  });
}
