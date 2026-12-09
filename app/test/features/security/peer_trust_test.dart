/// @file        peer_trust_test.dart
/// @description The trust shield of design 2026-12-07-peer-trust-shield on a real database: a refused key
///              keeps the verified mark and records whether the peer was verified then; only
///              acknowledgeRejection clears the warning (the verified switch does not); a peer with
///              no row is grey; the three states and their shields; one query for every peer.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-07
/// @lastUpdated 2026-12-09 (F-23: an older safety number version is not verified). Earlier 2026-12-07
///
/// @functions
///  - main(): the cases above
library;

import 'dart:typed_data';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:snowchat/core/storage/database.dart';
import 'package:snowchat/features/security/peer_trust.dart';

const _alice = 'snow0123456789abcdef0123456789abcdef';
const _bob = 'snow1123456789abcdef0123456789abcdef';
const _carol = 'snow2123456789abcdef0123456789abcdef';

void main() {
  setUpAll(() => driftRuntimeOptions.dontWarnAboutMultipleDatabases = true);

  late SnowDatabase db;
  setUp(() => db = SnowDatabase(NativeDatabase.memory()));
  tearDown(() => db.close());

  Future<void> verified(String peer) async {
    await db.identityVerificationDao.upsertVerification(
      snowchatId: peer,
      ed25519Key: Uint8List(32),
      safetyNumber: '0' * 60,
    );
    await db.identityVerificationDao.markVerified(peer);
  }

  Future<PeerTrust> trustOf(String peer) async =>
      peerTrustOf(await db.identityVerificationDao.getByPeer(peer));

  test('F-23: a verification over an older safety number version does not count', () async {
    await db.identityVerificationDao.upsertVerification(
      snowchatId: _carol,
      ed25519Key: Uint8List(32),
      safetyNumber: '0' * 60,
      algorithmVersion: 1,
    );
    await db.identityVerificationDao.markVerified(_carol);
    final row = (await db.identityVerificationDao.getByPeer(_carol))!;
    expect(row.verified, isTrue, reason: 'the row says verified');
    expect(await trustOf(_carol), PeerTrust.unverified, reason: 'but the shield is grey');
  });

  group('the record', () {
    test('a refused key of a verified peer: the mark stays, the warning comes '
        'first, the row says the peer was verified', () async {
      await verified(_alice);
      await db.identityVerificationDao.markIdentityRejected(snowchatId: _alice);
      final row = (await db.identityVerificationDao.getByPeer(_alice))!;
      expect(row.verified, isTrue);
      expect(row.wasPreviouslyVerified, isTrue);
      expect(row.lastChangedAt, isNotNull);
      expect(await trustOf(_alice), PeerTrust.warning);

      // The verified switch does not clear it.
      await db.identityVerificationDao.markUnverified(_alice);
      await db.identityVerificationDao.markVerified(_alice);
      expect(await trustOf(_alice), PeerTrust.warning);

      // Read: green again — the verification held.
      await db.identityVerificationDao.acknowledgeRejection(_alice);
      final after = (await db.identityVerificationDao.getByPeer(_alice))!;
      expect(after.lastChangedAt, isNull);
      expect(after.wasPreviouslyVerified, isFalse);
      expect(await trustOf(_alice), PeerTrust.verified);
    });

    test('a refused key of a peer never verified, or with no row yet: a '
        'warning that says nobody verified them', () async {
      await db.identityVerificationDao.upsertVerification(
        snowchatId: _bob,
        ed25519Key: Uint8List(32),
        safetyNumber: '1' * 60,
      );
      await db.identityVerificationDao.markIdentityRejected(snowchatId: _bob);
      await db.identityVerificationDao.markIdentityRejected(snowchatId: _carol);
      for (final peer in [_bob, _carol]) {
        final row = (await db.identityVerificationDao.getByPeer(peer))!;
        expect(row.verified, isFalse, reason: peer);
        expect(row.wasPreviouslyVerified, isFalse, reason: peer);
        expect(await trustOf(peer), PeerTrust.warning, reason: peer);
        await db.identityVerificationDao.acknowledgeRejection(peer);
        expect(await trustOf(peer), PeerTrust.unverified, reason: peer);
      }
    });

    test('no row: grey', () async {
      expect(await trustOf(_alice), PeerTrust.unverified);
    });

    test('one query names every peer with its state', () async {
      await verified(_alice);
      await db.identityVerificationDao.markIdentityRejected(snowchatId: _bob);
      final rows = await db.identityVerificationDao.watchAll().first;
      expect({for (final r in rows) r.peerSnowchatId: peerTrustOf(r)},
          {_alice: PeerTrust.verified, _bob: PeerTrust.warning});
    });
  });

  testWidgets('the shields: green, grey, red (a peer the map does not name '
      'is grey)', (tester) async {
    await tester.pumpWidget(ProviderScope(
      overrides: [
        peerTrustMapProvider.overrideWith((ref) => Stream.value(
            {_alice: PeerTrust.verified, _bob: PeerTrust.warning})),
      ],
      child: const MaterialApp(
        home: Scaffold(
          body: Column(children: [
            TrustShield(peer: _alice, name: 'Alice'),
            TrustShield(peer: _bob, name: 'Bob'),
            TrustShield(peer: _carol, name: 'Carol'),
          ]),
        ),
      ),
    ));
    await tester.pump();

    Icon iconOf(String peer) => tester.widget<Icon>(find.descendant(
        of: find.byKey(ValueKey('trust-shield:$peer')),
        matching: find.byType(Icon)));
    expect(iconOf(_alice).icon, TrustShield.iconOf(PeerTrust.verified));
    expect(iconOf(_alice).color, TrustShield.colorOf(PeerTrust.verified));
    expect(iconOf(_bob).icon, TrustShield.iconOf(PeerTrust.warning));
    expect(iconOf(_bob).color, TrustShield.colorOf(PeerTrust.warning));
    expect(iconOf(_carol).icon, TrustShield.iconOf(PeerTrust.unverified));
    expect(iconOf(_carol).color, TrustShield.colorOf(PeerTrust.unverified));
  });
}
