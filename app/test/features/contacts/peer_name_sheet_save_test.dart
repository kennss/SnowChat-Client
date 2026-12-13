/// @file        peer_name_sheet_save_test.dart
/// @description The "Edit name" sheet's Save button saves — under the app theme, whose ElevatedButton has an infinite
///              minimum width: next to a Spacer in a Row that could not be laid out, and the button took no taps
///              (found on the emulators 2026-12-11; Done on the keyboard still saved).
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-11
/// @lastUpdated 2026-12-11
///
/// @functions
///  - _Names: the name certificate service the sheet uses
///  - main(): the case
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:snowchat/app/app.dart' show snowTheme;
import 'package:snowchat/app/providers.dart';
import 'package:snowchat/core/contacts/name_cert_service.dart';
import 'package:snowchat/core/contacts/peer_alias.dart';
import 'package:snowchat/features/contacts/widgets/peer_name_sheet.dart';
import 'package:snowchat/features/security/peer_trust.dart';

const _peer = 'snow0123456789abcdef0123456789abcdef';

class _Names extends Fake implements NameCertService {
  final saved = <String>[];

  @override
  Future<String?> aliasOf(String peer) async => null;

  @override
  Future<String?> certifiedNameOf(String peer) async => 'bob';

  @override
  Future<PeerAliasInput> setAlias(String peer, String raw) async {
    saved.add(raw);
    return PeerAliasName(raw);
  }
}

void main() {
  testWidgets('a tap on Save saves, under the app theme', (tester) async {
    final names = _Names();
    await tester.pumpWidget(ProviderScope(
      overrides: [
        nameCertServiceProvider.overrideWithValue(names),
        peerTrustProvider.overrideWith((ref, peer) => PeerTrust.unverified),
      ],
      child: MaterialApp(
        theme: snowTheme(),
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showPeerNameSheet(context, _peer),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull, reason: 'the sheet lays out');

    await tester.enterText(find.byKey(const ValueKey('peer-alias-field')), 'Bobby');
    await tester.tap(find.byKey(const ValueKey('peer-alias-save')));
    await tester.pumpAndSettle();
    expect(names.saved, ['Bobby']);
    expect(find.text('Edit name'), findsNothing, reason: 'saved and closed');
  });
}
