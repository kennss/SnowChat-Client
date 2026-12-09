/// @file        gv2_invite_tile_test.dart
/// @description Gv2InviteTile while groups are not running on this device (no runtime): Accept and
///              Decline are off and the tile says why — a tap never silently does nothing (B-2,
///              2026-12-09). An invite that pairs with a group its sender started over says where it moved
///              from (design 2026-12-08 §6.6).
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-09
/// @lastUpdated 2026-12-09
///
/// @functions
///  - main(): the case above
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:snowchat/app/providers.dart';
import 'package:snowchat/core/group_v2/gv2_keys.dart' show Gv2GroupKind;
import 'package:snowchat/features/group/providers/gv2_group_provider.dart';
import 'package:snowchat/features/group/widgets/gv2_invite_tile.dart';

void main() {
  testWidgets('without a runtime the answers are off and the tile says why', (tester) async {
    await tester.pumpWidget(ProviderScope(
      overrides: [gv2RuntimeProvider.overrideWithValue(null)],
      child: MaterialApp(
        home: Scaffold(
          body: Gv2InviteTile(
            invite: Gv2InviteView(
              groupId: 'ab' * 32,
              title: 'Team chat',
              inviterSnowId: 'snow${'e5' * 16}',
              inviterName: 'sc19caller',
              kind: Gv2GroupKind.chat,
            ),
          ),
        ),
      ),
    ));
    await tester.pump();
    expect(find.text(gv2NotRunningText), findsOneWidget);
    final accept = tester.widget<TextButton>(find.widgetWithText(TextButton, 'Accept'));
    final decline = tester.widget<TextButton>(find.widgetWithText(TextButton, 'Decline'));
    expect(accept.onPressed, isNull);
    expect(decline.onPressed, isNull);
  });

  testWidgets('an invite that pairs with a group started over says where it moved from', (tester) async {
    await tester.pumpWidget(ProviderScope(
      overrides: [gv2RuntimeProvider.overrideWithValue(null)],
      child: MaterialApp(
        home: Scaffold(
          body: Gv2InviteTile(
            invite: Gv2InviteView(
              groupId: 'ab' * 32,
              title: 'Team chat',
              inviterSnowId: 'snow${'e5' * 16}',
              inviterName: 'sc19caller',
              kind: Gv2GroupKind.chat,
              movedFromGroupId: 'cd' * 32,
              movedFromTitle: 'Old team',
            ),
          ),
        ),
      ),
    ));
    await tester.pump();
    expect(find.text('Moved from Old team'), findsOneWidget);
  });
}
