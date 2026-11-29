/// @file        delivery_receipts_test.dart
/// @description A-15 — DeliveryReceiptBatcher: stored messages are collected per sender and go as
///              one receipt per sender after the delay (in chunks of maxIdsPerReceipt); a sender
///              this user did not choose gets none; a failed send or a failed check is swallowed;
///              after dispose nothing goes. The send budget: one receipt per peer per peerInterval
///              (the ids in between go together), at most maxPerMinute / maxPerDay receipts; a
///              receipt that could not go (false) waits for the next flush; at most
///              maxPendingPerPeer ids are kept per peer.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-11-29
/// @lastUpdated 2026-11-29
///
/// @functions
///  - main(): the cases

import 'package:flutter_test/flutter_test.dart';
import 'package:snowchat/core/messaging/delivery_receipts.dart';

const _alice = 'snow0123456789abcdef0123456789abcdef';
const _bob = 'snow1123456789abcdef0123456789abcdef';
const _stranger = 'snow2123456789abcdef0123456789abcdef';

class _Clock {
  DateTime now = DateTime.utc(2026, 11, 29, 12);
  void advance(Duration d) => now = now.add(d);
}

void main() {
  late List<String> sent;
  late Set<String> chosen;
  late _Clock clock;

  DeliveryReceiptBatcher make({int maxIds = 100, Object? failWith}) =>
      DeliveryReceiptBatcher(
        send: (peer, ids) async {
          if (failWith != null) throw failWith;
          sent.add('$peer:${ids.join(",")}');
          return true;
        },
        isChosen: (peer) async => chosen.contains(peer),
        delay: const Duration(milliseconds: 20),
        maxIdsPerReceipt: maxIds,
      );

  setUp(() {
    sent = [];
    chosen = {_alice, _bob};
    clock = _Clock();
  });

  /// A batcher on the test clock that the test flushes itself.
  DeliveryReceiptBatcher paced({
    int perMinute = 20,
    int perDay = 1000,
    int pendingPerPeer = 500,
    bool Function()? online,
  }) =>
      DeliveryReceiptBatcher(
        send: (peer, ids) async {
          if (online != null && !online()) return false;
          sent.add('$peer:${ids.join(",")}');
          return true;
        },
        isChosen: (peer) async => chosen.contains(peer) || peer == _stranger,
        now: () => clock.now,
        delay: const Duration(days: 1),
        maxPerMinute: perMinute,
        maxPerDay: perDay,
        maxPendingPerPeer: pendingPerPeer,
      );

  test('one receipt per peer per 30 s: the ids in between go together', () async {
    final b = paced();
    await b.add(_alice, 'm1');
    await b.flush();
    await b.add(_alice, 'm2');
    await b.add(_alice, 'm3');
    await b.flush();
    expect(sent, ['$_alice:m1'], reason: 'the next receipt to alice waits');
    clock.advance(const Duration(seconds: 31));
    await b.flush();
    expect(sent, ['$_alice:m1', '$_alice:m2,m3']);
    b.dispose();
  });

  test('the minute budget: the rest waits for the next minute', () async {
    final b = paced(perMinute: 2);
    await b.add(_alice, 'a');
    await b.add(_bob, 'b');
    await b.add(_stranger, 's');
    await b.flush();
    expect(sent, ['$_alice:a', '$_bob:b']);
    clock.advance(const Duration(seconds: 61));
    await b.flush();
    expect(sent, ['$_alice:a', '$_bob:b', '$_stranger:s']);
    b.dispose();
  });

  test('the day budget: past it what is collected is dropped', () async {
    final b = paced(perDay: 1);
    await b.add(_alice, 'a');
    await b.add(_bob, 'b');
    await b.flush();
    clock.advance(const Duration(minutes: 5));
    await b.flush();
    expect(sent, ['$_alice:a']);
    clock.advance(const Duration(days: 1));
    await b.add(_bob, 'c');
    await b.flush();
    expect(sent, ['$_alice:a', '$_bob:c'], reason: 'a new day, a new budget');
    b.dispose();
  });

  test('not sent (no socket): kept, and sent by the next flush', () async {
    var up = false;
    final b = paced(online: () => up);
    await b.add(_alice, 'm1');
    await b.flush();
    expect(sent, isEmpty);
    await b.add(_alice, 'm2');
    up = true;
    await b.flush();
    expect(sent, ['$_alice:m1,m2']);
    b.dispose();
  });

  test('at most maxPendingPerPeer ids are kept per peer (the oldest go)', () async {
    final b = paced(pendingPerPeer: 3);
    for (final id in ['a', 'b', 'c', 'd', 'e']) {
      await b.add(_alice, id);
    }
    await b.flush();
    expect(sent, ['$_alice:c,d,e']);
    b.dispose();
  });

  test('one receipt per sender after the delay, ids in order', () async {
    final b = make();
    await b.add(_alice, 'm1');
    await b.add(_bob, 'm2');
    await b.add(_alice, 'm3');
    await b.add(_alice, 'm1'); // the same id twice is named once
    expect(sent, isEmpty, reason: 'collected, not sent yet');
    await Future<void>.delayed(const Duration(milliseconds: 60));
    expect(sent, [
      '$_alice:m1,m3',
      '$_bob:m2',
    ]);
    b.dispose();
  });

  test('a sender this user did not choose gets no receipt', () async {
    final b = make();
    await b.add(_stranger, 'm1');
    await b.flush();
    expect(sent, isEmpty);
    b.dispose();
  });

  test('many ids go in chunks', () async {
    final b = make(maxIds: 2);
    for (final id in ['a', 'b', 'c', 'd', 'e']) {
      await b.add(_alice, id);
    }
    await b.flush();
    expect(sent, [
      '$_alice:a,b',
      '$_alice:c,d',
      '$_alice:e',
    ]);
    b.dispose();
  });

  test('a failed send is dropped, never thrown; a failed check sends nothing', () async {
    final failing = make(failWith: StateError('socket down'));
    await failing.add(_alice, 'm1');
    await failing.flush(); // does not throw
    failing.dispose();

    final b = DeliveryReceiptBatcher(
      send: (peer, ids) async {
        sent.add('$peer:${ids.join(",")}');
        return true;
      },
      isChosen: (_) async => throw StateError('storage locked'),
    );
    await b.add(_alice, 'm1');
    await b.flush();
    expect(sent, isEmpty);
    b.dispose();
  });

  test('after dispose nothing goes', () async {
    final b = make();
    await b.add(_alice, 'm1');
    b.dispose();
    await Future<void>.delayed(const Duration(milliseconds: 60));
    await b.add(_alice, 'm2');
    await b.flush();
    expect(sent, isEmpty);
  });
}
