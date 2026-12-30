/// @file        sealed_trusted_keys.dart
/// @description The Sealed Sender server verification keys this build trusts, from its server profile.
///              A sender certificate is accepted only when one of them signed it; a key the
///              server hands out at run time is never used (2026-11-10 report, SC-06 / A-3) —
///              a compromised server could otherwise sign certificates for any account.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-11-22
/// @lastUpdated 2026-12-24 (comment: who prints the production key). Earlier 2026-12-23 (comment: where the development key is made). Earlier 2026-12-09 (the keys come from the server profile — stage 3-1; SEALED_SERVER_KEYS, a comma-separated
///              list). Earlier 2026-11-30 (comment: the production key is printed by the server script, not served by a route). Earlier 2026-11-22
///
/// @functions
///  - sealedTrustedServerKeysOf(profile): the keys a server profile pins, or null
///  - sealedTrustedServerKeys: the keys of the server this build talks to
///
/// Notes:
///  - dev: the development server derives its key from a fixed public label
///    (server/src/security/sealedSigningKey.ts DEV_SEALED_KEY_LABEL),
///    so it is the same on every machine and survives a restart; the server
///    refuses it in production. A server test pins the same value.
///  - prod (profiles/prod.json): the production key, rotated 2026-11-22. No route serves it (GET
///    /auth/server-key is gone since 2026-11-30); the operator prints it with
///    server/src/scripts/appKeys.ts.
///  - Rotation, with no change to the certificate format: (1) release an app
///    whose list holds the current AND the next key; (2) give users time to
///    update; (3) switch the server to the next key; (4) drop the old key in a
///    later release. A certificate signed by any key of the list is accepted.
///  - Pure Dart (no Flutter, no packages).
library;

import 'dart:typed_data';

import '../config/server_profile.dart';

/// The Ed25519 public keys [profile] trusts to sign sender certificates, or null when it pins none (Sealed
/// Sender — and with it 1:1 messaging — cannot run).
List<Uint8List>? sealedTrustedServerKeysOf(ServerProfile profile) =>
    profile.sealedServerKeys.isEmpty ? null : profile.sealedServerKeys;

/// The keys of the server this build talks to (its server profile), or null.
final List<Uint8List>? sealedTrustedServerKeys = sealedTrustedServerKeysOf(activeServerProfile);
