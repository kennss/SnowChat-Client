/// @file        voip_policy_dialog_test.dart
/// @description QA-12: the first-call policy dialog can be turned down — Cancel calls nobody and keeps nothing (the
///              dialog shows again next time); Call goes ahead and is kept; once kept, no dialog.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-11
/// @lastUpdated 2026-12-11
///
/// @functions
///  - main(): the cases
library;

import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:snowchat/features/call/screens/voip_policy_dialog.dart';

void main() {
  bool? answer;

  Future<void> pump(WidgetTester tester) async {
    answer = null;
    await tester.pumpWidget(MaterialApp(
      home: Builder(
        builder: (context) => TextButton(
          onPressed: () async => answer = await VoipPolicyDialog.showIfNeeded(context),
          child: const Text('call'),
        ),
      ),
    ));
    await tester.tap(find.text('call'));
    await tester.pumpAndSettle();
  }

  testWidgets('Cancel: no call, nothing kept — asked again next time', (tester) async {
    FlutterSecureStorage.setMockInitialValues({});
    await pump(tester);
    expect(find.text('SnowChat Call Policy'), findsOneWidget);
    await tester.tap(find.byKey(const Key('voip_policy_cancel')));
    await tester.pumpAndSettle();
    expect(answer, isFalse);

    await tester.tap(find.text('call'));
    await tester.pumpAndSettle();
    expect(find.text('SnowChat Call Policy'), findsOneWidget, reason: 'nothing was kept');
    await tester.tap(find.byKey(const Key('voip_policy_call')));
    await tester.pumpAndSettle();
    expect(answer, isTrue);

    // Kept: no dialog any more.
    await tester.tap(find.text('call'));
    await tester.pumpAndSettle();
    expect(find.text('SnowChat Call Policy'), findsNothing);
    expect(answer, isTrue);
  });
}
