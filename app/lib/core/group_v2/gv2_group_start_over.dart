/// @file        gv2_group_start_over.dart
/// @description Group protocol v2 — "start over" (design 2026-12-08-enterprise-admin-hidden-communities §6.6,
///              2-4c): a group (or a community) is made again with a new master key, its name, description,
///              category and picture, and the members the user picked invited; once the server has the new group
///              the old one gets the moved notice and is closed for writing on every device that takes it. Part of
///              gv2_groups.dart (an extension of Gv2GroupActions).
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-09
/// @lastUpdated 2026-12-30 (F-25: the rule is the store's, asked by the receiver too; useAgain). Earlier 2026-12-09
///
/// @functions
///  - Gv2GroupStartOver.mayStartOver(): whether this account may start a group over
///  - Gv2GroupStartOver.useAgain(): open a group again that a moved notice closed, on this device
///  - Gv2GroupStartOver.startOver(): the new group made with the picked members invited; returns its id
///  - Gv2GroupStartOver.finishStartOvers(): for every group this account is starting over whose new group the
///    server has — the picture copied, the moved notice sent; a new group the server refused gives it up
///
/// Notes:
///  - Who: an owner or admin; or anybody when no other admin or owner is confirmed and reachable (design
///    §6.6 — "when there is no admin"). The new group's owner is this account. The same rule (gv2MayStartOver)
///    decides on each device that takes the moved notice (F-25): the server and the log cannot, they never see it.
///  - The moved notice goes only once the new group exists (the server signed its head): the old group is
///    never closed for a new group that was not made. Which group it moves to is kept in the old group's row
///    (moving_to), so a restart or a closed screen does not lose it; the runtime calls finishStartOvers on
///    every pump.
///  - The picture is opened with the old group's avatar key and stored again under the new group's; if that
///    fails the notice still goes (the picture can be set again).
///  - Nothing here logs: groups and accounts are not named in logs.
part of 'gv2_groups.dart';

extension Gv2GroupStartOver on Gv2GroupActions {
  /// Whether this account may start [groupId] over: a member of it, on no
  /// hold and not started over already, that is its owner or an admin — or
  /// any member when no other owner or admin is confirmed and reachable.
  Future<bool> mayStartOver(String groupId) async {
    final row = await _groups.group(groupId);
    if (row == null ||
        row.membership != Gv2Membership.active ||
        row.hold != Gv2Hold.none ||
        row.movedBySnowId != null) {
      return false;
    }
    return _groups.mayStartOver(groupId, row.myCiphertext);
  }

  /// Go on with [groupId], which a moved notice had closed: on this device
  /// only, nothing is sent (F-25).
  Future<void> useAgain(String groupId) => _groups.clearMoved(groupId);

  /// Start [groupId] over: a new group of the same kind, with the name (and,
  /// for a community, the description and category) of its valid title, and
  /// [invite] (snowIds) invited. Returns the new group's id; the picture and
  /// the moved notice follow once the server has it (finishStartOvers).
  ///
  /// Throws [Gv2GroupException]: `notAllowed` when this account may not
  /// (mayStartOver) or a start over of this group is already under way;
  /// `noValidTitle` when the group has no valid title to carry over; what
  /// create() throws.
  Future<String> startOver(String groupId, List<String> invite) async {
    final row = await _activeGroup(groupId);
    if (row.movingTo != null || !await mayStartOver(groupId)) {
      throw const Gv2GroupException(Gv2GroupFailure.notAllowed);
    }
    final valid = Gv2GroupActions._validTitleOf(row);
    if (valid == null) {
      throw const Gv2GroupException(Gv2GroupFailure.noValidTitle);
    }
    final kind = gv2KindOfRow(row);
    final roster = kind == Gv2GroupKind.roster;
    final newId = await create(
      title: valid.name,
      invite: invite,
      kind: kind,
      description: roster ? valid.description : '',
      category: roster ? valid.category : 0,
    );
    await _groups.setMovingTo(groupId, newId);
    return newId;
  }

  /// Finish the start overs of this account whose new group the server has:
  /// copy the picture, send the moved notice into the old group, and forget
  /// the move. A new group that is gone (the server did not take it) gives
  /// the move up; one still being created waits. Calls made while one runs
  /// join it. Never throws for what a server can cause.
  Future<void> finishStartOvers() => _finishingStartOvers ??=
      _finishStartOvers().whenComplete(() => _finishingStartOvers = null);

  Future<void> _finishStartOvers() async {
    for (final old in await _groups.startingOver()) {
      final to = old.movingTo!;
      final next = await _groups.group(to);
      if (next == null) {
        await _groups.setMovingTo(old.groupId, null);
        continue;
      }
      if (next.membership == Gv2Membership.creating) continue;
      try {
        final avatar = await avatarOf(old.groupId);
        if (avatar != null) await setAvatar(to, avatar);
      } on Gv2GroupException {
        // The picture can be set again; the notice goes regardless.
      } on Gv2NetworkException {
        continue; // offline: the next pump tries again
      }
      try {
        await _messaging.sendMoved(old.groupId);
      } on Gv2NotSendable {
        // This account is no longer in the old group (or it froze): there is
        // nobody left to tell from here.
      }
      await _groups.setMovingTo(old.groupId, null);
    }
  }
}
