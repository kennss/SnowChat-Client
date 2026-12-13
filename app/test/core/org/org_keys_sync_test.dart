/// @file        org_keys_sync_test.dart
/// @description R-03 (F-03 — design 2026-12-10-r02-r03-org-key-state-proofs): OrgKeysRefresher keeps the organisation
///              key state current beyond the cold start — one refresh at a time; a start forces one; resume and
///              reconnect refresh at most every five minutes; a proof that does not verify at most once a minute; the
///              proof statuses are judged again only when the keys in force moved, and a carry-over proof that
///              replaced this account's own is announced; a failed refresh does not count against the budget.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-11
/// @lastUpdated 2026-12-11
library;

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:snowchat/core/org/org_keys_sync.dart';

void main() {
  late DateTime now;
  late int syncs;
  late int keysChanged;
  late int proofReplaced;
  late ({bool keysChanged, bool proofReplaced}) next;
  Completer<void>? gate;
  Object? failWith;

  OrgKeysRefresher make() => OrgKeysRefresher(
        sync: () async {
          syncs++;
          if (gate != null) await gate!.future;
          if (failWith != null) throw failWith!;
          return next;
        },
        onKeysChanged: () => keysChanged++,
        onOwnProofReplaced: () => proofReplaced++,
        now: () => now,
      );

  setUp(() {
    now = DateTime.utc(2026, 12, 11, 9);
    syncs = 0;
    keysChanged = 0;
    proofReplaced = 0;
    next = (keysChanged: false, proofReplaced: false);
    gate = null;
    failWith = null;
  });

  test('one refresh at a time', () async {
    final r = make();
    gate = Completer<void>();
    final a = r.refresh(force: true);
    final b = r.refresh(force: true);
    final c = r.forProof();
    gate!.complete();
    await Future.wait([a, b, c]);
    expect(syncs, 1);
  });

  test('resume and reconnect: at most every five minutes; a start forces one', () async {
    final r = make();
    await r.refresh();
    expect(syncs, 1);
    now = now.add(const Duration(minutes: 4));
    await r.refresh();
    expect(syncs, 1);
    await r.refresh(force: true);
    expect(syncs, 2);
    now = now.add(const Duration(minutes: 5, seconds: 1));
    await r.refresh();
    expect(syncs, 3);
  });

  test('a proof that does not verify: at most once a minute', () async {
    final r = make();
    await r.forProof();
    now = now.add(const Duration(seconds: 30));
    await r.forProof();
    expect(syncs, 1);
    now = now.add(const Duration(seconds: 31));
    await r.forProof();
    expect(syncs, 2);
  });

  test('statuses are judged again only when the keys moved; a replaced own proof is announced', () async {
    final r = make();
    await r.refresh(force: true);
    expect((keysChanged, proofReplaced), (0, 0));
    next = (keysChanged: true, proofReplaced: true);
    await r.refresh(force: true);
    expect((keysChanged, proofReplaced), (1, 1));
  });

  test('a failed refresh is not counted: the next one runs', () async {
    final r = make();
    failWith = Exception('offline');
    await r.refresh();
    failWith = null;
    await r.refresh();
    expect(syncs, 2);
    expect(keysChanged, 0);
  });
}
