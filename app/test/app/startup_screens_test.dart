/// @file        startup_screens_test.dart
/// @description The two screens of a start that cannot reach its data: an Android key store that does not answer is
///              tried again by itself, by the button and on resume (F-01); a damaged message database is set aside only
///              when the user confirms it (F-07).
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-30
/// @lastUpdated 2026-12-30
///
/// @functions
///  - main(): the cases
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:snowchat/app/database_damaged_screen.dart';
import 'package:snowchat/app/startup_waiting_screen.dart';

void main() {
  testWidgets('a key store that does not answer: retried after 2, 4, 8 s … and by the button', (tester) async {
    var retries = 0;
    await tester.pumpWidget(MaterialApp(
      home: StartupWaitingScreen(keyStoreFailed: true, onRetry: () => retries++),
    ));
    expect(find.textContaining('Unlock your device'), findsNothing);
    expect(find.textContaining('Nothing was deleted'), findsOneWidget);
    await tester.pump(const Duration(seconds: 2));
    expect(retries, 1);
    await tester.pump(const Duration(seconds: 3));
    expect(retries, 1);
    await tester.pump(const Duration(seconds: 1));
    expect(retries, 2);
    await tester.tap(find.byKey(const Key('startup_waiting_retry')));
    expect(retries, 3);
    // Never further apart than a minute.
    await tester.pump(const Duration(seconds: 8));
    await tester.pump(const Duration(seconds: 16));
    await tester.pump(const Duration(seconds: 32));
    final before = retries;
    await tester.pump(const Duration(minutes: 1));
    await tester.pump(const Duration(minutes: 1));
    expect(retries, before + 2);
  });

  testWidgets('a locked iPhone is not asked by the clock', (tester) async {
    var retries = 0;
    await tester.pumpWidget(MaterialApp(home: StartupWaitingScreen(onRetry: () => retries++)));
    await tester.pump(const Duration(minutes: 5));
    expect(retries, 0);
    expect(find.byKey(const Key('startup_waiting_retry')), findsNothing);
  });

  testWidgets('a damaged store: nothing happens without the confirmation; a failure is said', (tester) async {
    var retries = 0;
    var emptied = 0;
    var fails = true;
    await tester.pumpWidget(MaterialApp(
      home: DatabaseDamagedScreen(
        onRetry: () => retries++,
        onStartEmpty: () async {
          if (fails) throw StateError('disk full');
          emptied++;
        },
      ),
    ));
    await tester.tap(find.byKey(const Key('database_damaged_retry')));
    expect(retries, 1);

    await tester.tap(find.byKey(const Key('database_damaged_start_empty')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(emptied, 0);

    await tester.tap(find.byKey(const Key('database_damaged_start_empty')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('database_damaged_confirm')));
    await tester.pumpAndSettle();
    expect(find.textContaining('That did not work'), findsOneWidget);

    fails = false;
    await tester.tap(find.byKey(const Key('database_damaged_start_empty')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('database_damaged_confirm')));
    await tester.pumpAndSettle();
    expect(emptied, 1);
    expect(find.textContaining('That did not work'), findsNothing);
  });
}
