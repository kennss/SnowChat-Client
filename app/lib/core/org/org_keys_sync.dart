/// @file        org_keys_sync.dart
/// @description Keeps this device's organisation key state current (design 2026-12-08 §6.8, stage 3-5): fetches the
///              key statements the server has after the stored one and applies them (org_key_state.dart); once signed
///              in, when the stored organisation account proof no longer verifies with the keys in force (its key was
///              revoked), fetches this account's carry-over proofs and keeps one that verifies.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-09
/// @lastUpdated 2026-12-09
///
/// @functions
///  - syncOrgKeys(api, storage, {accountPub}): refresh the key state; with [accountPub] (signed in) also the proof —
///    true when the proof was replaced
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';

import '../config/server_profile.dart';
import '../network/api_client.dart';
import '../network/api_endpoints.dart';
import '../storage/secure_storage.dart';
import 'org_enrollment.dart';
import 'org_formats.dart';
import 'org_key_state.dart';

/// Nothing on a public build. Network failures propagate to the caller (who decides whether that matters). True
/// when this account's own proof was replaced by a carry-over proof — the caller has it sent to every peer again.
Future<bool> syncOrgKeys(ApiClient api, SecureStorageService storage, {Uint8List? accountPub}) async {
  final pins = OrgKeyPins.ofProfile(activeServerProfile);
  if (pins == null) return false;
  final state = await refreshOrgKeyState(
    pins: pins,
    store: OrgKeyStateStore(storage),
    fetch: (after) async {
      final res = await api.get<dynamic>(ApiEndpoints.orgKeys, queryParameters: {'after': after});
      final list = (res.data as Map)['statements'];
      return list is List ? list.whereType<String>().toList() : const [];
    },
  );
  debugPrint('[OrgKeys] key statements applied: ${state.seq}');
  if (accountPub == null) return false;
  final enrollment = OrgEnrollmentStore(storage);
  final proof = await enrollment.accountProof();
  final keys = state.activeKeys;
  if (proof != null &&
      verifyOrgAccountProof(proof: proof, orgId: pins.orgId, accountPub: accountPub, activeOrgKeys: keys)) {
    return false;
  }
  final res = await api.get<dynamic>(ApiEndpoints.orgCarryOverMine);
  final proofs = (res.data as Map)['proofs'];
  if (proofs is! List) return false;
  for (final p in proofs) {
    if (p is! Map || p['proof'] is! String) continue;
    final parsed = OrgAccountProof.parse(base64Decode(p['proof'] as String));
    if (parsed != null &&
        verifyOrgAccountProof(proof: parsed, orgId: pins.orgId, accountPub: accountPub, activeOrgKeys: keys)) {
      await enrollment.replaceAccountProof(parsed);
      debugPrint('[OrgKeys] account proof carried over');
      return true;
    }
  }
  return false;
}
