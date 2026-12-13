/// @file        account_picker_list_test.dart
/// @description R-03 (F-17 — design 2026-12-10-r02-r03-org-key-state-proofs): the group pickers show each account's
///              organisation status in an organisation build — the known accounts too, since a friend request
///              accepted makes an account "known" — and nothing on a public build.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-11
/// @lastUpdated 2026-12-11
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:snowchat/app/providers.dart' show orgProofServiceProvider;
import 'package:snowchat/core/config/server_profile.dart' show OrgUnprovenPolicy;
import 'package:snowchat/core/org/org_proof_service.dart';
import 'package:snowchat/features/group/providers/pick_candidates.dart';
import 'package:snowchat/features/group/widgets/account_picker_list.dart';

const _alice = 'snow0123456789abcdef0123456789abcdef';
const _bob = 'snow1123456789abcdef0123456789abcdef';

class _OrgProofs extends Fake implements OrgProofService {
  _OrgProofs({required this.organisation, this.confirmed = const {}});
  final bool organisation;
  final Set<String> confirmed;

  @override
  OrgUnprovenPolicy? get policy => organisation ? OrgUnprovenPolicy.warn : null;

  @override
  Future<OrgPeerStatus?> statusOf(String snowId) async => !organisation
      ? null
      : confirmed.contains(snowId)
          ? OrgPeerStatus.confirmed
          : OrgPeerStatus.notConfirmed;

  @override
  Stream<String> get changes => const Stream.empty();
}

Future<void> _show(WidgetTester tester, OrgProofService proofs) async {
  await tester.pumpWidget(ProviderScope(
    overrides: [orgProofServiceProvider.overrideWithValue(proofs)],
    child: MaterialApp(
      home: Scaffold(
        body: AccountPickerList(
          candidates: const [
            PickCandidate(snowId: _alice, name: 'alice', known: true),
            PickCandidate(snowId: _bob, name: 'bob', known: true),
          ],
          selected: const {},
          onToggle: (_) {},
          emptyText: 'none',
        ),
      ),
    ),
  ));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('an organisation build: every row shows its organisation status', (tester) async {
    await _show(tester, _OrgProofs(organisation: true, confirmed: {_alice}));
    expect(find.byKey(const Key('org_status_confirmed')), findsOneWidget);
    expect(find.byKey(const Key('org_status_not_confirmed')), findsOneWidget);
  });

  testWidgets('a public build: no status', (tester) async {
    await _show(tester, _OrgProofs(organisation: false));
    expect(find.byKey(const Key('org_status_confirmed')), findsNothing);
    expect(find.byKey(const Key('org_status_not_confirmed')), findsNothing);
  });
}
