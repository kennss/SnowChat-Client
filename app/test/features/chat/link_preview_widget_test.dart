/// @file        link_preview_widget_test.dart
/// @description SC-39 (design 2026-11-30-audit-1130-fixes §2.1): a received message draws the link preview that came
///              inside it — an imageless one too — with the host taken from its url (not the sender's site name),
///              and draws none when the kept preview's url is not in the body. Nothing is fetched for a URL in the text.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-01
/// @lastUpdated 2026-12-01
///
/// @functions
///  - main(): the cases above
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:snowchat/core/link_preview/link_preview.dart';
import 'package:snowchat/features/chat/models/message.dart';
import 'package:snowchat/features/chat/widgets/message_bubble.dart';

Message _message(String text, Map<String, dynamic>? metadata) => Message(
      id: 'm1',
      conversationId: 'snow0123456789abcdef0123456789abcdef',
      senderSnowchatId: 'snow0123456789abcdef0123456789abcdef',
      plaintext: text,
      timestamp: DateTime(2026, 12, 1, 9),
      type: MessageType.text,
      status: MessageStatus.delivered,
      metadata: metadata,
    );

Widget _bubble(Message m) => MaterialApp(
      home: Scaffold(body: MessageBubble(message: m, isMine: false)),
    );

void main() {
  const url = 'https://news.example.org/story';

  testWidgets('an imageless preview that came with the message is drawn, the host from its url', (tester) async {
    final preview = LinkPreview(url: url, title: 'Story title', description: 'What happened', siteName: 'bank.example');
    await tester.pumpWidget(_bubble(_message('read $url', withLinkPreview(null, preview))));
    expect(find.text('Story title'), findsOneWidget);
    expect(find.text('What happened'), findsOneWidget);
    expect(find.text('news.example.org'), findsOneWidget);
    // The sender's site name is shown as its own label; the host line is the url's host.
    expect(find.text('bank.example'), findsOneWidget);
  });

  testWidgets('no preview is drawn for a URL in the text alone, or for a kept one whose url left the body',
      (tester) async {
    await tester.pumpWidget(_bubble(_message('read $url', null)));
    expect(find.text('news.example.org'), findsNothing);

    final preview = LinkPreview(url: url, title: 'Story title');
    await tester.pumpWidget(_bubble(_message('no link here', withLinkPreview(null, preview))));
    expect(find.text('Story title'), findsNothing);
  });
}
