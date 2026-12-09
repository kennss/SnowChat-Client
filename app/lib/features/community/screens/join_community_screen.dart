/// @file        join_community_screen.dart
/// @description What a community request link asks (design 2026-12-08-enterprise-admin-hidden-communities §3.5)
///              and sending the request: until when it holds, whether the admins approve first, and the
///              accounts the request goes to — shown before anything is sent, because this device cannot check
///              the link (it has no key of the community) and whoever passed it on could have put other accounts
///              there. The request goes to each of them as a sealed 1:1 control (roster_join_request) with this
///              account's name certificate; an invite comes back on the Communities tab.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-08
/// @lastUpdated 2026-12-08
///
/// @functions
///  - JoinCommunityScreen: the screen ([linkText]: the link as base64url)
///  - _send(): queue the request for every admin of the link (DirectOutbox.enqueueControl)
///
/// Notes:
///  - The request shows this account to the admins named; nothing else learns of it (the server relays a
///    sealed message).
///  - Nothing here logs: the link names accounts.
library;

import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../app/providers.dart';
import '../../../core/group_v2/gv2_member_check.dart' show gv2SnowIdOfAccountId;
import '../../../core/group_v2/gv2_roster_link.dart';
import '../../../shared/constants/colors.dart';
import '../../../shared/constants/sizes.dart';
import '../../../shared/widgets/snow_avatar.dart';
import '../../group/providers/gv2_group_provider.dart';

class JoinCommunityScreen extends ConsumerStatefulWidget {
  final String linkText;

  const JoinCommunityScreen({super.key, required this.linkText});

  @override
  ConsumerState<JoinCommunityScreen> createState() => _JoinCommunityScreenState();
}

class _JoinCommunityScreenState extends ConsumerState<JoinCommunityScreen> {
  bool _sending = false;
  bool _sent = false;

  /// The admins the request goes to: every account the link names but this one.
  List<String> _admins(Gv2RosterLinkSealed link) {
    final me = ref.read(currentSnowIdProvider);
    return [
      for (final id in link.header.adminAccountIds)
        if (gv2SnowIdOfAccountId(id) != me) gv2SnowIdOfAccountId(id),
    ];
  }

  Future<void> _send(Uint8List link, List<String> admins) async {
    if (_sending || admins.isEmpty) return;
    setState(() => _sending = true);
    try {
      final outbox = ref.read(directOutboxProvider);
      for (final admin in admins) {
        await outbox.enqueueControl(peer: admin, inner: gv2JoinRequestInner(link), nameCert: true);
      }
      if (mounted) setState(() => _sent = true);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('The request could not be queued. Try again.'),
          backgroundColor: SnowColors.error,
        ));
      }
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final bytes = gv2RosterLinkFromText(widget.linkText);
    final link = bytes == null ? null : gv2ParseRosterLink(bytes);
    return Scaffold(
      backgroundColor: SnowColors.background,
      appBar: AppBar(
        leading: IconButton(icon: const Icon(Icons.close_rounded), onPressed: () => context.pop()),
        title: const Text('Join a community'),
      ),
      body: link == null || bytes == null
          ? const _Note('This is not a community link SnowChat can read.')
          : _body(bytes, link),
    );
  }

  Widget _body(Uint8List bytes, Gv2RosterLinkSealed link) {
    final known = ref.watch(gv2KnownNamesProvider);
    final admins = _admins(link);
    final expires = DateTime.fromMillisecondsSinceEpoch(link.header.expiresAtMs);
    final expired = expires.isBefore(DateTime.now());
    final automatic = link.header.mode == Gv2LinkMode.automatic;
    if (admins.isEmpty) return const _Note('You made this link: it asks you.');
    return ListView(
      padding: const EdgeInsets.all(SnowSizes.md),
      children: [
        Text(
          expired
              ? 'This link has expired. Ask for a new one.'
              : automatic
                  ? 'An admin\'s app invites you as soon as it gets your request.'
                  : 'An admin decides on your request.',
          style: TextStyle(color: expired ? SnowColors.error : SnowColors.textPrimary, fontSize: 15),
        ),
        const SizedBox(height: SnowSizes.xs),
        Text(
          'Valid until ${expires.year}-${_two(expires.month)}-${_two(expires.day)} '
          '${_two(expires.hour)}:${_two(expires.minute)}',
          style: const TextStyle(color: SnowColors.textTertiary, fontSize: 13),
        ),
        const SizedBox(height: SnowSizes.lg),
        const Text(
          'Your request goes to these accounts',
          style: TextStyle(color: SnowColors.textTertiary, fontSize: 13, fontWeight: FontWeight.w600),
        ),
        for (final admin in admins)
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: SnowAvatar(snowId: admin, size: SnowSizes.avatarMd, displayName: known[admin]),
            title: Text(known[admin] ?? 'Not in your contacts',
                style: TextStyle(color: known[admin] == null ? SnowColors.textTertiary : SnowColors.textPrimary)),
            subtitle: Text(shortSnowId(admin), style: const TextStyle(color: SnowColors.textTertiary, fontSize: 12)),
          ),
        const SizedBox(height: SnowSizes.sm),
        const Text(
          'SnowChat cannot check this link before you ask: only the community\'s admins can. Send it only if '
          'you trust where it came from — your request shows your account to the accounts above.',
          style: TextStyle(color: SnowColors.textSecondary, fontSize: 13),
        ),
        const SizedBox(height: SnowSizes.lg),
        if (_sent)
          const Text(
            'Request sent. An invite will appear on the Communities tab.',
            style: TextStyle(color: SnowColors.primary, fontSize: 14),
          )
        else
          FilledButton(
            onPressed: expired || _sending ? null : () => _send(bytes, admins),
            child: Text(_sending ? 'Sending…' : 'Send request'),
          ),
      ],
    );
  }

  static String _two(int n) => n.toString().padLeft(2, '0');
}

class _Note extends StatelessWidget {
  final String text;
  const _Note(this.text);

  @override
  Widget build(BuildContext context) => Center(
        child: Padding(
          padding: const EdgeInsets.all(SnowSizes.lg),
          child: Text(text, textAlign: TextAlign.center, style: const TextStyle(color: SnowColors.textTertiary)),
        ),
      );
}
