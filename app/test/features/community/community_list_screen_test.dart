/// @file        community_list_screen_test.dart
/// @description The Communities tab with nothing on this device: the empty state says what a community is
///              and offers to create one; the "+" leads to the new-community screen. A build without
///              groups says communities are not available.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-08
/// @lastUpdated 2026-12-08 (the "+" menu: new community, scan or paste a link)
///
/// @functions
///  - main(): the cases above
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:snowchat/features/community/screens/community_list_screen.dart';
import 'package:snowchat/features/group/providers/gv2_group_provider.dart';

void main() {
  Widget app({required bool onDevice}) {
    final router = GoRouter(
      initialLocation: '/contacts',
      routes: [
        GoRoute(path: '/contacts', builder: (_, __) => const CommunityListScreen()),
        GoRoute(
          path: '/create-community',
          builder: (_, __) => const Scaffold(body: Text('create community screen')),
        ),
      ],
    );
    return ProviderScope(
      overrides: [
        gv2GroupsOnDeviceProvider.overrideWithValue(onDevice),
        gv2CommunitiesProvider.overrideWithValue(const []),
        gv2InvitesProvider.overrideWithValue(const []),
      ],
      child: MaterialApp.router(routerConfig: router),
    );
  }

  testWidgets('nothing yet: what a community is, and a way to create one', (tester) async {
    await tester.pumpWidget(app(onDevice: true));
    await tester.pumpAndSettle();
    expect(find.text('No communities yet'), findsOneWidget);
    expect(find.textContaining('not on the server'), findsOneWidget);
    await tester.tap(find.text('Create a community'));
    await tester.pumpAndSettle();
    expect(find.text('create community screen'), findsOneWidget);
  });

  testWidgets('the "+" offers a new community or a link; a pasted text that is '
      'no link is refused', (tester) async {
    await tester.pumpWidget(app(onDevice: true));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('New community'));
    await tester.pumpAndSettle();
    expect(find.text('Scan a community link'), findsOneWidget);
    await tester.tap(find.text('Paste a community link'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'snowchat://join/not-a-link');
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    expect(find.text('That is not a community link.'), findsOneWidget);

    await tester.tap(find.byTooltip('New community'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('New community').last);
    await tester.pumpAndSettle();
    expect(find.text('create community screen'), findsOneWidget);
  });

  testWidgets('a build without groups says communities are not available', (tester) async {
    await tester.pumpWidget(app(onDevice: false));
    await tester.pumpAndSettle();
    expect(find.text('Communities are not available in this build.'), findsOneWidget);
    expect(find.byTooltip('New community'), findsNothing);
  });
}
