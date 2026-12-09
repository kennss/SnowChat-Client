/// @file        org_key_state.dart
/// @description The organisation's key state on this device (design 2026-12-08 §6.8, stage 3-5): the keys pinned in
///              the build with the signed key statements the server hands out applied in order — OrgRotate (the old
///              and the new key sign) and OrgRevoke (the recovery key signs). The same rules as the server's
///              org/orgKeyState.ts, over the same vectors. A revocation applied here stays, whatever the server says
///              later.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-09
/// @lastUpdated 2026-12-09
///
/// @functions
///  - OrgKeyPins.ofProfile(): the organisation keys pinned in this build (null on a public build)
///  - OrgKeyState: seq, active and revoked keys (hex); initial(pins), toJson / fromJson
///  - parseOrgKeyStatement(): a rotate (258 bytes) or a revoke (202 bytes), or null
///  - applyOrgKeyStatement(): the next state, or null when the statement does not apply
///  - OrgKeyStateStore: the state in secure storage (load / save)
///  - refreshOrgKeyState(): fetch GET /org/keys?after=<seq>, apply in order, save — stops at the first statement
///    that does not apply
///
/// Notes:
///  - Only seq = current + 1 applies. rotate: old active, new pinned in reserve and not revoked, both signatures.
///    revoke: recovery signature, revoked active or reserve and not revoked yet, new reserve or active, not revoked,
///    not the revoked one — revoked leaves the active keys for good, new joins them.
///  - Nothing here logs keys.
library;

import 'dart:convert';
import 'dart:typed_data';

import '../config/server_profile.dart';
import '../crypto/ed25519_strict.dart';
import '../storage/secure_storage.dart';
import 'org_formats.dart';

String _hex(Uint8List b) => b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();
Uint8List _unhex(String h) =>
    Uint8List.fromList([for (var i = 0; i < h.length; i += 2) int.parse(h.substring(i, i + 2), radix: 16)]);

class OrgKeyPins {
  final Uint8List orgId;
  final List<Uint8List> active;
  final List<Uint8List> reserve;
  final Uint8List recovery;

  const OrgKeyPins({required this.orgId, required this.active, required this.reserve, required this.recovery});

  static OrgKeyPins? ofProfile(ServerProfile p) => p.isOrganisation && p.orgRecoveryKey != null
      ? OrgKeyPins(orgId: orgIdOf(p.orgKeys.first), active: p.orgKeys, reserve: p.orgReserveKeys, recovery: p.orgRecoveryKey!)
      : null;
}

class OrgKeyState {
  final int seq;
  final List<String> active;
  final List<String> revoked;

  const OrgKeyState({required this.seq, required this.active, required this.revoked});

  factory OrgKeyState.initial(OrgKeyPins pins) =>
      OrgKeyState(seq: 0, active: [for (final k in pins.active) _hex(k)], revoked: const []);

  List<Uint8List> get activeKeys => [for (final h in active) _unhex(h)];

  Map<String, Object> toJson() => {'seq': seq, 'active': active, 'revoked': revoked};

  static OrgKeyState? fromJson(Object? json) {
    if (json is! Map) return null;
    final seq = json['seq'];
    final active = json['active'];
    final revoked = json['revoked'];
    if (seq is! int || active is! List || revoked is! List) return null;
    return OrgKeyState(seq: seq, active: active.whereType<String>().toList(), revoked: revoked.whereType<String>().toList());
  }
}

/// A parsed key statement.
sealed class OrgKeyStatement {
  final Uint8List message;
  final Uint8List orgId;
  final int seq;
  const OrgKeyStatement(this.message, this.orgId, this.seq);
}

class OrgRotateStatement extends OrgKeyStatement {
  final Uint8List oldPub;
  final Uint8List newPub;
  final Uint8List sigOld;
  final Uint8List sigNew;
  const OrgRotateStatement(super.message, super.orgId, super.seq, this.oldPub, this.newPub, this.sigOld, this.sigNew);
}

class OrgRevokeStatement extends OrgKeyStatement {
  final Uint8List revokedPub;
  final Uint8List newPub;
  final int compromisedSinceMs;
  final Uint8List sig;
  const OrgRevokeStatement(super.message, super.orgId, super.seq, this.revokedPub, this.newPub, this.compromisedSinceMs, this.sig);
}

bool _header(Uint8List m, String label) {
  if (m[0] != 0xff) return false;
  final l = ascii.encode(label);
  for (var i = 0; i < l.length; i++) {
    if (m[1 + i] != l[i]) return false;
  }
  return true;
}

int _u32(Uint8List b, int o) => ByteData.sublistView(b, o, o + 4).getUint32(0);
int? _u64(Uint8List b, int o) {
  final hi = ByteData.sublistView(b, o, o + 4).getUint32(0);
  final lo = ByteData.sublistView(b, o + 4, o + 8).getUint32(0);
  if (hi > 0x1FFFFF) return null; // beyond 2^53
  return hi * 0x100000000 + lo;
}

OrgKeyStatement? parseOrgKeyStatement(Uint8List b) {
  if (b.length == 130 + 128) {
    final m = Uint8List.sublistView(b, 0, 130);
    const label = 'SnowChat_OrgRotate_v1';
    if (!_header(m, label)) return null;
    var o = 1 + label.length;
    final orgId = Uint8List.fromList(m.sublist(o, o + 32));
    final seq = _u32(m, o + 32);
    final oldPub = Uint8List.fromList(m.sublist(o + 36, o + 68));
    final newPub = Uint8List.fromList(m.sublist(o + 68, o + 100));
    if (_u64(m, o + 100) == null) return null;
    return OrgRotateStatement(Uint8List.fromList(m), orgId, seq, oldPub, newPub,
        Uint8List.fromList(b.sublist(130, 194)), Uint8List.fromList(b.sublist(194)));
  }
  if (b.length == 138 + 64) {
    final m = Uint8List.sublistView(b, 0, 138);
    const label = 'SnowChat_OrgRevoke_v1';
    if (!_header(m, label)) return null;
    final o = 1 + label.length;
    final orgId = Uint8List.fromList(m.sublist(o, o + 32));
    final seq = _u32(m, o + 32);
    final revokedPub = Uint8List.fromList(m.sublist(o + 36, o + 68));
    final newPub = Uint8List.fromList(m.sublist(o + 68, o + 100));
    final since = _u64(m, o + 100);
    if (since == null || _u64(m, o + 108) == null) return null;
    return OrgRevokeStatement(Uint8List.fromList(m), orgId, seq, revokedPub, newPub, since, Uint8List.fromList(b.sublist(138)));
  }
  return null;
}

bool _same(Uint8List a, Uint8List b) {
  if (a.length != b.length) return false;
  var d = 0;
  for (var i = 0; i < a.length; i++) {
    d |= a[i] ^ b[i];
  }
  return d == 0;
}

/// The state after [s], or null when it does not apply.
OrgKeyState? applyOrgKeyStatement(OrgKeyState state, OrgKeyPins pins, OrgKeyStatement s) {
  if (!_same(s.orgId, pins.orgId) || s.seq != state.seq + 1) return null;
  final reserve = {for (final k in pins.reserve) _hex(k)};
  final active = {...state.active};
  final revoked = {...state.revoked};
  switch (s) {
    case OrgRotateStatement():
      final oldH = _hex(s.oldPub);
      final newH = _hex(s.newPub);
      if (!active.contains(oldH) || !reserve.contains(newH) || revoked.contains(newH)) return null;
      if (!verifyEd25519Strict(s.oldPub, s.message, s.sigOld) || !verifyEd25519Strict(s.newPub, s.message, s.sigNew)) {
        return null;
      }
      active.add(newH);
    case OrgRevokeStatement():
      final revH = _hex(s.revokedPub);
      final newH = _hex(s.newPub);
      if (!(active.contains(revH) || reserve.contains(revH)) || revoked.contains(revH)) return null;
      if (!(reserve.contains(newH) || active.contains(newH)) || revoked.contains(newH) || newH == revH) return null;
      if (!verifyEd25519Strict(pins.recovery, s.message, s.sig)) return null;
      active.remove(revH);
      revoked.add(revH);
      active.add(newH);
  }
  return OrgKeyState(seq: s.seq, active: active.toList(), revoked: revoked.toList());
}

/// The key state in secure storage, for one organisation.
class OrgKeyStateStore {
  static const String _key = 'org_key_state';
  final SecureStorageService _storage;
  OrgKeyStateStore(this._storage);

  Future<OrgKeyState> load(OrgKeyPins pins) async {
    final raw = await _storage.read(_key);
    if (raw == null) return OrgKeyState.initial(pins);
    try {
      final json = jsonDecode(raw) as Map<String, dynamic>;
      if (json['orgId'] != _hex(pins.orgId)) return OrgKeyState.initial(pins);
      return OrgKeyState.fromJson(json) ?? OrgKeyState.initial(pins);
    } on Object {
      return OrgKeyState.initial(pins);
    }
  }

  Future<void> save(OrgKeyPins pins, OrgKeyState state) =>
      _storage.write(_key, jsonEncode({...state.toJson(), 'orgId': _hex(pins.orgId)}));
}

/// Fetch the statements after the stored seq — [fetch] returns the base64 statements after a seq — and apply them in
/// order; save. Stops at the first that does not apply (the state stays where it was). Network failures propagate.
Future<OrgKeyState> refreshOrgKeyState({
  required OrgKeyPins pins,
  required OrgKeyStateStore store,
  required Future<List<String>> Function(int after) fetch,
}) async {
  var state = await store.load(pins);
  for (;;) {
    final batch = await fetch(state.seq);
    if (batch.isEmpty) break;
    var moved = false;
    for (final text in batch) {
      final s = parseOrgKeyStatement(base64Decode(text));
      final next = s == null ? null : applyOrgKeyStatement(state, pins, s);
      if (next == null) {
        await store.save(pins, state);
        return state;
      }
      state = next;
      moved = true;
    }
    await store.save(pins, state);
    if (!moved || batch.length < 100) break;
  }
  return state;
}
