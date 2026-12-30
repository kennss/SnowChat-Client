/// @file        gv2_group_provider.dart
/// @description What the screens show of group protocol v2 groups: the
///              group, its members and its open invites as this device
///              holds them (the local state — nothing here asks the
///              server), with a name for every account, what this account
///              may do there, and the invites waiting for an answer.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-11-20
/// @lastUpdated 2026-12-30 (F-25: canStartOver asks gv2MayStartOver; canUseAgain). Earlier 2026-12-11 (QA-31: the noAccount failure's text). Earlier 2026-12-10 (an admin learns of a join request: gv2WaitingRequestsProvider — every community's
///              waiting requests, for the Communities tab badge and the roster rows — and gv2JoinRequestNotifierProvider,
///              a local notification when one starts waiting; before, a request waited silently in the community's
///              info screen). Earlier 2026-12-09 (public listings, design 2026-12-08 §3.10: Gv2GroupView.canList, gv2ListingProvider, gv2ListingOfferedProvider, gv2ListingFailureText). Earlier 2026-12-09 (start over, design 2026-12-08 §6.6: Gv2Standing.moved — a group a member started over is read-only, canWrite false; Gv2GroupView.canStartOver / movedBySnowId; an invite pairs with the moved group of the same sender and kind — Gv2InviteView.movedFromGroupId / movedFromTitle). Earlier 2026-12-09 (gv2NotRunningText — B-2). Earlier 2026-12-09 (an invite is listed once this device has checked its inviter's member row, and names the inviter by the name it joined the group with when confirmed — gv2InviterChecksProvider; contact names still come first. Listed before the check, the invite and its notification named the inviter by a short snowId). Earlier 2026-12-08 (communities: gv2CommunitiesProvider, the kind of a view and of an invite, a view's valid title, gv2AvatarProvider; members show the name they joined with — gv2DisplayName(joinName:); the text of Gv2GroupFailure.noValidTitle). Earlier 2026-11-22 (gv2KnownNamesProvider: the names of the friend list on this device — no
///              server friend list). Earlier 2026-11-22 (gv2InviteNotifierProvider: an invite that arrives while the app is open is notified — the server's push is not shown in the foreground). Earlier 2026-11-21 (X1: the invites list leaves out invites from blocked accounts; P5.6: member and invitee views carry their ciphertext; one that names no account can be removed or taken back, and counts as a place taken; P5.6: the group rows are read without the runtime — gv2GroupsOnDeviceProvider; a group shown while groups are not running is notReady, never gone). Earlier 2026-11-21 (text for Gv2GroupFailure.rateLimited). Earlier 2026-11-21 (text for Gv2GroupFailure.full). Earlier 2026-11-20 (where the server's keys differ from the ones this build trusts, and whether a group's title commits to them)
///
/// @functions
///  - gv2GroupsOnDeviceProvider: whether this device's groups can be read
///  - gv2GroupsProvider: every v2 group row, as it changes
///  - gv2InvitesProvider: the invites waiting for this account's answer (both kinds)
///  - gv2InviterChecksProvider: which invites' inviters are checked, with their confirmed join names
///  - gv2CommunitiesProvider: the communities (rosters) this account is in
///  - gv2RosterProvider(groupId): a community's name and members, for a picker
///  - gv2MyLinksProvider(groupId) / gv2JoinRequestsProvider(groupId): an admin's links and waiting requests
///  - gv2WaitingRequestsProvider: the waiting requests of every community (badge, roster rows)
///  - gv2JoinRequestNotifierProvider: a local notification for a join request that starts waiting
///  - gv2ListingProvider(groupId) / gv2ListingOfferedProvider(groupId): this device's public listing of a
///    community, and whether the server lists communities (design 2026-12-08 §3.10)
///  - gv2ListingFailureText(): what a failed listing operation tells the user
///  - gv2AvatarProvider((groupId, hash)): a group's avatar as its title names it
///  - gv2InviteNotifierProvider: a local notification for an invite that
///    arrives while the app is open
///  - gv2GroupViewProvider(groupId): one group for a screen (Gv2GroupView)
///  - Gv2GroupView: the group, its members, its open invites and what this
///    account may do (the permission table of the change log, design §5.3)
///  - Gv2MemberView / Gv2InviteeView / Gv2InviteView: rows of those lists
///  - Gv2Standing: where a group stands for the chat screen (usable, waiting
///    for confirmation, on hold, no longer a member)
///  - gv2ServerKeysDifferProvider: whether the server publishes other group
///    keys than this build trusts
///  - gv2TitleKeysMatchProvider(groupId): whether a group's title commits
///    to the keys this build trusts
///  - gv2DisplayName(): contact name → join name → looked-up nickname → short snowId
///  - gv2FailureText(): why a change could not be made, in words
///  - gv2NotRunningText: the line shown where groups are not running yet
///
/// Notes:
///  - Names are for display only (design §5.7): a contact's or friend's
///    name first, then the name the member joined with (its server-signed
///    name certificate in the member payload — design 2026-12-08 §3.3), then
///    the nickname looked up from the server, then a short form of the
///    snowId. Who an account IS was decided by its account key
///    (Gv2MemberCheckState.confirmed), never by a name.
///  - The permissions here only decide which controls a screen offers. The
///    change log's rules are enforced when a change is built
///    (gv2_groups.dart) and again by the server and every member.
///  - A member this device could not confirm is shown as such: it receives
///    nothing from this device and can be given no role.
library;

import 'dart:async';

import 'package:flutter/widgets.dart' show AppLifecycleState, WidgetsBinding;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/providers.dart';
import '../../../core/group_v2/gv2_codec.dart';
import '../../../core/group_v2/gv2_avatar_blob.dart';
import '../../../core/group_v2/gv2_groups.dart';
import '../../../core/group_v2/gv2_keys.dart' show Gv2GroupKind;
import '../../../core/group_v2/gv2_payloads_v2.dart';
import '../../../core/group_v2/gv2_store.dart' show gv2MayStartOver, gv2KindOfRow;
import '../../../core/group_v2/gv2_trusted_keys.dart' show gv2GroupsAvailable;
import '../../../core/storage/database.dart';
import '../../../core/storage/tables/gv2_tables.dart';
import '../../contacts/contact_provider.dart';

/// A member of a group, for a list.
class Gv2MemberView {
  /// The account, or null when the member's ciphertext does not decrypt to
  /// one (it is then shown as unknown and can only be removed).
  final String? snowId;

  /// Its member ciphertext (lowercase hex): what a removal names — also of
  /// a member whose ciphertext names no account.
  final String ciphertext;

  /// 0 member, 1 admin, 2 owner (gv2_codec.dart).
  final int role;

  /// Whether this device confirmed the account behind the member.
  final bool confirmed;

  /// Whether the member has not been looked at yet (a check is pending),
  /// as opposed to having failed it.
  final bool unchecked;
  final Gv2Reach reach;
  final String name;
  final bool isMe;
  final int joinedRevision;

  const Gv2MemberView({
    required this.snowId,
    required this.ciphertext,
    required this.role,
    required this.confirmed,
    required this.unchecked,
    required this.reach,
    required this.name,
    required this.isMe,
    required this.joinedRevision,
  });

  bool get isOwner => role == gv2RoleOwner;
  bool get isAdmin => role == gv2RoleAdmin;
}

/// An account invited into a group that has not answered yet.
class Gv2InviteeView {
  final String? snowId;

  /// Its ciphertext (lowercase hex): what taking the invite back names.
  final String ciphertext;
  final String name;

  /// Whether this account made the invite (it may then take it back).
  final bool invitedByMe;

  const Gv2InviteeView({
    required this.snowId,
    required this.ciphertext,
    required this.name,
    required this.invitedByMe,
  });
}

/// Where a group stands, for the chat screen.
enum Gv2Standing {
  /// A member; messages go out.
  usable,

  /// This device is still creating the group (the server has not answered).
  creating,

  /// A member, but nobody has confirmed the head of the log yet: what is
  /// written waits (design §5.5).
  awaitingConfirm,

  /// The server signed two different logs: read-only, the way out is to
  /// leave.
  frozen,

  /// The log holds something this build cannot read: the app has to be
  /// updated before anything is sent or shown.
  updateRequired,

  /// A member showed that the server keeps changes back: nothing is sent
  /// until this device has them.
  withheld,

  /// The server publishes other group keys than this build trusts: nothing
  /// it issues or signs under them is taken, so groups wait.
  serverKeysDiffer,

  /// Invited, not answered.
  invited,

  /// Not a member any more: left, removed, or the group ended.
  gone,

  /// Groups are not running on this device yet (no connection to the
  /// server since the app started): the group is there, nothing can be
  /// done in it until they are.
  notReady,

  /// A member started the group over (its moved notice, design 2026-12-08
  /// §6.6): read-only — its members were invited to a new group; leaving
  /// removes it.
  moved,
}

/// One group for a screen.
class Gv2GroupView {
  final Gv2GroupRow row;
  final List<Gv2MemberView> members;
  final List<Gv2InviteeView> invitees;

  /// The server publishes other group keys than this build trusts.
  final bool serverKeysDiffer;

  /// Whether the group's title commits to the keys this build trusts; false
  /// when it was created under other ones, null when not known.
  final bool? titleKeysMatch;

  /// Whether groups run on this device now (the runtime is up). Without it
  /// the stored rows are shown, and nothing can be changed or sent.
  final bool ready;

  const Gv2GroupView({
    required this.row,
    required this.members,
    required this.invitees,
    this.serverKeysDiffer = false,
    this.titleKeysMatch,
    this.ready = true,
  });

  String get groupId => row.groupId;
  String? get title => row.title;

  /// A chat group or a community (a roster) — fixed by the master key.
  Gv2GroupKind get kind => gv2KindOfRow(row);

  /// The last valid title this device accepted (name, description,
  /// category, avatar hash); null when none was seen.
  Gv2TitleV2? get validTitle {
    final payload = row.validTitlePayload;
    return payload == null
        ? null
        : gv2OpenValidTitle(row.masterKey, gv2Unhex(row.groupId), payload);
  }

  Gv2MemberView? get me {
    for (final m in members) {
      if (m.isMe) return m;
    }
    return null;
  }

  int? get myRole => me?.role;

  Gv2Standing get standing {
    switch (row.membership) {
      case Gv2Membership.creating:
        return Gv2Standing.creating;
      case Gv2Membership.invited:
        return Gv2Standing.invited;
      case Gv2Membership.left:
      case Gv2Membership.removed:
      case Gv2Membership.declined:
      case Gv2Membership.ended:
        return Gv2Standing.gone;
      case Gv2Membership.awaitingConfirm:
      case Gv2Membership.active:
        break;
    }
    if (row.hold == Gv2Hold.frozen) return Gv2Standing.frozen;
    if (!ready) return Gv2Standing.notReady;
    if (serverKeysDiffer) return Gv2Standing.serverKeysDiffer;
    switch (row.hold) {
      case Gv2Hold.frozen:
        return Gv2Standing.frozen;
      case Gv2Hold.updateRequired:
        return Gv2Standing.updateRequired;
      case Gv2Hold.withheld:
        return Gv2Standing.withheld;
      case Gv2Hold.none:
        break;
    }
    if (row.movedBySnowId != null) return Gv2Standing.moved;
    return row.membership == Gv2Membership.awaitingConfirm
        ? Gv2Standing.awaitingConfirm
        : Gv2Standing.usable;
  }

  /// Whether this account is in the group (whatever holds it back).
  bool get isMember =>
      row.membership == Gv2Membership.active ||
      row.membership == Gv2Membership.awaitingConfirm;

  /// Whether something written now is taken: sent, or kept until the group
  /// can send. Nothing can be written in a frozen group or one this account
  /// is not in, nor while groups are not running on this device, nor in a
  /// group a member started over (design 2026-12-08 §6.6 — a member not yet
  /// moved would give a departed one a new Sender Key).
  bool get canWrite =>
      ready && isMember && row.hold != Gv2Hold.frozen && row.movedBySnowId == null;

  /// The member whose moved notice closed this group (§6.6), else null.
  String? get movedBySnowId => row.movedBySnowId;

  /// Whether this account may start the group over (design 2026-12-08 §6.6):
  /// a group on no hold with a valid title to carry over, not started over
  /// already, by its owner or an admin — or by anyone when no other owner or
  /// admin is confirmed and reachable. (Gv2GroupStartOver.mayStartOver
  /// decides again.)
  bool get canStartOver =>
      _mayChange &&
      row.movedBySnowId == null &&
      row.movingTo == null &&
      validTitle != null &&
      gv2MayStartOver([
        for (final m in members)
          (
            ciphertext: m.ciphertext,
            role: m.role,
            reachable: m.isMe || (m.confirmed && m.reach == Gv2Reach.ok),
          ),
      ], who: row.myCiphertext);

  /// Whether the user may go on with a group that a moved notice closed
  /// (Gv2GroupStartOver.useAgain, F-25).
  bool get canUseAgain => standing == Gv2Standing.moved;

  /// Whether this account may change the group at all: a confirmed member
  /// of a group on no hold, with groups running on this device.
  bool get _mayChange =>
      ready &&
      row.membership == Gv2Membership.active &&
      row.hold == Gv2Hold.none &&
      !serverKeysDiffer;

  bool get _ownerOrAdmin =>
      myRole == gv2RoleOwner || myRole == gv2RoleAdmin;

  bool get canInvite => _mayChange && _ownerOrAdmin;

  /// Whether this account may list the community publicly (design 2026-12-08 §3.10): an owner or admin of a
  /// community with a valid title, not started over. (Gv2GroupListings.mayList decides again.)
  bool get canList =>
      _mayChange &&
      _ownerOrAdmin &&
      kind == Gv2GroupKind.roster &&
      validTitle != null &&
      row.movedBySnowId == null;
  bool get canRename => _mayChange && _ownerOrAdmin;
  bool get canEnd => _mayChange && myRole == gv2RoleOwner;

  /// Leaving is possible while a member — also on hold (a frozen group is
  /// only erased from this device) — once groups run on this device.
  bool get canLeave => ready && isMember;

  /// An owner removes anyone, an admin removes members — also one whose
  /// ciphertext names no account (it still takes a place in the group).
  bool canRemove(Gv2MemberView member) {
    if (!_mayChange || member.isMe) return false;
    if (myRole == gv2RoleOwner) return true;
    return myRole == gv2RoleAdmin && member.role == gv2RoleMember;
  }

  /// Only the owner changes roles, and only of accounts this device
  /// confirmed (design §5.6). The owner's own role moves by a transfer.
  bool canSetRole(Gv2MemberView member) =>
      _mayChange &&
      myRole == gv2RoleOwner &&
      !member.isMe &&
      member.snowId != null &&
      (member.confirmed || member.isAdmin);

  bool canMakeOwner(Gv2MemberView member) =>
      _mayChange &&
      myRole == gv2RoleOwner &&
      !member.isMe &&
      member.confirmed;

  /// An owner or admin takes back any invite, a member its own.
  bool canRevoke(Gv2InviteeView invitee) =>
      _mayChange && (_ownerOrAdmin || invitee.invitedByMe);

  /// The places taken in the group: members and open invites, those whose
  /// ciphertext names no account included (gv2GroupSizeLimit).
  int get placesTaken => members.length + invitees.length;
}

/// An invite waiting for this account's answer.
class Gv2InviteView {
  final String groupId;
  final String? title;
  final String? inviterSnowId;
  final String inviterName;

  /// A chat group or a community (a roster) — fixed by the master key.
  final Gv2GroupKind kind;

  /// The avatar hash of the group's valid title (null: none seen).
  final List<int>? avatarHash;

  /// The group this one moved from (design 2026-12-08 §6.6): one this
  /// account is in whose moved notice came from this invite's sender, of the
  /// same kind. Null when the invite pairs with none.
  final String? movedFromGroupId;

  /// The name of [movedFromGroupId] on this device.
  final String? movedFromTitle;

  const Gv2InviteView({
    required this.groupId,
    required this.title,
    required this.inviterSnowId,
    required this.inviterName,
    required this.kind,
    this.avatarHash,
    this.movedFromGroupId,
    this.movedFromTitle,
  });
}

/// A short form of a snowId, for an account nothing else is known of.
String gv2ShortSnowId(String snowId) => snowId.length > 12
    ? '${snowId.substring(0, 8)}…${snowId.substring(snowId.length - 4)}'
    : snowId;

/// The name shown for [snowId]: a contact's or friend's name, else
/// [joinName] (the name it joined the group with), else [nickname] (looked
/// up from the server), else a short form of the id.
String gv2DisplayName(
  String? snowId, {
  required Map<String, String> known,
  String? joinName,
  String? nickname,
}) {
  if (snowId == null) return 'Unknown member';
  final mine = known[snowId];
  if (mine != null && mine.isNotEmpty) return mine;
  if (joinName != null && joinName.isNotEmpty) return joinName;
  if (nickname != null && nickname.isNotEmpty) return nickname;
  return gv2ShortSnowId(snowId);
}

/// The names of the accounts in this user's friend list (from their name
/// certificates, or the lookup that found them).
final gv2KnownNamesProvider = Provider<Map<String, String>>((ref) {
  final names = <String, String>{};
  for (final c in ref.watch(contactProvider)) {
    final name = c.displayName;
    if (name != null && name.isNotEmpty) names[c.snowChatId] = name;
  }
  return names;
});

/// Whether this device's groups can be read: the build runs group protocol
/// v2 and somebody is signed in. The rows are local — reading them does not
/// wait for the runtime (which needs the server); a screen without the
/// runtime shows the group as it is stored and says groups are not ready.
final gv2GroupsOnDeviceProvider = Provider<bool>((ref) {
  if (!gv2GroupsAvailable) return false;
  final snowId = ref.watch(currentSnowIdProvider);
  return snowId != null && snowId.isNotEmpty;
});

/// Every v2 group row of this account's database, as it changes. Empty
/// while the build runs no v2 groups or nobody is signed in.
final gv2GroupsProvider = StreamProvider<List<Gv2GroupRow>>((ref) {
  if (!ref.watch(gv2GroupsOnDeviceProvider)) {
    return Stream.value(const <Gv2GroupRow>[]);
  }
  return ref.watch(snowDatabaseProvider).gv2Store.watchGroups();
});

/// The invites waiting for this account's answer whose inviter this device
/// has checked, each with the name the inviter joined the group with when it
/// was confirmed (the name certificate in its member payload), else null
/// (Gv2Store.watchInviterChecks). Showing the name vouches for nothing: the
/// pickers' "people you know" stays what the user did on this device.
final gv2InviterChecksProvider = StreamProvider<Map<String, String?>>((ref) {
  if (!ref.watch(gv2GroupsOnDeviceProvider)) return Stream.value(const {});
  return ref.watch(snowDatabaseProvider).gv2Store.watchInviterChecks();
});

/// The invites waiting for this account's answer: those the server's log
/// bore out (the state is loaded — an invite that could not be checked yet
/// has no name to show and is settled first; Gv2GroupActions.resume) and
/// whose inviter this device has checked (the check follows the sync that
/// loads the state; listed before it, the invite and its notification named
/// the inviter by a short snowId although its name was about to be known).
final gv2InvitesProvider = Provider<List<Gv2InviteView>>((ref) {
  final groups = ref.watch(gv2GroupsProvider).valueOrNull ?? const [];
  final known = ref.watch(gv2KnownNamesProvider);
  final inviterChecks = ref.watch(gv2InviterChecksProvider).valueOrNull ?? const {};
  // The groups a member started over, by that member and kind: an invite of
  // the same sender and kind is where it moved to (design §6.6).
  final movedFrom = <(String, Gv2GroupKind), Gv2GroupRow>{
    for (final o in groups)
      if (o.movedBySnowId != null &&
          (o.membership == Gv2Membership.active ||
              o.membership == Gv2Membership.awaitingConfirm))
        (o.movedBySnowId!, gv2KindOfRow(o)): o,
  };
  // X1: not one from an account this user blocked (it may have come before
  // the block) — and none until the list is read.
  final blocked = ref.watch(blockedAccountsProvider).valueOrNull;
  if (blocked == null) return const [];
  return [
    for (final g in groups)
      if (g.membership == Gv2Membership.invited &&
          g.stateLoaded &&
          inviterChecks.containsKey(g.groupId) &&
          !blocked.contains(g.invitedBySnowId))
        Gv2InviteView(
          groupId: g.groupId,
          title: g.title,
          inviterSnowId: g.invitedBySnowId,
          inviterName: gv2DisplayName(
            g.invitedBySnowId,
            known: known,
            joinName: inviterChecks[g.groupId],
          ),
          kind: gv2KindOfRow(g),
          avatarHash: g.validTitlePayload == null
              ? null
              : gv2OpenValidTitle(g.masterKey, gv2Unhex(g.groupId), g.validTitlePayload!)
                  ?.avatarHash,
          movedFromGroupId: switch (g.invitedBySnowId) {
            final by? => movedFrom[(by, gv2KindOfRow(g))]?.groupId,
            null => null,
          },
          movedFromTitle: switch (g.invitedBySnowId) {
            final by? => movedFrom[(by, gv2KindOfRow(g))]?.title,
            null => null,
          },
        ),
  ];
});

/// A community's roster as a picker needs it: its name and members.
class Gv2Roster {
  final String? title;
  final List<({String snowId, String name, bool confirmed})> members;

  const Gv2Roster({required this.title, required this.members});
}

/// The roster of community [groupId] on this device (gv2GroupViewProvider);
/// null when this device holds no such group.
final gv2RosterProvider = Provider.autoDispose
    .family<AsyncValue<Gv2Roster?>, String>((ref, groupId) =>
        ref.watch(gv2GroupViewProvider(groupId)).whenData((view) => view == null
            ? null
            : Gv2Roster(
                title: view.title,
                members: [
                  for (final m in view.members)
                    if (m.snowId != null)
                      (snowId: m.snowId!, name: m.name, confirmed: m.confirmed),
                ],
              )));

/// The request links of community [groupId] this device made that still hold
/// (design 2026-12-08 §3.5), newest first, as they change.
/// What a listing operation that failed tells the user (design 2026-12-08 §3.10).
String gv2ListingFailureText(Gv2ListingFailure reason) => switch (reason) {
      Gv2ListingFailure.notOffered => 'This server does not list communities.',
      Gv2ListingFailure.blocked => 'The server operator took this listing down.',
      Gv2ListingFailure.notAllowed => 'Only an admin of this community can list it.',
      Gv2ListingFailure.noValidTitle =>
        'This device cannot read the community\'s name yet. Try again later.',
      Gv2ListingFailure.unavailable =>
        'The server could not be reached. This device sends it once it can.',
      Gv2ListingFailure.notFound => 'This listing is no longer there.',
    };

/// This device's public listing of the community [groupId], as it changes (design 2026-12-08 §3.10).
final gv2ListingProvider = StreamProvider.autoDispose.family<Gv2ListingRow?, String>((ref, groupId) {
  if (!ref.watch(gv2GroupsOnDeviceProvider)) return Stream.value(null);
  return ref.watch(snowDatabaseProvider).gv2ListingStore.watchListing(groupId);
});

/// Whether this server lists communities, asked when an admin opens the community [groupId] — which also
/// brings this device's listing in line with the server's (Gv2GroupListings.refreshListing: taken over after
/// a reinstall). An error when the server could not be asked.
final gv2ListingOfferedProvider = FutureProvider.autoDispose.family<bool, String>((ref, groupId) async {
  final groups = ref.watch(gv2RuntimeProvider)?.groups;
  if (groups == null) throw const Gv2ListingException(Gv2ListingFailure.unavailable);
  try {
    await groups.refreshListing(groupId);
    return true;
  } on Gv2ListingException catch (e) {
    if (e.reason == Gv2ListingFailure.notOffered) return false;
    rethrow;
  }
});

final gv2MyLinksProvider = StreamProvider.autoDispose
    .family<List<Gv2LinkRow>, String>((ref, groupId) {
      if (!ref.watch(gv2GroupsOnDeviceProvider)) return Stream.value(const []);
      return ref
          .watch(snowDatabaseProvider)
          .gv2LinkStore
          .watchMyLinks(groupId, () => DateTime.now().millisecondsSinceEpoch);
    });

/// The join requests of community [groupId] waiting for an admin of this
/// device, oldest first, as they change.
final gv2JoinRequestsProvider = StreamProvider.autoDispose
    .family<List<Gv2JoinRequestRow>, String>((ref, groupId) {
      if (!ref.watch(gv2GroupsOnDeviceProvider)) return Stream.value(const []);
      return ref.watch(snowDatabaseProvider).gv2LinkStore.watchWaitingApproval(groupId);
    });

/// The join requests of every community waiting for an admin of this device,
/// oldest first, as they change (the Communities tab badge, the roster rows
/// and gv2JoinRequestNotifierProvider).
final gv2WaitingRequestsProvider = StreamProvider<List<Gv2JoinRequestRow>>((ref) {
  if (!ref.watch(gv2GroupsOnDeviceProvider)) return Stream.value(const []);
  return ref.watch(snowDatabaseProvider).gv2LinkStore.watchAllWaitingApproval();
});

/// Notifies this admin of a join request that starts waiting for an answer
/// (the group runtime checked it and it is not invited at once). Before, a
/// request waited silently in the community's info screen. A request is taken
/// in when the app runs, so one that arrived in the background is notified
/// when the app opens and takes it in; the requests already waiting when the
/// list is first read raise nothing (the tab badge shows them). app.dart
/// watches this.
final gv2JoinRequestNotifierProvider = Provider<void>((ref) {
  Set<int>? seen;
  ref.listen<AsyncValue<List<Gv2JoinRequestRow>>>(gv2WaitingRequestsProvider, (_, next) {
    final requests = next.valueOrNull;
    if (requests == null) return;
    final ids = {for (final r in requests) r.id};
    final before = seen;
    seen = ids;
    if (before == null) return;
    final fresh = [for (final r in requests) if (!before.contains(r.id)) r];
    if (fresh.isEmpty) return;
    if (WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
      return;
    }
    final groups = ref.read(gv2GroupsProvider).valueOrNull ?? const <Gv2GroupRow>[];
    final names = ref.read(nameCertServiceProvider);
    final notifications = ref.read(notificationServiceProvider);
    for (final request in fresh) {
      final groupId = request.groupId;
      if (groupId == null) continue;
      final title = groups.where((g) => g.groupId == groupId).firstOrNull?.title;
      unawaited(() async {
        final name = await names.nameOf(request.requester) ?? gv2ShortSnowId(request.requester);
        await notifications.showJoinRequestNotification(
          requesterName: name,
          communityTitle: title,
          groupId: groupId,
          requestId: request.id,
        );
      }());
    }
  }, fireImmediately: true);
});

/// The communities (rosters — design 2026-12-08 §3.1) this account is in or
/// is making, by name. Invites wait in gv2InvitesProvider.
final gv2CommunitiesProvider = Provider<List<Gv2GroupRow>>((ref) {
  final groups = ref.watch(gv2GroupsProvider).valueOrNull ?? const [];
  const inside = {
    Gv2Membership.creating,
    Gv2Membership.active,
    Gv2Membership.awaitingConfirm,
  };
  return [
    for (final g in groups)
      if (inside.contains(g.membership) &&
          gv2KindOfRow(g) == Gv2GroupKind.roster)
        g,
  ]..sort((a, b) => (a.title ?? '').toLowerCase().compareTo((b.title ?? '').toLowerCase()));
});

/// The avatar of a group as its valid title names it ([hash], lowercase
/// hex of the title's avatarHash), fetched once per group and hash while
/// the app runs. Null when the server holds none or not that one, or it
/// cannot be read now (Gv2GroupActions.avatarOf).
final gv2AvatarProvider = FutureProvider.autoDispose
    .family<Gv2Avatar?, ({String groupId, String hash})>((ref, key) async {
      final groups = ref.watch(gv2RuntimeProvider)?.groups;
      if (groups == null) return null;
      try {
        final avatar = await groups.avatarOf(key.groupId);
        // Kept while the app runs: the hash names exactly this image.
        if (avatar != null) ref.keepAlive();
        return avatar;
      } on Gv2GroupException {
        return null;
      }
    });

/// Notifies of an invite that arrives while the app is open. In the
/// background the server's push ("New message") covers it, and an open app
/// shows no push — before this, an invite that came while the app was open
/// told nobody. Invites already listed when the list becomes readable (on a
/// start) and those that came while the app was in the background raise
/// nothing. app.dart watches this.
final gv2InviteNotifierProvider = Provider<void>((ref) {
  Set<String>? seen;
  ref.listen<List<Gv2InviteView>>(gv2InvitesProvider, (_, invites) {
    // Readable only once the groups and the block list are read: until then
    // the list is empty for want of data, not for want of invites.
    if (!ref.read(gv2GroupsProvider).hasValue ||
        !ref.read(blockedAccountsProvider).hasValue) {
      return;
    }
    final ids = {for (final i in invites) i.groupId};
    final before = seen;
    seen = ids;
    if (before == null) return;
    if (WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
      return;
    }
    final notifications = ref.read(notificationServiceProvider);
    for (final invite in invites) {
      if (before.contains(invite.groupId)) continue;
      unawaited(notifications.showGroupInviteNotification(
        inviterName: invite.inviterName,
        groupTitle: invite.title,
        groupId: invite.groupId,
      ));
    }
  }, fireImmediately: true);
});

/// The rows a group view is made of, as they change. Null while this device
/// holds no such group.
final _gv2GroupRowsProvider = StreamProvider.autoDispose
    .family<
      ({
        Gv2GroupRow row,
        List<Gv2MemberRow> members,
        List<Gv2PendingRow> pending,
      })?,
      String
    >((ref, groupId) {
      if (!ref.watch(gv2GroupsOnDeviceProvider) || !gv2IsGroupId(groupId)) {
        return Stream.value(null);
      }
      final store = ref.watch(snowDatabaseProvider).gv2Store;
      final out =
          StreamController<
            ({
              Gv2GroupRow row,
              List<Gv2MemberRow> members,
              List<Gv2PendingRow> pending,
            })?
          >();
      // The three tables change in one transaction; any of them changing
      // reads all three again, so a view never mixes two states.
      var reading = false;
      var again = false;
      Future<void> read() async {
        if (reading) {
          again = true;
          return;
        }
        reading = true;
        try {
          do {
            again = false;
            final row = await store.group(groupId);
            final value = row == null
                ? null
                : (
                    row: row,
                    members: await store.memberRows(groupId),
                    pending: await store.pendingInvites(groupId),
                  );
            if (!out.isClosed) out.add(value);
          } while (again);
        } catch (e, st) {
          if (!out.isClosed) out.addError(e, st);
        } finally {
          reading = false;
        }
      }

      final subs = [
        store.watchGroup(groupId).listen((_) => read()),
        store.watchMemberRows(groupId).listen((_) => read()),
        store.watchPendingInvites(groupId).listen((_) => read()),
      ];
      ref.onDispose(() {
        for (final s in subs) {
          unawaited(s.cancel());
        }
        unawaited(out.close());
      });
      return out.stream;
    });

/// One group for a screen; null while this device holds no such group.
/// Whether the server publishes other group keys than this build trusts
/// (Gv2Credentials.serverKeysDiffer), as it changes. False without a
/// runtime.
final gv2ServerKeysDifferProvider = StreamProvider<bool>((ref) async* {
  final runtime = ref.watch(gv2RuntimeProvider);
  if (runtime == null) {
    yield false;
    return;
  }
  yield runtime.credentials.serverKeysDiffer;
  yield* runtime.credentials.serverKeysDifferChanges;
});

/// Whether the title of [groupId] commits to the server keys this build
/// trusts (design §6.1): false when the group was created under other keys,
/// null when that is not known (no runtime, no state, a title that does not
/// open). Looked at again when the group changes (a rename writes the
/// current keys).
final gv2TitleKeysMatchProvider = FutureProvider.autoDispose
    .family<bool?, String>((ref, groupId) async {
      final runtime = ref.watch(gv2RuntimeProvider);
      ref.watch(_gv2GroupRowsProvider(groupId));
      if (runtime == null) return null;
      try {
        return await runtime.sync.titleMatchesServerKeys(groupId);
      } catch (_) {
        return null;
      }
    });

final gv2GroupViewProvider = Provider.autoDispose
    .family<AsyncValue<Gv2GroupView?>, String>((ref, groupId) {
      final rows = ref.watch(_gv2GroupRowsProvider(groupId));
      final known = ref.watch(gv2KnownNamesProvider);
      final keysDiffer =
          ref.watch(gv2ServerKeysDifferProvider).valueOrNull ?? false;
      final ready = ref.watch(gv2RuntimeProvider) != null;
      final titleKeysMatch =
          ref.watch(gv2TitleKeysMatchProvider(groupId)).valueOrNull;
      return rows.whenData((data) {
        if (data == null) return null;
        final mine = data.row.myCiphertext;
        final members = [
          for (final m in data.members)
            Gv2MemberView(
              snowId: m.snowId,
              ciphertext: m.ciphertext,
              role: m.role,
              confirmed: m.checkState == Gv2MemberCheckState.confirmed,
              unchecked: m.checkState == Gv2MemberCheckState.unchecked,
              reach: m.reach,
              name: gv2DisplayName(
                m.snowId,
                known: known,
                joinName: m.joinName,
                nickname: m.nickname,
              ),
              isMe: m.ciphertext == mine,
              joinedRevision: m.joinedRevision,
            ),
        ];
        // Owner, admins, members; within a role, this account first and
        // then by name.
        members.sort((a, b) {
          if (a.role != b.role) return b.role.compareTo(a.role);
          if (a.isMe != b.isMe) return a.isMe ? -1 : 1;
          return a.name.toLowerCase().compareTo(b.name.toLowerCase());
        });
        final invitees = [
          for (final p in data.pending)
            Gv2InviteeView(
              snowId: p.snowId,
              ciphertext: p.ciphertext,
              name: gv2DisplayName(p.snowId, known: known),
              invitedByMe: p.invitedBy == mine,
            ),
        ]..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
        return Gv2GroupView(
          row: data.row,
          members: members,
          invitees: invitees,
          serverKeysDiffer: keysDiffer,
          titleKeysMatch: titleKeysMatch,
          ready: ready,
        );
      });
    });

/// Why a change could not be made, for a snack bar.
/// Why nothing about a group can be done right now: the group runtime is not
/// up on this device yet (no connection to the server since the start, or a
/// build without pinned group keys).
const String gv2NotRunningText =
    'Groups are not running on this device yet. They start once it can reach the server.';

String gv2FailureText(Object error) {
  if (error is Gv2ListingException) return gv2ListingFailureText(error.reason);
  if (error is! Gv2GroupException) return 'Something went wrong. Try again.';
  return switch (error.reason) {
    Gv2GroupFailure.notAllowed => 'You cannot do this in this group right now.',
    Gv2GroupFailure.alreadyThere =>
      'This person is already in the group or invited.',
    Gv2GroupFailure.notThere => 'This person is no longer in the group.',
    Gv2GroupFailure.noSuccessor =>
      'Nobody can take over the group yet. Remove the other members or end '
          'the group instead.',
    Gv2GroupFailure.inviteGone => 'This invite is no longer valid.',
    Gv2GroupFailure.rejected => 'The group does not allow this change.',
    Gv2GroupFailure.full =>
      'A group holds up to $gv2GroupSizeLimit people for now.',
    Gv2GroupFailure.noValidTitle =>
      'This device cannot read the group\'s name yet. Try again later, or '
          'set a new name for the group.',
    Gv2GroupFailure.rateLimited =>
      'Too many changes to this group right now. Try again in a minute.',
    Gv2GroupFailure.unavailable =>
      'The server could not be reached. Try again.',
    Gv2GroupFailure.busy => 'The group is changing right now. Try again.',
    Gv2GroupFailure.untrusted =>
      'The server answered with something that could not be verified. '
          'Nothing was changed.',
    Gv2GroupFailure.noAccount => error.accounts.length > 1
        ? '${error.accounts.length} of these accounts no longer exist. Nobody was invited.'
        : 'This account no longer exists. Nobody was invited.',
  };
}
