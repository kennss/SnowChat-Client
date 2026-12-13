/// @file        gv2_link_store.dart
/// @description Group protocol v2 — what an admin's device keeps of community request links and join
///              requests (design 2026-12-08-enterprise-admin-hidden-communities §3.5): the links it made, the
///              automatic invites counted against a link, the links it saw revoked (remembered until they would
///              have expired), the join requests that came over the 1:1 path and where each stands, and the
///              accounts it saw taken out of a group by a REMOVE.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-08
/// @lastUpdated 2026-12-10 (watchAllWaitingApproval(): every group's waiting requests — the admin's notification and
///              the Communities tab badge). Earlier 2026-12-09 (a link made for the public listing is marked — putMyLink(listing:),
///              listingLinks())
///
/// @functions
///  - Gv2LinkStore.putMyLink() / myLinks() / watchMyLinks() / link(): the links this device made
///  - Gv2LinkStore.listingLinks(): the live links this device made for its public listing of a group
///  - Gv2LinkStore.markRevoked() / isRevoked(): a revocation remembered until the link expires
///  - Gv2LinkStore.countAutoInvite() / autoInvitesOf(): automatic invites through a link
///  - Gv2LinkStore.storeRequest() / requests() / setRequest() / removeRequest(): join requests
///  - Gv2LinkStore.waitingApproval() / watchWaitingApproval(): the requests an admin decides
///  - Gv2LinkStore.watchAllWaitingApproval(): the requests an admin decides, of every group
///  - Gv2LinkStore.wasRemoved(): whether this device saw an account REMOVEd from a group
///  - Gv2LinkStore.forgetGroup() / pruneExpired(): what goes with a group, and with time
///
/// Notes:
///  - Local only: nothing here is backed up. A lost device loses its waiting requests (the requesters ask
///    again — accepted, §3.5) and its counts.
///  - Nothing here logs: rows name accounts and groups.
library;

import 'dart:typed_data';

import 'package:drift/drift.dart';

import '../storage/database.dart';
import '../storage/tables/gv2_tables.dart';

part 'gv2_link_store.g.dart';

@DriftAccessor(tables: [Gv2Links, Gv2JoinRequests, Gv2RemovedAccounts])
class Gv2LinkStore extends DatabaseAccessor<SnowDatabase> with _$Gv2LinkStoreMixin {
  Gv2LinkStore(super.db);

  // ---------------------------------------------------------------------------
  // Links
  // ---------------------------------------------------------------------------

  /// Keep [link], made by this device for [groupId].
  Future<void> putMyLink({
    required String groupId,
    required Uint8List linkId,
    required Uint8List link,
    required bool automatic,
    required int expiresAtMs,
    required int createdAtMs,
    bool listing = false,
  }) =>
      into(gv2Links).insertOnConflictUpdate(Gv2LinksCompanion.insert(
        groupId: groupId,
        linkId: linkId,
        link: Value(link),
        automatic: Value(automatic),
        expiresAtMs: expiresAtMs,
        createdAtMs: Value(createdAtMs),
        listing: Value(listing),
      ));

  /// The links of [groupId] this device made for its public listing that are neither revoked nor expired at
  /// [nowMs].
  Future<List<Gv2LinkRow>> listingLinks(String groupId, int nowMs) => (select(gv2Links)
        ..where((l) =>
            l.groupId.equals(groupId) &
            l.listing.equals(true) &
            l.link.isNotNull() &
            l.revoked.equals(false) &
            l.expiresAtMs.isBiggerThanValue(nowMs)))
      .get();

  /// The links of [groupId] this device made that are neither revoked nor expired at [nowMs], newest first.
  Future<List<Gv2LinkRow>> myLinks(String groupId, int nowMs) => (select(gv2Links)
        ..where((l) =>
            l.groupId.equals(groupId) &
            l.link.isNotNull() &
            l.revoked.equals(false) &
            l.expiresAtMs.isBiggerThanValue(nowMs))
        ..orderBy([(l) => OrderingTerm.desc(l.createdAtMs)]))
      .get();

  /// [myLinks] as it changes (the expiry is judged at [nowMs] of each read).
  Stream<List<Gv2LinkRow>> watchMyLinks(String groupId, int Function() nowMs) =>
      (select(gv2Links)..where((l) => l.groupId.equals(groupId))).watch().asyncMap((_) => myLinks(groupId, nowMs()));

  Future<Gv2LinkRow?> link(String groupId, Uint8List linkId) => (select(gv2Links)
        ..where((l) => l.groupId.equals(groupId) & l.linkId.equals(linkId)))
      .getSingleOrNull();

  /// Remember [linkId] of [groupId] as revoked until [expiresAtMs].
  Future<void> markRevoked(String groupId, Uint8List linkId, int expiresAtMs) => transaction(() async {
        final row = await link(groupId, linkId);
        if (row == null) {
          await into(gv2Links).insert(Gv2LinksCompanion.insert(
            groupId: groupId,
            linkId: linkId,
            expiresAtMs: expiresAtMs,
            revoked: const Value(true),
          ));
          return;
        }
        await (update(gv2Links)..where((l) => l.groupId.equals(groupId) & l.linkId.equals(linkId)))
            .write(const Gv2LinksCompanion(revoked: Value(true)));
      });

  Future<bool> isRevoked(String groupId, Uint8List linkId) async => (await link(groupId, linkId))?.revoked ?? false;

  Future<int> autoInvitesOf(String groupId, Uint8List linkId) async =>
      (await link(groupId, linkId))?.autoInvites ?? 0;

  /// Count one automatic invite through [linkId] (kept until [expiresAtMs]).
  Future<void> countAutoInvite(String groupId, Uint8List linkId, int expiresAtMs) => transaction(() async {
        final row = await link(groupId, linkId);
        if (row == null) {
          await into(gv2Links).insert(Gv2LinksCompanion.insert(
            groupId: groupId,
            linkId: linkId,
            expiresAtMs: expiresAtMs,
            autoInvites: const Value(1),
          ));
          return;
        }
        await (update(gv2Links)..where((l) => l.groupId.equals(groupId) & l.linkId.equals(linkId)))
            .write(Gv2LinksCompanion(autoInvites: Value(row.autoInvites + 1)));
      });

  // ---------------------------------------------------------------------------
  // Join requests
  // ---------------------------------------------------------------------------

  /// Keep a join request of [requester] naming [link], from the 1:1 message [serverRowId]. False when that
  /// message was kept already.
  Future<bool> storeRequest({
    required String serverRowId,
    required String requester,
    required Uint8List link,
    required int nowMs,
  }) async {
    final id = await into(gv2JoinRequests).insert(
      Gv2JoinRequestsCompanion.insert(
        serverRowId: serverRowId,
        requester: requester,
        link: link,
        receivedAtMs: nowMs,
        state: Gv2JoinRequestState.received,
      ),
      mode: InsertMode.insertOrIgnore,
    );
    return id > 0;
  }

  /// The requests in [state], oldest first.
  Future<List<Gv2JoinRequestRow>> requests(Gv2JoinRequestState state) => (select(gv2JoinRequests)
        ..where((r) => r.state.equalsValue(state))
        ..orderBy([(r) => OrderingTerm.asc(r.id)]))
      .get();

  Future<Gv2JoinRequestRow?> request(int id) =>
      (select(gv2JoinRequests)..where((r) => r.id.equals(id))).getSingleOrNull();

  Future<void> setRequest(
    int id, {
    required Gv2JoinRequestState state,
    String? groupId,
    Uint8List? linkId,
    int? invitedAtMs,
  }) =>
      (update(gv2JoinRequests)..where((r) => r.id.equals(id))).write(Gv2JoinRequestsCompanion(
        state: Value(state),
        groupId: groupId == null ? const Value.absent() : Value(groupId),
        linkId: linkId == null ? const Value.absent() : Value(linkId),
        invitedAtMs: invitedAtMs == null ? const Value.absent() : Value(invitedAtMs),
      ));

  Future<void> removeRequest(int id) => (delete(gv2JoinRequests)..where((r) => r.id.equals(id))).go();

  /// The requests of [groupId] an admin of this device decides, oldest first.
  Future<List<Gv2JoinRequestRow>> waitingApproval(String groupId) => (select(gv2JoinRequests)
        ..where((r) => r.groupId.equals(groupId) & r.state.equalsValue(Gv2JoinRequestState.waitingApproval))
        ..orderBy([(r) => OrderingTerm.asc(r.id)]))
      .get();

  Stream<List<Gv2JoinRequestRow>> watchWaitingApproval(String groupId) => (select(gv2JoinRequests)
        ..where((r) => r.groupId.equals(groupId) & r.state.equalsValue(Gv2JoinRequestState.waitingApproval))
        ..orderBy([(r) => OrderingTerm.asc(r.id)]))
      .watch();

  /// The requests an admin of this device decides, of every group, oldest first (the notification of a new one
  /// and the Communities tab badge).
  Stream<List<Gv2JoinRequestRow>> watchAllWaitingApproval() => (select(gv2JoinRequests)
        ..where((r) => r.state.equalsValue(Gv2JoinRequestState.waitingApproval))
        ..orderBy([(r) => OrderingTerm.asc(r.id)]))
      .watch();

  /// Whether a request of [requester] for [groupId] already waits or was invited from this device.
  Future<bool> hasOpenRequest(String groupId, String requester) async =>
      (await (select(gv2JoinRequests)
                ..where((r) =>
                    r.groupId.equals(groupId) &
                    r.requester.equals(requester) &
                    r.state.isInValues(const [Gv2JoinRequestState.waitingApproval, Gv2JoinRequestState.invited])))
              .get())
          .isNotEmpty;

  // ---------------------------------------------------------------------------
  // Removed accounts
  // ---------------------------------------------------------------------------

  Future<bool> wasRemoved(String groupId, String snowId) async =>
      (await (select(gv2RemovedAccounts)..where((r) => r.groupId.equals(groupId) & r.snowId.equals(snowId)))
              .getSingleOrNull()) !=
          null;

  // ---------------------------------------------------------------------------
  // Upkeep
  // ---------------------------------------------------------------------------

  /// Everything of [groupId] (this device no longer holds it).
  Future<void> forgetGroup(String groupId) => transaction(() async {
        await (delete(gv2Links)..where((l) => l.groupId.equals(groupId))).go();
        await (delete(gv2JoinRequests)..where((r) => r.groupId.equals(groupId))).go();
        await (delete(gv2RemovedAccounts)..where((r) => r.groupId.equals(groupId))).go();
      });

  /// Links that have expired at [nowMs] (a revocation is remembered only until then).
  Future<void> pruneExpired(int nowMs) =>
      (delete(gv2Links)..where((l) => l.expiresAtMs.isSmallerOrEqualValue(nowMs))).go();
}
