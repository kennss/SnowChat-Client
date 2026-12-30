/// @file        partly_sent_bubble_test.dart
/// @description F-02: a group message that did not reach every member says so under its bubble, on the sender's side
///              only, and offers no retry (it went again on its own; the members that have it would get it once more).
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
import 'package:snowchat/features/chat/models/message.dart';
import 'package:snowchat/features/chat/widgets/message_bubble.dart';

void main() {
  Future<void> show(WidgetTester tester, MessageStatus status, {bool isMine = true}) => tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: MessageBubble(
              message: Message(
                id: 'm1',
                conversationId: 'ab' * 32,
                senderSnowchatId: 'snow${'f' * 32}',
                plaintext: 'hello',
                timestamp: DateTime(2026, 12, 30, 9),
                type: MessageType.text,
                status: status,
              ),
              isMine: isMine,
              onRetry: () {},
            ),
          ),
        ),
      );

  testWidgets('partly sent: says so, with no retry', (tester) async {
    await show(tester, MessageStatus.partlySent);
    expect(find.text('Not delivered to everyone'), findsOneWidget);
    expect(find.textContaining('retry'), findsNothing);
  });

  testWidgets('a sent message, and one of somebody else, do not', (tester) async {
    await show(tester, MessageStatus.sent);
    expect(find.text('Not delivered to everyone'), findsNothing);
    await show(tester, MessageStatus.partlySent, isMine: false);
    expect(find.text('Not delivered to everyone'), findsNothing);
  });
}
