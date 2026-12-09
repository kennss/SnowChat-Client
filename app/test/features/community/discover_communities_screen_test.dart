/// @file        discover_communities_screen_test.dart
/// @description The public listing search screen (design 2026-12-08-enterprise-admin-hidden-communities §3.10)
///              without a group runtime: it says the server could not be reached and offers to try again; the
///              categories are there to pick. (Searching, checking, reporting and hiding are gv2_groups_test's.)
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-09
/// @lastUpdated 2026-12-09
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:snowchat/app/providers.dart';
import 'package:snowchat/features/community/screens/discover_communities_screen.dart';

void main() {
  testWidgets('without groups running: could not reach the server, try again; categories to pick', (tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [gv2RuntimeProvider.overrideWithValue(null)],
        child: const MaterialApp(home: DiscoverCommunitiesScreen()),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('The server could not be reached.'), findsOneWidget);
    expect(find.text('Try again'), findsOneWidget);
    expect(find.widgetWithText(ChoiceChip, 'All'), findsOneWidget);
    expect(find.widgetWithText(ChoiceChip, 'Gaming'), findsOneWidget);
    await tester.tap(find.text('Try again'));
    await tester.pumpAndSettle();
    expect(find.text('The server could not be reached.'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
