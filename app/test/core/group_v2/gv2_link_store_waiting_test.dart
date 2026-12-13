/// @file        gv2_link_store_waiting_test.dart
/// @description Gv2LinkStore.watchAllWaitingApproval(): the join requests an admin decides, of every community — what
///              the Communities tab badge counts and gv2JoinRequestNotifierProvider notifies. Only requests checked and
///              waiting count; one not looked at yet, or already invited, does not.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-10
/// @lastUpdated 2026-12-10
///
/// @functions
///  - main(): the tests
library;

import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:snowchat/core/storage/database.dart';
import 'package:snowchat/core/storage/tables/gv2_tables.dart';

String _snowId(int n) => 'snow${n.toRadixString(16).padLeft(32, '0')}';
String _groupId(int n) => n.toRadixString(16).padLeft(64, '0');

void main() {
  late SnowDatabase db;

  setUp(() => db = SnowDatabase(NativeDatabase.memory()));
  tearDown(() => db.close());

  Future<int> add(int n) async {
    final links = db.gv2LinkStore;
    await links.storeRequest(
      serverRowId: 'row-$n',
      requester: _snowId(n),
      link: Uint8List.fromList([n]),
      nowMs: 1000 + n,
    );
    return (await links.requests(Gv2JoinRequestState.received)).firstWhere((r) => r.requester == _snowId(n)).id;
  }

  test('only checked requests that wait for an admin count, across communities', () async {
    final store = db.gv2LinkStore;
    final a = await add(1);
    final b = await add(2);
    final c = await add(3);
    final d = await add(4);
    await store.setRequest(a, state: Gv2JoinRequestState.waitingApproval, groupId: _groupId(1));
    await store.setRequest(b, state: Gv2JoinRequestState.waitingApproval, groupId: _groupId(2));
    await store.setRequest(c, state: Gv2JoinRequestState.invited, groupId: _groupId(1), invitedAtMs: 2000);
    // d stays "received": not looked at yet.

    final waiting = await store.watchAllWaitingApproval().first;
    expect(waiting.map((r) => r.id), [a, b]);
    expect(waiting.map((r) => r.groupId), [_groupId(1), _groupId(2)]);
    expect(waiting.any((r) => r.id == d), isFalse);
  });

  test('a request that starts waiting shows up; one answered leaves', () async {
    final store = db.gv2LinkStore;
    final a = await add(1);
    final b = await add(2);
    await store.setRequest(a, state: Gv2JoinRequestState.waitingApproval, groupId: _groupId(1));

    final seen = <List<int>>[];
    final sub = store.watchAllWaitingApproval().listen((rows) => seen.add([for (final r in rows) r.id]));
    await pumpEventQueue();
    await store.setRequest(b, state: Gv2JoinRequestState.waitingApproval, groupId: _groupId(1));
    await pumpEventQueue();
    await store.removeRequest(a); // declined
    await pumpEventQueue();
    await sub.cancel();

    expect(seen.first, [a]);
    expect(seen, contains(equals([a, b])));
    expect(seen.last, [b]);
  });
}
