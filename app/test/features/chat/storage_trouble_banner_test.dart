/// @file        storage_trouble_banner_test.dart
/// @description The line above the tabs while messages wait for this device's storage: it follows MessageQueue.storageTrouble.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-22
/// @lastUpdated 2026-12-22
///
/// @functions
///  - main(): shown, gone, fits a narrow screen with large text
///  - _Queue: only the signal the banner reads
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:snowchat/app/providers.dart';
import 'package:snowchat/core/messaging/message_queue.dart';
import 'package:snowchat/features/chat/widgets/storage_trouble_banner.dart';

class _Queue extends Fake implements MessageQueue {
  @override
  final ValueNotifier<bool> storageTrouble = ValueNotifier(false);
}

void main() {
  late _Queue queue;
  setUp(() => queue = _Queue());

  Future<void> show(WidgetTester tester, {double textScale = 1}) => tester.pumpWidget(ProviderScope(
        overrides: [messageQueueProvider.overrideWithValue(queue)],
        child: MaterialApp(
          home: MediaQuery(
            data: MediaQueryData(textScaler: TextScaler.linear(textScale)),
            child: const Scaffold(body: Column(children: [StorageTroubleBanner(), Text('the tabs')])),
          ),
        ),
      ));

  final text = find.text(StorageTroubleBanner.text), icon = find.byIcon(Icons.sd_card_alert_rounded);

  testWidgets('nothing while all is well', (tester) async {
    await show(tester);
    expect(text, findsNothing);
    expect(icon, findsNothing);
    expect(tester.getSize(find.byType(StorageTroubleBanner)).height, 0);
  });

  testWidgets('there while the storage fails, gone when it works again', (tester) async {
    await show(tester);
    for (var i = 0; i < 2; i++) {
      queue.storageTrouble.value = true;
      await tester.pump();
      expect(text, findsOneWidget);
      expect(icon, findsOneWidget);
      expect(tester.getTopLeft(find.text('the tabs')).dy, greaterThan(tester.getBottomLeft(text).dy));
      queue.storageTrouble.value = false;
      await tester.pump();
      expect(text, findsNothing);
      expect(tester.getSize(find.byType(StorageTroubleBanner)).height, 0);
    }
  });

  testWidgets('already so when the screen opens', (tester) async {
    queue.storageTrouble.value = true;
    await show(tester);
    expect(text, findsOneWidget);
  });

  testWidgets('the whole text fits a narrow screen with large letters', (tester) async {
    tester.view
      ..physicalSize = const Size(320, 640)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    queue.storageTrouble.value = true;
    await show(tester, textScale: 2);
    expect(tester.takeException(), isNull);
    expect(tester.getRect(text).right, lessThanOrEqualTo(320));
    expect(tester.getSize(text).height, greaterThan(100), reason: 'it wraps');
  });
}
