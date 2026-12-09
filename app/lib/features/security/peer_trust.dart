/// @file        peer_trust.dart
/// @description Where this user stands with a peer's identity, for every screen that names a 1:1
///              peer (design 2026-12-07-peer-trust-shield): a green shield — the safety number was
///              verified; a grey one — not verified yet; a red one — a key for this account was
///              refused (a device key the account did not sign, or none) and the user has not read
///              the warning yet. The shield opens the safety number screen, which explains a
///              warning first. Who someone is, is their key, not their name.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-07
/// @lastUpdated 2026-12-09 (F-23: only a verification of the current safety number version counts). Earlier 2026-12-07 (three states — PeerTrust, peerTrustMapProvider, TrustShield — replace the green-only
///              VerifiedMark / peerVerifiedProvider of the nickname design §5)
///
/// @functions
///  - PeerTrust / peerTrustOf(row): the state of a peer from its IdentityVerifications row
///  - peerTrustMapProvider: every peer's state from one query, as it changes
///  - peerTrustProvider: one peer's state (grey while unknown)
///  - TrustShield: the shield of a state; a tap opens the safety number screen
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../app/providers.dart' show identityVerificationDaoProvider;
import '../../core/storage/daos/identity_verification_dao.dart' show IdentityVerificationDao;
import '../../core/storage/database.dart' show IdentityVerification;
import '../../shared/constants/colors.dart';

/// Where this user stands with a peer's identity.
enum PeerTrust {
  /// The safety number was verified (and no warning is open).
  verified,

  /// Not verified yet (or nothing recorded).
  unverified,

  /// A key for this account was refused and the user has not read the
  /// warning yet. Comes before [verified]: the verified mark stays under it.
  warning,
}

/// The state of a peer from its IdentityVerifications [row] (null: none).
///
/// F-23 (R-08): a verification counts only when it was made over the current
/// safety number algorithm ([IdentityVerificationDao.currentVersion]) — a
/// number of an older version no longer names the same keys.
PeerTrust peerTrustOf(IdentityVerification? row) {
  if (row == null) return PeerTrust.unverified;
  if (row.lastChangedAt != null) return PeerTrust.warning;
  final current = row.algorithmVersion >= IdentityVerificationDao.currentVersion;
  return row.verified && current ? PeerTrust.verified : PeerTrust.unverified;
}

/// Every peer with a row, and its state, as the table changes.
final peerTrustMapProvider = StreamProvider<Map<String, PeerTrust>>((ref) => ref
    .watch(identityVerificationDaoProvider)
    .watchAll()
    .map((rows) => {for (final r in rows) r.peerSnowchatId: peerTrustOf(r)}));

/// The state of [peer] (unverified while the table is being read).
final peerTrustProvider = Provider.family<PeerTrust, String>((ref, peer) =>
    ref.watch(peerTrustMapProvider).value?[peer] ?? PeerTrust.unverified);

/// The shield of [peer]'s state. A tap opens the safety number screen
/// (explaining a warning first); [name] is the name that screen shows.
class TrustShield extends ConsumerWidget {
  final String peer;
  final String name;
  final double size;

  const TrustShield({
    super.key,
    required this.peer,
    required this.name,
    this.size = 16,
  });

  static IconData iconOf(PeerTrust trust) => switch (trust) {
        PeerTrust.verified => Icons.verified_user_rounded,
        PeerTrust.unverified => Icons.shield_outlined,
        PeerTrust.warning => Icons.gpp_bad_rounded,
      };

  static Color colorOf(PeerTrust trust) => switch (trust) {
        PeerTrust.verified => SnowColors.primary,
        PeerTrust.unverified => SnowColors.textTertiary,
        PeerTrust.warning => SnowColors.error,
      };

  static String labelOf(PeerTrust trust) => switch (trust) {
        PeerTrust.verified => 'Safety number verified',
        PeerTrust.unverified => 'Safety number not verified',
        PeerTrust.warning => 'Warning: a key for this account was refused',
      };

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final trust = ref.watch(peerTrustProvider(peer));
    return Semantics(
      button: true,
      label: labelOf(trust),
      child: InkResponse(
        key: ValueKey('trust-shield:$peer'),
        radius: 18,
        onTap: () => context.push(
            '/safety/$peer?name=${Uri.encodeQueryComponent(name)}'),
        child: SizedBox(
          width: 32,
          height: 32,
          child: Center(
            child: Icon(iconOf(trust), size: size, color: colorOf(trust)),
          ),
        ),
      ),
    );
  }
}
