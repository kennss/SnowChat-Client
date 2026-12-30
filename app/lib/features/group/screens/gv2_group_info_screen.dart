/// @file        gv2_group_info_screen.dart
/// @description Group info for a group protocol v2 group: its name, its
///              members with their roles, the accounts invited and not yet
///              in, and what this account may do there — rename, invite,
///              take an invite back, make or unmake an admin, hand the
///              group over, remove a member, leave, end the group. Shows
///              the group as this device holds it; every change is an entry
///              in the group's change log (Gv2GroupActions).
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-11-20
/// @lastUpdated 2026-12-30 (F-25: a group closed by a moved notice can be used again on this phone). Earlier 2026-12-15 (a member's sheet offers Report for another member's account — the report screen with that
///              member's messages in this group, design 2026-12-15-app-review-1028 §4.1; the sheet opens for any other
///              member with an account, not only when an admin action applies). Earlier 2026-12-11 (QA-18: the group name and its pencil are one tap target with a screen-reader label; QA-31: an invitee whose account no longer exists reads so, in red, with Take back).
///              Earlier 2026-12-11 (a join request shows the requester's organisation status, and inviting one the organisation
///              has not confirmed asks first — R-03, F-02). Earlier 2026-12-09 (member rows show the organisation status on an organisation build — §6.4). Earlier 2026-12-09 (public listing of a community, design 2026-12-08 §3.10: an admin lists it (what is made public, approval or invite at once) or withdraws it, sees whether it is listed, waiting, withdrawing or taken down; the listing's links are marked in the link list; nothing shows when the server lists nothing). Earlier 2026-12-09 (start over, design 2026-12-08 §6.6: "Start over" for whoever may — Gv2GroupView.canStartOver; the note of a moved group). Earlier 2026-12-09 (turning one link off asks first — it cannot be undone, I-5). Earlier 2026-12-09 (a join request row: the avatar carries the requester's name, the name is looked up once and keeps the width — Invite and Decline on a row under it; on a 320 dp screen the name wrapped and the avatar showed letters of the snowId). Earlier 2026-12-08 (an admin of a community makes, shares (QR, copy, share) and turns off request links and answers join requests — design §3.5; a community — a roster — is shown here too: its avatar, description and category, edited together (CommunityDetailsDialog) and its picture changed by an admin; "everyone sees who else is in it"; leaving or deleting it goes back to the Communities tab, a gone one is removed from this device; any group shows the avatar its title names). Earlier 2026-12-08 (a rename refused for want of a valid title offers, after a warning, to start the title over — resetTitle; the name limit of title format v2). Earlier 2026-12-08 (text fields ask the keyboard not to learn what is typed — enableIMEPersonalizedLearning: false, W-16). Earlier 2026-11-21 (a leave or end that was made takes the chat from the list also when the screen closed meanwhile; P5.6: a member or invite whose ciphertext names no account can be removed / taken back; Add Members counts every place taken; the leave dialog is shared with the chat screen — askGv2Leave; P5.6: shown from the stored rows while groups are not running — says so, offers no change; a failed read is not "not on this device"). Earlier 2026-11-20 (the server keys this app trusts: a paused note, and a group created under other keys)
///
/// @functions
///  - Gv2GroupInfoScreen: the screen
///  - _run(): make a change, showing progress and why it failed
///  - _catchUp(): sync the group's change log (on opening, and on a pull)
///  - _rename() / _memberSheet() / _confirm(): the dialogs
///  - _leave(): leave (optionally taking back this account's messages),
///    then remove the chat from this device
///
/// Notes:
///  - Which controls show follows Gv2GroupView (the permission table of the
///    change log, design §5.3); the change is checked again when it is
///    built and by the server.
///  - A member whose account this device could not confirm is marked: it
///    receives nothing from this device and can be given no role.
///  - Leaving removes the chat from this device, as it does for a v1 group.
///    A group this account was removed from stays, read-only, until the
///    user removes its chat.
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:share_plus/share_plus.dart';

import '../../../app/providers.dart';
import '../../../core/group_v2/gv2_codec.dart' show gv2RoleAdmin, gv2RoleMember;
import '../../../core/group_v2/gv2_groups.dart';
import '../../../core/group_v2/gv2_keys.dart' show Gv2GroupKind;
import '../../../core/group_v2/gv2_payloads_v2.dart' show gv2CategoryName, gv2TitleV2NameBytes;
import '../../../core/group_v2/gv2_roster_link.dart' show gv2RosterLinkText;
import '../../community/widgets/community_details_dialog.dart';
import '../widgets/gv2_group_avatar.dart';
import '../../../core/storage/tables/gv2_tables.dart';
import '../../../shared/constants/colors.dart';
import '../../../shared/constants/sizes.dart';
import '../../../shared/widgets/snow_avatar.dart';
import '../../chat/providers/chat_provider.dart';
import '../../chat/providers/conversation_list_provider.dart';
import '../providers/gv2_group_provider.dart';
import '../widgets/gv2_leave_dialog.dart';
import '../../org/org_confirm.dart';
import '../../org/org_status.dart';
import '../../report/account_report.dart' show ReportContext;
import '../../report/report_account_screen.dart';
import '../../../core/config/server_profile.dart';
import '../../../core/contacts/account_presence.dart';

class Gv2GroupInfoScreen extends ConsumerStatefulWidget {
  final String groupId;

  const Gv2GroupInfoScreen({super.key, required this.groupId});

  @override
  ConsumerState<Gv2GroupInfoScreen> createState() => _Gv2GroupInfoScreenState();
}

class _Gv2GroupInfoScreenState extends ConsumerState<Gv2GroupInfoScreen> {
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    // Catch up with the group's change log (what is shown here is this
    // device's copy; an invite that was declined, for one, is told to
    // nobody and shows only in the log), and look up the members' display
    // names, at most once a day per member.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(_catchUp());
      ref.read(gv2RuntimeProvider)?.groups.refreshNames(widget.groupId);
    });
  }

  /// Ask for a sync of the group through its inbox lane (syncs of one group
  /// are spaced by the messaging layer). Never throws: the screen goes on
  /// showing what this device holds.
  Future<void> _catchUp() async {
    try {
      await ref.read(gv2RuntimeProvider)?.inbox.requestSync(widget.groupId);
    } catch (_) {
      // Shown as it is held.
    }
  }

  Gv2GroupActions? get _groups => ref.read(gv2RuntimeProvider)?.groups;

  void _say(String text, {bool error = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(text),
        backgroundColor: error ? SnowColors.error : SnowColors.surface,
      ),
    );
  }

  /// Make a change: one at a time, with a progress bar while the server is
  /// asked, and the reason when it could not be made. Returns whether it
  /// was made.
  Future<bool> _run(Future<void> Function(Gv2GroupActions groups) change) async {
    if (_busy) return false;
    final groups = _groups;
    if (groups == null) {
      _say('Groups are not running on this device yet. Try again once it can '
          'reach the server.', error: true);
      return false;
    }
    setState(() => _busy = true);
    try {
      await change(groups);
      return true;
    } catch (e) {
      _say(gv2FailureText(e), error: true);
      return false;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<bool> _confirm({
    required String title,
    required String text,
    required String action,
  }) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: SnowColors.surface,
        title: Text(title, style: const TextStyle(color: SnowColors.textPrimary)),
        content: Text(
          text,
          style: const TextStyle(color: SnowColors.textSecondary),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text(
              'Cancel',
              style: TextStyle(color: SnowColors.textSecondary),
            ),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text(action, style: const TextStyle(color: SnowColors.error)),
          ),
        ],
      ),
    );
    return ok ?? false;
  }

  Future<void> _rename(Gv2GroupView group) async {
    final controller = TextEditingController(text: group.title ?? '');
    final name = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: SnowColors.surface,
        title: const Text(
          'Group name',
          style: TextStyle(color: SnowColors.textPrimary),
        ),
        content: TextField(
          enableIMEPersonalizedLearning: false,
          controller: controller,
          autofocus: true,
          style: const TextStyle(color: SnowColors.textPrimary),
          decoration: const InputDecoration(
            hintText: 'Enter group name',
            hintStyle: TextStyle(color: SnowColors.textTertiary),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text(
              'Cancel',
              style: TextStyle(color: SnowColors.textSecondary),
            ),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(controller.text.trim()),
            child: const Text(
              'Save',
              style: TextStyle(color: SnowColors.primary),
            ),
          ),
        ],
      ),
    );
    if (name == null || name.isEmpty || name == group.title) return;
    await _renameTo(name);
  }

  /// Rename the group to [name]. A rename merges into the group's valid
  /// title; when this device never saw one, the user may start the title
  /// over (design 2026-12-08 §3.2).
  Future<void> _renameTo(String name) async {
    if (utf8.encode(name).length > gv2TitleV2NameBytes) {
      _say('This name is too long.', error: true);
      return;
    }
    var noValidTitle = false;
    await _run((groups) async {
      try {
        await groups.setTitle(widget.groupId, name);
      } on Gv2GroupException catch (e) {
        if (e.reason != Gv2GroupFailure.noValidTitle) rethrow;
        noValidTitle = true;
      }
    });
    if (!noValidTitle || !mounted) return;
    final reset = await _confirm(
      title: 'Set a new name?',
      text: 'This device cannot read the current name and details. Setting a '
          'new name starts them over: the description, picture and invite '
          'links are cleared for everyone.',
      action: 'Set name',
    );
    if (!reset) return;
    await _run((groups) => groups.resetTitle(widget.groupId, name));
  }

  void _memberSheet(Gv2GroupView group, Gv2MemberView member) {
    final snowId = member.snowId;
    // Roles and ownership go only to an account (canSetRole / canMakeOwner
    // ask for one); a removal names the ciphertext.
    final setRole = snowId != null && group.canSetRole(member);
    final makeOwner = snowId != null && group.canMakeOwner(member);
    final remove = group.canRemove(member);
    // Any member may report another member's account (design 2026-12-15-app-review-1028 §4.1).
    final report = snowId != null && !member.isMe;
    if (!setRole && !makeOwner && !remove && !report) return;

    Widget option(IconData icon, String label, VoidCallback onTap,
        {bool danger = false}) {
      final color = danger ? SnowColors.error : SnowColors.textPrimary;
      return ListTile(
        leading: Icon(icon, color: color),
        title: Text(label, style: TextStyle(color: color)),
        onTap: () {
          Navigator.of(context).pop();
          onTap();
        },
      );
    }

    showModalBottomSheet<void>(
      context: context,
      backgroundColor: SnowColors.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (_) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.all(SnowSizes.md),
              child: Text(
                member.name,
                style: const TextStyle(
                  color: SnowColors.textPrimary,
                  fontSize: 16,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            if (setRole && !member.isAdmin && member.confirmed)
              option(
                Icons.shield_outlined,
                'Make admin',
                () => _run(
                  (groups) => groups.setRole(widget.groupId, snowId!, admin: true),
                ),
              ),
            if (setRole && member.isAdmin)
              option(
                Icons.remove_moderator_outlined,
                'Remove as admin',
                () => _run(
                  (groups) =>
                      groups.setRole(widget.groupId, snowId!, admin: false),
                ),
              ),
            if (makeOwner)
              option(Icons.workspace_premium_outlined, 'Make owner', () async {
                final ok = await _confirm(
                  title: 'Hand over the group',
                  text: '${member.name} becomes the owner. You stay in the '
                      'group as an admin.',
                  action: 'Hand over',
                );
                if (ok) {
                  await _run(
                    (groups) => groups.transferOwner(widget.groupId, snowId!),
                  );
                }
              }),
            if (remove)
              option(
                Icons.person_remove_outlined,
                'Remove from group',
                () async {
                  final ok = await _confirm(
                    title: 'Remove ${member.name}',
                    text: 'They can no longer read new messages of this '
                        'group.',
                    action: 'Remove',
                  );
                  if (ok) {
                    await _run(
                      (groups) =>
                          groups.removeMember(widget.groupId, member.ciphertext),
                    );
                  }
                },
                danger: true,
              ),
            if (report)
              option(
                Icons.flag_outlined,
                'Report',
                // The group chat's id is the group id: only this member's messages are offered.
                () => unawaited(openReportAccount(
                  context,
                  snowId: snowId,
                  name: member.name,
                  reportContext: ReportContext.group,
                  conversationId: widget.groupId,
                )),
                danger: true,
              ),
            const SizedBox(height: SnowSizes.sm),
          ],
        ),
      ),
    );
  }

  /// Leave the group, then remove its chat from this device and go back to
  /// the list. Nothing is removed when the leave could not be made.
  Future<void> _leave({required bool deleteMyMessages}) => _takeOut(
    (chat) => deleteMyMessages
        ? chat.leaveAndDeleteMyMessages()
        : chat.leaveGroup(),
  );

  /// Make a change that takes this account out of the group (a leave, the
  /// end). When it was made the chat goes from the list — also when this
  /// screen was closed meanwhile — and the list is shown; when not, why.
  Future<void> _takeOut(Future<void> Function(ChatNotifier chat) change) async {
    if (_busy) return;
    setState(() => _busy = true);
    final chat = ref.read(chatProvider(widget.groupId).notifier);
    final list = ref.read(conversationListProvider.notifier);
    try {
      await change(chat);
    } catch (e) {
      _say(gv2FailureText(e), error: true);
      if (mounted) setState(() => _busy = false);
      return;
    }
    try {
      list.removeConversation(widget.groupId);
    } catch (_) {
      // The list was taken down meanwhile (a reset): nothing to update.
    }
    if (mounted) context.go('/chat');
  }

  Future<void> _askLeave(Gv2GroupView group) async {
    final choice = await askGv2Leave(context, group);
    if (choice == null) return;
    await _leave(deleteMyMessages: choice == Gv2LeaveChoice.leaveAndDelete);
  }

  Future<void> _askEnd() async {
    final ok = await _confirm(
      title: 'End group',
      text: 'The group ends for everyone. Nobody can write in it again, and '
          'this cannot be undone.',
      action: 'End group',
    );
    if (!ok) return;
    await _takeOut((chat) => chat.deleteGroup());
  }

  /// Invite the requester of a waiting join request — after the organisation
  /// confirmation when the organisation has not confirmed it (R-03, F-02).
  Future<void> _approve(int id, String requester) async {
    final go = await confirmOrgUnconfirmed(
      context: context,
      proofs: ref.read(orgProofServiceProvider),
      snowId: requester,
      action: OrgConfirmAction.inviteRequester,
    );
    if (!go || !mounted) return;
    await _run((groups) => groups.approveRequest(id));
  }

  /// An admin's request links and the join requests waiting for an answer
  /// (design 2026-12-08 §3.5).
  List<Widget> _linkSection(Gv2GroupView group) {
    final links = ref.watch(gv2MyLinksProvider(widget.groupId)).valueOrNull ?? const [];
    final requests = ref.watch(gv2JoinRequestsProvider(widget.groupId)).valueOrNull ?? const [];
    return [
      if (requests.isNotEmpty) ...[
        _sectionTitle('Join requests (${requests.length})'),
        for (final r in requests)
          _JoinRequestTile(
            key: ValueKey(r.id),
            snowId: r.requester,
            onInvite: _busy ? null : () => _approve(r.id, r.requester),
            onDecline: _busy ? null : () => _run((groups) => groups.declineRequest(r.id)),
          ),
        const Divider(color: SnowColors.divider, height: 1),
      ],
      _sectionTitle('Invite links'),
      const Padding(
        padding: EdgeInsets.fromLTRB(SnowSizes.md, 0, SnowSizes.md, SnowSizes.sm),
        child: Text(
          'Whoever has a link can ask to join; the request comes to admins\' devices.',
          style: TextStyle(color: SnowColors.textTertiary, fontSize: 12),
        ),
      ),
      ListTile(
        leading: const Icon(Icons.add_link_rounded, color: SnowColors.primary),
        title: const Text('Create a link', style: TextStyle(color: SnowColors.primary)),
        onTap: _busy ? null : _createLink,
      ),
      for (final l in links)
        ListTile(
          leading: const Icon(Icons.link_rounded, color: SnowColors.textSecondary),
          title: Text(
            '${l.listing ? 'Public listing · ' : ''}${l.automatic ? 'Invites at once' : 'Asks an admin first'}',
            style: const TextStyle(color: SnowColors.textPrimary, fontSize: 14),
          ),
          subtitle: Text('Valid until ${_date(l.expiresAtMs)}',
              style: const TextStyle(color: SnowColors.textTertiary, fontSize: 12)),
          trailing: Wrap(
            spacing: 4,
            children: [
              IconButton(
                tooltip: 'Share',
                icon: const Icon(Icons.qr_code_rounded, color: SnowColors.textSecondary),
                onPressed: () => _showLink(gv2RosterLinkText(l.link!)),
              ),
              IconButton(
                tooltip: 'Turn off',
                icon: const Icon(Icons.link_off_rounded, color: SnowColors.error),
                onPressed: _busy
                    ? null
                    : () async {
                        // Turning a link off cannot be undone: ask first (I-5).
                        final ok = await _confirm(
                          title: 'Turn off this link',
                          text: 'Nobody can ask to join with this link any more. '
                              'You can make a new link at any time.',
                          action: 'Turn off',
                        );
                        if (ok) {
                          await _run((groups) =>
                              groups.revokeLink(widget.groupId, l.linkId, l.expiresAtMs));
                        }
                      },
              ),
            ],
          ),
        ),
      ListTile(
        leading: const Icon(Icons.link_off_rounded, color: SnowColors.error),
        title: const Text('Turn off every link', style: TextStyle(color: SnowColors.error)),
        subtitle: const Text('Also the links of the other admins.',
            style: TextStyle(color: SnowColors.textTertiary, fontSize: 12)),
        onTap: _busy
            ? null
            : () async {
                final ok = await _confirm(
                  title: 'Turn off every link',
                  text: 'No link made so far admits anyone any more, also those of the other admins.',
                  action: 'Turn off',
                );
                if (ok) await _run((groups) => groups.revokeAllLinks(widget.groupId));
              },
      ),
      const Divider(color: SnowColors.divider, height: 1),
    ];
  }

/// The public listing of a community, for an admin (design 2026-12-08 §3.10): whether this server lists
  /// communities, this device's listing and its state, list or withdraw.
  List<Widget> _listingSection(Gv2GroupView group) {
    final offered = ref.watch(gv2ListingOfferedProvider(widget.groupId));
    final listing = ref.watch(gv2ListingProvider(widget.groupId)).valueOrNull;
    if (offered.valueOrNull == false) return const [];
    const small = TextStyle(color: SnowColors.textTertiary, fontSize: 12);
    final Widget tile;
    if (listing == null) {
      tile = ListTile(
        leading: const Icon(Icons.public_rounded, color: SnowColors.primary),
        title: const Text('List publicly', style: TextStyle(color: SnowColors.primary)),
        subtitle: Text(
          offered.hasError
              ? 'The server could not be reached to check this community\'s listing.'
              : 'Anyone can find this community and ask to join.',
          style: small,
        ),
        onTap: _busy || offered.isLoading ? null : () => _listPublicly(group),
      );
    } else {
      switch (listing.state) {
        case Gv2ListingState.listed:
          tile = ListTile(
            leading: const Icon(Icons.public_rounded, color: SnowColors.primary),
            title: const Text('Listed publicly', style: TextStyle(color: SnowColors.textPrimary, fontSize: 14)),
            subtitle: Text(
              listing.confirmedAtMs == null
                  ? 'Waiting to reach the server.'
                  : '${listing.automatic ? 'Requests are invited at once.' : 'An admin approves each request.'} '
                      'Kept up to date by this device while you are an admin.',
              style: small,
            ),
            trailing: TextButton(
              onPressed: _busy ? null : _withdrawListing,
              child: const Text('Withdraw', style: TextStyle(color: SnowColors.error)),
            ),
          );
        case Gv2ListingState.withdrawing:
          tile = const ListTile(
            leading: Icon(Icons.public_off_rounded, color: SnowColors.textSecondary),
            title: Text('Withdrawing the listing', style: TextStyle(color: SnowColors.textPrimary, fontSize: 14)),
            subtitle: Text('This device sends it once the server can be reached.', style: small),
          );
        case Gv2ListingState.blocked:
          tile = ListTile(
            leading: const Icon(Icons.block_rounded, color: SnowColors.error),
            title: const Text('Listing taken down', style: TextStyle(color: SnowColors.textPrimary, fontSize: 14)),
            subtitle: const Text('The server operator took this listing down.', style: small),
            trailing: TextButton(
              onPressed: _busy ? null : () => _run((groups) => groups.withdrawListing(widget.groupId)),
              child: const Text('Dismiss', style: TextStyle(color: SnowColors.textSecondary)),
            ),
          );
      }
    }
    return [
      _sectionTitle('Public listing'),
      tile,
      const Divider(color: SnowColors.divider, height: 1),
    ];
  }

  /// Say what a listing makes public, ask how requests are answered, list.
  Future<void> _listPublicly(Gv2GroupView group) async {
    final automatic = await showDialog<bool>(
      context: context,
      builder: (_) => const _ListPubliclyDialog(),
    );
    if (automatic == null || !mounted) return;
    await _run((groups) => groups.publishListing(widget.groupId, automatic: automatic));
  }

  Future<void> _withdrawListing() async {
    final ok = await _confirm(
      title: 'Withdraw the listing',
      text: 'The community is no longer listed, and the links the listing made stop working. '
          'People already in it stay.',
      action: 'Withdraw',
    );
    if (ok) await _run((groups) => groups.withdrawListing(widget.groupId));
  }

  /// Ask how the new link works, make it, show it.
  Future<void> _createLink() async {
    final choice = await showDialog<({bool automatic, int days})>(
      context: context,
      builder: (_) => const _NewLinkDialog(),
    );
    if (choice == null || !mounted) return;
    String? text;
    final made = await _run((groups) async {
      text = await groups.createLink(
        widget.groupId,
        automatic: choice.automatic,
        life: Duration(days: choice.days),
      );
    });
    if (made && text != null && mounted) await _showLink(text!);
  }

  /// The link as a QR code, to copy or share.
  Future<void> _showLink(String text) async {
    final uri = 'snowchat://join/$text';
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: SnowColors.surface,
        title: const Text('Invite link', style: TextStyle(color: SnowColors.textPrimary)),
        content: SizedBox(
          width: 260,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                color: Colors.white,
                padding: const EdgeInsets.all(8),
                child: QrImageView(data: uri, size: 220),
              ),
              const SizedBox(height: SnowSizes.sm),
              const Text(
                'Everyone in a community sees who else is in it. Share this only with people who may join.',
                style: TextStyle(color: SnowColors.textTertiary, fontSize: 12),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () {
              Clipboard.setData(ClipboardData(text: uri));
              Navigator.of(ctx).pop();
              _say('Link copied.');
            },
            child: const Text('Copy'),
          ),
          TextButton(
            onPressed: () {
              Navigator.of(ctx).pop();
              SharePlus.instance.share(ShareParams(text: uri));
            },
            child: const Text('Share'),
          ),
        ],
      ),
    );
  }

  static String _date(int ms) {
    final d = DateTime.fromMillisecondsSinceEpoch(ms);
    String two(int n) => n.toString().padLeft(2, '0');
    return '${d.year}-${two(d.month)}-${two(d.day)}';
  }

  /// The description and category of a community, under its name.
  List<Widget> _details(Gv2GroupView group) {
    final title = group.validTitle;
    final category = title == null ? null : gv2CategoryName(title.category);
    final description = title?.description ?? '';
    return [
      if (category != null)
        Padding(
          padding: const EdgeInsets.only(top: SnowSizes.xs),
          child: Center(child: _chip(category, SnowColors.primary)),
        ),
      if (description.isNotEmpty)
        Padding(
          padding: const EdgeInsets.fromLTRB(SnowSizes.lg, SnowSizes.sm, SnowSizes.lg, 0),
          child: Text(
            description,
            textAlign: TextAlign.center,
            style: const TextStyle(color: SnowColors.textSecondary, fontSize: 14),
          ),
        ),
    ];
  }

  /// Change the name, description and category of a community together
  /// (Gv2GroupActions.updateTitle).
  Future<void> _editDetails(Gv2GroupView group) async {
    final current = group.validTitle;
    final edited = await showDialog<({String name, String description, int category})>(
      context: context,
      builder: (_) => CommunityDetailsDialog(
        name: group.title ?? '',
        description: current?.description ?? '',
        category: current?.category ?? 0,
      ),
    );
    if (edited == null || !mounted) return;
    if (current == null) {
      // No valid title to merge into: start it over (resetTitle) after the
      // warning _rename gives.
      await _renameTo(edited.name);
      return;
    }
    await _run((groups) => groups.updateTitle(
          widget.groupId,
          name: edited.name,
          description: edited.description,
          category: edited.category,
        ));
  }

  /// Pick a new avatar for the group, or take it away.
  Future<void> _changeAvatar(Gv2GroupView group) async {
    final named = group.validTitle?.avatarHash.any((b) => b != 0) ?? false;
    final choice = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: SnowColors.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.photo_library_outlined, color: SnowColors.textPrimary),
              title: const Text('Choose a picture', style: TextStyle(color: SnowColors.textPrimary)),
              onTap: () => Navigator.of(ctx).pop('pick'),
            ),
            if (named)
              ListTile(
                leading: const Icon(Icons.delete_outline_rounded, color: SnowColors.error),
                title: const Text('Remove the picture', style: TextStyle(color: SnowColors.error)),
                onTap: () => Navigator.of(ctx).pop('remove'),
              ),
          ],
        ),
      ),
    );
    if (choice == null || !mounted) return;
    if (choice == 'remove') {
      await _run((groups) => groups.setAvatar(widget.groupId, null));
      return;
    }
    final avatar = await pickGv2Avatar();
    if (avatar == null) {
      _say('This picture cannot be used.', error: true);
      return;
    }
    await _run((groups) => groups.setAvatar(widget.groupId, avatar));
  }

  /// Leave a community (an owner hands it over first — the successor rule).
  Future<void> _askLeaveCommunity(Gv2GroupView group) async {
    final ok = await _confirm(
      title: 'Leave community',
      text: group.me?.isOwner == true
          ? 'The community goes to another member: an admin first. You can '
              'only come back with a new invite.'
          : 'You can only come back with a new invite.',
      action: 'Leave',
    );
    if (!ok) return;
    if (await _run((groups) => groups.leave(widget.groupId)) && mounted) {
      context.go('/contacts');
    }
  }

  Future<void> _askEndCommunity() async {
    final ok = await _confirm(
      title: 'Delete community',
      text: 'The community ends for everyone, and this cannot be undone.',
      action: 'Delete',
    );
    if (!ok) return;
    if (await _run((groups) => groups.end(widget.groupId)) && mounted) {
      context.go('/contacts');
    }
  }

  static String _roleLabel(Gv2MemberView m) =>
      m.isOwner ? 'Owner' : (m.isAdmin ? 'Admin' : '');

  /// What this device knows of the member beyond its role; null when there
  /// is nothing to say.
  static (String, Color)? _memberNote(Gv2MemberView m) {
    if (m.reach == Gv2Reach.deleted) {
      return ('Deleted account', SnowColors.error);
    }
    if (m.snowId == null || (!m.confirmed && !m.unchecked)) {
      return ('Not verified', SnowColors.error);
    }
    if (m.unchecked) return ('Checking…', SnowColors.textTertiary);
    if (m.reach == Gv2Reach.unreachable) {
      return ('Not reachable', SnowColors.textTertiary);
    }
    return null;
  }

  static String? _standingNote(Gv2Standing standing) => switch (standing) {
    Gv2Standing.awaitingConfirm =>
      'Waiting for a member to confirm this device.',
    Gv2Standing.withheld => 'The server is holding back changes of this group.',
    Gv2Standing.serverKeysDiffer =>
      'The server is not using the keys this app trusts. Groups are paused.',
    Gv2Standing.updateRequired => 'Update SnowChat to go on using this group.',
    Gv2Standing.frozen =>
      'The server showed two different histories of this group. It is '
          'read-only; leaving removes it.',
    Gv2Standing.gone => 'You are no longer in this group.',
    Gv2Standing.notReady =>
      'Groups are not running on this device yet. They start once it can '
          'reach the server.',
    Gv2Standing.creating => 'This group is still being created.',
    Gv2Standing.invited => 'You are invited to this group.',
    Gv2Standing.moved =>
      'A member started this group over. It is read-only now: accept the '
          'new invite, then leave this one.',
    Gv2Standing.usable => null,
  };

  Widget _chip(String text, Color color) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
    decoration: BoxDecoration(
      color: color.withValues(alpha: 0.15),
      borderRadius: BorderRadius.circular(4),
    ),
    child: Text(text, style: TextStyle(color: color, fontSize: 10)),
  );

  Widget _sectionTitle(String text) => Padding(
    padding: const EdgeInsets.symmetric(
      horizontal: SnowSizes.md,
      vertical: SnowSizes.sm,
    ),
    child: Text(
      text,
      style: const TextStyle(
        color: SnowColors.textTertiary,
        fontSize: 13,
        fontWeight: FontWeight.w600,
      ),
    ),
  );

  Widget _action(IconData icon, String label, VoidCallback onTap) => ListTile(
    leading: Icon(icon, color: SnowColors.error),
    title: Text(label, style: const TextStyle(color: SnowColors.error)),
    onTap: _busy ? null : onTap,
  );

  @override
  Widget build(BuildContext context) {
    final view = ref.watch(gv2GroupViewProvider(widget.groupId));
    final group = view.valueOrNull;
    // No row is "not on this device" only where the groups can be read.
    final readable = !view.hasError && ref.watch(gv2GroupsOnDeviceProvider);

    return Scaffold(
      backgroundColor: SnowColors.background,
      appBar: AppBar(
        leading: IconButton(
          icon: const Icon(Icons.arrow_back_rounded),
          onPressed: () => context.pop(),
        ),
        title: Text(
          group?.kind == Gv2GroupKind.roster ? 'Community' : 'Group Info',
        ),
        bottom: _busy
            ? const PreferredSize(
                preferredSize: Size.fromHeight(2),
                child: LinearProgressIndicator(
                  minHeight: 2,
                  color: SnowColors.primary,
                ),
              )
            : null,
      ),
      body: view.isLoading
          ? const Center(
              child: CircularProgressIndicator(color: SnowColors.primary),
            )
          : group == null
          ? Center(
              child: Padding(
                padding: const EdgeInsets.all(SnowSizes.lg),
                child: Text(
                  readable
                      ? 'This group is not on this device.'
                      : 'Groups are not running on this device yet.',
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: SnowColors.textTertiary),
                ),
              ),
            )
          : _body(group),
    );
  }

  Widget _body(Gv2GroupView group) {
    final community = group.kind == Gv2GroupKind.roster;
    final name = (group.title == null || group.title!.isEmpty)
        ? (community ? 'Unnamed Community' : 'Unnamed Group')
        : group.title!;
    // A group created under other server keys than this app trusts says so
    // (a rename records the current ones), when nothing weightier does.
    final note = _standingNote(group.standing) ??
        (group.titleKeysMatch == false
            ? 'This group was created under other server keys than this app '
                'trusts. Renaming it records the current ones.'
            : null);
    final gone = group.standing == Gv2Standing.gone;

    return RefreshIndicator(
      onRefresh: _catchUp,
      color: SnowColors.primary,
      child: _list(group, name: name, note: note, gone: gone),
    );
  }

  Widget _list(
    Gv2GroupView group, {
    required String name,
    required String? note,
    required bool gone,
  }) {
    final community = group.kind == Gv2GroupKind.roster;
    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      children: [
        const SizedBox(height: SnowSizes.xl),
        Center(
          child: GestureDetector(
            onTap: group.canRename && !_busy ? () => _changeAvatar(group) : null,
            child: Gv2GroupAvatar(
              groupId: widget.groupId,
              name: name,
              avatarHash: group.validTitle?.avatarHash,
              size: 80,
            ),
          ),
        ),
        const SizedBox(height: SnowSizes.md),
        // QA-18: the name and its pencil are one target — a tap on the name
        // renames too — and say what they do to a screen reader.
        Semantics(
          button: group.canRename,
          label: group.canRename
              ? (group.kind == Gv2GroupKind.roster ? 'Edit community details' : 'Rename group')
              : null,
          child: InkWell(
            borderRadius: BorderRadius.circular(8),
            onTap: !group.canRename || _busy
                ? null
                : () => group.kind == Gv2GroupKind.roster
                    ? _editDetails(group)
                    : _rename(group),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: SnowSizes.sm, vertical: 4),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Flexible(
                    child: Text(
                      name,
                      style: const TextStyle(
                        color: SnowColors.textPrimary,
                        fontSize: 22,
                        fontWeight: FontWeight.w700,
                      ),
                      textAlign: TextAlign.center,
                    ),
                  ),
                  if (group.canRename) ...[
                    const SizedBox(width: SnowSizes.sm),
                    const Icon(
                      Icons.edit_rounded,
                      size: SnowSizes.iconSm,
                      color: SnowColors.textSecondary,
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
        if (community) ..._details(group),
        if (note != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(
              SnowSizes.lg,
              SnowSizes.sm,
              SnowSizes.lg,
              0,
            ),
            child: Text(
              note,
              textAlign: TextAlign.center,
              style: TextStyle(
                color: group.standing == Gv2Standing.frozen
                    ? SnowColors.error
                    : SnowColors.textSecondary,
                fontSize: 13,
              ),
            ),
          ),
        const SizedBox(height: SnowSizes.xl),
        const Divider(color: SnowColors.divider, height: 1),

        // The public listing: an admin's (Gv2GroupListings.mayList checks again).
        if (group.canList) ..._listingSection(group),
        // Links are an admin's (Gv2GroupLinks.createLink checks the role too).
        if (community &&
            (group.myRole ?? gv2RoleMember) >= gv2RoleAdmin &&
            group.standing == Gv2Standing.usable)
          ..._linkSection(group),
        if (!gone) ...[
          _sectionTitle('Members (${group.members.length})'),
          if (community)
            const Padding(
              padding: EdgeInsets.fromLTRB(SnowSizes.md, 0, SnowSizes.md, SnowSizes.sm),
              child: Text(
                'Everyone in a community sees who else is in it.',
                style: TextStyle(color: SnowColors.textTertiary, fontSize: 12),
              ),
            ),
          if (group.canInvite)
            ListTile(
              leading: Container(
                width: SnowSizes.avatarMd,
                height: SnowSizes.avatarMd,
                decoration: BoxDecoration(
                  color: SnowColors.primary.withValues(alpha: 0.15),
                  shape: BoxShape.circle,
                ),
                child: const Icon(
                  Icons.person_add_rounded,
                  color: SnowColors.primary,
                  size: SnowSizes.iconMd,
                ),
              ),
              title: const Text(
                'Add Members',
                style: TextStyle(
                  color: SnowColors.primary,
                  fontSize: 15,
                  fontWeight: FontWeight.w500,
                ),
              ),
              onTap: _busy
                  ? null
                  : () => context.push(
                      '/add-group-members/${widget.groupId}',
                      extra: (
                        existing: [
                          for (final m in group.members) ?m.snowId,
                          for (final i in group.invitees) ?i.snowId,
                        ],
                        // Every place, those that name no account included.
                        taken: group.placesTaken,
                      ),
                    ),
            ),
          for (final member in group.members)
            ListTile(
              leading: SnowAvatar(
                snowId: member.snowId ?? widget.groupId,
                size: SnowSizes.avatarMd,
                displayName: member.name,
              ),
              title: Text(
                member.isMe ? '${member.name} (you)' : member.name,
                style: TextStyle(
                  color: member.confirmed
                      ? SnowColors.textPrimary
                      : SnowColors.textTertiary,
                  fontSize: 15,
                ),
              ),
              // Stage 4 (§6.4): organisation builds — whether the member is
              // one of the organisation's accounts.
              subtitle: member.snowId != null && !member.isMe && activeServerProfile.isOrganisation
                  ? Align(alignment: Alignment.centerLeft, child: OrgStatusBadge(snowId: member.snowId!))
                  : null,
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (_memberNote(member) case (final text, final color))
                    _chip(text, color),
                  if (_roleLabel(member).isNotEmpty) ...[
                    const SizedBox(width: 6),
                    Text(
                      _roleLabel(member),
                      style: const TextStyle(
                        color: SnowColors.textTertiary,
                        fontSize: 12,
                      ),
                    ),
                  ],
                ],
              ),
              onTap: _busy ? null : () => _memberSheet(group, member),
            ),

          if (group.invitees.isNotEmpty) ...[
            const Divider(color: SnowColors.divider, height: 1),
            _sectionTitle('Invited (${group.invitees.length})'),
            for (final invitee in group.invitees)
              ListTile(
                leading: SnowAvatar(
                  snowId: invitee.snowId ?? widget.groupId,
                  size: SnowSizes.avatarMd,
                  displayName: invitee.name,
                ),
                title: Text(
                  invitee.name,
                  style: const TextStyle(
                    color: SnowColors.textTertiary,
                    fontSize: 15,
                  ),
                ),
                // QA-31: an invite to an account that no longer exists
                // waits for good — say so, so an admin takes it back.
                subtitle: _InviteeStatus(snowId: invitee.snowId),
                trailing: group.canRevoke(invitee)
                    ? TextButton(
                        onPressed: _busy
                            ? null
                            : () => _run(
                                (groups) => groups.revokePending(
                                  widget.groupId,
                                  invitee.ciphertext,
                                ),
                              ),
                        child: const Text(
                          'Take back',
                          style: TextStyle(color: SnowColors.error),
                        ),
                      )
                    : null,
              ),
          ],
          const Divider(color: SnowColors.divider, height: 1),
        ],

        // Start over (design 2026-12-08 §6.6): a new group with a new key,
        // the members picked by the user; this one becomes read-only.
        if (group.canStartOver)
          ListTile(
            leading: const Icon(Icons.restart_alt_rounded, color: SnowColors.primary),
            title: const Text('Start over', style: TextStyle(color: SnowColors.primary)),
            subtitle: const Text(
              'A new group with a new key. You choose who comes along; this one '
              'becomes read-only.',
              style: TextStyle(color: SnowColors.textTertiary, fontSize: 12),
            ),
            onTap: () => context.push('/create-group?startOver=${widget.groupId}'),
          ),
        // F-25: a moved notice that should not have closed this group here.
        if (group.canUseAgain)
          ListTile(
            leading: const Icon(Icons.undo_rounded, color: SnowColors.primary),
            title: Text(
              community ? 'Use this community again' : 'Use this group again',
              style: const TextStyle(color: SnowColors.primary),
            ),
            subtitle: const Text(
              'Opens it on this phone. The other members are not told.',
              style: TextStyle(color: SnowColors.textTertiary, fontSize: 12),
            ),
            onTap: _busy ? null : () => _run((groups) => groups.useAgain(widget.groupId)),
          ),
        if (group.canLeave && community)
          _action(
            Icons.exit_to_app_rounded,
            'Leave community',
            () => _askLeaveCommunity(group),
          ),
        if (group.canEnd && community)
          _action(Icons.delete_forever_rounded, 'Delete community', _askEndCommunity),
        if (gone && community)
          _action(Icons.delete_outline_rounded, 'Remove from this device', () async {
            final runtime = ref.read(gv2RuntimeProvider);
            if (runtime == null) return;
            await ref.read(snowDatabaseProvider).gv2Store.forgetGone(widget.groupId);
            runtime.inbox.groupsChanged();
            if (mounted) context.go('/contacts');
          }),
        if (group.canLeave && !community)
          _action(
            Icons.exit_to_app_rounded,
            'Leave group',
            () => _askLeave(group),
          ),
        if (group.canEnd && !community)
          _action(Icons.delete_forever_rounded, 'End group', _askEnd),
        if (gone && !community)
          _action(Icons.delete_outline_rounded, 'Remove chat', () async {
            final ok = await _confirm(
              title: 'Remove chat',
              text: 'The messages and media of this group will be removed '
                  'from this device.',
              action: 'Remove',
            );
            if (!ok || !mounted) return;
            await ref.read(chatProvider(widget.groupId).notifier).deleteChat();
            if (!mounted) return;
            ref
                .read(conversationListProvider.notifier)
                .removeConversation(widget.groupId);
            context.go('/chat');
          }),
        const SizedBox(height: SnowSizes.xl),
      ],
    );
  }
}

/// One join request: the requester under the name this device knows for it (its name certificate came
/// with the request), else a short form of its id — looked up once, not on every rebuild — with Invite
/// and Decline on a row of their own, so the name keeps the width on a small screen.
/// Under an invitee: "Has not accepted yet", or — when the identity
/// directory does not know the account (deleted or suspended) — that it no
/// longer exists (QA-31).
class _InviteeStatus extends ConsumerWidget {
  const _InviteeStatus({required this.snowId});
  final String? snowId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final id = snowId;
    final gone = id != null &&
        ref.watch(accountPresenceOfProvider(id)).valueOrNull == AccountPresence.notFound;
    return Text(
      gone ? 'This account no longer exists. Take the invite back.' : 'Has not accepted yet',
      style: TextStyle(
        color: gone ? SnowColors.error : SnowColors.textTertiary,
        fontSize: 12,
      ),
    );
  }
}

class _JoinRequestTile extends ConsumerStatefulWidget {
  final String snowId;
  final VoidCallback? onInvite;
  final VoidCallback? onDecline;
  const _JoinRequestTile({
    super.key,
    required this.snowId,
    required this.onInvite,
    required this.onDecline,
  });

  @override
  ConsumerState<_JoinRequestTile> createState() => _JoinRequestTileState();
}

class _JoinRequestTileState extends ConsumerState<_JoinRequestTile> {
  late final Future<String?> _name = ref.read(nameCertServiceProvider).nameOf(widget.snowId);

  @override
  Widget build(BuildContext context) => FutureBuilder<String?>(
        future: _name,
        builder: (_, snap) {
          final name = snap.data;
          return Padding(
            padding: const EdgeInsets.fromLTRB(SnowSizes.md, SnowSizes.sm, SnowSizes.md, 0),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SnowAvatar(snowId: widget.snowId, size: SnowSizes.avatarMd, displayName: name),
                const SizedBox(width: SnowSizes.md),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        name ?? shortSnowId(widget.snowId),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(color: SnowColors.textPrimary, fontSize: 15),
                      ),
                      Text(
                        shortSnowId(widget.snowId),
                        style: const TextStyle(color: SnowColors.textTertiary, fontSize: 12),
                      ),
                      // R-03 (F-02): whether the organisation confirmed the requester (nothing on a public build).
                      OrgStatusBadge(snowId: widget.snowId),
                      // Wrap: on a narrow screen or with large text the buttons take a second line.
                      Wrap(
                        children: [
                          TextButton(
                            onPressed: widget.onInvite,
                            child: const Text('Invite', style: TextStyle(color: SnowColors.primary)),
                          ),
                          TextButton(
                            onPressed: widget.onDecline,
                            child: const Text('Decline', style: TextStyle(color: SnowColors.textSecondary)),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ),
          );
        },
      );
}

/// How a new link works: invite at once or ask an admin first, and for how long.
/// What a public listing makes public, and how its requests are answered (design 2026-12-08 §3.10): pops true
/// for "invite at once", false for "an admin approves", null for cancel.
class _ListPubliclyDialog extends StatefulWidget {
  const _ListPubliclyDialog();

  @override
  State<_ListPubliclyDialog> createState() => _ListPubliclyDialogState();
}

class _ListPubliclyDialogState extends State<_ListPubliclyDialog> {
  bool _automatic = false;

  @override
  Widget build(BuildContext context) {
    const body = TextStyle(color: SnowColors.textSecondary, fontSize: 13);
    return AlertDialog(
      backgroundColor: SnowColors.surface,
      title: const Text('List publicly', style: TextStyle(color: SnowColors.textPrimary)),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Anyone using this server can find the listing: the community\'s name, description and '
              'category, and you and up to two other admins as the people requests go to.',
              style: body,
            ),
            const SizedBox(height: SnowSizes.sm),
            const Text(
              'The members and how many there are are not listed. Whoever joins sees everyone in it.',
              style: body,
            ),
            const SizedBox(height: SnowSizes.sm),
            const Text(
              'This device keeps the listing up to date while you are an admin.',
              style: body,
            ),
            const SizedBox(height: SnowSizes.md),
            RadioGroup<bool>(
              groupValue: _automatic,
              onChanged: (v) => setState(() => _automatic = v ?? false),
              child: const Column(
                children: [
                  RadioListTile<bool>(
                    value: false,
                    contentPadding: EdgeInsets.zero,
                    title: Text('An admin approves each request',
                        style: TextStyle(color: SnowColors.textPrimary, fontSize: 14)),
                  ),
                  RadioListTile<bool>(
                    value: true,
                    contentPadding: EdgeInsets.zero,
                    title: Text('Invite at once', style: TextStyle(color: SnowColors.textPrimary, fontSize: 14)),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel', style: TextStyle(color: SnowColors.textSecondary)),
        ),
        TextButton(
          onPressed: () => Navigator.of(context).pop(_automatic),
          child: const Text('List', style: TextStyle(color: SnowColors.primary)),
        ),
      ],
    );
  }
}

class _NewLinkDialog extends StatefulWidget {
  const _NewLinkDialog();

  @override
  State<_NewLinkDialog> createState() => _NewLinkDialogState();
}

class _NewLinkDialogState extends State<_NewLinkDialog> {
  bool _automatic = false;
  int _days = 7;

  @override
  Widget build(BuildContext context) => AlertDialog(
        backgroundColor: SnowColors.surface,
        title: const Text('New invite link', style: TextStyle(color: SnowColors.textPrimary)),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            RadioGroup<bool>(
              groupValue: _automatic,
              onChanged: (v) => setState(() => _automatic = v ?? false),
              child: const Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  RadioListTile<bool>(
                    value: false,
                    title: Text('Ask an admin first', style: TextStyle(color: SnowColors.textPrimary)),
                  ),
                  RadioListTile<bool>(
                    value: true,
                    title: Text('Invite at once', style: TextStyle(color: SnowColors.textPrimary)),
                  ),
                ],
              ),
            ),
            DropdownButtonFormField<int>(
              initialValue: _days,
              dropdownColor: SnowColors.surface,
              style: const TextStyle(color: SnowColors.textPrimary),
              decoration: const InputDecoration(labelText: 'Valid for'),
              items: const [
                DropdownMenuItem(value: 1, child: Text('1 day')),
                DropdownMenuItem(value: 7, child: Text('7 days')),
                DropdownMenuItem(value: 14, child: Text('14 days')),
              ],
              onChanged: (v) => setState(() => _days = v ?? 7),
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Cancel')),
          TextButton(
            onPressed: () => Navigator.of(context).pop((automatic: _automatic, days: _days)),
            child: const Text('Create'),
          ),
        ],
      );
}
