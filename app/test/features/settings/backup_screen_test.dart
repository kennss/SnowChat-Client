/// @file        backup_screen_test.dart
/// @description BackupScreen (QA-22): the recovery phrase is shown only after the app
///              passcode — a wrong entry shows nothing and says how many attempts are
///              left, a running wait is reported without a check, the right one reads
///              the phrase (behind tap-to-reveal), and leaving the app locks it again. DR-12: leaving
///              while the passcode is checked opens nothing.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-11
/// @lastUpdated 2026-12-14 (DR-12: a check in flight when the app is left)
///
/// @functions
///  - _Store: a PasscodeStore that records each check (no KDF); [hold] keeps the answer back
///  - _Identity: an IdentityManager whose phrase is fixed and counts its reads
///  - main(): the cases
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:snowchat/app/providers.dart';
import 'package:snowchat/core/crypto/identity_manager.dart';
import 'package:snowchat/core/security/passcode.dart';
import 'package:snowchat/features/settings/screens/backup_screen.dart';

import '../../core/crypto/identity_test_support.dart';

class _Store extends PasscodeStore {
  _Store(this._right, {this.lockedOut = Duration.zero})
      : super(InMemorySecureStorage());
  final String _right;
  final Duration lockedOut;
  final checked = <String>[];

  /// When set, a check answers only once it completes (the KDF still runs).
  Completer<void>? hold;

  @override
  Future<PasscodeKind?> kind() async => PasscodeKind.numeric6;

  @override
  Future<PasscodeCheck> check(String entry) async {
    if (lockedOut > Duration.zero) return PasscodeLockedOut(lockedOut);
    checked.add(entry);
    await hold?.future;
    if (entry == _right) return const PasscodeAccepted();
    return const PasscodeRejected(wait: Duration.zero, attemptsLeft: 4);
  }
}

class _Identity extends IdentityManager {
  _Identity() : super(InMemorySecureStorage());
  int reads = 0;
  static const words = [
    'alpha', 'bravo', 'charlie', 'delta', 'echo', 'foxtrot',
    'golf', 'hotel', 'india', 'juliet', 'kilo', 'lima',
  ];

  @override
  Future<List<String>?> getMnemonic() async {
    reads++;
    return words;
  }
}

void main() {
  Future<({_Store store, _Identity identity})> pump(
    WidgetTester tester, {
    Duration lockedOut = Duration.zero,
  }) async {
    final store = _Store('123456', lockedOut: lockedOut);
    final identity = _Identity();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          passcodeStoreProvider.overrideWithValue(store),
          identityManagerProvider.overrideWithValue(identity),
        ],
        child: const MaterialApp(home: BackupScreen()),
      ),
    );
    await tester.pumpAndSettle();
    return (store: store, identity: identity);
  }

  Future<void> enter(WidgetTester tester, String passcode) async {
    await tester.enterText(find.byKey(const ValueKey('backup-passcode')), passcode);
    await tester.pump();
    await tester.tap(find.text('Show recovery phrase'));
    await tester.pumpAndSettle();
  }

  testWidgets('nothing is shown before the passcode', (tester) async {
    final r = await pump(tester);
    expect(find.text('Tap to reveal'), findsNothing);
    expect(find.text('alpha'), findsNothing);
    expect(r.identity.reads, 0, reason: 'the phrase is not even read');
  });

  testWidgets('a wrong passcode shows nothing and counts down', (tester) async {
    final r = await pump(tester);
    await enter(tester, '000000');
    expect(r.store.checked, ['000000']);
    expect(find.text('Wrong passcode. 4 attempts left.'), findsOneWidget);
    expect(find.text('Tap to reveal'), findsNothing);
    expect(r.identity.reads, 0);
  });

  testWidgets('a running wait is reported, nothing is checked', (tester) async {
    final r = await pump(tester, lockedOut: const Duration(minutes: 5));
    await enter(tester, '123456');
    expect(r.store.checked, isEmpty);
    expect(find.text('Too many attempts. Try again in 5 min.'), findsOneWidget);
    expect(r.identity.reads, 0);
  });

  testWidgets('the right passcode opens tap-to-reveal, then the words',
      (tester) async {
    final r = await pump(tester);
    await enter(tester, '123456');
    expect(r.identity.reads, 1);
    expect(find.text('Tap to reveal'), findsOneWidget);
    await tester.tap(find.text('Tap to reveal'));
    await tester.pumpAndSettle();
    expect(find.textContaining('alpha'), findsWidgets);
  });

  testWidgets('DR-12: leaving the app while the passcode is checked opens nothing', (tester) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final r = await pump(tester);
    r.store.hold = Completer<void>();
    await tester.enterText(find.byKey(const ValueKey('backup-passcode')), '123456');
    await tester.pump();
    await tester.tap(find.text('Show recovery phrase'));
    await tester.pump();
    // Left while the check runs.
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    r.store.hold!.complete();
    await tester.pump();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(r.identity.reads, 0, reason: 'the words are not read');
    expect(find.text('Tap to reveal'), findsNothing);
    expect(find.text('Show recovery phrase'), findsOneWidget);
  });

  testWidgets('leaving the app locks the screen again', (tester) async {
    // The app is in front (the test binding starts with no state).
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await pump(tester);
    await enter(tester, '123456');
    await tester.tap(find.text('Tap to reveal'));
    await tester.pumpAndSettle();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    // Back in front (no frames are drawn while paused): the passcode again.
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(find.textContaining('alpha'), findsNothing);
    expect(find.text('Show recovery phrase'), findsOneWidget);
  });
}
