/// @file        join_community_screen_test.dart
/// @description The join screen of a community request link: it shows whether the admins approve first and the
///              accounts the request goes to (this account left out), and sending queues one sealed
///              roster_join_request control for each of them, with this account's name certificate. An expired
///              link offers no sending; text that is no link says so.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-08
/// @lastUpdated 2026-12-08
///
/// @functions
///  - main(): the cases above
///  - _Outbox: records the controls queued
library;

import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:snowchat/app/providers.dart';
import 'package:snowchat/core/group_v2/gv2_keys.dart';
import 'package:snowchat/core/group_v2/gv2_member_check.dart' show gv2SnowIdOfAccountId;
import 'package:snowchat/core/group_v2/gv2_roster_link.dart';
import 'package:snowchat/core/messaging/direct_outbox.dart';
import 'package:snowchat/features/community/screens/join_community_screen.dart';
import 'package:snowchat/features/group/providers/gv2_group_provider.dart';

class _Outbox extends Fake implements DirectOutbox {
  final List<(String, Map<String, Object?>, bool)> controls = [];

  @override
  Future<void> enqueueControl({
    required String peer,
    required Map<String, Object?> inner,
    bool nameCert = false,
  }) async =>
      controls.add((peer, inner, nameCert));
}

Uint8List _id(int b) => Uint8List(16)..[0] = b;

String _link({required int expiresAtMs, List<int> admins = const [1, 2]}) => gv2RosterLinkText(gv2CreateRosterLink(
      header: Gv2RosterLinkHeader(
        linkId: Uint8List(12)..[0] = 1,
        expiresAtMs: expiresAtMs,
        mode: Gv2LinkMode.approval,
        adminAccountIds: [for (final a in admins) _id(a)],
      ),
      groupId: Uint8List(32),
      linkKey: Uint8List(32),
      linkEpoch: 1,
      signer: Gv2SigningKey.fromSeed(Uint8List(32)..[0] = 3),
    ));

void main() {
  final me = gv2SnowIdOfAccountId(_id(2));
  final admin = gv2SnowIdOfAccountId(_id(1));

  Future<_Outbox> show(WidgetTester tester, String text) async {
    final outbox = _Outbox();
    await tester.pumpWidget(ProviderScope(
      overrides: [
        directOutboxProvider.overrideWithValue(outbox),
        currentSnowIdProvider.overrideWith((_) => me),
        gv2KnownNamesProvider.overrideWithValue({admin: 'Ann'}),
      ],
      child: MaterialApp(home: JoinCommunityScreen(linkText: text)),
    ));
    await tester.pumpAndSettle();
    return outbox;
  }

  testWidgets('shows who decides and who is asked; sends one request to each '
      'admin but this account', (tester) async {
    final later = DateTime.now().add(const Duration(days: 3)).millisecondsSinceEpoch;
    final text = _link(expiresAtMs: later);
    final outbox = await show(tester, text);
    expect(find.text('An admin decides on your request.'), findsOneWidget);
    expect(find.text('Ann'), findsOneWidget);
    expect(find.text('Not in your contacts'), findsNothing, reason: 'this account is left out');
    await tester.tap(find.text('Send request'));
    await tester.pumpAndSettle();
    expect(outbox.controls, hasLength(1));
    final (peer, inner, nameCert) = outbox.controls.single;
    expect(peer, admin);
    expect(inner, {'type': 'roster_join_request', 'v': 1, 'link': text});
    expect(nameCert, isTrue);
    expect(find.textContaining('Request sent'), findsOneWidget);
  });

  testWidgets('an expired link offers no sending', (tester) async {
    final past = DateTime.now().subtract(const Duration(days: 1)).millisecondsSinceEpoch;
    final outbox = await show(tester, _link(expiresAtMs: past));
    expect(find.text('This link has expired. Ask for a new one.'), findsOneWidget);
    await tester.tap(find.text('Send request'));
    await tester.pumpAndSettle();
    expect(outbox.controls, isEmpty);
  });

  testWidgets('text that is no link says so', (tester) async {
    await show(tester, 'not-a-link');
    expect(find.text('This is not a community link SnowChat can read.'), findsOneWidget);
  });
}
