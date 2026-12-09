/// @file        gv2_invite_tile.dart
/// @description One invite into a group protocol v2 group that waits for
///              this account's answer — in the Chats list for a chat group,
///              on the Communities tab for a community: the name and
///              picture, who invited, and Accept / Decline. An invite from a friend
///              whose identity this device confirmed never gets here — it
///              is accepted on its own (design §9.2).
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-11-20
/// @lastUpdated 2026-12-09 (the inviter's organisation status; accepting an invite from an account the organisation
///              has not confirmed asks first — §6.4). Earlier 2026-12-09 (an invite that pairs with a group a member started over says "Moved from …", and accepting it offers to leave the old one — a chat group the way the group screens leave it, its chat going too — design 2026-12-08 §6.6). Earlier 2026-12-09 (B-2: while groups are not running on this device — no runtime yet — Accept and Decline are off and the tile says so; a tap that still meets no runtime says so instead of doing nothing). Earlier 2026-12-08 (a community invite says so — joining shows this account to everyone in it; the group's picture)
///
/// @functions
///  - Gv2InviteTile: the tile
///  - _answer(): accept or decline, showing progress and why it failed
///
/// Notes:
///  - Accepting makes this account a member by the group's change log; the
///    group then appears among the chats. Until a member has confirmed this
///    device, what is written there waits (design §5.5).
///  - Without a runtime (groups not running yet: just after start, or a build
///    without pinned group keys) nothing can be answered: the buttons are off
///    and a line says why — never a tap that silently does nothing.
///  - The buttons sit in a Wrap, not a Row: a Row of buttons inside the
///    list's scroll view stalled the body's paint before.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/providers.dart';
import '../../../core/group_v2/gv2_groups.dart';
import '../../../core/storage/tables/gv2_tables.dart';
import '../../../shared/constants/colors.dart';
import '../../../shared/constants/sizes.dart';
import '../../../core/group_v2/gv2_keys.dart' show Gv2GroupKind;
import '../../chat/providers/chat_provider.dart';
import '../../chat/providers/conversation_list_provider.dart';
import '../providers/gv2_group_provider.dart';
import 'gv2_group_avatar.dart';
import '../../org/org_status.dart';
import '../../../core/org/org_proof_service.dart';

class Gv2InviteTile extends ConsumerStatefulWidget {
  final Gv2InviteView invite;

  /// Called after the invite was accepted (the group is among the chats).
  final void Function(String groupId)? onAccepted;

  const Gv2InviteTile({super.key, required this.invite, this.onAccepted});

  @override
  ConsumerState<Gv2InviteTile> createState() => _Gv2InviteTileState();
}

class _Gv2InviteTileState extends ConsumerState<Gv2InviteTile> {
  bool _busy = false;

  Future<void> _answer({required bool accept}) async {
    if (_busy) return;
    final groups = ref.read(gv2RuntimeProvider)?.groups;
    if (groups == null) {
      // The runtime went away between the build and the tap.
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text(gv2NotRunningText)),
      );
      return;
    }
    // Read now: this tile leaves the list the moment the answer is stored,
    // and a disposed widget's ref cannot be used.
    final store = ref.read(snowDatabaseProvider).gv2Store;
    final messenger = ScaffoldMessenger.of(context);
    // Outlives this tile (it leaves the list once the answer is stored): the
    // leave offered after accepting a moved group goes through it.
    final container = ProviderScope.containerOf(context, listen: false);
    final onAccepted = widget.onAccepted;
    // Stage 4 (§6.4): an organisation build asks before joining through an
    // account its organisation has not confirmed (ORG_UNPROVEN_POLICY warn;
    // under block such an invite never arrives).
    final inviter = widget.invite.inviterSnowId;
    if (accept && inviter != null) {
      final proofs = ref.read(orgProofServiceProvider);
      if (proofs.policy != null && await proofs.statusOf(inviter) != OrgPeerStatus.confirmed) {
        if (!mounted) return;
        final go = await showDialog<bool>(
          context: context,
          builder: (dialogContext) => AlertDialog(
            title: const Text('Not confirmed by your organisation'),
            content: const Text(
              'The account that invited you is not confirmed as one of your organisation\'s. It may be someone '
              'outside it. Join anyway?',
            ),
            actions: [
              TextButton(onPressed: () => Navigator.of(dialogContext).pop(false), child: const Text('Cancel')),
              TextButton(
                key: const Key('org_unconfirmed_join_anyway'),
                onPressed: () => Navigator.of(dialogContext).pop(true),
                child: const Text('Join anyway'),
              ),
            ],
          ),
        );
        if (go != true || !mounted) return;
      }
    }
    setState(() => _busy = true);
    final groupId = widget.invite.groupId;
    Object? failure;
    try {
      if (accept) {
        await groups.accept(groupId);
      } else {
        await groups.decline(groupId);
      }
    } catch (e) {
      failure = e;
      // The kind of failure only: no group, no account.
      debugPrint('[Gv2Invite] answer failed: ${e.runtimeType} '
          '${e is Gv2GroupException ? e.reason.name : ''}');
    }
    // What counts is where the group stands now: an ACCEPT the server took
    // made this account a member, whatever a later step ran into.
    var joined = false;
    if (accept) {
      try {
        final row = await store.group(groupId);
        joined = row != null &&
            (row.membership == Gv2Membership.awaitingConfirm ||
                row.membership == Gv2Membership.active);
      } catch (_) {
        // This device failed to read its own row: go by the answer.
      }
    }
    if (joined) {
      onAccepted?.call(groupId);
      // A group that moved here (design 2026-12-08 §6.6): offer to leave the
      // old one. The tile is gone by now — the messenger outlives it.
      final from = widget.invite.movedFromGroupId;
      if (from != null) {
        messenger.showSnackBar(
          SnackBar(
            duration: const Duration(seconds: 10),
            content: Text(
              'Leave ${widget.invite.movedFromTitle ?? 'the old group'}? It is read-only now.',
            ),
            action: SnackBarAction(
              label: 'Leave',
              onPressed: () async {
                try {
                  if (widget.invite.kind == Gv2GroupKind.chat) {
                    // As the group screens leave: the chat goes with it.
                    await container.read(chatProvider(from).notifier).leaveGroup();
                    container.read(conversationListProvider.notifier).removeConversation(from);
                  } else {
                    await groups.leave(from);
                  }
                } catch (e) {
                  messenger.showSnackBar(
                    SnackBar(
                      content: Text(gv2FailureText(e)),
                      backgroundColor: SnowColors.error,
                    ),
                  );
                }
              },
            ),
          ),
        );
      }
    } else if (failure != null) {
      messenger.showSnackBar(
        SnackBar(
          content: Text(gv2FailureText(failure)),
          backgroundColor: SnowColors.error,
        ),
      );
    }
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) {
    final invite = widget.invite;
    final running = ref.watch(gv2RuntimeProvider) != null;
    final community = invite.kind == Gv2GroupKind.roster;
    final name = (invite.title == null || invite.title!.isEmpty)
        ? (community ? 'Community' : 'Group')
        : invite.title!;
    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: SnowSizes.md,
        vertical: SnowSizes.sm,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Gv2GroupAvatar(
                groupId: invite.groupId,
                name: name,
                avatarHash: invite.avatarHash,
                size: SnowSizes.avatarMd,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: SnowColors.textPrimary,
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    Text(
                      'Invited by ${invite.inviterName}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: SnowColors.textTertiary,
                        fontSize: 13,
                      ),
                    ),
                    // Stage 4 (§6.4): whether the inviter is one of the
                    // organisation's accounts (organisation builds).
                    if (invite.inviterSnowId != null) OrgStatusBadge(snowId: invite.inviterSnowId!),
                    if (invite.movedFromGroupId != null)
                      Text(
                        'Moved from ${invite.movedFromTitle ?? 'a group you are in'}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: SnowColors.primary,
                          fontSize: 12,
                        ),
                      ),
                    if (community)
                      const Text(
                        'Joining shows you to everyone in it.',
                        style: TextStyle(
                          color: SnowColors.textTertiary,
                          fontSize: 12,
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
          if (_busy)
            const Padding(
              padding: EdgeInsets.only(top: 10, left: 52),
              child: SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  color: SnowColors.primary,
                ),
              ),
            )
          else ...[
            Padding(
              padding: const EdgeInsets.only(left: 44),
              child: Wrap(
                spacing: 4,
                children: [
                  TextButton(
                    onPressed: running ? () => _answer(accept: true) : null,
                    child: Text(
                      'Accept',
                      style: TextStyle(
                        color: running ? SnowColors.primary : SnowColors.textTertiary,
                      ),
                    ),
                  ),
                  TextButton(
                    onPressed: running ? () => _answer(accept: false) : null,
                    child: const Text(
                      'Decline',
                      style: TextStyle(color: SnowColors.textSecondary),
                    ),
                  ),
                ],
              ),
            ),
            if (!running)
              const Padding(
                padding: EdgeInsets.only(left: 56),
                child: Text(
                  gv2NotRunningText,
                  style: TextStyle(color: SnowColors.textTertiary, fontSize: 12),
                ),
              ),
          ],
        ],
      ),
    );
  }
}
