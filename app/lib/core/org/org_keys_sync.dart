/// @file        org_keys_sync.dart
/// @description Keeps this device's organisation key state current (design 2026-12-08 §6.8, stage 3-5; R-03 — design
///              2026-12-10-r02-r03-org-key-state-proofs, F-03): fetches the organisation's key statements and keeps the
///              ones it accepts (org_key_state.dart); once signed in, when the stored organisation account proof no
///              longer verifies with the keys in force (its key was revoked), fetches this account's carry-over proofs
///              and keeps one that verifies. OrgKeysRefresher runs it beyond the cold start: on resume, on every
///              socket (re)connect and when a proof another account sent does not verify.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-09
/// @lastUpdated 2026-12-11 (R-03: syncOrgKeys() says whether the keys in force moved; OrgKeysRefresher — one refresh at a
///              time, a start forces one, resume / reconnect at most every [orgKeysRefreshInterval], a failed proof at
///              most every [orgKeysProofRefreshInterval])
///
/// @functions
///  - syncOrgKeys(api, storage, {accountPub}): refresh the key state; with [accountPub] (signed in) also the proof —
///    whether the keys in force moved and whether this account's proof was replaced
///  - OrgKeysRefresher.refresh({force}) / forProof(): run it, single flight and throttled
library;

import 'dart:async';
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

/// The least time between two refreshes for a resume or a reconnect.
const Duration orgKeysRefreshInterval = Duration(minutes: 5);

/// The least time between two refreshes a proof that does not verify asks for.
const Duration orgKeysProofRefreshInterval = Duration(minutes: 1);

/// Nothing on a public build. Network failures propagate to the caller (who decides whether that matters).
/// [keysChanged]: the keys in force or the revoked keys moved. [proofReplaced]: this account's own proof was
/// replaced by a carry-over proof — the caller has it sent to every peer again.
Future<({bool keysChanged, bool proofReplaced})> syncOrgKeys(ApiClient api, SecureStorageService storage,
    {Uint8List? accountPub}) async {
  final pins = OrgKeyPins.ofProfile(activeServerProfile);
  if (pins == null) return (keysChanged: false, proofReplaced: false);
  final (:state, :changed) = await refreshOrgKeyState(
    pins: pins,
    store: OrgKeyStateStore(storage),
    fetch: (after) async {
      final res = await api.get<dynamic>(ApiEndpoints.orgKeys, queryParameters: {'after': after});
      final list = (res.data as Map)['statements'];
      return list is List ? list.whereType<String>().toList() : const [];
    },
  );
  debugPrint('[OrgKeys] key statements kept: ${state.seq}');
  if (accountPub == null) return (keysChanged: changed, proofReplaced: false);
  final enrollment = OrgEnrollmentStore(storage);
  final proof = await enrollment.accountProof();
  final keys = state.activeKeys;
  if (proof != null &&
      verifyOrgAccountProof(proof: proof, orgId: pins.orgId, accountPub: accountPub, activeOrgKeys: keys)) {
    return (keysChanged: changed, proofReplaced: false);
  }
  final res = await api.get<dynamic>(ApiEndpoints.orgCarryOverMine);
  final proofs = (res.data as Map)['proofs'];
  if (proofs is! List) return (keysChanged: changed, proofReplaced: false);
  for (final p in proofs) {
    if (p is! Map || p['proof'] is! String) continue;
    final parsed = OrgAccountProof.parse(base64Decode(p['proof'] as String));
    if (parsed != null &&
        verifyOrgAccountProof(proof: parsed, orgId: pins.orgId, accountPub: accountPub, activeOrgKeys: keys)) {
      await enrollment.replaceAccountProof(parsed);
      debugPrint('[OrgKeys] account proof carried over');
      return (keysChanged: changed, proofReplaced: true);
    }
  }
  return (keysChanged: changed, proofReplaced: false);
}

/// Runs [sync] (syncOrgKeys for the signed-in account) one at a time and not too often: [refresh] for a start
/// (force), a resume or a reconnect, [forProof] when a proof another account sent does not verify. Only a refresh
/// that succeeded counts against the intervals. After one that moved the keys in force, [onKeysChanged] (every
/// status is judged again); after one that replaced this account's proof, [onOwnProofReplaced]. Never throws.
class OrgKeysRefresher {
  OrgKeysRefresher({
    required Future<({bool keysChanged, bool proofReplaced})> Function() sync,
    required void Function() onKeysChanged,
    required void Function() onOwnProofReplaced,
    DateTime Function()? now,
  })  : _sync = sync,
        _onKeysChanged = onKeysChanged,
        _onOwnProofReplaced = onOwnProofReplaced,
        _now = now ?? DateTime.now;

  final Future<({bool keysChanged, bool proofReplaced})> Function() _sync;
  final void Function() _onKeysChanged;
  final void Function() _onOwnProofReplaced;
  final DateTime Function() _now;

  Future<void>? _running;
  DateTime? _lastDone;

  /// A start ([force]), a resume or a reconnect.
  Future<void> refresh({bool force = false}) => _run(force ? null : orgKeysRefreshInterval);

  /// A proof another account sent does not verify with the keys in force.
  Future<void> forProof() => _run(orgKeysProofRefreshInterval);

  Future<void> _run(Duration? interval) {
    final running = _running;
    if (running != null) return running;
    final last = _lastDone;
    if (interval != null && last != null && _now().difference(last) < interval) return Future<void>.value();
    final run = _once();
    _running = run;
    return run.whenComplete(() => _running = null);
  }

  Future<void> _once() async {
    try {
      final result = await _sync();
      _lastDone = _now();
      if (result.keysChanged) _onKeysChanged();
      if (result.proofReplaced) _onOwnProofReplaced();
    } on Object catch (e) {
      debugPrint('[OrgKeys] organisation keys not refreshed: ${e.runtimeType}');
    }
  }
}
