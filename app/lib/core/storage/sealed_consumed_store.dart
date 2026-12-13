/// @file        sealed_consumed_store.dart
/// @description The consumed-envelope record of the 1:1 queue (Sealed Sender v3 design §7.1, §15) over the
///              sealed_consumed table: whether an envelope was consumed, recording one with its sender's tag, and
///              dropping the expired ones.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-09
/// @lastUpdated 2026-12-10 (R-06 F-08: the tag key is kept only once it was read — a failed keychain read is retried
///              by the next record instead of failing every record until a restart; tagOf / recordTagged, so a
///              control's record can be written in the transaction of its effect — F-10). Earlier 2026-12-10
///              (lifetime = 2 × the 8-day window; the sender kept as a device-keyed HMAC tag — §15.1, §15.7)
///
/// @functions
///  - SealedConsumedStore.ekHashOf(envelope): the record key of a v3 envelope (null for anything else)
///  - SealedConsumedStore.isConsumed(ekHash, nowMs): recorded and not expired
///  - SealedConsumedStore.record(ekHash, sender, nowMs): record; at most [perSenderCap] per sender (its oldest go)
///  - SealedConsumedStore.tagOf(sender): the sender's tag under this device's key (throws when the key cannot be read)
///  - SealedConsumedStore.recordTagged(ekHash, tag, nowMs): record under a tag read before — inside a caller's
///    transaction it is part of it
///  - SealedConsumedStore.purgeExpired(nowMs): drop the expired records
///
/// Notes:
///  - Expiry = written + 16 days. The envelope's own time is within ±8 days of its arrival (sealed_sender.dart
///    sealedEnvelopeWindowMs), so this is never earlier than "envelope time + 8 days", after which the time window
///    refuses the envelope anyway.
///  - No total cap: only outcomes attributed to a sender whose identity this device holds bound are recorded, so a
///    flood of made-up senders records nothing; a real sender's flood pushes out only its own records.
///  - [tagKey] is this device's key for the sender tags (SecureStorageService.sealedConsumedTagKey), kept once it was
///    read; a read that fails is not kept (F-08).
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto_hash;
import 'package:drift/drift.dart';

import '../crypto/sealed_sender.dart' show SealedSenderService, sealedEnvelopeWindowMs;
import 'database.dart';

class SealedConsumedStore {
  SealedConsumedStore(this._db, {required Future<Uint8List> Function() tagKey, this.perSenderCap = defaultPerSenderCap})
      : _tagKeySource = tagKey;

  final SnowDatabase _db;
  final Future<Uint8List> Function() _tagKeySource;

  /// The tag key once it was read. Never a pending or failed read: one keychain failure must not fail every later
  /// record until the process restarts (F-08).
  Uint8List? _tagKey;

  /// Records kept per sender.
  final int perSenderCap;

  static const int defaultPerSenderCap = 10000;

  /// How long a record lives after it is written.
  static const int lifetimeMs = 2 * sealedEnvelopeWindowMs;

  /// The record key of [envelope] — SHA-256 of its ephemeral key; null when it is not a v3 envelope.
  static Uint8List? ekHashOf(Uint8List envelope) {
    final ek = SealedSenderService.ephemeralKeyOf(envelope);
    return ek == null ? null : Uint8List.fromList(crypto_hash.sha256.convert(ek).bytes);
  }

  /// [sender]'s tag under this device's key. Throws when the key cannot be read (the next call reads it again).
  Future<Uint8List> tagOf(String sender) async {
    final key = _tagKey ??= await _tagKeySource();
    return Uint8List.fromList(crypto_hash.Hmac(crypto_hash.sha256, key).convert(utf8.encode(sender)).bytes);
  }

  Future<bool> isConsumed(Uint8List ekHash, int nowMs) async {
    final row = await (_db.select(_db.sealedConsumed)..where((t) => t.ekHash.equals(ekHash))).getSingleOrNull();
    return row != null && row.expiresAtMs > nowMs;
  }

  Future<void> record(Uint8List ekHash, String sender, int nowMs) async =>
      recordTagged(ekHash, await tagOf(sender), nowMs);

  /// Record [ekHash] under the sender tag [tag] ([tagOf]). Called inside a caller's transaction it is part of it (a
  /// nested transaction): the record is written with the caller's other writes, or not at all.
  Future<void> recordTagged(Uint8List ekHash, Uint8List tag, int nowMs) async {
    await _db.transaction(() async {
      await _db.into(_db.sealedConsumed).insertOnConflictUpdate(
            SealedConsumedCompanion.insert(ekHash: ekHash, senderTag: tag, expiresAtMs: nowMs + lifetimeMs),
          );
      final count = _db.sealedConsumed.ekHash.count();
      final n = await (_db.selectOnly(_db.sealedConsumed)
            ..addColumns([count])
            ..where(_db.sealedConsumed.senderTag.equals(tag)))
          .map((r) => r.read(count) ?? 0)
          .getSingle();
      if (n > perSenderCap) {
        final oldest = await (_db.select(_db.sealedConsumed)
              ..where((t) => t.senderTag.equals(tag))
              ..orderBy([(t) => OrderingTerm.asc(t.expiresAtMs)])
              ..limit(n - perSenderCap))
            .get();
        for (final row in oldest) {
          await (_db.delete(_db.sealedConsumed)..where((t) => t.ekHash.equals(row.ekHash))).go();
        }
      }
    });
  }

  Future<int> purgeExpired(int nowMs) =>
      (_db.delete(_db.sealedConsumed)..where((t) => t.expiresAtMs.isSmallerOrEqualValue(nowMs))).go();
}
