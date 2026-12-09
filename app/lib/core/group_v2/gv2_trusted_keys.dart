/// @file        gv2_trusted_keys.dart
/// @description Group protocol v2 — the server keys this build trusts, from
///              its server profile (core/config/server_profile.dart): the zkgroup server public params and the
///              Ed25519 key that signs the head of every accepted change log
///              entry. They are part of the build, as Signal ships its
///              zkgroup params, so a server cannot hand one account other
///              keys than everyone else gets (with other zk params it could
///              tell that account's presentations apart; with another log
///              key it could show that account another log and leave no
///              evidence). What the server publishes at GET /zk/params is
///              only compared with these (gv2_credentials.dart).
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-11-20
/// @lastUpdated 2026-12-09 (the keys come from the server profile — stage 3-1; the dev and prod keys moved to
///              server_profile.dart and profiles/prod.json). Earlier 2026-11-22 (the release gate is tool/require_server_keys.dart). Earlier 2026-11-22 (prod keys pinned — generated on the production host for the beta
///              reset, build 1000). Earlier 2026-11-20 (gv2GroupsAvailable: whether groups can run in this build at all — the
///              group entry points are hidden without it)
///
/// @functions
///  - Gv2TrustedServerKeys: the two public keys
///  - gv2TrustedServerKeysOf(profile): the keys a server profile pins, or null
///    (group protocol v2 then does not run)
///  - gv2TrustedServerKeys: the keys of the server this build talks to
///  - gv2GroupsAvailable: whether this build trusts server keys at all (else
///    groups never run here and their entry points are hidden)
///
/// Notes:
///  - dev: the development server derives both keys from fixed public labels
///    (server/src/services/ZkServerKeys.ts), so they are the same on every
///    machine and survive a restart. They are public by construction and the
///    server refuses them in production. A server test pins their hash; when
///    a libsignal upgrade changes the derivation, both change together.
///  - prod: generated once on the production host for the beta reset
///    (2026-11-22; ZK_SERVER_SECRET_PARAMS, GV2_LOG_SIGNING_KEY in its
///    environment, never off the host); profiles/prod.json holds the public
///    halves GET /api/v2/zk/params returns there.
///  - Changing these keys is an app release: credentials and endorsements
///    issued under the old ones are erased when the new build first runs
///    (Gv2Store.saveServerKeys), and every group's title still commits to the
///    keys it was created under until an admin renames it.
library;

import 'dart:typed_data';

import '../config/server_profile.dart';

class Gv2TrustedServerKeys {
  /// ServerPublicParams.serialize() of the server's zkgroup params.
  final Uint8List serverPublicParams;

  /// The 32-byte Ed25519 public key that verifies the server's head
  /// signatures.
  final Uint8List headPublicKey;

  const Gv2TrustedServerKeys({
    required this.serverPublicParams,
    required this.headPublicKey,
  });
}

/// The keys [profile] pins, or null when it pins none (group protocol v2 then does not run).
Gv2TrustedServerKeys? gv2TrustedServerKeysOf(ServerProfile profile) {
  final params = profile.gv2ServerPublicParams;
  final head = profile.gv2HeadPublicKey;
  if (params == null || head == null) return null;
  return Gv2TrustedServerKeys(serverPublicParams: params, headPublicKey: head);
}

/// The keys of the server this build talks to (its server profile), or null.
final Gv2TrustedServerKeys? gv2TrustedServerKeys = gv2TrustedServerKeysOf(activeServerProfile);

/// Whether groups can run in this build at all: it pins the server keys of
/// the server it talks to. Without them the group entry points (create
/// a group, the group message retention setting) are hidden — never shown as
/// "not ready" forever. A release build cannot lack them
/// (tool/require_release_profile.dart).
bool get gv2GroupsAvailable => gv2TrustedServerKeys != null;
