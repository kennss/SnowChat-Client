/// @file        signal_peer_state.dart
/// @description The Signal state this device has with one account, and the working copy an operation changes (design
///              Documentation/TO-DO/2026-12-22-audit-fixes-design.md §2.1, §4, §7). SignalProtocolService commits a copy to the
///              database and only then publishes it.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-22
/// @lastUpdated 2026-12-22
///
/// @functions
///  - PeerState: active and archived sessions, base keys, identity key of one account; PeerState.decode(rows)
///  - PeerWork: a copy of it — setSessions, archive, putBase, baseFor, retain, purgeNotMatching
///  - PeerWork.tidy(all): what goes by age and by the limits
///  - PeerWork.writeTo(batch) / result: the changed records, and the state to publish
///  - SignalLimits: the limits and lifetimes
///
/// Notes:
///  - A session that leaves the active and the archived ones stays under its base key for the rest of its 16 days: a
///    message on its way to it still opens, and its first message never makes a second session.
///  - Over a limit the oldest states go; the hash of the base key stays.
library;

import 'dart:convert';
import 'dart:typed_data';

import '../time/trusted_time.dart';
import 'sealed_sender.dart' show sealedMaxWindowMs;
import 'signal_state_records.dart';
import 'signal_state_store.dart';

abstract final class SignalLimits {
  /// Active sessions with one device. Two at most in sequential use; more when both sides start at once.
  static const int activePerDevice = 5;

  /// Archived sessions with one device, and how long they stay archived.
  static const int archivedPerDevice = 5;
  static const Duration archivedFor = Duration(hours: 1);

  /// How long a base key is known. The sealed timestamp check is symmetric (8 days for 1:1), so an envelope dated a
  /// window ahead still passes a window after it first arrived: twice the largest window (16 days).
  static const Duration baseKeyFor = Duration(milliseconds: 2 * sealedMaxWindowMs);

  /// How long the key of a message that did not come is kept: the largest Sealed Sender window (8 days).
  static const Duration skippedKeyFor = Duration(milliseconds: sealedMaxWindowMs);

  /// States kept under base keys, for one account and for the device.
  static const int statesPerAccount = 16;
  static const int statesPerDevice = 500;

  /// Skipped keys in the archived sessions and kept states of one account.
  static const int skippedPerAccount = 1000;

  /// Base keys known of one account. Past it a new first message of the account is refused.
  static const int baseKeysPerAccount = 2000;
}

class PeerState {
  /// Device id → active sessions, the most recently used last. Encrypting uses the last one.
  final Map<String, List<SessionJson>> sessions;

  /// Device id → sessions put aside, oldest first.
  final Map<String, List<ArchivedSession>> archives;

  /// Hash → base key.
  final Map<String, BaseKeyRecord> bases;

  /// The account's X25519 identity key.
  final Uint8List? identityKey;

  const PeerState({this.sessions = const {}, this.archives = const {}, this.bases = const {}, this.identityKey});

  int get states => bases.values.where((b) => b.session != null).length;

  /// The state in [rows] (all of one account), and how many records or items did not parse.
  static (PeerState, int) decode(Iterable<StateRecord> rows) {
    final sessions = <String, List<SessionJson>>{};
    final archives = <String, List<ArchivedSession>>{};
    final bases = <String, BaseKeyRecord>{};
    Uint8List? identityKey;
    var bad = 0;
    for (final r in rows) {
      try {
        final name = r.key.substring(r.key.indexOf(':') + 1);
        switch (r.kind) {
          case StateKind.session:
            final (good, n) = decodeSessions(jsonDecode(r.value));
            if (good.isNotEmpty) sessions[name] = good;
            bad += n;
          case StateKind.archive:
            final (good, n) = ArchivedSession.decodeAll(jsonDecode(r.value));
            if (good.isNotEmpty) archives[name] = good;
            bad += n;
          case StateKind.base:
            bases[name] = BaseKeyRecord.decode(r.value);
          case StateKind.remote:
            identityKey = hexToBytesStrict(r.value);
        }
      } catch (_) {
        bad++;
      }
    }
    return (PeerState(sessions: sessions, archives: archives, bases: bases, identityKey: identityKey), bad);
  }
}

/// The copy one operation changes. Lists and records are replaced, never changed in place.
class PeerWork {
  final String snowId;

  /// SignalStateStore.generation when the operation began.
  final int generation;

  final Map<String, List<SessionJson>> _sessions;
  final Map<String, List<ArchivedSession>> _archives;
  final Map<String, BaseKeyRecord> _bases;
  Uint8List? _identityKey;

  final Set<String> _changedSessions = {}, _changedArchives = {}, _changedBases = {};
  bool _changedIdentityKey = false;

  /// What the operation changes outside the account's own records.
  final Set<int> spentOneTimePreKeys = {};
  final Map<String, OpenedPlaintext> opened = {};

  /// Set before throwing: what was changed so far is written all the same.
  bool keepOnFailure = false;

  /// Written and published (or given up): an operation commits once.
  bool committed = false;

  PeerWork(this.snowId, PeerState before, this.generation)
      : _sessions = Map.of(before.sessions),
        _archives = Map.of(before.archives),
        _bases = Map.of(before.bases),
        _identityKey = before.identityKey;

  PeerState get result =>
      PeerState(sessions: _sessions, archives: _archives, bases: _bases, identityKey: _identityKey);

  // -------------------------------------------------------------------------
  // Sessions
  // -------------------------------------------------------------------------

  Iterable<String> get devices => {..._sessions.keys, ..._archives.keys};
  List<SessionJson> sessionsWith(String device) => _sessions[device] ?? const [];
  List<ArchivedSession> archivedWith(String device) => _archives[device] ?? const [];

  void setSessions(String device, List<SessionJson> sessions) {
    final gone = sessions.length - SignalLimits.activePerDevice;
    for (var i = 0; i < gone; i++) {
      retain(sessions[i]);
    }
    _put(_sessions, device, gone > 0 ? sessions.sublist(gone) : sessions, _changedSessions);
  }

  void setArchived(String device, List<ArchivedSession> archived) =>
      _put(_archives, device, archived, _changedArchives);

  static void _put<T>(Map<String, List<T>> into, String device, List<T> list, Set<String> changed) {
    list.isEmpty ? into.remove(device) : into[device] = list;
    changed.add(device);
  }

  /// Put the active sessions with [device] aside. Returns how many there were.
  int archive(String device) {
    final active = sessionsWith(device);
    if (active.isEmpty) return 0;
    final now = Stamp.now();
    setArchived(device, [...archivedWith(device), for (final s in active) ArchivedSession(s, now)]);
    setSessions(device, const []);
    return active.length;
  }

  /// Remove every session — active, archived, kept under a base key — with [device], or with every device. The hashes
  /// of the base keys stay: a first message that made one of them never makes another.
  void removeSessions([String? device]) {
    bool goes(String d) => device == null || d == device;
    for (final d in _sessions.keys.where(goes).toList()) {
      setSessions(d, const []);
    }
    for (final d in _archives.keys.where(goes).toList()) {
      setArchived(d, const []);
    }
    for (final b in _bases.values
        .where((b) => b.session != null && goes(b.device))
        .toList()) {
      putBase(b.withSession(null));
    }
  }

  Uint8List? get identityKey => _identityKey;
  set identityKey(Uint8List? key) {
    if (key == null || (_identityKey != null && _same(_identityKey!, key))) return;
    _identityKey = Uint8List.fromList(key);
    _changedIdentityKey = true;
  }

  // -------------------------------------------------------------------------
  // Base keys
  // -------------------------------------------------------------------------

  int get baseKeyCount => _bases.length;

  BaseKeyRecord? base(String hash) => _bases[hash];

  void putBase(BaseKeyRecord record) {
    _bases[record.hash] = record;
    _changedBases.add(record.hash);
  }

  void _dropBase(String hash) {
    _bases.remove(hash);
    _changedBases.add(hash);
  }

  /// The record of [baseKey], in whatever form it is written this time.
  BaseKeyRecord? baseFor(Uint8List baseKey) {
    if (_bases.isEmpty) return null;
    var found = _bases[baseKeyHash(baseKey)];
    if (found == null) {
      final point = baseKeyPoint(baseKey);
      if (point != null) found = _bases.values.where((b) => b.point == point).firstOrNull;
    }
    return found == null || found.at.olderThan(SignalLimits.baseKeyFor) ? null : found;
  }

  /// [session] leaves the active and the archived ones: it stays under its base key.
  void retain(SessionJson session) {
    final hex = session['remoteBaseKey'];
    if (hex is! String) return;
    final record = _bases[baseKeyHash(hexToBytesStrict(hex))];
    if (record == null || record.at.olderThan(SignalLimits.baseKeyFor)) return;
    putBase(record.withSession(session));
  }

  // -------------------------------------------------------------------------
  // The account's identity
  // -------------------------------------------------------------------------

  bool hasNotMatching(Uint8List identityKey) =>
      _sessions.values.any((l) => l.any((s) => !_isWith(s, identityKey))) ||
      _archives.values.any((l) => l.any((a) => !_isWith(a.session, identityKey))) ||
      _bases.values.any((b) => b.session != null && !_isWith(b.session!, identityKey));

  /// Remove every session, active or archived or kept, that is not with [identityKey]; the hashes of their base keys
  /// stay. Returns how many went.
  int purgeNotMatching(Uint8List identityKey) {
    var gone = 0;
    for (final device in _sessions.keys.toList()) {
      final list = _sessions[device]!, kept = [for (final s in list) if (_isWith(s, identityKey)) s];
      if (kept.length == list.length) continue;
      gone += list.length - kept.length;
      setSessions(device, kept);
    }
    for (final device in _archives.keys.toList()) {
      final list = _archives[device]!, kept = [for (final a in list) if (_isWith(a.session, identityKey)) a];
      if (kept.length == list.length) continue;
      gone += list.length - kept.length;
      setArchived(device, kept);
    }
    for (final b in _bases.values.toList()) {
      if (b.session == null || _isWith(b.session!, identityKey)) continue;
      putBase(b.withSession(null));
      gone++;
    }
    if (gone > 0) this.identityKey = identityKey;
    return gone;
  }

  /// A session with no identity key of the other side (from before identity bindings) is with none.
  static bool _isWith(SessionJson session, Uint8List identityKey) {
    final hex = session['remoteIdentityKey'];
    return hex is String && _same(hexToBytesStrict(hex), identityKey);
  }

  static bool _same(List<int> a, List<int> b) {
    if (a.length != b.length) return false;
    var diff = 0;
    for (var i = 0; i < a.length; i++) {
      diff |= a[i] ^ b[i];
    }
    return diff == 0;
  }

  // -------------------------------------------------------------------------
  // Age and limits
  // -------------------------------------------------------------------------

  /// Archived sessions past their hour go under their base key. Base keys past their time and what is over the
  /// limits go too — when this operation touched them, or [all] (which also ages the skipped keys everywhere).
  void tidy({bool all = false}) {
    for (final device in _archives.keys.toList()) {
      final list = _archives[device]!, kept = <ArchivedSession>[];
      var changed = false;
      for (final a in list) {
        final at = a.at.settled();
        if (at.olderThan(SignalLimits.archivedFor)) {
          retain(a.session);
          changed = true;
          continue;
        }
        final session = all ? _aged(a.session) : a.session;
        final same = identical(at, a.at) && identical(session, a.session);
        kept.add(same ? a : ArchivedSession(session, at));
        changed = changed || !same;
      }
      while (kept.length > SignalLimits.archivedPerDevice) {
        retain(kept.removeAt(0).session);
        changed = true;
      }
      if (changed) setArchived(device, kept);
    }
    if (all) {
      for (final device in _sessions.keys.toList()) {
        final list = _sessions[device]!, aged = [for (final s in list) _aged(s)];
        if (Iterable<int>.generate(list.length).any((i) => !identical(list[i], aged[i]))) setSessions(device, aged);
      }
    }
    if (all || _changedBases.isNotEmpty || _changedArchives.isNotEmpty) _tidyBases(all);
  }

  void _tidyBases(bool all) {
    for (final b in _bases.values.toList()) {
      final at = b.at.settled();
      if (at.olderThan(SignalLimits.baseKeyFor)) {
        _dropBase(b.hash);
        continue;
      }
      final session = all && b.session != null ? _aged(b.session!) : b.session;
      if (!identical(at, b.at) || !identical(session, b.session)) putBase(b.withDate(at).withSession(session));
    }
    final states = [for (final b in _bases.values) if (b.session != null) b]
      ..sort((a, b) => a.at.ms.compareTo(b.at.ms));
    void dropOldestState() => putBase(states.removeAt(0).withSession(null));
    while (states.length > SignalLimits.statesPerAccount) {
      dropOldestState();
    }
    var skipped = states.fold(0, (n, b) => n + skippedKeysIn(b.session)) +
        _archives.values.fold(0, (n, l) => n + l.fold(0, (m, a) => m + skippedKeysIn(a.session)));
    while (skipped > SignalLimits.skippedPerAccount && states.isNotEmpty) {
      skipped -= skippedKeysIn(states.first.session);
      dropOldestState();
    }
    while (skipped > SignalLimits.skippedPerAccount && _archives.isNotEmpty) {
      final device = _archives.keys.reduce((a, b) => _archives[a]!.first.at.ms <= _archives[b]!.first.at.ms ? a : b);
      final list = _archives[device]!;
      skipped -= skippedKeysIn(list.first.session);
      setArchived(device, list.sublist(1));
    }
  }

  /// [session] itself when nothing in it is dated or too old.
  static SessionJson _aged(SessionJson session) {
    if (skippedKeysIn(session) == 0) return session;
    final aged = ageSkippedKeys(session, lifetime: SignalLimits.skippedKeyFor);
    return jsonEncode(aged['skippedAt']) == jsonEncode(session['skippedAt']) ? session : aged;
  }

  // -------------------------------------------------------------------------
  // Commit
  // -------------------------------------------------------------------------

  bool get hasChanges =>
      _changedSessions.isNotEmpty ||
      _changedArchives.isNotEmpty ||
      _changedBases.isNotEmpty ||
      _changedIdentityKey ||
      spentOneTimePreKeys.isNotEmpty ||
      opened.isNotEmpty;

  void writeTo(StateBatch batch) {
    for (final device in _changedSessions) {
      final list = _sessions[device];
      list == null
          ? batch.delete(StateKind.session, '$snowId:$device')
          : batch.put(StateKind.session, '$snowId:$device', encodeSessions(list), peer: snowId);
    }
    for (final device in _changedArchives) {
      final list = _archives[device];
      list == null
          ? batch.delete(StateKind.archive, '$snowId:$device')
          : batch.put(StateKind.archive, '$snowId:$device', jsonEncode(list), peer: snowId);
    }
    for (final hash in _changedBases) {
      final record = _bases[hash];
      record == null
          ? batch.delete(StateKind.base, baseRowKey(snowId, hash))
          : batch.put(StateKind.base, baseRowKey(snowId, hash), record.encode(), peer: snowId);
    }
    if (_changedIdentityKey) batch.put(StateKind.remote, snowId, bytesToHexKey(_identityKey!), peer: snowId);
    for (final id in spentOneTimePreKeys) {
      batch.delete(StateKind.opk, '$id');
    }
    opened.forEach((key, value) => batch.put(StateKind.opened, key, value.encode(), peer: snowId));
  }
}
