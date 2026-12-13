/// @file        gv2_group_links.dart
/// @description Group protocol v2 — community request links and join requests on an admin's device (design
///              2026-12-08-enterprise-admin-hidden-communities §3.5): making a link (signed with the admin's
///              member key, sealed with K_link), revoking one or all, and handling the requests that come over
///              the sealed 1:1 path — the checks of §3.5, then an invite at once or a place on the approval list.
///              Part of gv2_groups.dart (an extension of Gv2GroupActions).
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-08
/// @lastUpdated 2026-12-11 (R-03, F-02: in an organisation build an automatic link invites only a requester the
///              organisation confirmed — any other waits for approval). Earlier 2026-12-09 (revokeLinks(): several links in one SET_TITLE; createLink(listing:) marks a public listing's link)
///
/// @functions
///  - Gv2GroupLinks.createLink(): a new request link of a community, as text
///  - Gv2GroupLinks.revokeLink() / revokeLinks() / revokeAllLinks(): a link, some, or every link, stops admitting
///    anyone
///  - Gv2GroupLinks.handleJoinRequests(): the requests received, checked and acted on; links' invites a week
///    unanswered taken back
///  - Gv2GroupLinks.approveRequest() / declineRequest(): an admin's answer to a waiting request
///
/// Notes:
///  - A request is believed only as far as the checks go: the link opens with exactly one community this
///    account administers, its signer is an admin of it NOW, the signature holds, its epoch is the valid
///    title's, it has not expired and is not revoked (the title's list or this device's memory). The requester is
///    the authenticated sender of the sealed message — never a field of the request.
///  - An automatic link invites at once, at most [gv2LinkAutoInviteCap] times per link from this device; an
///    account this device saw REMOVEd from the community waits for approval instead, and so does, in an
///    organisation build, an account the organisation has not confirmed (R-03).
///  - Nothing here logs: requests name accounts and communities.
part of 'gv2_groups.dart';

/// Invites one device makes at once through one link; the requests after them wait for approval.
const int gv2LinkAutoInviteCap = 50;

/// The longest a link may be valid (appendix A.4).
const Duration gv2LinkMaxLife = Duration(days: 14);

/// An invite made through a link that waits this long unanswered is taken back (§3.5).
const Duration gv2LinkInviteWait = Duration(days: 7);

/// How far another device's clock may be ahead when a link's expiry is judged.
const Duration _linkClockSlack = Duration(days: 1);

/// The revoked-link slots of a title (appendix A.2).
const int _revokedSlots = 8;

extension Gv2GroupLinks on Gv2GroupActions {
  Gv2LinkStore get _linkStore {
    final store = _links;
    if (store == null) throw StateError('gv2 groups: no link store');
    return store;
  }

  /// A new request link of community [groupId] (owner or admin): requests go to this account and up to two
  /// other confirmed admins; [automatic] invites a requester at once, else an admin approves; valid for [life]
  /// (at most [gv2LinkMaxLife]). Returns the link as text (gv2RosterLinkText). Kept on this device to share
  /// again (Gv2LinkStore.myLinks); [listing] marks it as the link of this device's public listing.
  ///
  /// Throws [Gv2GroupException]: `notAllowed` (not a community, not an admin, not active), `noValidTitle`
  /// (the link epoch is the valid title's).
  Future<String> createLink(
    String groupId, {
    required bool automatic,
    Duration life = gv2LinkMaxLife,
    bool listing = false,
  }) async {
    if (life <= Duration.zero || life > gv2LinkMaxLife) {
      throw ArgumentError('gv2 links: a link lives at most ${gv2LinkMaxLife.inDays} days');
    }
    final row = await _activeGroup(groupId);
    final groupIdBytes = gv2Unhex(groupId);
    if (gv2KindOfRow(row) != Gv2GroupKind.roster) {
      throw const Gv2GroupException(Gv2GroupFailure.notAllowed);
    }
    if ((await _groups.myRole(groupId) ?? gv2RoleMember) < gv2RoleAdmin) {
      throw const Gv2GroupException(Gv2GroupFailure.notAllowed);
    }
    final valid = Gv2GroupActions._validTitleOf(row);
    if (valid == null) throw const Gv2GroupException(Gv2GroupFailure.noValidTitle);

    final mine = Uint8List.fromList((await _accountPublicKey()).sublist(0, gv2AdminIdLen));
    final others = [
      for (final m in await _groups.memberRows(groupId))
        if (m.ciphertext != row.myCiphertext &&
            m.role >= gv2RoleAdmin &&
            m.checkState == Gv2MemberCheckState.confirmed &&
            m.reach != Gv2Reach.deleted &&
            m.accountPublicKey != null)
          m,
    ]..sort((a, b) => b.role != a.role ? b.role.compareTo(a.role) : a.joinedRevision.compareTo(b.joinedRevision));
    final admins = [
      mine,
      for (final m in others.take(gv2RosterLinkMaxAdmins - 1))
        Uint8List.fromList(m.accountPublicKey!.sublist(0, gv2AdminIdLen)),
    ];
    final now = _nowMs();
    final header = Gv2RosterLinkHeader(
      linkId: Uint8List.fromList(List<int>.generate(gv2LinkIdLen, (_) => _random.nextInt(256))),
      expiresAtMs: now + life.inMilliseconds,
      mode: automatic ? Gv2LinkMode.automatic : Gv2LinkMode.approval,
      adminAccountIds: admins,
    );
    final link = gv2CreateRosterLink(
      header: header,
      groupId: groupIdBytes,
      linkKey: gv2DeriveLinkKey(row.masterKey, groupIdBytes),
      linkEpoch: valid.linkEpoch,
      signer: await _memberKey(groupIdBytes),
    );
    await _linkStore.putMyLink(
      groupId: groupId,
      linkId: header.linkId,
      link: link,
      automatic: automatic,
      expiresAtMs: header.expiresAtMs,
      createdAtMs: now,
      listing: listing,
    );
    return gv2RosterLinkText(link);
  }

  /// Revoke the link [linkId] of [groupId] (expiring at [expiresAtMs]) for every admin's device: this device
  /// remembers it at once, and a SET_TITLE adds it to the title's revoked links (owner or admin). When the
  /// title has no room, the link that expires first leaves the list (devices that saw it remember it).
  ///
  /// Throws as setTitle().
  Future<void> revokeLink(String groupId, Uint8List linkId, int expiresAtMs) =>
      revokeLinks(groupId, [Gv2RevokedLink(linkId: linkId, expiresAtMs: expiresAtMs)]);

  /// [revokeLink] for several links of [groupId] in one SET_TITLE (a withdrawn public listing turns off its
  /// links at once).
  ///
  /// Throws as setTitle().
  Future<void> revokeLinks(String groupId, List<Gv2RevokedLink> links) async {
    if (links.isEmpty) return;
    for (final l in links) {
      await _linkStore.markRevoked(groupId, l.linkId, l.expiresAtMs);
    }
    await _activeGroup(groupId);
    final groupIdBytes = gv2Unhex(groupId);
    final keys = await _serverKeysForTitle();
    final memberKey = await _memberKey(groupIdBytes);
    await _submit(groupId, (row, state) async {
      Gv2GroupActions._stillActive(row);
      final valid = Gv2GroupActions._validTitleOf(row);
      if (valid == null) throw const _UnlessBehind(Gv2GroupFailure.noValidTitle);
      final now = _nowMs();
      final revoked = [
        for (final r in valid.revoked)
          if (r.expiresAtMs > now && !links.any((l) => _sameBytes(r.linkId, l.linkId))) r,
        ...links,
      ]..sort((a, b) => b.expiresAtMs.compareTo(a.expiresAtMs));
      return _Change(
        const [Gv2SetTitle()],
        memberKey,
        titlePayload: gv2SealTitleV2(
          gv2DeriveStateKey(row.masterKey, groupIdBytes),
          _merged(valid, keys, revoked: revoked.take(_revokedSlots).toList()),
        ),
      );
    });
    await _announce(groupId);
  }

  /// Every link of [groupId] stops admitting anyone (owner or admin): a SET_TITLE with a new link epoch; the
  /// revoked list starts empty (no older link holds the new epoch).
  ///
  /// Throws as setTitle().
  Future<void> revokeAllLinks(String groupId) async {
    await _activeGroup(groupId);
    final groupIdBytes = gv2Unhex(groupId);
    final keys = await _serverKeysForTitle();
    final memberKey = await _memberKey(groupIdBytes);
    await _submit(groupId, (row, state) async {
      Gv2GroupActions._stillActive(row);
      final valid = Gv2GroupActions._validTitleOf(row);
      if (valid == null) throw const _UnlessBehind(Gv2GroupFailure.noValidTitle);
      var epoch = gv2NewLinkEpoch();
      while (epoch == valid.linkEpoch) {
        epoch = gv2NewLinkEpoch();
      }
      return _Change(
        const [Gv2SetTitle()],
        memberKey,
        titlePayload: gv2SealTitleV2(
          gv2DeriveStateKey(row.masterKey, groupIdBytes),
          _merged(valid, keys, linkEpoch: epoch, revoked: const []),
        ),
      );
    });
    for (final l in await _linkStore.myLinks(groupId, _nowMs())) {
      await _linkStore.markRevoked(groupId, l.linkId, l.expiresAtMs);
    }
    await _announce(groupId);
  }

  /// Handle the join requests this device received (Gv2LinkStore, state received): each is checked (§3.5) and
  /// then invites its requester at once, waits for an admin's approval, or goes. Then the invites made through
  /// links that a week left unanswered are taken back, and expired links are forgotten. A request that cannot be
  /// handled now (the server cannot be reached) stays for the next run. Never throws for what a requester or a
  /// server can cause.
  Future<void> handleJoinRequests() async {
    final store = _links;
    if (store == null) return;
    for (final request in await store.requests(Gv2JoinRequestState.received)) {
      final done = await _handleJoinRequest(store, request);
      if (!done) break; // the server cannot be reached now: the rest wait too
    }
    await _settleLinkInvites(store);
    await store.pruneExpired(_nowMs());
  }

  /// Invite the requester of the waiting request [id] (owner or admin).
  ///
  /// Throws [Gv2GroupException] as invite(); `notThere` when the request is gone.
  Future<void> approveRequest(int id) async {
    final store = _linkStore;
    final request = await store.request(id);
    final groupId = request?.groupId;
    if (request == null || groupId == null || request.state != Gv2JoinRequestState.waitingApproval) {
      throw const Gv2GroupException(Gv2GroupFailure.notThere);
    }
    try {
      await invite(groupId, request.requester);
    } on Gv2GroupException catch (e) {
      if (e.reason != Gv2GroupFailure.alreadyThere) rethrow;
      await store.removeRequest(id);
      return;
    }
    await store.setRequest(id, state: Gv2JoinRequestState.invited, invitedAtMs: _nowMs());
  }

  /// Drop the waiting request [id]: the requester is told nothing.
  Future<void> declineRequest(int id) => _linkStore.removeRequest(id);

  /// Check one request and act on it. False when it could not be handled now (it stays).
  Future<bool> _handleJoinRequest(Gv2LinkStore store, Gv2JoinRequestRow request) async {
    Future<bool> drop() async {
      await store.removeRequest(request.id);
      return true;
    }

    final link = gv2ParseRosterLink(request.link);
    if (link == null) return drop();
    final mine = (await _accountPublicKey()).sublist(0, gv2AdminIdLen);
    if (!link.header.adminAccountIds.any((a) => _sameBytes(a, mine))) return drop();
    if (request.requester == _me) return drop();

    // Exactly one community this account administers opens the link.
    final matches = <(Gv2GroupRow, Gv2RosterLinkInner)>[];
    for (final g in await _groups.groups()) {
      if (g.membership != Gv2Membership.active || !g.stateLoaded) continue;
      if (gv2KindOfRow(g) != Gv2GroupKind.roster) continue;
      final inner = gv2OpenRosterLink(link, gv2DeriveLinkKey(g.masterKey, gv2Unhex(g.groupId)));
      if (inner != null) matches.add((g, inner));
    }
    if (matches.length != 1) return drop();
    final (found, inner) = matches.single;
    final groupId = found.groupId;
    final groupIdBytes = gv2Unhex(groupId);

    // The group as the server has it now.
    if (!await _catchUp(groupId)) return false;
    final row = await _groups.group(groupId);
    if (row == null || row.membership != Gv2Membership.active || row.hold != Gv2Hold.none) return drop();
    if ((await _groups.myRole(groupId) ?? gv2RoleMember) < gv2RoleAdmin) return drop();

    // Its signer is an admin of the community now, and signed exactly this link.
    final members = await _groups.memberRows(groupId);
    final signer = members.where((m) => _sameBytes(m.memberPub, inner.signerMemberPub)).firstOrNull;
    if (signer == null || signer.role < gv2RoleAdmin) return drop();
    if (!gv2VerifyRosterLinkSignature(link: link, inner: inner, groupId: groupIdBytes)) return drop();

    // Of this link generation, not expired, not revoked.
    final valid = Gv2GroupActions._validTitleOf(row);
    if (valid == null || valid.linkEpoch != inner.linkEpoch) return drop();
    final now = _nowMs();
    // A link lives at most gv2LinkMaxLife from when it was made; a day of
    // clock difference between the two devices is allowed.
    if (link.header.expiresAtMs <= now ||
        link.header.expiresAtMs > now + gv2LinkMaxLife.inMilliseconds + _linkClockSlack.inMilliseconds) {
      return drop();
    }
    final linkId = link.header.linkId;
    if (valid.revoked.any((r) => _sameBytes(r.linkId, linkId))) return drop();
    if (await store.isRevoked(groupId, linkId)) return drop();

    // Already in, already invited, or already asking: nothing more.
    final requester = request.requester;
    if (await _groups.memberBySnowId(groupId, requester) != null) return drop();
    if ((await _groups.pendingInvites(groupId)).any((p) => p.snowId == requester)) return drop();
    if (await store.hasOpenRequest(groupId, requester)) return drop();

    // R-03 (F-02): in an organisation build an automatic link invites only a requester whose organisation proof
    // verifies with the keys in force (its request carried it); any other waits for an admin, who sees its status.
    final orgUnconfirmed = _orgUnconfirmed;
    final automatic = link.header.mode == Gv2LinkMode.automatic &&
        !await store.wasRemoved(groupId, requester) &&
        await store.autoInvitesOf(groupId, linkId) < gv2LinkAutoInviteCap &&
        (orgUnconfirmed == null || !await orgUnconfirmed(requester));
    if (!automatic) {
      await store.setRequest(request.id,
          state: Gv2JoinRequestState.waitingApproval, groupId: groupId, linkId: linkId);
      return true;
    }
    try {
      await invite(groupId, requester);
    } on Gv2GroupException catch (e) {
      switch (e.reason) {
        case Gv2GroupFailure.alreadyThere:
          return drop();
        case Gv2GroupFailure.unavailable:
        case Gv2GroupFailure.rateLimited:
        case Gv2GroupFailure.busy:
          return false;
        default:
          // Full, or the rules refuse it now: an admin looks at it.
          await store.setRequest(request.id,
              state: Gv2JoinRequestState.waitingApproval, groupId: groupId, linkId: linkId);
          return true;
      }
    }
    await store.countAutoInvite(groupId, linkId, link.header.expiresAtMs);
    await store.setRequest(request.id,
        state: Gv2JoinRequestState.invited, groupId: groupId, linkId: linkId, invitedAtMs: now);
    return true;
  }

  /// Invites made through links: answered (a member now) or gone → the row goes; a week unanswered → the
  /// invite is taken back.
  Future<void> _settleLinkInvites(Gv2LinkStore store) async {
    final now = _nowMs();
    for (final request in await store.requests(Gv2JoinRequestState.invited)) {
      final groupId = request.groupId;
      if (groupId == null) {
        await store.removeRequest(request.id);
        continue;
      }
      if (await _groups.memberBySnowId(groupId, request.requester) != null) {
        await store.removeRequest(request.id);
        continue;
      }
      final pending = (await _groups.pendingInvites(groupId)).any((p) => p.snowId == request.requester);
      if (!pending) {
        await store.removeRequest(request.id);
        continue;
      }
      final invitedAt = request.invitedAtMs ?? request.receivedAtMs;
      if (now - invitedAt < gv2LinkInviteWait.inMilliseconds) continue;
      try {
        await revokeInvite(groupId, request.requester);
        await store.removeRequest(request.id);
      } on Gv2GroupException catch (e) {
        if (e.reason == Gv2GroupFailure.notThere) await store.removeRequest(request.id);
        // Otherwise the next run tries again.
      }
    }
  }
}

bool _sameBytes(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}
