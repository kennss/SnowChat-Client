/// @file        gv2_group_listings.dart
/// @description Group protocol v2 — public listings of communities (design 2026-12-08-enterprise-admin-hidden-
///              communities §3.10, 2-4d; record format appendix A.12): an admin lists a community (name,
///              description, category and a request link made for it), this device keeps the listing up while it
///              stays an admin — renewed before its link ends, published again when the title changes — and
///              withdraws it when asked or when it may no longer list; anyone searches, reports or hides
///              listings. Part of gv2_groups.dart (an extension of Gv2GroupActions).
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-09
/// @lastUpdated 2026-12-09
///
/// @functions
///  - Gv2GroupListings.mayList(): whether this account may list a community
///  - Gv2GroupListings.publishListing(): list a community (approval or automatic link)
///  - Gv2GroupListings.withdrawListing(): withdraw it and turn off its links
///  - Gv2GroupListings.refreshListing(): what the server holds for one community's listing key — taken over
///    after a reinstall; called when an admin opens the community
///  - Gv2GroupListings.maintainListings(): every pump — send what the server has not taken, renew, update,
///    withdraw what may no longer be listed
///  - Gv2GroupListings.searchListings() / reportListing() / hideListing(): for anyone
///
/// Notes:
///  - The listing key comes from the account seed and the group id (gv2DeriveListingSeed): no other member can
///    change or withdraw this account's listing, and a reinstall still can.
///  - Versions: max(now, last + 1); a server that holds a greater one (409 stale_version) gets that + 1, once.
///  - What is published is the valid title's name, description and category — the community as its members
///    see it; a renamed community is listed again under the new name.
///  - Every listing operation of this device runs one after the other (a screen and the pump never renew one
///    listing twice).
///  - Nothing here logs: a listing names a community.
part of 'gv2_groups.dart';

/// A listing whose link ends within this is renewed with a new link (§3.10, 2-4d).
const Duration gv2ListingRenewBefore = Duration(days: 7);

/// A record the server has not taken yet is sent again after this (the pump wakes for it).
const Duration gv2ListingRetry = Duration(minutes: 5);

/// Report reasons (the server's: 1 spam, 2 scam or impersonation, 3 illegal or harmful, 4 other).
enum Gv2ListingReport { spam, scam, illegal, other }

enum Gv2ListingFailure {
  /// This server lists nothing (an enterprise server, or one that left the routes out).
  notOffered,

  /// The server's operator took this listing key down.
  blocked,

  /// Not an admin of an active community, or the community moved.
  notAllowed,

  /// The community has no valid title on this device: nothing to list.
  noValidTitle,

  /// The server could not be reached; what was asked is kept and sent later.
  unavailable,

  /// The listing is gone (withdrawn or expired) — for a report.
  notFound,
}

class Gv2ListingException implements Exception {
  final Gv2ListingFailure reason;
  const Gv2ListingException(this.reason);

  @override
  String toString() => 'Gv2ListingException(${reason.name})';
}

/// One page of listings a viewer may show (each checked — gv2CheckListing — and none of the hidden ones).
class Gv2ListingResults {
  final List<Gv2PublicListing> listings;
  final String? next;

  const Gv2ListingResults(this.listings, this.next);
}

extension Gv2GroupListings on Gv2GroupActions {
  Gv2ListingStore get _listingStore {
    final store = _listings;
    if (store == null) throw StateError('gv2 groups: no listing store');
    return store;
  }

  Future<Gv2SigningKey> _listingKeyOf(String groupId) {
    final key = _listingKey;
    if (key == null) throw StateError('gv2 groups: no listing key');
    return key(gv2Unhex(groupId));
  }

  /// Run [work] after every listing operation of this device that came before it.
  Future<T> _serially<T>(Future<T> Function() work) {
    final result = _listingQueue.then((_) => work());
    _listingQueue = result.then((_) {}, onError: (_) {});
    return result;
  }

  /// Whether this account may list [groupId]: an active community (no hold, not moved) with a valid title, of
  /// which it is an owner or admin.
  Future<bool> mayList(String groupId) async {
    final row = await _groups.group(groupId);
    if (row == null ||
        row.membership != Gv2Membership.active ||
        row.hold != Gv2Hold.none ||
        row.movedBySnowId != null ||
        gv2KindOfRow(row) != Gv2GroupKind.roster ||
        Gv2GroupActions._validTitleOf(row) == null) {
      return false;
    }
    return (await _groups.myRole(groupId) ?? gv2RoleMember) >= gv2RoleAdmin;
  }

  /// List the community [groupId] publicly: a new request link ([automatic] invites at once, else an admin
  /// approves) and a record with the valid title's name, description and category. Kept on this device first,
  /// so a record the server could not take now is sent by the pump.
  ///
  /// Throws [Gv2ListingException]: notAllowed, noValidTitle, blocked, notOffered (the record is dropped and its
  /// link turned off); unavailable (kept — sent later). Throws as createLink() when the link cannot be made.
  Future<void> publishListing(String groupId, {required bool automatic}) => _serially(() async {
        final row = await _groups.group(groupId);
        if (row != null && Gv2GroupActions._validTitleOf(row) == null) {
          throw const Gv2ListingException(Gv2ListingFailure.noValidTitle);
        }
        if (!await mayList(groupId)) throw const Gv2ListingException(Gv2ListingFailure.notAllowed);
        final existing = await _listingStore.listing(groupId);
        if (existing?.state == Gv2ListingState.blocked) throw const Gv2ListingException(Gv2ListingFailure.blocked);
        await _renew(groupId, automatic: automatic, lastVersion: existing?.version ?? 0);
        await _sendOrThrow(groupId, revokeWhenNotOffered: true);
      });

  /// Withdraw this account's listing of [groupId] and, while this account is an admin, turn off the links the
  /// listing made (one SET_TITLE). The withdrawal is kept on this device first and sent until the server takes
  /// it.
  ///
  /// Throws [Gv2ListingException] unavailable (the withdrawal is kept and sent later; the links are turned off
  /// once the server can be reached — call again); [Gv2GroupException] when the links cannot be turned off.
  Future<void> withdrawListing(String groupId) => _serially(() async {
        final row = await _listingStore.listing(groupId);
        if (row == null) return;
        if (row.state == Gv2ListingState.blocked) {
          // The operator already took it down; there is nothing on the server to withdraw.
          await _listingStore.removeListing(groupId);
          return;
        }
        if (row.state != Gv2ListingState.withdrawing) await _putWithdrawal(groupId, row.version);
        await _sendOrThrow(groupId, revokeWhenNotOffered: false);
        if ((await _groups.myRole(groupId) ?? gv2RoleMember) >= gv2RoleAdmin) {
          final live = await _linkStore.listingLinks(groupId, _nowMs());
          await revokeLinks(groupId, [
            for (final l in live) Gv2RevokedLink(linkId: l.linkId, expiresAtMs: l.expiresAtMs),
          ]);
        }
      });

  /// Ask the server what it holds for this account's listing of [groupId] (an admin opened the community) and
  /// bring this device in line: a listing this device does not know (a reinstall) is taken over — its link
  /// goes back to the link list — a greater version is taken over, a listing withdrawn elsewhere is forgotten,
  /// a key the operator took down is shown as such.
  ///
  /// Throws [Gv2ListingException] notOffered, unavailable.
  Future<void> refreshListing(String groupId) => _serially(() async {
        final key = await _listingKeyOf(groupId);
        final Gv2ListingLookup lookup;
        try {
          lookup = await _transport.listing(key.publicKey);
        } on Gv2NetworkException {
          throw const Gv2ListingException(Gv2ListingFailure.unavailable);
        } on Gv2ProtocolException {
          throw const Gv2ListingException(Gv2ListingFailure.unavailable);
        } on Gv2ApiException catch (e) {
          throw Gv2ListingException(_listingsGone(e) ? Gv2ListingFailure.notOffered : Gv2ListingFailure.unavailable);
        }
        final row = await _listingStore.listing(groupId);
        if (lookup.blocked) {
          if (row != null) {
            await _listingStore.markBlocked(groupId);
          } else {
            await _listingStore.putListing(Gv2ListingsCompanion.insert(
              groupId: groupId,
              state: Gv2ListingState.blocked,
              version: 0,
              automatic: false,
              record: Uint8List(0),
            ));
          }
          return;
        }
        if (row == null) {
          final record = lookup.record;
          if (record != null) await _takeOver(groupId, key, record);
          return;
        }
        if (row.state == Gv2ListingState.blocked) {
          // Unblocked by the operator: nothing stands; the admin may list again.
          await _listingStore.removeListing(groupId);
          return;
        }
        final serverVersion = lookup.version;
        if (serverVersion != null && serverVersion > row.version) {
          // Another install of this account withdrew or published since.
          await _listingStore.removeListing(groupId);
          final record = lookup.record;
          if (record != null) await _takeOver(groupId, key, record);
        }
      });

  /// Every pump: for each listing of this device — a withdrawal or record the server has not taken is sent; a
  /// listing this account may no longer keep is withdrawn; one whose link ends within [gv2ListingRenewBefore],
  /// whose link was turned off, or whose title changed is published again with a new link. A listing that cannot
  /// be handled now stays for the next pump. Never throws.
  Future<void> maintainListings() async {
    final store = _listings;
    if (store == null || _listingKey == null) return;
    await _serially(() async {
      for (final row in await store.allListings()) {
        try {
          await _maintain(row);
        } on Gv2ListingException {
          // Not now (offline, not offered): the next pump.
        } on Gv2GroupException {
          // The link could not be made now: the next pump.
        } on Gv2NetworkException {
          // The next pump.
        }
      }
    });
  }

  /// One page of public listings matching [query] (name or description, any case) and [category] (null = any),
  /// after [cursor]: only records this device checked (gv2CheckListing) and did not hide.
  ///
  /// Throws [Gv2ListingException]: notOffered, unavailable.
  Future<Gv2ListingResults> searchListings({String query = '', int? category, String? cursor}) async {
    final Uint8List serverKeyHash;
    try {
      serverKeyHash = Gv2GroupActions._serverKeyHash(await _serverKeysForTitle());
    } on Gv2GroupException {
      throw const Gv2ListingException(Gv2ListingFailure.unavailable);
    }
    final Gv2ListingPage page;
    try {
      page = await _transport.searchListings(query: query, category: category, cursor: cursor);
    } on Gv2NetworkException {
      throw const Gv2ListingException(Gv2ListingFailure.unavailable);
    } on Gv2ProtocolException {
      throw const Gv2ListingException(Gv2ListingFailure.unavailable);
    } on Gv2ApiException catch (e) {
      throw Gv2ListingException(_listingsGone(e) ? Gv2ListingFailure.notOffered : Gv2ListingFailure.unavailable);
    }
    final hidden = await _listings?.hiddenKeys() ?? const <String>{};
    final now = _nowMs();
    return Gv2ListingResults([
      for (final bytes in page.records)
        if (gv2CheckListing(bytes, serverKeyHash: serverKeyHash, nowMs: now) case final listing?)
          if (!hidden.contains(gv2Hex(listing.listingPub))) listing,
    ], page.next);
  }

  /// Report the listing [listingPub] for [reason]. Nothing names the reporter.
  ///
  /// Throws [Gv2ListingException]: notFound (withdrawn or expired meanwhile), notOffered, unavailable.
  Future<void> reportListing(Uint8List listingPub, Gv2ListingReport reason) async {
    try {
      await _transport.reportListing(listingPub, reason.index + 1);
    } on Gv2NetworkException {
      throw const Gv2ListingException(Gv2ListingFailure.unavailable);
    } on Gv2ApiException catch (e) {
      if (e.status == 404 && e.code == 'listing_not_found') {
        throw const Gv2ListingException(Gv2ListingFailure.notFound);
      }
      throw Gv2ListingException(_listingsGone(e) ? Gv2ListingFailure.notOffered : Gv2ListingFailure.unavailable);
    }
  }

  /// Leave the listing [listingPub] out of this device's searches from now on.
  Future<void> hideListing(Uint8List listingPub) => _listingStore.hide(listingPub, _nowMs());

  // ---------------------------------------------------------------------------
  // Internals
  // ---------------------------------------------------------------------------

  /// A 404 that is not about one listing: this server has no listing routes.
  static bool _listingsGone(Gv2ApiException e) => e.status == 404 && e.code != 'listing_not_found';

  Future<void> _maintain(Gv2ListingRow row) async {
    final groupId = row.groupId;
    switch (row.state) {
      case Gv2ListingState.blocked:
        return;
      case Gv2ListingState.withdrawing:
        if (row.confirmedAtMs == null) await _sendOrThrow(groupId, revokeWhenNotOffered: false);
        return;
      case Gv2ListingState.listed:
        break;
    }
    if (!await mayList(groupId)) {
      // No longer an admin, left, ended, moved: the listing goes (its links are not this account's to turn off
      // any more).
      await _putWithdrawal(groupId, row.version);
      await _sendOrThrow(groupId, revokeWhenNotOffered: false);
      return;
    }
    final group = (await _groups.group(groupId))!;
    final valid = Gv2GroupActions._validTitleOf(group)!;
    final linkId = row.linkId;
    final stale = linkId == null ||
        row.linkExpiresAtMs - _nowMs() < gv2ListingRenewBefore.inMilliseconds ||
        await _linkStore.isRevoked(groupId, linkId) ||
        row.linkEpoch != valid.linkEpoch ||
        row.name != valid.name ||
        row.description != valid.description ||
        row.category != valid.category;
    if (stale) await _renew(groupId, automatic: row.automatic, lastVersion: row.version);
    final current = await _listingStore.listing(groupId);
    if (current != null && current.confirmedAtMs == null) {
      await _sendOrThrow(groupId, revokeWhenNotOffered: false);
    }
  }

  /// A new link and a new record from the valid title, kept unconfirmed.
  Future<void> _renew(String groupId, {required bool automatic, required int lastVersion}) async {
    final group = await _activeGroup(groupId);
    final valid = Gv2GroupActions._validTitleOf(group);
    if (valid == null) throw const Gv2ListingException(Gv2ListingFailure.noValidTitle);
    final serverKeyHash = Gv2GroupActions._serverKeyHash(await _serverKeysForTitle());
    final link = gv2RosterLinkFromText(await createLink(groupId, automatic: automatic, listing: true))!;
    final header = gv2ParseRosterLink(link)!.header;
    final key = await _listingKeyOf(groupId);
    final version = max(_nowMs(), lastVersion + 1);
    final record = gv2SignListing(
      key,
      gv2EncodeListingBody(
        op: gv2ListingOpPublish,
        listingPub: key.publicKey,
        serverKeyHash: serverKeyHash,
        version: version,
        category: valid.category,
        name: valid.name,
        description: valid.description,
        link: link,
      ),
    );
    await _listingStore.putListing(Gv2ListingsCompanion.insert(
      groupId: groupId,
      state: Gv2ListingState.listed,
      version: version,
      automatic: automatic,
      linkId: Value(header.linkId),
      linkExpiresAtMs: Value(header.expiresAtMs),
      linkEpoch: Value(valid.linkEpoch),
      name: Value(valid.name),
      description: Value(valid.description),
      category: Value(valid.category),
      record: record,
    ));
  }

  /// A withdrawal after [lastVersion], kept unconfirmed.
  Future<void> _putWithdrawal(String groupId, int lastVersion) async {
    final key = await _listingKeyOf(groupId);
    final row = await _listingStore.listing(groupId);
    final serverKeyHash = Gv2GroupActions._serverKeyHash(await _serverKeysForTitle());
    final version = max(_nowMs(), lastVersion + 1);
    await _listingStore.putListing(Gv2ListingsCompanion.insert(
      groupId: groupId,
      state: Gv2ListingState.withdrawing,
      version: version,
      automatic: row?.automatic ?? false,
      record: gv2SignListing(
        key,
        gv2EncodeListingBody(
          op: gv2ListingOpWithdraw,
          listingPub: key.publicKey,
          serverKeyHash: serverKeyHash,
          version: version,
        ),
      ),
    ));
  }

  /// The record kept in [row] signed again with [version] (the server holds a version at least as great).
  Future<void> _resign(Gv2ListingRow row, int version) async {
    final key = await _listingKeyOf(row.groupId);
    final parsed = gv2ParseListingRecord(row.record);
    if (parsed == null) return;
    final record = gv2SignListing(
      key,
      gv2EncodeListingBody(
        op: parsed.op,
        listingPub: key.publicKey,
        serverKeyHash: parsed.serverKeyHash,
        version: version,
        category: parsed.category,
        name: parsed.name,
        description: parsed.description,
        link: parsed.op == gv2ListingOpPublish ? parsed.link : null,
      ),
    );
    await _listingStore.putListing(row.toCompanion(true).copyWith(version: Value(version), record: Value(record)));
  }

  /// Send the record kept for [groupId] until the server takes it. A stale version is signed again above the
  /// server's, once.
  ///
  /// Throws [Gv2ListingException]: unavailable (kept), blocked (marked), notOffered (a publish is dropped and —
  /// with [revokeWhenNotOffered] — its link turned off; a withdrawal is dropped: nothing is listed).
  Future<void> _sendOrThrow(String groupId, {required bool revokeWhenNotOffered}) async {
    for (var attempt = 0; attempt < 2; attempt++) {
      final row = await _listingStore.listing(groupId);
      if (row == null || row.confirmedAtMs != null || row.state == Gv2ListingState.blocked) return;
      try {
        final version = await _transport.publishListing(row.record);
        await _listingStore.confirm(groupId, version, _nowMs());
        return;
      } on Gv2NetworkException {
        throw const Gv2ListingException(Gv2ListingFailure.unavailable);
      } on Gv2ProtocolException {
        throw const Gv2ListingException(Gv2ListingFailure.unavailable);
      } on Gv2ApiException catch (e) {
        final serverVersion = e.version;
        if (e.status == 409 && e.code == 'stale_version' && serverVersion != null && attempt == 0) {
          await _resign(row, max(_nowMs(), serverVersion + 1));
          continue;
        }
        if (e.status == 403 && e.code == 'listing_blocked') {
          await _listingStore.markBlocked(groupId);
          throw const Gv2ListingException(Gv2ListingFailure.blocked);
        }
        if (_listingsGone(e)) {
          await _listingStore.removeListing(groupId);
          final linkId = row.linkId;
          if (revokeWhenNotOffered && row.state == Gv2ListingState.listed && linkId != null) {
            await revokeLink(groupId, linkId, row.linkExpiresAtMs);
          }
          throw const Gv2ListingException(Gv2ListingFailure.notOffered);
        }
        if (e.status == 422 && row.state == Gv2ListingState.listed) {
          // The record no longer holds (its link ended while it waited, the server keys changed): the next
          // maintenance makes a new one.
          await _listingStore.putListing(row.toCompanion(true).copyWith(linkExpiresAtMs: const Value(0)));
          throw const Gv2ListingException(Gv2ListingFailure.unavailable);
        }
        if (e.status == 422) {
          // A withdrawal the server cannot take withdraws nothing it holds.
          await _listingStore.removeListing(groupId);
          return;
        }
        throw const Gv2ListingException(Gv2ListingFailure.unavailable);
      }
    }
    throw const Gv2ListingException(Gv2ListingFailure.unavailable);
  }

  /// Take over [bytes], this account's record on the server that this device does not know (a reinstall): kept
  /// as confirmed, its link back in the link list. A record that does not check is left alone (it is replaced the
  /// next time the admin lists).
  Future<void> _takeOver(String groupId, Gv2SigningKey key, Uint8List bytes) async {
    final record = gv2ParseListingRecord(bytes);
    if (record == null ||
        record.op != gv2ListingOpPublish ||
        !_sameBytes(record.listingPub, key.publicKey) ||
        !gv2VerifyListingRecord(record)) {
      return;
    }
    final link = gv2ParseRosterLink(record.link);
    final group = await _groups.group(groupId);
    if (link == null || group == null) return;
    final inner = gv2OpenRosterLink(link, gv2DeriveLinkKey(group.masterKey, gv2Unhex(groupId)));
    final automatic = link.header.mode == Gv2LinkMode.automatic;
    await _linkStore.putMyLink(
      groupId: groupId,
      linkId: link.header.linkId,
      link: record.link,
      automatic: automatic,
      expiresAtMs: link.header.expiresAtMs,
      createdAtMs: _nowMs(),
      listing: true,
    );
    await _listingStore.putListing(Gv2ListingsCompanion.insert(
      groupId: groupId,
      state: Gv2ListingState.listed,
      version: record.version,
      automatic: automatic,
      linkId: Value(link.header.linkId),
      linkExpiresAtMs: Value(link.header.expiresAtMs),
      // A link this group's key does not open is renewed by the next maintenance: its epoch is unknown, and 0
      // differs from the title's (or costs one early renewal when the title's is 0).
      linkEpoch: Value(inner?.linkEpoch ?? 0),
      name: Value(record.name),
      description: Value(record.description),
      category: Value(record.category),
      record: bytes,
    ));
    await _listingStore.confirm(groupId, record.version, _nowMs());
  }
}
