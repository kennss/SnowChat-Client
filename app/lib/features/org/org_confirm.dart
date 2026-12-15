/// @file        org_confirm.dart
/// @description The one confirmation an organisation build asks before an action that lets an account the
///              organisation has not confirmed in (design 2026-12-08 §6.4; R-03 of the 2026-12-10 security report —
///              design 2026-12-10-r02-r03-org-key-state-proofs, F-02 / F-17): joining a group it invited this user to,
///              accepting its friend request (which makes it "known" to the group pickers), inviting it from a
///              community join request. Nothing is asked on a public build or for a confirmed account.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-11
/// @lastUpdated 2026-12-14 (DR-7, security delta review 2026-12-13: addFriend — a friend request this user sends vouches for
///              the account too; every place that adds or accepts a friend asks — the 1:1 chat bar, the chat menu, the
///              add-from-group sheet, the add-friend screen — not only the friend list's Accept)
///
/// @functions
///  - OrgConfirmAction: what the user is about to do
///  - confirmOrgUnconfirmed(): true when the action may go on (asked only when the account is not confirmed)
library;

import 'package:flutter/material.dart';

import '../../core/org/org_proof_service.dart';
import '../../shared/constants/colors.dart';

/// What the user is about to do with an account the organisation has not confirmed.
enum OrgConfirmAction {
  /// Accept a group or community invite it sent.
  joinGroup,

  /// Accept its friend request.
  acceptFriend,

  /// Send it a friend request (it is vouched for at once — DR-7).
  addFriend,

  /// Invite it from a community join request.
  inviteRequester,
}

/// True when [action] with [snowId] may go on: a public build, a confirmed account, or the user confirmed.
Future<bool> confirmOrgUnconfirmed({
  required BuildContext context,
  required OrgProofService proofs,
  required String snowId,
  required OrgConfirmAction action,
}) async {
  if (proofs.policy == null) return true;
  if (await proofs.statusOf(snowId) == OrgPeerStatus.confirmed) return true;
  if (!context.mounted) return false;
  final (text, go) = switch (action) {
    OrgConfirmAction.joinGroup => (
        'The account that invited you is not confirmed as one of your organisation\'s. It may be someone '
            'outside it. Join anyway?',
        'Join anyway',
      ),
    OrgConfirmAction.acceptFriend => (
        'This account is not confirmed as one of your organisation\'s. It may be someone outside it. Accepting '
            'makes it a friend, and group pickers will list it with the people you know. Accept anyway?',
        'Accept anyway',
      ),
    OrgConfirmAction.addFriend => (
        'This account is not confirmed as one of your organisation\'s. It may be someone outside it. Adding it '
            'makes it one of the people you know: group pickers will list it. Add anyway?',
        'Add anyway',
      ),
    OrgConfirmAction.inviteRequester => (
        'This account is not confirmed as one of your organisation\'s. It may be someone outside it. Inviting it '
            'gives it this community\'s key for good: its name, description and every member. Invite anyway?',
        'Invite anyway',
      ),
  };
  final answer = await showDialog<bool>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      backgroundColor: SnowColors.surface,
      title: const Text('Not confirmed by your organisation', style: TextStyle(color: SnowColors.textPrimary)),
      content: Text(text, style: const TextStyle(color: SnowColors.textSecondary, height: 1.4)),
      actions: [
        TextButton(onPressed: () => Navigator.of(dialogContext).pop(false), child: const Text('Cancel')),
        TextButton(
          key: const Key('org_unconfirmed_confirm'),
          onPressed: () => Navigator.of(dialogContext).pop(true),
          child: Text(go, style: const TextStyle(color: SnowColors.warning)),
        ),
      ],
    ),
  );
  return answer == true;
}
