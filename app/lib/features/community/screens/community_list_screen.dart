/// @file        community_list_screen.dart
/// @description The Communities tab: the communities (group protocol v2 rosters — design
///              2026-12-08-enterprise-admin-hidden-communities §4) this account is in, as this device
///              holds them, and the community invites waiting for an answer. A community unfolds into its
///              roster; from there its info screen (details, members, roles, invites, leave) and a new group
///              from its members. Nothing here asks the server who is in a community — it does not know.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-08
/// @lastUpdated 2026-12-10 (a community with join requests waiting for this admin says how many, on its row and in its
///              unfolded roster — the row opens the info screen where they are answered). Earlier 2026-12-09 (no "Discover
///              communities" on an organisation build — its server lists none, stage 3-2).
///              Earlier 2026-12-09 ("Discover communities" — public listings, design 2026-12-08 §3.10). Earlier 2026-12-09 (a community a member started over says so — design 2026-12-08 §6.6). Earlier 2026-12-08 (the "+" also joins a community with a request link, scanned or pasted)
///
/// @functions
///  - CommunityListScreen: the tab ("+": new community, or join with a link — _addMenu) ([expandGroupId]: a community shown unfolded on arrival)
///  - _CommunityTile: one community, unfolding into its roster (_CommunityRoster)
///
/// Notes:
///  - A member's name follows gv2DisplayName (contact → name it joined with → server nickname → short id);
///    tapping a member other than this account opens the 1:1 chat with it.
///  - The buttons are full-width tiles in a Column, not a Row of buttons inside the scroll view (a Row of
///    buttons there stalled the body's paint before).
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../app/deeplink_handler.dart' show joinPathFor;
import '../../../core/config/server_profile.dart';
import '../../../core/group_v2/gv2_codec.dart';
import '../../../core/group_v2/gv2_keys.dart' show Gv2GroupKind;
import '../../../core/group_v2/gv2_payloads_v2.dart';
import '../../../core/storage/database.dart' show Gv2GroupRow;
import '../../../core/storage/tables/gv2_tables.dart';
import '../../../shared/constants/colors.dart';
import '../../../shared/constants/sizes.dart';
import '../../../shared/widgets/snow_avatar.dart';
import '../../chat/services/start_direct_chat.dart';
import '../../contacts/screens/my_qr_screen.dart' show QrScanScreen;
import '../../group/providers/gv2_group_provider.dart';
import '../../group/widgets/gv2_group_avatar.dart';
import '../../group/widgets/gv2_invite_tile.dart';

class CommunityListScreen extends ConsumerStatefulWidget {
  /// A community to show unfolded on arrival.
  final String? expandGroupId;

  const CommunityListScreen({super.key, this.expandGroupId});

  @override
  ConsumerState<CommunityListScreen> createState() => _CommunityListScreenState();
}

class _CommunityListScreenState extends ConsumerState<CommunityListScreen> {
  late final Set<String> _expanded = {?widget.expandGroupId};

  @override
  void didUpdateWidget(CommunityListScreen old) {
    super.didUpdateWidget(old);
    final id = widget.expandGroupId;
    if (id != null && id != old.expandGroupId) setState(() => _expanded.add(id));
  }

  /// New community, or join one with a request link (scanned or pasted).
  Future<void> _addMenu() async {
    final choice = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: SnowColors.surface,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(16))),
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.group_add_rounded, color: SnowColors.textPrimary),
              title: const Text('New community', style: TextStyle(color: SnowColors.textPrimary)),
              onTap: () => Navigator.of(ctx).pop('create'),
            ),
            ListTile(
              leading: const Icon(Icons.qr_code_scanner_rounded, color: SnowColors.textPrimary),
              title: const Text('Scan a community link', style: TextStyle(color: SnowColors.textPrimary)),
              onTap: () => Navigator.of(ctx).pop('scan'),
            ),
            ListTile(
              leading: const Icon(Icons.link_rounded, color: SnowColors.textPrimary),
              title: const Text('Paste a community link', style: TextStyle(color: SnowColors.textPrimary)),
              onTap: () => Navigator.of(ctx).pop('paste'),
            ),
          ],
        ),
      ),
    );
    if (!mounted || choice == null) return;
    switch (choice) {
      case 'create':
        context.push('/create-community');
      case 'scan':
        final raw = await Navigator.of(context).push<String>(
          MaterialPageRoute(builder: (_) => const QrScanScreen(title: 'Scan a community link')),
        );
        if (raw != null && mounted) _openJoin(raw);
      case 'paste':
        final raw = await showDialog<String>(context: context, builder: (_) => const _PasteLinkDialog());
        if (raw != null && mounted) _openJoin(raw);
    }
  }

  void _openJoin(String raw) {
    final path = joinPathFor(raw);
    if (path == null) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        content: Text('That is not a community link.'),
        backgroundColor: SnowColors.error,
      ));
      return;
    }
    context.push(path);
  }

  @override
  Widget build(BuildContext context) {
    final onDevice = ref.watch(gv2GroupsOnDeviceProvider);
    final communities = ref.watch(gv2CommunitiesProvider);
    final invites = [
      for (final i in ref.watch(gv2InvitesProvider))
        if (i.kind == Gv2GroupKind.roster) i,
    ];
    return Scaffold(
      backgroundColor: SnowColors.background,
      appBar: AppBar(
        title: const Text('Communities'),
        actions: [
          // An organisation's server lists no communities (design 2026-12-08 §6, stage 3).
          if (onDevice && !activeServerProfile.isOrganisation)
            IconButton(
              icon: const Icon(Icons.travel_explore_rounded, color: SnowColors.textSecondary),
              tooltip: 'Discover communities',
              onPressed: () => context.push('/discover-communities'),
            ),
          if (onDevice)
            IconButton(
              icon: const Icon(Icons.add_rounded, color: SnowColors.primary),
              tooltip: 'New community',
              onPressed: _addMenu,
            ),
        ],
      ),
      body: !onDevice
          ? const _Message('Communities are not available in this build.')
          : ListView(
              children: [
                if (invites.isNotEmpty) ...[
                  const _Section('Invitations'),
                  for (final invite in invites)
                    Gv2InviteTile(
                      key: ValueKey('community-invite-${invite.groupId}'),
                      invite: invite,
                      onAccepted: (groupId) => setState(() => _expanded.add(groupId)),
                    ),
                  const Divider(color: SnowColors.divider, height: 1),
                ],
                if (communities.isEmpty && invites.isEmpty) const _Empty(),
                for (final row in communities)
                  _CommunityTile(
                    key: ValueKey('community-${row.groupId}'),
                    row: row,
                    expanded: _expanded.contains(row.groupId),
                    onToggle: () => setState(() {
                      if (!_expanded.remove(row.groupId)) _expanded.add(row.groupId);
                    }),
                  ),
              ],
            ),
    );
  }
}

class _CommunityTile extends ConsumerWidget {
  final Gv2GroupRow row;
  final bool expanded;
  final VoidCallback onToggle;

  const _CommunityTile({super.key, required this.row, required this.expanded, required this.onToggle});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final title = row.validTitlePayload == null
        ? null
        : gv2OpenValidTitle(row.masterKey, gv2Unhex(row.groupId), row.validTitlePayload!);
    final name = (row.title == null || row.title!.isEmpty) ? 'Unnamed Community' : row.title!;
    final waiting = _waitingRequests(ref, row.groupId);
    final subtitle = switch (row.membership) {
      Gv2Membership.creating => 'Being created…',
      Gv2Membership.awaitingConfirm => 'Waiting for a member to confirm this device',
      _ when waiting > 0 => _requestsText(waiting),
      _ => title == null ? null : gv2CategoryName(title.category),
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ListTile(
          leading: Gv2GroupAvatar(
            groupId: row.groupId,
            name: name,
            avatarHash: title?.avatarHash,
            size: SnowSizes.avatarMd,
          ),
          title: Text(
            name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(color: SnowColors.textPrimary, fontWeight: FontWeight.w600),
          ),
          subtitle: subtitle == null
              ? null
              : Text(
                  subtitle,
                  style: TextStyle(
                    color: waiting > 0 ? SnowColors.primary : SnowColors.textTertiary,
                    fontSize: 12,
                  ),
                ),
          trailing: Icon(
            expanded ? Icons.expand_less_rounded : Icons.expand_more_rounded,
            color: SnowColors.textTertiary,
          ),
          onTap: onToggle,
        ),
        if (expanded) _CommunityRoster(groupId: row.groupId, description: title?.description ?? ''),
        const Divider(color: SnowColors.divider, height: 1),
      ],
    );
  }
}

class _CommunityRoster extends ConsumerWidget {
  final String groupId;
  final String description;

  const _CommunityRoster({required this.groupId, required this.description});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final view = ref.watch(gv2GroupViewProvider(groupId)).valueOrNull;
    if (view == null) {
      return const Padding(
        padding: EdgeInsets.all(SnowSizes.md),
        child: Center(child: CircularProgressIndicator(strokeWidth: 2)),
      );
    }
    final canGroup = view.standing == Gv2Standing.usable;
    return Padding(
      padding: const EdgeInsets.only(left: SnowSizes.md),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Started over by a member (design 2026-12-08 §6.6).
          if (view.standing == Gv2Standing.moved)
            const Padding(
              padding: EdgeInsets.fromLTRB(SnowSizes.md, 0, SnowSizes.md, SnowSizes.sm),
              child: Text(
                'A member started this community over. Accept the new invite; '
                'this one is read-only now.',
                style: TextStyle(color: SnowColors.textSecondary, fontSize: 13),
              ),
            ),
          if (description.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(SnowSizes.md, 0, SnowSizes.md, SnowSizes.sm),
              child: Text(description, style: const TextStyle(color: SnowColors.textSecondary, fontSize: 13)),
            ),
          if (_waitingRequests(ref, groupId) case final waiting when waiting > 0)
            ListTile(
              dense: true,
              leading: const Icon(Icons.person_add_alt_1_rounded, color: SnowColors.primary),
              title: Text(_requestsText(waiting), style: const TextStyle(color: SnowColors.primary)),
              onTap: () => context.push('/group-info/$groupId'),
            ),
          ListTile(
            dense: true,
            leading: const Icon(Icons.info_outline_rounded, color: SnowColors.primary),
            title: const Text('Community info', style: TextStyle(color: SnowColors.primary)),
            onTap: () => context.push('/group-info/$groupId'),
          ),
          if (canGroup)
            ListTile(
              dense: true,
              leading: const Icon(Icons.group_add_rounded, color: SnowColors.primary),
              title: const Text('New group from members', style: TextStyle(color: SnowColors.primary)),
              onTap: () => context.push('/create-group?roster=$groupId'),
            ),
          Padding(
            padding: const EdgeInsets.fromLTRB(SnowSizes.md, SnowSizes.sm, SnowSizes.md, 0),
            child: Text(
              'Members (${view.members.length})',
              style: const TextStyle(color: SnowColors.textTertiary, fontSize: 12, fontWeight: FontWeight.w600),
            ),
          ),
          for (final m in view.members)
            ListTile(
              dense: true,
              leading: SnowAvatar(snowId: m.snowId ?? groupId, size: 32, displayName: m.name),
              title: Text(
                m.isMe ? '${m.name} (you)' : m.name,
                style: TextStyle(
                  color: m.confirmed ? SnowColors.textPrimary : SnowColors.textTertiary,
                  fontSize: 14,
                ),
              ),
              trailing: m.isOwner || m.isAdmin
                  ? Text(m.isOwner ? 'Owner' : 'Admin',
                      style: const TextStyle(color: SnowColors.textTertiary, fontSize: 12))
                  : null,
              onTap: m.isMe || m.snowId == null || !m.confirmed
                  ? null
                  : () => openDirectChatWith(
                        context: context,
                        ref: ref,
                        recipientSnowchatId: m.snowId!,
                        recipientDisplayName: m.name,
                      ),
            ),
        ],
      ),
    );
  }
}

/// How many join requests of [groupId] wait for an admin of this device.
int _waitingRequests(WidgetRef ref, String groupId) =>
    (ref.watch(gv2WaitingRequestsProvider).valueOrNull ?? const [])
        .where((r) => r.groupId == groupId)
        .length;

String _requestsText(int n) => n == 1 ? '1 join request' : '$n join requests';

/// A text field for a pasted community link; owns its controller (disposed with the dialog, after its exit).
class _PasteLinkDialog extends StatefulWidget {
  const _PasteLinkDialog();

  @override
  State<_PasteLinkDialog> createState() => _PasteLinkDialogState();
}

class _PasteLinkDialogState extends State<_PasteLinkDialog> {
  final TextEditingController _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        backgroundColor: SnowColors.surface,
        title: const Text('Community link', style: TextStyle(color: SnowColors.textPrimary)),
        content: TextField(
          enableIMEPersonalizedLearning: false,
          controller: _controller,
          autofocus: true,
          style: const TextStyle(color: SnowColors.textPrimary),
          decoration: const InputDecoration(hintText: 'snowchat://join/…'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Cancel')),
          TextButton(onPressed: () => Navigator.of(context).pop(_controller.text), child: const Text('Open')),
        ],
      );
}

class _Section extends StatelessWidget {
  final String text;
  const _Section(this.text);

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(SnowSizes.md, SnowSizes.md, SnowSizes.md, SnowSizes.xs),
        child: Text(
          text,
          style: const TextStyle(color: SnowColors.textTertiary, fontSize: 13, fontWeight: FontWeight.w600),
        ),
      );
}

class _Empty extends StatelessWidget {
  const _Empty();

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.all(SnowSizes.lg),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text(
              'No communities yet',
              textAlign: TextAlign.center,
              style: TextStyle(color: SnowColors.textPrimary, fontSize: 17, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: SnowSizes.sm),
            const Text(
              'A community is a member list you keep with others — a team, a department, your clients. '
              'Its member list is kept on the members\' devices, not on the server.',
              textAlign: TextAlign.center,
              style: TextStyle(color: SnowColors.textTertiary, fontSize: 14),
            ),
            const SizedBox(height: SnowSizes.lg),
            FilledButton(
              onPressed: () => context.push('/create-community'),
              child: const Text('Create a community'),
            ),
          ],
        ),
      );
}

class _Message extends StatelessWidget {
  final String text;
  const _Message(this.text);

  @override
  Widget build(BuildContext context) => Center(
        child: Padding(
          padding: const EdgeInsets.all(SnowSizes.lg),
          child: Text(text, textAlign: TextAlign.center, style: const TextStyle(color: SnowColors.textTertiary)),
        ),
      );
}
