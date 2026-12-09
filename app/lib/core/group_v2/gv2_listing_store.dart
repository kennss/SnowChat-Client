/// @file        gv2_listing_store.dart
/// @description Public listings on this device (design 2026-12-08-enterprise-admin-hidden-communities §3.10, 2-4d):
///              the listings this account publishes — kept to renew, update and withdraw them — and the listings
///              this user hid from searches.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-09
/// @lastUpdated 2026-12-09
///
/// @functions
///  - Gv2ListingStore.listing() / watchListing() / allListings(): this device's listings
///  - Gv2ListingStore.putListing(): a new record to send (unconfirmed until confirm())
///  - Gv2ListingStore.confirm(): the server took the record of that version
///  - Gv2ListingStore.markBlocked() / removeListing(): taken down by the operator; withdrawn
///  - Gv2ListingStore.nextWakeMs(): when the pump has listing work next
///  - Gv2ListingStore.hide() / hiddenKeys(): listings this user does not want to see
///
/// Notes:
///  - Local only, never backed up: a reinstall takes its listings over from the server when an admin opens the
///    community (Gv2GroupListings.refreshListing).
///  - Nothing here logs: a row names a community.
library;

import 'dart:typed_data';

import 'package:drift/drift.dart';

import '../storage/database.dart';
import '../storage/tables/gv2_tables.dart';
import 'gv2_codec.dart' show gv2Hex;

part 'gv2_listing_store.g.dart';

@DriftAccessor(tables: [Gv2Listings, Gv2HiddenListings])
class Gv2ListingStore extends DatabaseAccessor<SnowDatabase> with _$Gv2ListingStoreMixin {
  Gv2ListingStore(super.db);

  Future<Gv2ListingRow?> listing(String groupId) =>
      (select(gv2Listings)..where((l) => l.groupId.equals(groupId))).getSingleOrNull();

  Stream<Gv2ListingRow?> watchListing(String groupId) =>
      (select(gv2Listings)..where((l) => l.groupId.equals(groupId))).watchSingleOrNull();

  Future<List<Gv2ListingRow>> allListings() => select(gv2Listings).get();

  /// Keep [row] as the record to send for its group (replacing what was there), not yet confirmed.
  Future<void> putListing(Gv2ListingsCompanion row) =>
      into(gv2Listings).insertOnConflictUpdate(row.copyWith(confirmedAtMs: const Value(null)));

  /// The server took the record of [version]: a newer record made meanwhile stays unconfirmed. A confirmed
  /// withdrawal removes the row.
  Future<void> confirm(String groupId, int version, int nowMs) => transaction(() async {
        final row = await listing(groupId);
        if (row == null || row.version != version) return;
        if (row.state == Gv2ListingState.withdrawing) {
          await removeListing(groupId);
          return;
        }
        await (update(gv2Listings)..where((l) => l.groupId.equals(groupId)))
            .write(Gv2ListingsCompanion(confirmedAtMs: Value(nowMs)));
      });

  /// The operator took the listing key down: kept, so the admin sees it, and never sent again.
  Future<void> markBlocked(String groupId) => (update(gv2Listings)..where((l) => l.groupId.equals(groupId)))
      .write(const Gv2ListingsCompanion(state: Value(Gv2ListingState.blocked)));

  Future<void> removeListing(String groupId) => (delete(gv2Listings)..where((l) => l.groupId.equals(groupId))).go();

  Future<void> hide(Uint8List listingPub, int nowMs) => into(gv2HiddenListings).insertOnConflictUpdate(
        Gv2HiddenListingsCompanion.insert(listingPub: listingPub, hiddenAtMs: nowMs),
      );

  /// When a pump has listing work next (local clock, ms), or null: a record the server has not taken —
  /// [retryMs] from [nowMs]; a listing whose link ends — [renewBeforeMs] before that.
  Future<int?> nextWakeMs({required int nowMs, required int renewBeforeMs, required int retryMs}) async {
    int? at;
    for (final r in await allListings()) {
      final int? due = switch (r.state) {
        Gv2ListingState.blocked => null,
        _ when r.confirmedAtMs == null => nowMs + retryMs,
        Gv2ListingState.listed => r.linkExpiresAtMs - renewBeforeMs,
        Gv2ListingState.withdrawing => null,
      };
      if (due != null && (at == null || due < at)) at = due;
    }
    return at;
  }

  /// The hidden listing keys, as lowercase hex.
  Future<Set<String>> hiddenKeys() async => {for (final r in await select(gv2HiddenListings).get()) gv2Hex(r.listingPub)};
}
