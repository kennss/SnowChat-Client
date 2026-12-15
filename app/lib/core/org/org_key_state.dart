/// @file        org_key_state.dart
/// @description The organisation's key state on this device (design 2026-12-08 §6.8, stage 3-5; R-02 — design
///              2026-12-10-r02-r03-org-key-state-proofs §0): the keys pinned in this build (ORG_ID, active, reserve,
///              revoked, recovery) and the signed key statements the server hands out — OrgRotate (the old and the
///              new key sign) and OrgRevoke (the recovery key signs). The statements this device accepted are kept;
///              the keys in force are folded from the build's pins and them on every load, by the same rules as the
///              server's org/orgKeyState.ts over the same vectors. A revocation kept here stays, whatever the server
///              says later; a new build's pins take a key out of service on a device that stored a state too.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-09
/// @lastUpdated 2026-12-14 (DR-10: the revoked keys a build before R-02 (1022) had applied are carried from its key-list
///              entry into their own entry and stay revoked — the entry was deleted unread before, so an upgraded
///              device trusted a revoked key again until the server showed the revoke; OrgKeyStateStore.effectivePins).
///              DR-5, security delta review 2026-12-13: a rotate is kept only when it can take effect in
///              this build — its old key pinned active or reserve, its new key a pinned reserve key; a revoke (the
///              recovery key signs) is never refused for its seq or for the cap — one stolen key and the server could
///              fill seqs with rotates between unpinned keys and so refuse a later honest revoke; statements are told
///              apart by their bytes, not their seq, and at one seq a revoke folds before a rotate).
///              Earlier 2026-12-11 (ofProfile derives the id of a profile from before R-02 (no ORG_ID) from its first key — moved here from ServerProfile, which the release gate runs without packages; R-02: ORG_ID pinned — never the hash of the first key; ORG_REVOKED_KEYS; the device keeps the
///              accepted statements, not a derived key list, and folds them with the build's pins on every load — a
///              revoke applies whatever the gaps and no statement blocks another; the refresh reads the whole chain)
///
/// @functions
///  - OrgKeyPins.ofProfile(): the organisation pinned in this build (null on a public build)
///  - OrgKeyState: seq, the keys in force and the revoked keys (hex)
///  - parseOrgKeyStatement(): a rotate (258 bytes) or a revoke (202 bytes), or null
///  - acceptOrgKeyStatement(): whether a statement may be kept (null) or the problem
///  - orgKeyStateOf(): the keys in force after the accepted statements
///  - OrgKeyStateStore: the accepted statements in secure storage (load / statements / keep), and the revoked keys
///    carried from a build before R-02 (effectivePins — DR-10)
///  - refreshOrgKeyState(): read GET /org/keys from the start, keep what is accepted, fold — the state and whether
///    the keys in force or the revoked keys changed
///
/// Notes:
///  - Fold, from revoked = pins.revoked: rotate — old in force, new a pinned reserve key, not revoked → new in force;
///    revoke — the revoked key is revoked (always), its new key in force when pinned active or reserve, not revoked
///    and not the revoked key. In force = (pins.active ∪ added) \ revoked.
///  - DR-5: a rotate is kept only when it can take effect in this build (old key pinned active or reserve, new key a
///    pinned reserve key, the two differ) and its seq is not held; at most [orgMaxKeptStatements] rotates. A revoke
///    (signed by the recovery key) is kept whatever seq it names and however many are kept — only one with the same
///    bytes is not kept twice. At one seq, a revoke folds before a rotate.
///  - Nothing here logs keys.
library;

import 'dart:convert';
import 'dart:typed_data';

import '../config/server_profile.dart';
import '../crypto/ed25519_strict.dart';
import 'org_formats.dart' show orgIdOf;
import '../storage/secure_storage.dart';

/// The most statements a device keeps (an organisation's whole history of rotations and revocations).
const int orgMaxKeptStatements = 256;

/// The most pages of statements one refresh reads (100 each).
const int _maxPages = 4;

String _hex(Uint8List b) => b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();
Uint8List _unhex(String h) =>
    Uint8List.fromList([for (var i = 0; i < h.length; i += 2) int.parse(h.substring(i, i + 2), radix: 16)]);

class OrgKeyPins {
  final Uint8List orgId;
  final List<Uint8List> active;
  final List<Uint8List> reserve;

  /// Keys this build pins as revoked (R-02): never in force, whatever a statement says.
  final List<Uint8List> revoked;
  final Uint8List recovery;

  const OrgKeyPins({
    required this.orgId,
    required this.active,
    required this.reserve,
    required this.revoked,
    required this.recovery,
  });

  /// The pins of an organisation profile; null for a public one. The id is the one the profile pins (ORG_ID); a
  /// profile from before R-02 pins none, and its id is derived from its first key — the rule that build used (the
  /// profile then revokes nothing: ServerProfile refuses ORG_REVOKED_KEYS without ORG_ID).
  static OrgKeyPins? ofProfile(ServerProfile p) {
    final recovery = p.orgRecoveryKey;
    if (!p.isOrganisation || recovery == null) return null;
    final orgId = p.orgId ?? (p.orgKeys.isEmpty ? null : orgIdOf(p.orgKeys.first));
    if (orgId == null) return null;
    return OrgKeyPins(
      orgId: orgId,
      active: p.orgKeys,
      reserve: p.orgReserveKeys,
      revoked: p.orgRevokedKeys,
      recovery: recovery,
    );
  }
}

class OrgKeyState {
  /// The highest seq of the accepted statements (0 for none).
  final int seq;

  /// The keys in force (hex).
  final List<String> active;

  /// The revoked keys — by the build or by a statement (hex).
  final List<String> revoked;

  const OrgKeyState({required this.seq, required this.active, required this.revoked});

  List<Uint8List> get activeKeys => [for (final h in active) _unhex(h)];
}

/// A parsed key statement.
sealed class OrgKeyStatement {
  /// The whole statement (message ‖ signatures), as kept.
  final Uint8List bytes;
  final Uint8List message;
  final Uint8List orgId;
  final int seq;
  const OrgKeyStatement(this.bytes, this.message, this.orgId, this.seq);
}

class OrgRotateStatement extends OrgKeyStatement {
  final Uint8List oldPub;
  final Uint8List newPub;
  final Uint8List sigOld;
  final Uint8List sigNew;
  const OrgRotateStatement(
      super.bytes, super.message, super.orgId, super.seq, this.oldPub, this.newPub, this.sigOld, this.sigNew);
}

class OrgRevokeStatement extends OrgKeyStatement {
  final Uint8List revokedPub;
  final Uint8List newPub;
  final int compromisedSinceMs;
  final Uint8List sig;
  const OrgRevokeStatement(
      super.bytes, super.message, super.orgId, super.seq, this.revokedPub, this.newPub, this.compromisedSinceMs, this.sig);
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
    return OrgRotateStatement(Uint8List.fromList(b), Uint8List.fromList(m), orgId, seq, oldPub, newPub,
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
    return OrgRevokeStatement(Uint8List.fromList(b), Uint8List.fromList(m), orgId, seq, revokedPub, newPub, since,
        Uint8List.fromList(b.sublist(138)));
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

enum OrgKeyStatementProblem { organisation, seq, signature }

/// Whether [s] may be kept next to [accepted]: this organisation, a seq from 1, its signatures (the server's
/// acceptKeyStatement). A rotate's seq must not be held yet; a revoke's may be (DR-5: a revoke signed by the
/// recovery key is never refused because of what else holds its seq). Null when it may.
OrgKeyStatementProblem? acceptOrgKeyStatement(OrgKeyPins pins, List<OrgKeyStatement> accepted, OrgKeyStatement s) {
  if (!_same(s.orgId, pins.orgId)) return OrgKeyStatementProblem.organisation;
  if (s.seq < 1) return OrgKeyStatementProblem.seq;
  if (s is OrgRotateStatement && accepted.any((a) => a.seq == s.seq)) return OrgKeyStatementProblem.seq;
  final ok = switch (s) {
    OrgRotateStatement() =>
      verifyEd25519Strict(s.oldPub, s.message, s.sigOld) && verifyEd25519Strict(s.newPub, s.message, s.sigNew),
    OrgRevokeStatement() => verifyEd25519Strict(pins.recovery, s.message, s.sig),
  };
  return ok ? null : OrgKeyStatementProblem.signature;
}

/// The keys in force and the revoked keys after [accepted] (each accepted with [acceptOrgKeyStatement]).
OrgKeyState orgKeyStateOf(OrgKeyPins pins, List<OrgKeyStatement> accepted) {
  final active = [for (final k in pins.active) _hex(k)];
  final reserve = {for (final k in pins.reserve) _hex(k)};
  final pinned = {...active, ...reserve};
  final revoked = <String>{for (final k in pins.revoked) _hex(k)};
  final added = <String>{};
  Set<String> inForce() => {...active, ...added}.where((k) => !revoked.contains(k)).toSet();
  var seq = 0;
  for (final s in [...accepted]..sort(_foldOrder)) {
    if (s.seq > seq) seq = s.seq;
    switch (s) {
      case OrgRotateStatement():
        final oldH = _hex(s.oldPub);
        final newH = _hex(s.newPub);
        if (inForce().contains(oldH) && reserve.contains(newH) && !revoked.contains(newH)) added.add(newH);
      case OrgRevokeStatement():
        final revH = _hex(s.revokedPub);
        final newH = _hex(s.newPub);
        revoked.add(revH);
        if (newH != revH && !revoked.contains(newH) && pinned.contains(newH)) added.add(newH);
    }
  }
  return OrgKeyState(seq: seq, active: inForce().toList(), revoked: revoked.toList());
}

/// Seq order; at one seq (only a revoke can share one — DR-5) the revoke first.
int _foldOrder(OrgKeyStatement a, OrgKeyStatement b) {
  final bySeq = a.seq.compareTo(b.seq);
  if (bySeq != 0) return bySeq;
  if (a is OrgRevokeStatement && b is! OrgRevokeStatement) return -1;
  if (b is OrgRevokeStatement && a is! OrgRevokeStatement) return 1;
  return 0;
}

/// DR-5: whether a rotate can take effect in this build — its old key pinned active or reserve, its new key a
/// pinned reserve key, the two different. Any other rotate is never kept: it changes nothing here, and kept it
/// would hold a seq.
bool _rotateCanTakeEffect(OrgKeyPins pins, OrgRotateStatement s) {
  final oldH = _hex(s.oldPub);
  final newH = _hex(s.newPub);
  if (oldH == newH) return false;
  final reserve = {for (final k in pins.reserve) _hex(k)};
  final pinned = {for (final k in pins.active) _hex(k), ...reserve};
  return pinned.contains(oldH) && reserve.contains(newH);
}

/// Whether [s] may join [kept] (accepted already): a rotate that can take effect, within the cap; a revoke always,
/// unless the same statement is kept.
bool _keepable(OrgKeyPins pins, List<OrgKeyStatement> kept, OrgKeyStatement s) => switch (s) {
      OrgRotateStatement() => _rotateCanTakeEffect(pins, s) &&
          kept.whereType<OrgRotateStatement>().length < orgMaxKeptStatements,
      OrgRevokeStatement() => !kept.any((k) => _same(k.bytes, s.bytes)),
    };

/// The accepted statements in secure storage, for one organisation.
class OrgKeyStateStore {
  static const String _key = 'org_key_chain';

  /// The key-list format before R-02 (seq, active, revoked). DR-10: its revoked keys are carried into
  /// [_carriedKey] before it is deleted; nothing else of it is read.
  static const String _oldKey = 'org_key_state';

  /// DR-10: the revoked keys carried from [_oldKey] ({orgId, revoked: [hex]}), kept for good.
  static const String _carriedKey = 'org_key_revoked_carried';

  final SecureStorageService _storage;
  OrgKeyStateStore(this._storage);

  /// DR-10: carry the revoked keys of a key-list entry from before R-02 (same organisation) into [_carriedKey],
  /// then delete that entry.
  Future<void> _carryOldEntry(OrgKeyPins pins) async {
    final raw = await _storage.read(_oldKey);
    if (raw == null) return;
    try {
      final json = jsonDecode(raw) as Map<String, dynamic>;
      if (json['orgId'] == _hex(pins.orgId)) {
        final old = [
          for (final k in (json['revoked'] as List? ?? const []))
            if (k is String && _isKeyHex(k)) k,
        ];
        if (old.isNotEmpty) {
          final kept = await _carried(pins);
          await _storage.write(
              _carriedKey,
              jsonEncode({
                'orgId': _hex(pins.orgId),
                'revoked': {...kept, ...old}.toList(),
              }));
        }
      }
    } on Object {
      // An entry this build cannot read carries nothing.
    }
    await _storage.delete(_oldKey);
  }

  static bool _isKeyHex(String k) => RegExp(r'^[0-9a-f]{64}$').hasMatch(k);

  /// The carried revoked keys of [pins]' organisation (hex).
  Future<List<String>> _carried(OrgKeyPins pins) async {
    final raw = await _storage.read(_carriedKey);
    if (raw == null) return const [];
    try {
      final json = jsonDecode(raw) as Map<String, dynamic>;
      if (json['orgId'] != _hex(pins.orgId)) return const [];
      return [
        for (final k in (json['revoked'] as List? ?? const []))
          if (k is String && _isKeyHex(k)) k,
      ];
    } on Object {
      return const [];
    }
  }

  /// [pins] with the revoked keys carried from a build before R-02 added to its revoked keys (DR-10) — the pins
  /// every fold of this device uses.
  Future<OrgKeyPins> effectivePins(OrgKeyPins pins) async {
    await _carryOldEntry(pins);
    final carried = await _carried(pins);
    if (carried.isEmpty) return pins;
    final have = {for (final k in pins.revoked) _hex(k)};
    return OrgKeyPins(
      orgId: pins.orgId,
      active: pins.active,
      reserve: pins.reserve,
      revoked: [...pins.revoked, for (final k in carried) if (!have.contains(k)) _unhex(k)],
      recovery: pins.recovery,
    );
  }

  /// The statements kept for [pins]' organisation, in seq order.
  Future<List<OrgKeyStatement>> statements(OrgKeyPins pins) async {
    await _carryOldEntry(pins);
    final raw = await _storage.read(_key);
    if (raw == null) return const [];
    try {
      final json = jsonDecode(raw) as Map<String, dynamic>;
      if (json['orgId'] != _hex(pins.orgId)) return const [];
      final list = json['statements'] as List;
      final out = <OrgKeyStatement>[];
      for (final text in list.whereType<String>()) {
        final s = parseOrgKeyStatement(base64Decode(text));
        if (s == null || s.seq < 1) continue;
        // DR-5: told apart by their bytes — a revoke may share its seq with a rotate kept before it. A rotate
        // that cannot take effect in this build (kept by an earlier one) is dropped.
        if (out.any((o) => _same(o.bytes, s.bytes))) continue;
        if (s is OrgRotateStatement &&
            (!_rotateCanTakeEffect(pins, s) || out.any((o) => o is OrgRotateStatement && o.seq == s.seq))) {
          continue;
        }
        out.add(s);
      }
      return out..sort(_foldOrder);
    } on Object {
      return const [];
    }
  }

  /// The keys in force with this build's [pins] (and the revoked keys carried from before R-02 — DR-10).
  Future<OrgKeyState> load(OrgKeyPins pins) async =>
      orgKeyStateOf(await effectivePins(pins), await statements(pins));

  /// Keep [statements] (already accepted) for [pins]' organisation.
  Future<void> keep(OrgKeyPins pins, List<OrgKeyStatement> statements) async {
    await _storage.write(
        _key,
        jsonEncode({
          'orgId': _hex(pins.orgId),
          'statements': [for (final s in statements) base64Encode(s.bytes)],
        }));
    await _storage.delete(_oldKey);
  }
}

/// Read the statements the server has, from the start — [fetch] returns the base64 statements after a seq —
/// keep each new one that is accepted, and fold. A statement that does not parse or verify is skipped: nothing
/// blocks what comes after it. Network failures propagate. [changed]: the keys in force or the revoked keys moved.
Future<({OrgKeyState state, bool changed})> refreshOrgKeyState({
  required OrgKeyPins pins,
  required OrgKeyStateStore store,
  required Future<List<String>> Function(int after) fetch,
}) async {
  final kept = [...await store.statements(pins)];
  // DR-10: the fold counts the revoked keys carried from a build before R-02.
  final folding = await store.effectivePins(pins);
  final before = orgKeyStateOf(folding, kept);
  var after = 0;
  var added = false;
  for (var page = 0; page < _maxPages; page++) {
    final batch = await fetch(after);
    for (final text in batch) {
      final OrgKeyStatement? s;
      try {
        s = parseOrgKeyStatement(base64Decode(text));
      } on FormatException {
        continue;
      }
      if (s == null) continue;
      if (s.seq > after) after = s.seq;
      if (acceptOrgKeyStatement(pins, kept, s) != null || !_keepable(pins, kept, s)) continue;
      kept.add(s);
      added = true;
    }
    if (batch.length < 100) break;
  }
  if (added) {
    kept.sort(_foldOrder);
    await store.keep(pins, kept);
  }
  final state = orgKeyStateOf(folding, kept);
  final changed = state.active.toSet().difference(before.active.toSet()).isNotEmpty ||
      before.active.toSet().difference(state.active.toSet()).isNotEmpty ||
      state.revoked.toSet().difference(before.revoked.toSet()).isNotEmpty;
  return (state: state, changed: changed);
}
