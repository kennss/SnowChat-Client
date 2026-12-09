/// @file        sealed_consumed_store_test.dart
/// @description The consumed 1:1 sealed envelopes (Sealed Sender v3 design §7.1) over a real in-memory database:
///              recorded, found until expiry, dropped by the purge; at most the cap per sender, a sender's flood
///              pushing out only its own records; the record key of a v3 envelope and none for anything else.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-09
/// @lastUpdated 2026-12-10 (16-day lifetime, sender tags — design §15). Earlier 2026-12-09
///
/// @functions
///  - main(): the cases above
library;

import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:snowchat/core/storage/database.dart';
import 'package:snowchat/core/storage/sealed_consumed_store.dart';

Uint8List _hash(int n) => Uint8List(32)..buffer.asByteData().setUint32(0, n);

void main() {
  const alice = 'snow11111111111111111111111111111111';
  const bob = 'snow22222222222222222222222222222222';
  late SnowDatabase db;

  setUp(() => db = SnowDatabase(NativeDatabase.memory()));
  tearDown(() => db.close());

  test('recorded, found until it expires, then dropped by the purge', () async {
    final store = SealedConsumedStore(db, tagKey: () async => Uint8List(32));
    const now = 1000000;
    expect(await store.isConsumed(_hash(1), now), isFalse);
    await store.record(_hash(1), alice, now);
    expect(await store.isConsumed(_hash(1), now + SealedConsumedStore.lifetimeMs - 1), isTrue);
    expect(await store.isConsumed(_hash(1), now + SealedConsumedStore.lifetimeMs), isFalse);
    expect(await store.purgeExpired(now + SealedConsumedStore.lifetimeMs - 1), 0);
    expect(await store.purgeExpired(now + SealedConsumedStore.lifetimeMs), 1);
    expect(await db.select(db.sealedConsumed).get(), isEmpty);
  });

  test('the lifetime covers the envelope window twice: 16 days (7-day retention + 1 day skew, × 2)', () {
    expect(SealedConsumedStore.lifetimeMs, 16 * 86400 * 1000);
  });

  test('the sender is kept as a tag under the device key, not as its snowId', () async {
    final key = Uint8List.fromList(List.filled(32, 9));
    final store = SealedConsumedStore(db, tagKey: () async => key);
    await store.record(_hash(7), alice, 1);
    final row = (await db.select(db.sealedConsumed).get()).single;
    expect(row.senderTag, hasLength(32));
    expect(String.fromCharCodes(row.senderTag).contains(alice), isFalse);
    final other = SealedConsumedStore(db, tagKey: () async => Uint8List(32));
    await other.record(_hash(8), alice, 1);
    final tags = (await db.select(db.sealedConsumed).get()).map((r) => r.senderTag.toString()).toSet();
    expect(tags, hasLength(2), reason: 'another device key gives another tag');
  });

  test("a sender's flood pushes out only its own oldest records", () async {
    final store = SealedConsumedStore(db, tagKey: () async => Uint8List(32), perSenderCap: 3);
    await store.record(_hash(100), bob, 1);
    for (var i = 0; i < 5; i++) {
      await store.record(_hash(i), alice, 10 + i);
    }
    expect(await store.isConsumed(_hash(0), 20), isFalse);
    expect(await store.isConsumed(_hash(1), 20), isFalse);
    for (final i in [2, 3, 4]) {
      expect(await store.isConsumed(_hash(i), 20), isTrue, reason: '$i');
    }
    expect(await store.isConsumed(_hash(100), 20), isTrue, reason: "the other sender's record stays");
  });

  test('the record key: SHA-256 of the ephemeral key of a v3 envelope; none for anything else', () {
    final envelope = Uint8List(200)..[0] = 0x03;
    envelope.fillRange(1, 33, 7);
    final other = Uint8List.fromList(envelope)..[40] = 1; // same E_pub, other body
    expect(SealedConsumedStore.ekHashOf(envelope), hasLength(32));
    expect(SealedConsumedStore.ekHashOf(envelope), SealedConsumedStore.ekHashOf(other));
    expect(SealedConsumedStore.ekHashOf(Uint8List.fromList(envelope)..[0] = 0x01), isNull);
    expect(SealedConsumedStore.ekHashOf(Uint8List(10)), isNull);
  });
}
