/// @file        org_status.dart
/// @description How an organisation build shows whether an account is one of the organisation's (design
///              2026-12-08 §6.4, stage 4): "Organisation" when its organisation account proof verified for the account
///              key this device confirmed with the keys in force, "Not confirmed" otherwise. Nothing on a public build.
///              Never a name — the proof carries none (§0-2).
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-09
/// @lastUpdated 2026-12-09
///
/// @functions
///  - orgPeerStatusProvider: an account's status, followed as proofs arrive and the organisation keys move
///  - OrgStatusBadge: a small mark (member rows, invite tiles, the incoming call screen)
///  - OrgStatusBar: the slim bar of a 1:1 chat
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart' show orgProofServiceProvider;
import '../../core/org/org_proof_service.dart';
import '../../shared/constants/colors.dart';

/// The status of [snowId]: null on a public build.
final orgPeerStatusProvider = StreamProvider.autoDispose.family<OrgPeerStatus?, String>((ref, snowId) async* {
  final service = ref.watch(orgProofServiceProvider);
  yield await service.statusOf(snowId);
  await for (final changed in service.changes) {
    if (changed.isEmpty || changed == snowId) yield await service.statusOf(snowId);
  }
});

/// A small mark: a check and "Organisation", or a warning and "Not confirmed". [onDark]: light text for the call
/// screen.
class OrgStatusBadge extends ConsumerWidget {
  final String snowId;
  final bool onDark;
  const OrgStatusBadge({super.key, required this.snowId, this.onDark = false});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final status = ref.watch(orgPeerStatusProvider(snowId)).valueOrNull;
    if (status == null) return const SizedBox.shrink();
    final confirmed = status == OrgPeerStatus.confirmed;
    final color = confirmed ? SnowColors.primary : SnowColors.warning;
    return Row(
      key: Key(confirmed ? 'org_status_confirmed' : 'org_status_not_confirmed'),
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(confirmed ? Icons.verified_rounded : Icons.gpp_maybe_outlined, size: 14, color: color),
        const SizedBox(width: 4),
        Text(
          confirmed ? 'Organisation' : 'Not confirmed by your organisation',
          style: TextStyle(fontSize: 12, color: onDark ? Colors.white70 : color),
        ),
      ],
    );
  }
}

/// The bar under the header of a 1:1 chat: a quiet line for an account of the organisation, a warning for one that
/// is not confirmed.
class OrgStatusBar extends ConsumerWidget {
  final String snowId;
  const OrgStatusBar({super.key, required this.snowId});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final status = ref.watch(orgPeerStatusProvider(snowId)).valueOrNull;
    if (status == null) return const SizedBox.shrink();
    final confirmed = status == OrgPeerStatus.confirmed;
    final color = confirmed ? SnowColors.primary : SnowColors.warning;
    return Container(
      key: Key(confirmed ? 'org_bar_confirmed' : 'org_bar_not_confirmed'),
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
      color: color.withValues(alpha: 0.12),
      child: Row(
        children: [
          Icon(confirmed ? Icons.verified_rounded : Icons.gpp_maybe_outlined, size: 16, color: color),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              confirmed
                  ? 'An account of your organisation'
                  : 'Not confirmed as an account of your organisation — it may be someone outside it',
              style: TextStyle(fontSize: 12.5, color: color),
            ),
          ),
        ],
      ),
    );
  }
}
