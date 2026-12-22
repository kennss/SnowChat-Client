/// @file        signal_protocol_service.dart
/// @description Pure Dart implementation of Signal Protocol. X3DH, Double Ratchet, Sender Key, PreKey management built on pinenacl
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-03-29
/// @lastUpdated 2026-12-22 (rewritten over SignalStateStore — design 2026-12-22-audit-fixes-design §2, §4, §5.2, §7:
///              the database is the original and memory a copy; an operation computes on copies (PeerWork), commits them,
///              then publishes and returns — P-02, P-08, P-13; an older epoch never replaces a newer proof; the store file of builds up to 1031 is moved once
///              (OldSignalStore); a device failure is thrown as it is (P-19); a gap or a dropped key is reported once no
///              session opens the message (P-14, P-15); expired archives stay under their base key (P-04); an identity is
///              recorded after its first message opened (L-26); base keys are known in every spelling (L-04); one-time
///              prekeys belong to batches (P-16); limits and ages in SignalLimits / TrustedTime).
///              Earlier 2026-12-15 (clearIdentity(): the whole Signal identity leaves memory — W-21, the deleted identity's Ed25519
///              key is not reused by the next account; W-20 D1, an identity another account holds is replaced).
///              Earlier 2026-12-11 (QA-19: the store's encode and seal are MainIsolateProbe phases). Earlier 2026-12-10 (R-06: the unused _archiveDecryptDirty flag removed — SignalSessionManager now retries a failed store write; F-09 — base-key states kept 2 x the largest Sealed Sender window (16 days), derived
///              from the windows; F-11 — the opened journal capped at 4 MiB as well as 2,000 entries, an entry living
///              the largest window (8 days), a dropped plaintext zeroed, also on clearAllSessions and a reload (A4);
///              A1 — a message that does not parse is a MalformedMessageException (strict JSON object, strict hex,
///              key and ciphertext lengths, counters, prekey ids, an X3DH key X3DH refuses), a prekey message a new
///              session cannot open a SignalProtocolException PREKEY_NOT_DECRYPTED; A5 — no prekey ids in a log line
///              or an error text; A6 — the second base-key check, which could never find anything, removed).
///              Earlier 2026-12-10 (Sealed Sender v3 §15: the opened journal kept with the ratchet state (keepOpenedAs,
///              openedFor, forgetOpened); a prekey message without a binding is refused with no directory lookup).
///              Earlier 2026-12-09 (F-14: each retained base key remembers the prekey messages seen under it — a copy of one is
///              dropped silently, a message its state cannot open is reported (DuplicatePreKeyMessageException.alreadySeen)).
///              Earlier 2026-12-09 (a prekey message replayed after the ratchet moved on is still refused, and the live
///              session is left as it was — the active-session trial restored its state only in a throw-away list).
///              Earlier 2026-12-01 (isVouched() for SC-43 §2.5; SC-38 §1.3-4: signed prekeys record when the server accepted them and when a later one
///              was; retireSignedPreKeys() deletes a superseded private key 30 days on; archiveAllSessions(). §1.3-5: a session made from an incoming prekey message records the sender's base
///              key; a later prekey message with that base key is opened only by that state — active, archived or
///              retained here for 48 h from its creation, whatever evicted it (LRU, archive cap, archive TTL); what
///              it cannot open throws DuplicatePreKeyMessageException (callers drop it: no session, reset or
///              receipt); a per-peer cap of 64 keeps older states as hashes only; retained base keys persist in the
///              session store). Earlier 2026-11-30 (comment: the missing-Ed25519 refusal no longer waits for a server poke (Stage B/C) — the server hands out only bound devices). Earlier 2026-11-29 (A-14 / SC-32: decryptMessage() takes the sealed certificate's identity key
///              (certifiedIdentityKey, required) — only sessions whose remote IK equals it, compared in constant
///              time, are tried (active and archived), and a prekey message whose X3DH IK differs is refused;
///              SC-23: the session store is never read as plaintext — no key, no load; a store that does not
///              decrypt is refused (no migration branch, no "was encrypted" flag)). Earlier 2026-11-22 (no message send log: nothing asks for a 1:1 message again — the server relays no retry requests, Part 3 E). Earlier 2026-11-21 (legacy TOFU removed: the identity store is required — a null store no longer switches admission off; admission results are always bound; a session without a stored remote IK is treated as not matching the bound identity (no inference / labelling for pre-B-2 sessions); no legacy IK seeding; no remoteIdentityKeySnapshot; no IdentityKeyChangedException). Earlier 2026-11-20 (a peer without an identity binding is refused at every admission point — refuseUnbound(); v1 groups removed: no Sender Key manager, SKDM tracker or group encrypt/decrypt here — group protocol v2 keeps its keys in the database; the session store no longer writes `senderKeys`. archiveSessionsOf(): archive the sessions with every device of a peer — used when the peer states that its sessions are gone). Earlier 2026-11-10 (B-2 Identity Binding v1: the TOFU IdentityPinStore is replaced by VerifiedIdentityStore + IdentityAdmission. createSession() verifies the account-signed binding of the bundle (or applies the Signal-style legacy policy) BEFORE X3DH; type-2 messages carry our binding (identityBinding) and decryptMessage() verifies the sender's binding offline BEFORE _receiveSession (header IK + envelope deviceId + epoch latch), falling back to the non-consuming identity directory only for binding-less senders. Sessions persist remoteIdentityKey; sessions (active + archived) that do not match a bound peer's IK are purged and never used (§5.6)). Earlier 2026-08-04 (Tier 2 persistent-PreKey re-arm: stop clearing isPreKeySession after the first SEND; instead retire the pending-prekey state (_clearPrekeyState) only when we DECRYPT an inbound message on the session — matching libsignal, which keeps emitting PreKey/type-2 until the peer replies. Fixes receive-first bootstrap failure (group GMK delivery + sealed first-contact): a lost single type-2 could previously leave the peer unable to establish the inbound session. Clear targets only the specific decrypting session (never blanket per-peer → glare safety) and nulls all X3DH metadata fields; type-2 _receiveSession failures now consult the archive fallback like type-1, preserving IdentityKeyChangedException propagation). Earlier 2026-08-03 (F3: resolveSealedMessageType() — recover Signal messageType from the unsealed DR ciphertext itself). Earlier 2026-05-05 (P0 fail-loud: throw when sender-named OPK missing locally)
///
/// @functions
///  - SignalProtocolService: Pure Dart Signal Protocol implementation class
///  - load(): read the state (and move the old store file); every operation waits for it
///  - bindIdentity(): what the stored state belongs to; another identity's sessions are removed
///  - close(): refuse every later operation (account wipe)
///  - sweep(): what goes by age and by the device-wide limit
///  - generateIdentityKeyPair() / setIdentityKeyPair() / setSigningKey() / clearIdentity(): this device's identity
///  - generateSignedPreKey() / generateOneTimePreKeys() / signedPreKeyToSendAgain / oneTimePreKeysToSendAgain / preKeysAnswered() /
///    retireSignedPreKeys(): this device's prekeys, stored before they are returned
///  - createSession() / hasSession(): sessions
///  - archiveSession() / archiveSessionsOf() / archiveAllSessions() / clearAllSessions(): sessions put aside or removed
///  - encryptMessage() / decryptMessage(): Double Ratchet messages
///  - refusalShown(): a refused first message was shown as lost — later copies are dropped silently
///  - openedFor() / forgetOpened(): opened plaintexts (Sealed Sender v3 §15.3)
///  - enforceBoundSessions(): purge sessions not matching a bound peer identity key
///  - provedEpoch(): the epoch with which an account proved an identity key to this device in this run
///  - resolveSealedMessageType(): the message type, from the ciphertext itself
///  - SignalProtocolException / MalformedMessageException / DuplicatePreKeyMessageException / RefusedFirstMessage
///
/// Notes:
///  - Lock order: gate, peer lane, prekeys lane, identity lane (concurrency/lanes.dart). Public functions take the
///    locks; the private ones expect them. No network and no caller's code inside.
///  - After a failed commit it is not known whether it happened: the account's records are read again before the next
///    operation with it, and so are the one-time prekeys it used.

import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart' as crypto_hash;
import 'package:flutter/foundation.dart';
import 'package:pinenacl/ed25519.dart' as ed;

import '../concurrency/lanes.dart';
import '../errors/device_failure.dart';
import '../time/trusted_time.dart';
import 'double_ratchet.dart';
import 'ed25519_strict.dart';
import 'identity_admission.dart';
import 'identity_binding.dart';
import 'identity_binding_exception.dart';
import 'old_signal_store.dart';
import 'prekey_bundle.dart';
import 'sealed_sender.dart' show SealingIdentity, sealedMaxWindowMs;
import 'signal_peer_state.dart';
import 'signal_state_records.dart';
import 'signal_state_store.dart';
import 'verified_identity_store.dart';
import 'x25519.dart';
import 'x3dh.dart';

/// Pure-Dart implementation of the Signal Protocol over pinenacl: X25519, Ed25519, XSalsa20-Poly1305, HMAC-SHA256.
class SignalProtocolService {
  SignalProtocolService({
    required VerifiedIdentityStore identityStore,
    required SignalStateStore stateStore,
    OldSignalStore? oldStore,
  })  : _identityStore = identityStore,
        _store = stateStore,
        _oldStore = oldStore;

  /// B-2: every session goes through identity admission — there is no configuration without it.
  final VerifiedIdentityStore _identityStore;
  final SignalStateStore _store;
  final OldSignalStore? _oldStore;

  VerifiedIdentityStore get identityStore => _identityStore;

  /// SC-43 §2.5: whether this user chose [snowId] on this device (friend
  /// request, a 1:1 message written, safety number verified) — the only
  /// accounts automatic recovery may answer.
  Future<bool> isVouched(String snowId) => _identityStore.isVouched(snowId);

  // ---------------------------------------------------------------------------
  // State: what the database holds
  // ---------------------------------------------------------------------------

  final Map<String, PeerState> _peers = {};
  final Map<int, SignedPreKeyRecord> _signedPreKeys = {};
  final Map<int, OneTimePreKeyRecord> _oneTimePreKeys = {};
  List<PreKeyBatch> _batches = const [];
  final Map<String, OpenedPlaintext> _opened = {};
  int _openedBytes = 0;

  /// The identity public key (hex) the stored records belong to.
  String? _storedIdentity;

  final OperationGate _gate = OperationGate();
  final OperationLanes _peerLanes = OperationLanes(LockRank.peer);
  final OperationLanes _preKeyLane = OperationLanes(LockRank.prekeys);

  /// Accounts and one-time prekeys of a commit that failed: read again before they are used.
  final Set<String> _unreadPeers = {};
  final Set<int> _unreadOneTimePreKeys = {};

  /// False: the store is read (again) before the next operation.
  bool _loaded = false;
  bool _closed = false;
  Future<void>? _loading;

  bool get isLoaded => _loaded;

  /// Read the state, once; a failed attempt is tried again by the next call. Throws [SignalNotReady].
  Future<void> load() async {
    if (_closed) throw const SignalNotReady();
    if (_loaded) return;
    final running = _loading ??= _gate.alone(_loadAll);
    try {
      await running;
    } finally {
      if (identical(_loading, running)) _loading = null;
    }
  }

  Future<void> _loadAll() async {
    if (_loaded) return;
    final List<StateRecord> rows;
    try {
      await _oldStore?.moveInto(_store);
      rows = await _store.loadAll();
    } catch (e) {
      throw SignalNotReady(e);
    }
    _forgetRecords(); // a second read replaces what the first one left
    var bad = 0;
    final byPeer = <String, List<StateRecord>>{};
    final opened = <(String, OpenedPlaintext)>[];
    for (final r in rows) {
      try {
        switch (r.kind) {
          case StateKind.session || StateKind.archive || StateKind.base || StateKind.remote:
            (byPeer[r.peer ?? r.key.split(':').first] ??= []).add(r);
          case StateKind.spk:
            final id = int.parse(r.key);
            _signedPreKeys[id] = SignedPreKeyRecord.decode(id, r.value);
          case StateKind.opk:
            final id = int.parse(r.key);
            _oneTimePreKeys[id] = OneTimePreKeyRecord.decode(id, r.value);
          case StateKind.opened when !_openedGone.contains(r.key):
            opened.add((r.key, OpenedPlaintext.decode(r.value)));
          case StateKind.meta when r.key == preKeyBatchesKey:
            _batches = PreKeyBatch.decodeAll(r.value);
          case StateKind.meta when r.key == identityKeyName:
            _storedIdentity = r.value;
        }
      } catch (_) {
        bad++;
      }
    }
    for (final e in byPeer.entries) {
      final (state, n) = PeerState.decode(e.value);
      _peers[e.key] = state;
      bad += n;
    }
    _states = _peers.values.fold(0, (n, p) => n + p.states);
    opened.sort((a, b) => a.$2.at.ms.compareTo(b.$2.at.ms));
    for (final (key, value) in opened) {
      _keepOpened(key, value);
    }
    _loaded = true;
    debugPrint('[SignalProtocolService] state read: ${_peers.length} accounts, ${_oneTimePreKeys.length} one-time '
        'prekeys, $bad record(s) did not parse');
  }

  void _forgetRecords() {
    _peers.clear();
    _states = 0;
    _signedPreKeys.clear();
    _oneTimePreKeys.clear();
    _batches = const [];
    _opened.keys.toList().forEach(_dropOpened);
    _unreadPeers.clear();
    _unreadOneTimePreKeys.clear();
    _storedIdentity = null;
  }

  /// Refuse every later operation: this account's state is being erased. Waits for the running ones.
  Future<void> close() async {
    _closed = true;
    await _gate.alone(() async => _store.raiseGeneration());
  }

  /// [body] inside the gate, with the state read. [clearIdentity] and a commit that failed can ask for another read
  /// between the read and the gate.
  Future<T> _whenLoaded<T>(
      Future<(T,)?> Function(Future<(T,)?> Function() entered) enter, Future<T> Function() body) async {
    for (;;) {
      await load();
      final done = await enter(() async {
        if (_closed) throw const SignalNotReady();
        return _loaded ? (await body(),) : null;
      });
      if (done != null) return done.$1;
    }
  }

  Future<T> _shared<T>(Future<T> Function() body) => _whenLoaded(_gate.shared, body);

  /// One operation with [snowId]: [body] changes a copy, which is committed, then published.
  Future<T> _withPeer<T>(String snowId, Future<T> Function(PeerWork work) body) async {
    final result = await _shared(() => _peerLanes.run(snowId, () async {
          if (_unreadPeers.contains(snowId)) await _readPeer(snowId);
          final work = PeerWork(snowId, _peers[snowId] ?? const PeerState(), _store.generation);
          try {
            final value = await body(work);
            await _commit(work);
            return value;
          } catch (_) {
            if (work.keepOnFailure) await _commit(work);
            rethrow;
          }
        }));
    _sweepWhenDue();
    return result;
  }

  Future<void> _readPeer(String snowId) async {
    final rows = await _store.loadPeer(snowId);
    final (state, _) = PeerState.decode(rows.where((r) => r.kind != StateKind.opened));
    _states += state.states - (_peers[snowId]?.states ?? 0);
    _peers[snowId] = state;
    for (final r in rows.where((r) => r.kind == StateKind.opened && !_openedGone.contains(r.key))) {
      try {
        _keepOpened(r.key, OpenedPlaintext.decode(r.value));
      } catch (_) {
        // A record that does not parse is as good as none.
      }
    }
    _unreadPeers.remove(snowId);
  }

  /// Write [work] and publish it, once. Throws [SignalStoreUnavailable].
  Future<void> _commit(PeerWork work) async {
    if (work.committed) return;
    work.committed = true;
    work.tidy();
    if (!work.hasChanges) return;
    final batch = StateBatch();
    work.writeTo(batch);
    try {
      await _store.apply(batch, generation: work.generation);
    } catch (_) {
      _unreadPeers.add(work.snowId);
      _unreadOneTimePreKeys.addAll(work.spentOneTimePreKeys);
      rethrow;
    }
    _publish(work);
  }

  void _publish(PeerWork work) {
    final before = _peers[work.snowId]?.states ?? 0;
    final after = _peers[work.snowId] = work.result;
    _states += after.states - before;
    work.spentOneTimePreKeys.forEach(_oneTimePreKeys.remove);
    work.opened.forEach(_keepOpened);
  }

  // ---------------------------------------------------------------------------
  // Whole-store operations
  // ---------------------------------------------------------------------------

  /// [body] with nothing else running; what was computed before it can no longer be written after it.
  Future<T> _alone<T>(Future<T> Function() body) => _whenLoaded(_gate.alone, () async {
        for (final snowId in _unreadPeers.toList()) {
          await _readPeer(snowId);
        }
        return body();
      });

  /// Write [batch], which is not about one account. When that fails, the whole state is read again.
  Future<void> _apply(StateBatch batch) async {
    if (batch.isEmpty) return;
    try {
      await _store.apply(batch, generation: _store.generation);
    } catch (_) {
      _loaded = false;
      rethrow;
    }
  }

  /// Change every account of [works], in one commit.
  Future<void> _commitAll(Iterable<PeerWork> works, [StateBatch? batch]) async {
    batch ??= StateBatch();
    for (final work in works) {
      work.writeTo(batch);
    }
    await _apply(batch);
    works.forEach(_publish);
  }

  PeerWork _workOf(String snowId) => PeerWork(snowId, _peers[snowId]!, _store.generation);

  /// The stored state belongs to the identity [publicKey]. That of another identity — sessions, opened plaintexts,
  /// prekeys: none of them opens anything any more — is removed. Returns whether it was.
  Future<bool> bindIdentity(Uint8List publicKey) => _alone(() async {
        final hex = bytesToHexKey(publicKey);
        if (_storedIdentity == hex) return false;
        final other = _storedIdentity != null;
        final batch = StateBatch()..put(StateKind.meta, identityKeyName, hex);
        if (other) {
          batch
            ..deletedKinds.addAll({..._sessionKinds, StateKind.spk, StateKind.opk})
            ..delete(StateKind.meta, preKeyBatchesKey);
        }
        await _apply(batch);
        _storedIdentity = hex;
        if (other) {
          for (final e in _peers.entries.toList()) {
            _peers[e.key] = PeerState(identityKey: e.value.identityKey);
          }
          _states = 0;
          _clearOpened();
          _signedPreKeys.clear();
          _oneTimePreKeys.clear();
          _batches = const [];
          _store.raiseGeneration();
        }
        return other;
      });

  static const Set<String> _sessionKinds = {
    StateKind.session, StateKind.archive, StateKind.base, StateKind.opened, //
  };

  /// Remove all sessions and opened plaintexts, but keep the prekeys (they open incoming prekey messages) and the
  /// base keys of the first messages that were opened: a replay of one must not make a session again (L-20).
  Future<void> clearAllSessions() => _alone(() async {
        final works = [for (final snowId in _peers.keys) _workOf(snowId)..removeSessions()];
        await _commitAll(
            works.where((w) => w.hasChanges).toList(), StateBatch()..deletedKinds.add(StateKind.opened));
        _clearOpened();
        _store.raiseGeneration();
        // An old store file that did not open is not this account's either.
        await _oldStore?.deleteFiles();
        debugPrint('[SignalProtocolService] All sessions cleared (prekeys and base keys kept)');
      });

  /// Drop this device's Signal identity, in memory and in the store: the X25519 pair and the Ed25519 signing key
  /// (both zeroed), the registration id, every prekey, every session and the peer keys learned from them, and our
  /// binding. The next [generateIdentityKeyPair] makes each of them anew — it reuses an Ed25519 key only while one is
  /// held here.
  ///
  /// W-21: an identity deleted with its account must not leave its Ed25519 key
  /// to the next account made on this install (the directory would link the
  /// two). W-20 D1: an identity key another account holds is replaced.
  ///
  /// Memory is cleared whatever happens to the store. After [close] only memory is.
  Future<void> clearIdentity() => _gate.alone(() async {
        _forgetRecords();
        _openedGone.clear();
        _provedIdentities.clear();
        forgetUnstoredIdentity();
        _store.raiseGeneration();
        if (!_closed) {
          // Read again: a store that could not be cleared must not come back as this identity's.
          _loaded = false;
          await _store.apply(
              StateBatch()
                ..deletedKinds.addAll({..._sessionKinds, StateKind.remote, StateKind.spk, StateKind.opk})
                ..delete(StateKind.meta, preKeyBatchesKey)
                ..delete(StateKind.meta, identityKeyName),
              generation: _store.generation);
        }
        debugPrint('[SignalProtocolService] Identity cleared');
      });

  /// Archive the sessions with every peer (see [archiveSession]). Returns how
  /// many peer devices had sessions.
  Future<int> archiveAllSessions() => _alone(() async {
        var n = 0;
        final works = <PeerWork>[];
        for (final snowId in _peers.keys) {
          final work = _workOf(snowId);
          final had = n;
          for (final device in work.devices.toList()) {
            if (work.archive(device) > 0) n++;
          }
          if (n > had) works.add(work..tidy());
        }
        await _commitAll(works);
        return n;
      });

  // ---------------------------------------------------------------------------
  // Age and the device-wide limit
  // ---------------------------------------------------------------------------

  /// States kept under base keys, of all accounts.
  int _states = 0;

  final Stopwatch _sinceSweep = Stopwatch();
  bool _sweeping = false;
  static const Duration _sweepEvery = Duration(minutes: 10);

  void _sweepWhenDue() {
    if (_sweeping || _closed) return;
    final due = TrustedTime.serverKnown && (!_sinceSweep.isRunning || _sinceSweep.elapsed >= _sweepEvery);
    if (!due && _states <= SignalLimits.statesPerDevice) return;
    _sweeping = true;
    // Not part of the caller's operation.
    Zone.root.run(() => unawaited(() async {
          try {
            await sweep();
          } catch (e) {
            debugPrint('[SignalProtocolService] sweep put off: ${errorLabel(e)}');
          } finally {
            _sweeping = false;
          }
        }()));
  }

  /// What goes by age, everywhere: archived sessions, base keys, skipped keys, opened plaintexts, superseded signed
  /// prekeys, an old store file that does not open. And the device-wide limit of kept states: accounts this user
  /// never vouched for lose theirs first, then those that have the most.
  Future<void> sweep() => _alone(() async {
        final works = {for (final snowId in _peers.keys) snowId: _workOf(snowId)..tidy(all: true)};
        var states = works.values.fold(0, (n, w) => n + w.result.states);
        if (states > SignalLimits.statesPerDevice) {
          final kept = <String, List<BaseKeyRecord>>{
            for (final w in works.values)
              w.snowId: [for (final b in w.result.bases.values) if (b.session != null) b]
                ..sort((a, b) => a.at.ms.compareTo(b.at.ms)),
          }..removeWhere((_, l) => l.isEmpty);
          final vouched = {for (final snowId in kept.keys) snowId: await _identityStore.isVouched(snowId)};
          for (; states > SignalLimits.statesPerDevice; states--) {
            final from = kept.keys.reduce((a, b) => vouched[a] != vouched[b]
                ? (vouched[a]! ? b : a)
                : (kept[a]!.length >= kept[b]!.length ? a : b));
            works[from]!.putBase(kept[from]!.removeAt(0).withSession(null));
            if (kept[from]!.isEmpty) kept.remove(from);
          }
        }
        final batch = StateBatch();
        final openedGone = <String>[], openedDated = <String, (OpenedPlaintext, OpenedPlaintext)>{};
        for (final MapEntry(:key, :value) in _opened.entries) {
          final at = value.at.settled();
          if (at.olderThan(openedLifetime)) {
            openedGone.add(key);
            batch.delete(StateKind.opened, key);
          } else if (!identical(at, value.at)) {
            final dated = OpenedPlaintext(value.plaintext, at);
            openedDated[key] = (value, dated);
            batch.put(StateKind.opened, key, dated.encode());
          }
        }
        await _commitAll(works.values.where((w) => w.hasChanges).toList(), batch);
        openedGone.forEach(_dropOpened);
        openedDated.forEach((key, change) {
          // forgetOpened() takes no lock: an entry that went meanwhile stays gone. Its row, written again here, goes
          // when this is done: the deletion waits for the gate.
          if (identical(_opened[key], change.$1)) _opened[key] = change.$2;
        });
        await _preKeyLane.run('', _retireLocked);
        await _oldStore?.deleteRefused(_store);
        if (TrustedTime.serverKnown) {
          _sinceSweep
            ..reset()
            ..start();
        }
      });

  // ---------------------------------------------------------------------------
  // This device's identity
  // ---------------------------------------------------------------------------

  /// Local identity key pair (X25519).
  X25519KeyPair? _identityKeyPair;

  /// Ed25519 identity key seed (for signing prekeys).
  Uint8List? _identitySigningKeySeed;

  /// Ed25519 identity public key (for prekey bundle).
  Uint8List? _identityVerifyKey;

  /// Registration ID for this device.
  int? _registrationId;

  static final _rng = Random.secure();

  /// Whether an identity key pair has been loaded or generated.
  bool get hasIdentityKey => _identityKeyPair != null;

  /// X25519 identity public key (for comparison).
  Uint8List? get identityPublicKey =>
      _identityKeyPair != null ? Uint8List.fromList(_identityKeyPair!.publicKey) : null;

  /// This device's identity for Sealed Sender seal / unseal — its public key and DH with it. The private key
  /// never leaves this service (Sealed Sender v3 design §4). Null before the identity exists.
  SealingIdentity? get sealingIdentity {
    final pair = _identityKeyPair;
    return pair == null ? null : _ServiceSealingIdentity(pair);
  }

  /// Get a remote peer's X25519 identity public key (learned during session creation).
  Uint8List? getRemoteIdentityKey(String recipientId) => _peers[recipientId]?.identityKey;

  /// B-2: our own Identity Binding, embedded in every type-2 (PreKey) message
  /// so the receiver can verify us offline. Installed by SignalSessionManager.
  LocalIdentityBinding? _localBinding;

  /// Install (or clear) our binding. Only embedded while it covers the
  /// current identity + Ed keys (a stale binding is never sent).
  void setLocalIdentityBinding(LocalIdentityBinding? binding) {
    _localBinding = binding;
  }

  LocalIdentityBinding? get localIdentityBinding => _localBinding;

  /// Access Ed25519 signing seed (for secure storage backup).
  Uint8List? get signingKeySeed =>
      _identitySigningKeySeed == null ? null : Uint8List.fromList(_identitySigningKeySeed!);

  /// Access Ed25519 verify key (for secure storage backup).
  Uint8List? get verifyKey => _identityVerifyKey;

  /// Access registration ID (for secure storage backup).
  int? get registrationId => _registrationId;

  /// Restore identity key pair from external storage (secure storage). Both keys are copied.
  void setIdentityKeyPair(Uint8List publicKey, Uint8List privateKey) {
    _identityKeyPair = X25519KeyPair(
      publicKey: Uint8List.fromList(publicKey),
      privateKey: Uint8List.fromList(privateKey),
    );
  }

  /// Restore registration ID from external storage.
  void setRegistrationId(int id) {
    _registrationId = id;
  }

  /// Forget the identity keys (zeroed) in memory only: they could not be stored, and an identity that is only here must not be
  /// used — the next start would make another. The stored state is untouched.
  void forgetUnstoredIdentity() {
    _identityKeyPair?.privateKey.fillRange(0, _identityKeyPair!.privateKey.length, 0);
    _identityKeyPair = null;
    _identitySigningKeySeed?.fillRange(0, _identitySigningKeySeed!.length, 0);
    _identitySigningKeySeed = null;
    _identityVerifyKey = null;
    _registrationId = null;
    _localBinding = null;
  }

  /// Generate Ed25519 signing key ONLY if missing. Does NOT touch _identityKeyPair.
  void generateSigningKeyIfMissing() {
    if (_identitySigningKeySeed != null) return;
    final signingKey = ed.SigningKey.generate();
    _identitySigningKeySeed = Uint8List.fromList(signingKey.seed);
    _identityVerifyKey = Uint8List.fromList(signingKey.verifyKey.toList());
    _registrationId ??= _rng.nextInt(0xFFFF);
  }

  /// Generate a new X25519 identity key pair.
  /// Also generates an Ed25519 signing key for prekey signatures.
  ///
  /// Returns { 'publicKey': Uint8List, 'privateKey': Uint8List }.
  Future<Map<String, dynamic>> generateIdentityKeyPair() async {
    _identityKeyPair = X25519KeyPair.generate();
    _registrationId ??= _rng.nextInt(0xFFFF);

    // Also generate an Ed25519 key pair for signing prekeys.
    // In production, this would be the user's identity Ed25519 key from
    // key_derivation.dart — but for the Signal layer we generate a fresh one.
    // The caller (IdentityManager) can override with setSigningKey().
    if (_identitySigningKeySeed == null) {
      final signingKey = ed.SigningKey.generate();
      _identitySigningKeySeed = Uint8List.fromList(signingKey.seed);
      _identityVerifyKey =
          Uint8List.fromList(signingKey.verifyKey.toList());
    }

    return {
      'publicKey': Uint8List.fromList(_identityKeyPair!.publicKey),
      'privateKey': Uint8List.fromList(_identityKeyPair!.privateKey),
    };
  }

  /// Set the Ed25519 signing key seed from the user's identity (from KeyDerivation).
  /// Call this after identity creation to link the Signal keys to the user identity.
  void setSigningKey(Uint8List ed25519Seed, Uint8List ed25519PublicKey) {
    _identitySigningKeySeed = Uint8List.fromList(ed25519Seed);
    _identityVerifyKey = Uint8List.fromList(ed25519PublicKey);
  }

  /// The identity keys. Asked for where they are used and not before: [clearIdentity] can come while an operation
  /// waits. Without them this device is not ready, which says nothing about the message in hand.
  (X25519KeyPair, Uint8List) _ensureIdentity() {
    final pair = _identityKeyPair, seed = _identitySigningKeySeed;
    if (pair == null || seed == null) throw const SignalNotReady();
    return (pair, seed);
  }

  // ---------------------------------------------------------------------------
  // Prekeys
  // ---------------------------------------------------------------------------

  /// One operation on this device's prekeys.
  Future<T> _withPreKeys<T>(Future<T> Function() body) => _shared(() => _preKeyLane.run('', () async {
        await _readOneTimePreKeys();
        return body();
      }));

  /// One-time prekeys of a commit that failed: those that are gone from the store are spent.
  Future<void> _readOneTimePreKeys() async {
    if (_unreadOneTimePreKeys.isEmpty) return;
    final ids = _unreadOneTimePreKeys.toSet();
    final there = {for (final r in await _store.loadKeys(StateKind.opk, ids.map((i) => '$i'))) int.parse(r.key)};
    for (final id in ids) {
      if (!there.contains(id)) _oneTimePreKeys.remove(id);
    }
    _unreadOneTimePreKeys.removeAll(ids);
  }

  static const Duration _spkRetireAfter = Duration(days: 30);

  /// One-time prekeys the server replaced, kept for messages still on their way.
  static const int replacedPreKeysKept = 500;

  /// Batches without an answer, after which the newest is sent again instead of making another.
  static const int unansweredBatches = 5;

  /// Generate a signed pre-key with the given [keyId], stored when this returns.
  /// Returns { 'keyId': int, 'publicKey': Uint8List, 'signature': Uint8List }.
  Future<Map<String, dynamic>> generateSignedPreKey(int keyId) => _withPreKeys(() async {
        final spk = PreKeyGenerator.generateSignedPreKey(keyId, _ensureIdentity().$2);
        final record = SignedPreKeyRecord(spk);
        await _apply(StateBatch()..put(StateKind.spk, '$keyId', record.encode()));
        _signedPreKeys[keyId] = record;
        return _signedPreKeyJson(spk);
      });

  static Map<String, dynamic> _signedPreKeyJson(SignedPreKey spk) => {
        'keyId': spk.keyId,
        'publicKey': Uint8List.fromList(spk.publicKey),
        'signature': Uint8List.fromList(spk.signature),
      };

  /// The newest signed prekey, when the server never accepted it (an upload without an answer): sent again instead of
  /// making one more. Null when there is none, or when another signing key made it.
  Map<String, dynamic>? get signedPreKeyToSendAgain {
    if (_signedPreKeys.isEmpty || _identityVerifyKey == null) return null;
    final newest = _signedPreKeys[_signedPreKeys.keys.reduce(max)]!;
    if (newest.acceptedAtMs != null || newest.supersededAt != null) return null;
    try {
      ed.VerifyKey(_identityVerifyKey!).verify(
        signature: ed.Signature(newest.key.signature),
        message: newest.key.publicKey,
      );
    } catch (_) {
      return null;
    }
    return _signedPreKeyJson(newest.key);
  }

  /// Generate a batch of one-time pre-keys starting from [startId], stored when this returns.
  ///
  /// Perf: The X25519 keypair generation loop (~7.9s for 100 keys on
  /// Galaxy S25 FE) is offloaded to an Isolate via `compute()` so the main
  /// isolate stays responsive — critical during restore/register where the
  /// user is about to interact with the PIN setup screen.
  Future<OneTimePreKeyBatch> generateOneTimePreKeys(int startId, int count) async {
    // pinenacl X25519KeyPair and our OneTimePreKey class are both serializable
    // across the isolate boundary (primitive fields + Uint8List).
    final keys = await compute(generateOneTimePreKeysIsolateWorker, (startId, count));
    return _withPreKeys(() async {
      final id = _batches.fold(PreKeyBatch.moved, (max, b) => b.id > max ? b.id : max) + 1;
      final batches = [..._batches, PreKeyBatch(id, PreKeyBatchState.unconfirmed)];
      final batch = StateBatch()..put(StateKind.meta, preKeyBatchesKey, PreKeyBatch.encodeAll(batches));
      final records = [for (final key in keys) OneTimePreKeyRecord(key, id)];
      for (final r in records) {
        batch.put(StateKind.opk, '${r.key.keyId}', r.encode());
      }
      await _apply(batch);
      _batches = batches;
      for (final r in records) {
        _oneTimePreKeys[r.key.keyId] = r;
      }
      return OneTimePreKeyBatch._(id, records);
    });
  }

  /// The batch to send again instead of making one: the newest, when the server refused it (it does not have it), or
  /// when [unansweredBatches] have no answer. Null: make one.
  OneTimePreKeyBatch? get oneTimePreKeysToSendAgain {
    final newest = _batches.lastOrNull;
    if (newest == null) return null;
    final unanswered = _batches.where((b) => b.state == PreKeyBatchState.unconfirmed).length;
    final again = newest.state == PreKeyBatchState.refused ||
        (newest.state == PreKeyBatchState.unconfirmed && unanswered >= unansweredBatches);
    if (!again) return null;
    final records = _oneTimePreKeys.values.where((r) => r.batch == newest.id).toList()
      ..sort((a, b) => a.key.keyId.compareTo(b.key.keyId));
    return records.isEmpty ? null : OneTimePreKeyBatch._(newest.id, records);
  }

  /// The server answered an upload of signed prekey [signedPreKeyId] and of the one-time prekeys [batch] (none:
  /// null). Without an answer nothing is called: the server may have them.
  ///
  /// [accepted]: the signed prekeys before it are superseded, the batches before [batch] replaced — of the replaced
  /// keys the newest [replacedPreKeysKept] stay.
  Future<void> preKeysAnswered({required int signedPreKeyId, int? batch, required bool accepted}) =>
      _withPreKeys(() async {
        final changes = StateBatch();
        final signed = <int, SignedPreKeyRecord>{};
        if (accepted) {
          final now = Stamp.now();
          for (final r in _signedPreKeys.values) {
            if (r.key.keyId == signedPreKeyId) {
              signed[r.key.keyId] = SignedPreKeyRecord(r.key, acceptedAtMs: now.ms); // the current one again, whatever was before
            } else if (r.supersededAt == null) {
              signed[r.key.keyId] = SignedPreKeyRecord(r.key, acceptedAtMs: r.acceptedAtMs, supersededAt: now);
            }
          }
          signed.forEach((id, r) => changes.put(StateKind.spk, '$id', r.encode()));
        }
        var batches = _batches;
        var gone = const <int>[];
        if (batch != null) {
          batches = [
            for (final b in _batches)
              if (b.id == batch)
                PreKeyBatch(b.id, accepted ? PreKeyBatchState.confirmed : PreKeyBatchState.refused)
              else if (accepted && b.id < batch)
                PreKeyBatch(b.id, PreKeyBatchState.replaced)
              else
                b,
          ];
          final replaced = {for (final b in batches) if (b.state == PreKeyBatchState.replaced) b.id};
          final old = [for (final r in _oneTimePreKeys.values) if (replaced.contains(r.batch)) r.key.keyId]..sort();
          if (old.length > replacedPreKeysKept) gone = old.sublist(0, old.length - replacedPreKeysKept);
          final left = {
            for (final r in _oneTimePreKeys.values) if (!gone.contains(r.key.keyId)) r.batch, //
          };
          batches = [
            for (final b in batches) if (b.state != PreKeyBatchState.replaced || left.contains(b.id)) b, //
          ];
          for (final id in gone) {
            changes.delete(StateKind.opk, '$id');
          }
          changes.put(StateKind.meta, preKeyBatchesKey, PreKeyBatch.encodeAll(batches));
        }
        await _apply(changes);
        _signedPreKeys.addAll(signed);
        _batches = batches;
        gone.forEach(_oneTimePreKeys.remove);
      });

  /// SC-38 §1.3-4: delete the private keys of signed prekeys superseded more than 30 days ago. Without it every old
  /// private key stays, and a recorded first message without a one-time prekey plus a later device extraction would
  /// open. Returns how many went.
  Future<int> retireSignedPreKeys() => _withPreKeys(_retireLocked);

  Future<int> _retireLocked() async {
    final batch = StateBatch();
    final gone = <int>[], dated = <int, SignedPreKeyRecord>{};
    for (final r in _signedPreKeys.values) {
      final superseded = r.supersededAt;
      if (superseded == null) continue;
      final at = superseded.settled();
      if (at.olderThan(_spkRetireAfter)) {
        gone.add(r.key.keyId);
        batch.delete(StateKind.spk, '${r.key.keyId}');
      } else if (!identical(at, superseded)) {
        final record = dated[r.key.keyId] =
            SignedPreKeyRecord(r.key, acceptedAtMs: r.acceptedAtMs, supersededAt: at);
        batch.put(StateKind.spk, '${r.key.keyId}', record.encode());
      }
    }
    await _apply(batch);
    gone.forEach(_signedPreKeys.remove);
    _signedPreKeys.addAll(dated);
    return gone.length;
  }

  /// When the newest accepted signed prekey was accepted (null: none recorded).
  DateTime? get lastSignedPreKeyAcceptedAt {
    final times = [for (final r in _signedPreKeys.values) ?r.acceptedAtMs];
    return times.isEmpty ? null : DateTime.fromMillisecondsSinceEpoch(times.reduce(max));
  }

  /// Public key of the locally-held signed prekey [keyId], or null if we do not
  /// hold its private key. Used by SPK self-heal to reconcile the local store
  /// against the server's advertised signed prekey (compare-by-pubkey).
  Uint8List? signedPreKeyPublicKey(int keyId) => _signedPreKeys[keyId]?.key.publicKey;

  /// Whether any signed prekey private key is held locally.
  bool get hasAnySignedPreKey => _signedPreKeys.isNotEmpty;

  /// Whether the one-time prekey [keyId] is still held (Sealed Sender v3 design §8: it goes only when the first
  /// message that used it decrypts).
  @visibleForTesting
  bool hasOneTimePreKey(int keyId) => _oneTimePreKeys.containsKey(keyId);

  /// The batches of one-time prekeys (tests).
  @visibleForTesting
  List<PreKeyBatch> get debugBatches => _batches;

  /// Build a PreKey bundle suitable for uploading to the server, with the newest signed prekey.
  Future<Map<String, dynamic>> getPreKeyBundle() => _shared(() async {
        final (pair, _) = _ensureIdentity();
        if (_signedPreKeys.isEmpty) {
          throw SignalProtocolException(
            'No signed prekey available. Call generateSignedPreKey() first.',
          );
        }
        return {
          'identityKey': Uint8List.fromList(pair.publicKey),
          'identityKeyEd25519': _identityVerifyKey != null ? Uint8List.fromList(_identityVerifyKey!) : null,
          'signedPreKey': _signedPreKeyJson(_signedPreKeys[_signedPreKeys.keys.reduce(max)]!.key),
          'registrationId': _registrationId,
        };
      });

  // ---------------------------------------------------------------------------
  // Opened plaintexts (Sealed Sender v3 design §15.3)
  // ---------------------------------------------------------------------------
  //
  // Plaintexts of messages opened but not handled yet, keyed by the hex SHA-256 of the sealed envelope's ephemeral
  // key. Written in the same commit as the ratchet step that opened them; one goes when its result is stored
  // ([forgetOpened]), after [openedLifetime], or beyond [openedMax] entries or [openedMaxBytes] bytes (oldest first).
  // A dropped plaintext is zeroed.

  static const int openedMax = 2000;

  /// F-11: a sender cannot grow the store past this. A plaintext larger than it is not kept (a copy of its message
  /// then reads as a plain duplicate).
  static const int openedMaxBytes = 4 * 1024 * 1024;

  /// The largest Sealed Sender window (8 days): a redelivery older than it is refused by unseal anyway.
  static const Duration openedLifetime = Duration(milliseconds: sealedMaxWindowMs);

  /// The buffer held for [key] itself (not a copy) — tests check that a dropped one is zeroed.
  @visibleForTesting
  Uint8List? debugOpenedBuffer(Uint8List key) => _opened[bytesToHexKey(key)]?.plaintext;

  /// Rows to delete.
  final Set<String> _openedGone = {};
  bool _deletingOpened = false;

  /// Into memory: the row is in the store.
  void _keepOpened(String key, OpenedPlaintext value) {
    _openedGone.remove(key);
    _dropOpened(key);
    _opened[key] = value;
    _openedBytes += value.plaintext.length;
    while (_opened.length > openedMax || _openedBytes > openedMaxBytes) {
      final oldest = _opened.keys.first;
      _dropOpened(oldest);
      _deleteOpenedRow(oldest);
    }
  }

  /// Out of memory, zeroed. Returns whether it was there.
  bool _dropOpened(String key) {
    final gone = _opened.remove(key);
    if (gone == null) return false;
    _openedBytes -= gone.plaintext.length;
    gone.plaintext.fillRange(0, gone.plaintext.length, 0);
    return true;
  }

  void _clearOpened() {
    _opened.keys.toList().forEach(_dropOpened);
    _openedGone.clear();
  }

  /// Delete the row soon, with others. A failed attempt is made up for by the next one; what is left when the app is
  /// killed goes by its age.
  void _deleteOpenedRow(String key) {
    _openedGone.add(key);
    if (_deletingOpened) return;
    _deletingOpened = true;
    Zone.root.run(() => scheduleMicrotask(() async {
          try {
            await _gate.shared(() async {
              while (_openedGone.isNotEmpty && !_closed) {
                final gone = _openedGone.toList();
                final batch = StateBatch();
                for (final key in gone) {
                  batch.delete(StateKind.opened, key);
                }
                await _store.apply(batch, generation: _store.generation);
                _openedGone.removeAll(gone);
              }
            });
          } catch (e) {
            debugPrint('[SignalProtocolService] opened rows not deleted yet: ${errorLabel(e)}');
          } finally {
            _deletingOpened = false;
          }
        }));
  }

  /// The kept plaintext of the envelope whose ephemeral-key hash is [key], or null.
  Uint8List? openedFor(Uint8List key) {
    final entry = _opened[bytesToHexKey(key)];
    if (entry == null || entry.at.olderThan(openedLifetime)) return null;
    return Uint8List.fromList(entry.plaintext);
  }

  /// Drop the kept plaintext of [key] — its result is stored. Returns whether there was one.
  bool forgetOpened(Uint8List key) {
    final hex = bytesToHexKey(key);
    if (!_dropOpened(hex)) return false;
    _deleteOpenedRow(hex);
    return true;
  }

  // ---------------------------------------------------------------------------
  // Archiving
  // ---------------------------------------------------------------------------

  /// Archive all sessions for [recipientId]:[deviceId] instead of deleting them: they open in-flight messages of the
  /// old ratchet state for an hour, and go on under their base keys after it. A fresh X3DH session can follow.
  Future<void> archiveSession(String recipientId, String deviceId) =>
      _withPeer(recipientId, (work) async => work.archive(deviceId));

  /// Archive the sessions with EVERY device of [recipientId] (see
  /// [archiveSession]) — for when the device id the peer now uses is not
  /// known. Returns how many devices had sessions.
  Future<int> archiveSessionsOf(String recipientId) => _withPeer(recipientId, (work) async {
        final n = work.devices.toList().where((device) => work.archive(device) > 0).length;
        if (n > 0) debugPrint('[SignalProtocolService] archived the sessions with $n device(s) of an account');
        return n;
      });

  // ---------------------------------------------------------------------------
  // B-2 Identity Binding v1 — admission
  // ---------------------------------------------------------------------------

  /// P1-6 (2026-04-18): mask sessionKey ("recipientId:deviceId") for
  /// log + exception messages so PII (the full SnowChat ID + device ID)
  /// does not leak into stack traces, crash reports, or device logs.
  ///
  /// Format: first 8 chars + "..." + last 4 chars. SnowChat IDs are
  /// 36 chars ("snow" + 32 hex), so the prefix preserves enough to
  /// distinguish peers in a small contact set without exposing the
  /// full identifier. Device IDs (typically UUID v4) are reduced to
  /// the last segment.
  ///
  /// Example: "snowabcdef0123456789...:deviceXYZ" → "snowabcd...eXYZ"
  static String _maskSessionKey(String sessionKey) {
    if (sessionKey.length <= 12) return sessionKey;
    return '${sessionKey.substring(0, 8)}...${sessionKey.substring(sessionKey.length - 4)}';
  }

  /// Send-side admission for the bundle of [snowId]:[deviceId]. An identity store that cannot be read or written is a
  /// [SignalNotReady]: nothing was decided about the peer.
  Future<AdmittedIdentity> _admitForSend({
    required String snowId,
    required String deviceId,
    required _Bundle bundle,
  }) async {
    final store = _identityStore;
    final admission = IdentityAdmission(store);
    try {
      if (bundle.bindingUnparseable) {
        throw admission.reject(snowId, IdentityBindingFailure.badFormat);
      }
      final binding = bundle.binding;
      if (binding == null) throw await admission.refuseUnbound(snowId);
      final account = bundle.accountPublicKey ?? (await store.getFresh(snowId))?.accountPublicKey;
      if (account == null) {
        throw admission.reject(snowId, IdentityBindingFailure.badFormat);
      }
      return await admission.admitBound(
        snowId: snowId,
        deviceId: deviceId,
        identityKey: bundle.identityKey,
        ed25519: bundle.ed25519,
        accountPublicKey: account,
        epoch: binding.epoch,
        signature: binding.signature,
      );
    } on SignalProtocolException {
      rethrow;
    } catch (e) {
      if (isDeviceFailure(e)) rethrow;
      throw SignalNotReady(e);
    }
  }

  /// Receive-side admission for a PreKey message: the embedded binding, verified offline. A prekey message without
  /// one is refused at once — every build since 1000 binds its prekey messages, and asking the identity directory
  /// about the sender would tell the server whether this device knows that account (Sealed Sender v3 design
  /// §15.8). Never touches the network. [commit]: false only checks — the identity is recorded once the message
  /// opened (L-26).
  Future<AdmittedIdentity> _admitForReceive({
    required String snowId,
    required String sessionDeviceId,
    required String? envelopeDeviceId,
    required _PreKeyMessageData parsed,
    required bool commit,
  }) async {
    final store = _identityStore;
    final admission = IdentityAdmission(store);
    final headerIk = parsed.identityKey;
    try {
      if (parsed.bindingUnparseable) {
        throw admission.reject(snowId, IdentityBindingFailure.badFormat);
      }
      final emb = parsed.binding;
      if (emb != null) {
        // The binding must name the device whose session this becomes (L-21), and
        // the device the envelope / sealed certificate names when there is one.
        if (emb.deviceId != sessionDeviceId ||
            (envelopeDeviceId != null &&
                envelopeDeviceId.isNotEmpty &&
                emb.deviceId != envelopeDeviceId)) {
          throw admission.reject(snowId, IdentityBindingFailure.deviceMismatch);
        }
        // The signature is checked over the X3DH HEADER IK: a header carrying
        // any other IK than the one the account signed fails here.
        return await admission.admitBound(
          snowId: snowId,
          deviceId: emb.deviceId,
          identityKey: headerIk,
          ed25519: emb.ed25519,
          accountPublicKey: emb.accountPublicKey,
          epoch: emb.epoch,
          signature: emb.signature,
          commit: commit,
        );
      }

      // No embedded binding: refused (downgrade when latched, else binding
      // required) — no directory lookup.
      throw await admission.refuseUnbound(snowId);
    } on SignalProtocolException {
      rethrow;
    } catch (e) {
      if (isDeviceFailure(e)) rethrow;
      throw SignalNotReady(e);
    }
  }

  /// Accounts whose prekey message carried a binding that verified in this run, the identity key it named and its
  /// epoch.
  final Map<String, (Uint8List, int)> _provedIdentities = {};
  static const int _provedMax = 500;

  void _noteProved(String snowId, Uint8List identityKey, int epoch) {
    // A late message of an earlier identity does not replace the newer proof.
    if ((_provedIdentities[snowId]?.$2 ?? epoch) > epoch) return;
    _provedIdentities.remove(snowId);
    _provedIdentities[snowId] = (Uint8List.fromList(identityKey), epoch);
    if (_provedIdentities.length > _provedMax) _provedIdentities.remove(_provedIdentities.keys.first);
  }

  /// The epoch of the binding with which the account [snowId] proved [identityKey] to this device in this run, or
  /// null. An identity is recorded only once its first message opened (L-26): this says who a message that did not
  /// open is from.
  int? provedEpoch(String snowId, Uint8List identityKey) {
    final proved = _provedIdentities[snowId];
    return proved != null && constantTimeEquals(proved.$1, identityKey) ? proved.$2 : null;
  }

  /// §5.6: if [snowId] is bound, purge every session (active, archived, kept under a base key) whose remote IK
  /// differs from the bound IK. Returns the purge count. When the identity store cannot be read it is not known which
  /// sessions may be used: [SignalNotReady].
  Future<int> enforceBoundSessions(String snowId) => _withPeer(snowId, _enforceBound);

  Future<int> _enforceBound(PeerWork work) async {
    try {
      final rec = await _identityStore.get(work.snowId);
      if (rec == null || !rec.bound || !work.hasNotMatching(rec.identityKey!)) return 0;
      // Destructive path: confirm against storage, not the in-memory cache —
      // another isolate may have accepted a newer bound identity.
      final fresh = await _identityStore.getFresh(work.snowId);
      if (fresh == null || !fresh.bound) return 0;
      return work.purgeNotMatching(fresh.identityKey!);
    } catch (e) {
      if (isDeviceFailure(e)) rethrow;
      throw SignalNotReady(e);
    }
  }

  // ---------------------------------------------------------------------------
  // Session Management (X3DH)
  // ---------------------------------------------------------------------------

  /// Create a new session with [recipientId]:[deviceId] using the
  /// provided [preKeyBundle] fetched from the server.
  ///
  /// Performs X3DH as the initiator (Alice). [unlessActive]: do nothing when there is a session by now — the bundle
  /// was fetched outside the lane. Returns whether one was made.
  Future<bool> createSession({
    required String recipientId,
    required String deviceId,
    required Map<String, dynamic> preKeyBundle,
    bool unlessActive = false,
  }) async {
    assert(
      recipientId.length == 36 && recipientId.startsWith('snow'),
      'Invalid SnowChat ID format',
    );
    _ensureIdentity();
    // Vuln 2 (Stage A): a bundle without the Ed25519 identity key is refused —
    // the server can leave it out to have the signature not verified.
    final bundle = _Bundle.parse(preKeyBundle);
    if (!verifyEd25519Strict(bundle.ed25519, bundle.signedPreKey, bundle.signedPreKeySignature)) {
      throw const SignalProtocolException(
          'Prekey bundle refused: the signature of the signed prekey does not verify',
          code: badPreKeyBundleCode);
    }

    return _withPeer(recipientId, (work) async {
      if (unlessActive) {
        await _enforceBound(work);
        if (work.sessionsWith(deviceId).isNotEmpty) return false;
      }
      // B-2 Identity Binding v1: admission BEFORE X3DH. A valid account-signed
      // binding (highest-epoch device already selected by the caller) is
      // verified and recorded; a missing binding is refused.
      final admitted = await _admitForSend(snowId: recipientId, deviceId: deviceId, bundle: bundle);
      work.purgeNotMatching(admitted.identityKey);

      final (pair, _) = _ensureIdentity();
      final X3DHResult x3dhResult;
      try {
        x3dhResult = X3DH.initiateSession(
          identityKeyPrivate: pair.privateKey,
          remoteIdentityKey: bundle.identityKey,
          remoteSignedPreKey: bundle.signedPreKey,
          remoteOneTimePreKey: bundle.oneTimePreKey,
        );
      } catch (_) {
        throw const SignalProtocolException('Prekey bundle refused: X3DH does not take one of its keys',
            code: badPreKeyBundleCode);
      }

      // Initialize Double Ratchet as sender
      final session = DoubleRatchetSession.initSender(x3dhResult.sharedSecret, bundle.signedPreKey)
        // Prekey message metadata, until the peer answers.
        ..ephemeralPublicKey = x3dhResult.ephemeralPublicKey
        ..isPreKeySession = true
        ..preKeySignedPreKeyId = bundle.signedPreKeyId
        ..preKeyOneTimePreKeyId = bundle.oneTimePreKeyId
        ..remoteIdentityKey = Uint8List.fromList(bundle.identityKey);

      work
        ..setSessions(deviceId, [...work.sessionsWith(deviceId), session.toJson()])
        // Phase 10.1: the remote identity key, for Sealed Sender seal().
        ..identityKey = bundle.identityKey;
      debugPrint('[SignalProtocolService] Session created with '
          '${_maskSessionKey('$recipientId:$deviceId')} via X3DH');
      return true;
    });
  }

  /// Whether there is an active session with the device. One that does not match the peer's bound identity key does
  /// not count (§5.6: it is purged here, so the caller re-runs X3DH).
  Future<bool> hasSession(String recipientId, String deviceId) => _withPeer(recipientId, (work) async {
        await _enforceBound(work);
        return work.sessionsWith(deviceId).isNotEmpty;
      });

  // ---------------------------------------------------------------------------
  // Message Encryption / Decryption (Double Ratchet)
  // ---------------------------------------------------------------------------

  /// [session], which came from [before], as it is stored.
  static SessionJson _stored(DoubleRatchetSession session, SessionJson before) =>
      ageSkippedKeys(session.toJson(), before: before, lifetime: SignalLimits.skippedKeyFor);

  /// Encrypt [plaintext] for the session with [recipientId]:[deviceId].
  /// Returns { 'ciphertext': Uint8List, 'messageType': int }.
  ///
  /// messageType: 1 = normal ciphertext, 2 = pre-key message (first message).
  ///
  /// The step of the ratchet is in the store when this returns: a ciphertext whose step could not be written never
  /// leaves (P-02).
  ///
  /// IMPORTANT: Never log the plaintext content.
  Future<Map<String, dynamic>> encryptMessage({
    required String recipientId,
    required String deviceId,
    required Uint8List plaintext,
  }) =>
      _withPeer(recipientId, (work) async {
        // B-2 §5.6 backstop: never encrypt on a session whose remote IK differs
        // from the peer's bound identity key.
        await _enforceBound(work);
        final sessions = work.sessionsWith(deviceId);
        if (sessions.isEmpty) {
          throw SignalProtocolException(
            'No session for ${_maskSessionKey('$recipientId:$deviceId')}. Call createSession() first.',
          );
        }
        // Phase 6.8: the most recently used session.
        final before = sessions.last;
        final session = DoubleRatchetSession.fromJson(before);
        final isPreKey = session.isPreKeySession;
        // A prekey message without our identity key is one nobody can read.
        final ikNow = isPreKey ? _ensureIdentity().$1.publicKey : null;
        final encrypted = session.encrypt(plaintext);
        work.setSessions(deviceId, [...sessions.take(sessions.length - 1), _stored(session, before)]);

        // B-2: embed our account-signed binding in every PreKey message, but only
        // while it covers our CURRENT identity + Ed keys.
        EmbeddedIdentityBinding? embedded;
        final local = _localBinding;
        final edNow = _identityVerifyKey;
        if (isPreKey &&
            local != null &&
            ikNow != null &&
            edNow != null &&
            constantTimeEquals(local.identityKey, ikNow) &&
            constantTimeEquals(local.ed25519, edNow)) {
          embedded = local.embedded;
        }

        // Serialize the encrypted message into a transport format
        final payload = _serializeEncryptedMessage(
          encrypted,
          isPreKey: isPreKey,
          identityKey: ikNow,
          ephemeralKey: isPreKey ? session.ephemeralPublicKey : null,
          signedPreKeyId: isPreKey ? session.preKeySignedPreKeyId : null,
          oneTimePreKeyId: isPreKey ? session.preKeyOneTimePreKeyId : null,
          identityBinding: embedded,
        );

        // Do NOT clear the prekey state here. libsignal keeps emitting PreKey
        // (type-2) messages until the initiator DECRYPTS an inbound message from the
        // peer (proof the peer bootstrapped the session) — see _clearPrekeyState,
        // called when a session opened an inbound message. Clearing after the
        // first SEND (the old behavior) made every later message type-1, so a
        // receive-first peer whose only bootstrap-capable (type-2) message was lost
        // could never establish the inbound session (broke group key delivery and
        // sealed first-contact). Emitting the same X3DH header repeatedly is safe:
        // the receiver consumes the OPK exactly once (decryptMessage trials the
        // existing session before _receiveSession) and the send chain advances
        // normally — only the wire wrapper differs.

        return {
          'ciphertext': payload,
          'messageType': isPreKey ? 2 : 1,
        };
      });

  /// Retire a session's pending-PreKey state once the peer has proven they
  /// bootstrapped it (i.e. we successfully decrypted an INBOUND message on it).
  /// After this, encryptMessage emits normal (type-1) messages for the session.
  /// Idempotent: a no-op on receiver sessions / already-established sessions.
  ///
  /// MUST be called ONLY on the specific session that decrypted the inbound
  /// message (never a blanket clear across a peer's sessions): in a concurrent-
  /// initiation (glare) race, blanket-clearing would flip an initiator session
  /// the peer has not yet received to type-1 and make it permanently
  /// undecryptable.
  void _clearPrekeyState(DoubleRatchetSession session) {
    if (!session.isPreKeySession) return;
    session.isPreKeySession = false;
    session.ephemeralPublicKey = null;
    session.preKeySignedPreKeyId = null;
    session.preKeyOneTimePreKeyId = null;
  }

  /// Decrypt [ciphertext] from [senderId]:[deviceId]. The state it leaves — and, with [keepOpenedAs], the plaintext
  /// under that key ([openedFor]) — is in the store when this returns.
  ///
  /// Prekey messages (type 2): the sender's embedded binding is verified offline before anything else — signature
  /// over (sender snowId, binding deviceId, epoch, X3DH header IK, binding Ed), binding deviceId ==
  /// [envelopeDeviceId] (envelope / sealed certificate), epoch latch — and recorded once the message opened (L-26).
  /// Without a binding the message is refused. For a bound peer, sessions whose remote IK differs from the bound IK
  /// are purged (§5.6).
  ///
  /// A-14 (SC-32): [certifiedIdentityKey] is the X25519 identity key the sealed sender certificate vouches for (every
  /// inbound 1:1 path is sealed). Only sessions established with that identity are tried — active and archived — and
  /// a prekey message whose X3DH identity differs is refused before anything else.
  ///
  /// Throws [DuplicateMessageException] / [DuplicatePreKeyMessageException] for a copy, [MessageKeyEvictedException] /
  /// [MessageGapException] when no session opened the message and one said why, [MalformedMessageException],
  /// [IdentityBindingInvalidException], a device failure as it is, else [SignalProtocolException].
  ///
  /// IMPORTANT: Never log the returned plaintext.
  Future<Uint8List> decryptMessage({
    required String senderId,
    required String deviceId,
    required Uint8List ciphertext,
    required int messageType,
    required Uint8List certifiedIdentityKey,
    String? envelopeDeviceId,
    Uint8List? keepOpenedAs,
  }) async {
    // Sealed Sender v3 design §15.3: the plaintext is written in the same commit as the ratchet state that produced
    // it, so the store never holds the one without the other.
    void keep(PeerWork work, Uint8List plaintext) {
      if (keepOpenedAs == null || plaintext.length > openedMaxBytes) return;
      work.opened[bytesToHexKey(keepOpenedAs)] = OpenedPlaintext(Uint8List.fromList(plaintext), Stamp.now());
    }

    if (messageType != 2) {
      final encrypted = _deserializeNormalMessage(ciphertext);
      return _withPeer(senderId, (work) async {
        // B-2 §5.6: a bound peer's sessions with a different remote IK are purged before decrypting — never used.
        await _enforceBound(work);
        final why = _WhyNot();
        final plaintext = _openActive(work, deviceId, encrypted, certifiedIdentityKey, why) ??
            _openArchived(work, deviceId, encrypted, certifiedIdentityKey, why);
        if (plaintext == null) {
          why.throwIfKnown();
          throw SignalProtocolException(
            'No session in ${_maskSessionKey('$senderId:$deviceId')} could decrypt the message '
            '(${work.sessionsWith(deviceId).length} active + ${work.archivedWith(deviceId).length} archived '
            'sessions tried).',
            code: noSessionOpensCode,
          );
        }
        keep(work, plaintext);
        return plaintext;
      });
    }

    final parsed = _deserializePreKeyMessage(ciphertext);
    // Sealed Sender Step 9, enforced here as well as by the callers'
    // resolveSealedMessageType(): the X3DH initiator is the certified one.
    if (!constantTimeEquals(parsed.identityKey, certifiedIdentityKey)) {
      throw SignalProtocolException('Sealed message rejected');
    }
    return _withPeer(senderId, (work) async {
      Future<void> admit({required bool commit}) async {
        final admitted = await _admitForReceive(
          snowId: senderId,
          sessionDeviceId: deviceId,
          envelopeDeviceId: envelopeDeviceId,
          parsed: parsed,
          commit: commit,
        );
        if (commit) work.purgeNotMatching(admitted.identityKey);
      }

      await admit(commit: false);
      _noteProved(senderId, parsed.identityKey, parsed.binding!.epoch);

      final message = parsed.encryptedMessage;
      final digest = _messageDigest(message);
      final why = _WhyNot();
      // SC-38 §1.3-5: a state was already made from this base key — only it
      // may open the message; anything it cannot open is a duplicate (a
      // replay, or a copy after the ratchet moved on) and is dropped.
      final base = work.baseFor(parsed.ephemeralKey);
      final plaintext = base != null
          ? _openWithBaseKey(work, base, message, digest, certifiedIdentityKey)
          : _openActive(work, deviceId, message, certifiedIdentityKey, why);
      if (plaintext != null) {
        await admit(commit: true);
        keep(work, plaintext);
        return plaintext;
      }

      if (work.baseKeyCount >= SignalLimits.baseKeysPerAccount) {
        throw const SignalProtocolException('Too many first messages of one account', code: prekeyNotDecryptedCode);
      }

      // From reading the one-time prekey to the commit that spends it nothing else uses the prekeys: two first
      // messages cannot both make a session of one key.
      return _preKeyLane.run('', () async {
        await _readOneTimePreKeys();
        // Persistent-PreKey (Tier 2) reset-race guard: a re-sent type-2 can arrive
        // after the peer reset the session and its one-time prekey was already
        // spent by the first copy. The archive is asked before giving up, as type-1 does.
        Future<Uint8List> fromArchiveOr(Object Function() failure) async {
          final plaintext = _openArchived(work, deviceId, message, certifiedIdentityKey, why);
          if (plaintext == null) {
            why.throwIfKnown();
            throw failure();
          }
          await admit(commit: true);
          keep(work, plaintext);
          return plaintext;
        }

        final DoubleRatchetSession session;
        try {
          session = _deriveReceivedSession(parsed);
        } on SignalNotReady {
          rethrow; // nothing about the message
        } catch (e) {
          return fromArchiveOr(() => e is SignalProtocolException
              ? e
              // A1: X3DH refused a key of the header (a small-order point).
              : MalformedMessageException('Pre-key message carries an invalid X3DH key (${errorLabel(e)})'));
        }
        final Uint8List plaintext;
        try {
          plaintext = session.decrypt(message);
        } catch (e) {
          // The new session was never kept, and its one-time prekey stays.
          why.note(e);
          return fromArchiveOr(() => SignalProtocolException(
                'Pre-key message for ${_maskSessionKey('$senderId:$deviceId')} did not decrypt '
                '(a new session and every archived session tried)',
                code: prekeyNotDecryptedCode,
              ));
        }
        await admit(commit: true);
        work
          ..putBase(BaseKeyRecord(
            hash: baseKeyHash(parsed.ephemeralKey),
            point: baseKeyPoint(parsed.ephemeralKey),
            device: deviceId,
            at: Stamp.now(),
            seen: [digest],
          ))
          // Existing sessions are KEPT for in-flight messages of an older shared secret.
          ..setSessions(deviceId, [...work.sessionsWith(deviceId), _stored(session, const {})])
          ..identityKey = parsed.identityKey;
        final opkId = parsed.oneTimePreKeyId;
        if (opkId != null) work.spentOneTimePreKeys.add(opkId);
        keep(work, plaintext);
        await _commit(work);
        debugPrint('[SignalProtocolService] Session received from ${_maskSessionKey('$senderId:$deviceId')} via X3DH');
        return plaintext;
      });
    });
  }

  /// The session as receiver of [parsed]. Changes nothing: identity admission has run, and the one-time prekey is
  /// spent only by the commit of a first message that opened (Sealed Sender v3 design §8).
  DoubleRatchetSession _deriveReceivedSession(_PreKeyMessageData parsed) {
    final (pair, _) = _ensureIdentity();
    final spk = _signedPreKeys[parsed.signedPreKeyId]?.key;
    if (spk == null) throw const SignalProtocolException('The signed prekey of this message is not held', code: signedPreKeyNotHeldCode);
    final opkId = parsed.oneTimePreKeyId;
    final opk = opkId == null ? null : _oneTimePreKeys[opkId]?.key;
    if (opkId != null && opk == null) {
      // P0 fail-loud (2026-05-05): the sender ran the 5-DH path. Going ahead without the one-time prekey would run
      // 4-DH → different shared secrets → every message decrypts as garbage.
      throw const SignalProtocolException('The one-time prekey of this message is not held');
    }
    final sharedSecret = X3DH.receiveSession(
      identityKeyPrivate: pair.privateKey,
      signedPreKeyPrivate: spk.privateKey,
      oneTimePreKeyPrivate: opk?.privateKey,
      remoteIdentityKey: parsed.identityKey,
      remoteEphemeralKey: parsed.ephemeralKey,
    );
    return DoubleRatchetSession.initReceiver(sharedSecret, spk.privateKey, spk.publicKey)
      ..remoteIdentityKey = Uint8List.fromList(parsed.identityKey)
      ..remoteBaseKey = Uint8List.fromList(parsed.ephemeralKey);
  }

  /// Open [message] with a copy of [session]: the session after it and the plaintext, or null. A copy of a message
  /// this session opened is a [DuplicateMessageException] (Sealed Sender v3 design §7.2): no other session may open
  /// it, and it is no failure.
  ///
  /// A-14 (SC-32): only a session established with the identity the sealed sender certificate vouches for is tried.
  (SessionJson, Uint8List)? _tryOpen(
      SessionJson session, EncryptedMessage message, Uint8List certifiedIdentityKey, _WhyNot why) {
    final copy = DoubleRatchetSession.fromJson(session);
    if (!constantTimeEquals(copy.remoteIdentityKey, certifiedIdentityKey)) return null;
    try {
      final plaintext = copy.decrypt(message);
      _clearPrekeyState(copy);
      return (_stored(copy, session), plaintext);
    } on DuplicateMessageException {
      rethrow;
    } catch (e) {
      why.note(e);
      return null;
    }
  }

  /// Newest first; the session that opened it becomes the most recently used.
  Uint8List? _openActive(
      PeerWork work, String device, EncryptedMessage message, Uint8List certifiedIdentityKey, _WhyNot why,
      {bool Function(SessionJson session)? only}) {
    final list = work.sessionsWith(device);
    for (var i = list.length - 1; i >= 0; i--) {
      if (only != null && !only(list[i])) continue;
      final result = _tryOpen(list[i], message, certifiedIdentityKey, why);
      if (result == null) continue;
      work.setSessions(device, [...list.take(i), ...list.skip(i + 1), result.$1]);
      return result.$2;
    }
    return null;
  }

  /// Phase 10 Mechanism 0: in-flight messages of a ratchet state archived since.
  Uint8List? _openArchived(
      PeerWork work, String device, EncryptedMessage message, Uint8List certifiedIdentityKey, _WhyNot why,
      {bool Function(SessionJson session)? only}) {
    final list = work.archivedWith(device);
    for (var i = list.length - 1; i >= 0; i--) {
      if (only != null && !only(list[i].session)) continue;
      final result = _tryOpen(list[i].session, message, certifiedIdentityKey, why);
      if (result == null) continue;
      work.setArchived(device, [...list.take(i), ArchivedSession(result.$1, list[i].at), ...list.skip(i + 1)]);
      return result.$2;
    }
    return null;
  }

  /// F-14 (R-09): what names one prekey message under its base key — its ratchet key, counters and ciphertext.
  static String _messageDigest(EncryptedMessage m) {
    final counters = ByteData(8)
      ..setUint32(0, m.messageNumber)
      ..setUint32(4, m.previousChainLength);
    return crypto_hash.sha256
        .convert([...m.ratchetPublicKey, ...counters.buffer.asUint8List(), ...m.ciphertext])
        .toString();
  }

  /// A prekey message whose base key made a state before: only that state may open it — never a new session, a reset
  /// or a receipt (design §1.3-5).
  ///
  /// F-14 (R-09): the [DuplicatePreKeyMessageException] says whether this exact message was seen under the base key
  /// (opened, or refused and shown as lost — a plain copy, dropped silently) or refused: a real message the state
  /// could not open, which the caller shows as lost and then reports with [refusalShown]. Until then it is refused
  /// again each time it comes, without being tried.
  Uint8List _openWithBaseKey(PeerWork work, BaseKeyRecord base, EncryptedMessage message, String digest,
      Uint8List certifiedIdentityKey) {
    if (base.seen.contains(digest)) throw const DuplicatePreKeyMessageException(alreadySeen: true);
    final refusal = RefusedFirstMessage._(work.snowId, base.hash, digest);
    if (base.refused.contains(digest)) throw DuplicatePreKeyMessageException(alreadySeen: false, refusal: refusal);

    bool made(SessionJson session) {
      final hex = session['remoteBaseKey'];
      return hex is String && baseKeyHash(hexToBytesStrict(hex)) == base.hash;
    }

    final why = _WhyNot();
    Uint8List? plaintext;
    try {
      plaintext = _openActive(work, base.device, message, certifiedIdentityKey, why, only: made) ??
          _openArchived(work, base.device, message, certifiedIdentityKey, why, only: made);
      if (plaintext == null && base.session != null) {
        final result = _tryOpen(base.session!, message, certifiedIdentityKey, why);
        if (result != null) {
          work.putBase(base.withSession(result.$1));
          plaintext = result.$2;
        }
      }
    } on DuplicateMessageException {
      work
        ..putBase(base.withSeen(digest))
        ..keepOnFailure = true;
      throw const DuplicatePreKeyMessageException(alreadySeen: true);
    }
    if (plaintext != null) {
      work.putBase(work.base(base.hash)!.withSeen(digest));
      return plaintext;
    }
    why.throwIfKnown();
    work
      ..putBase(base.withRefused(digest))
      ..keepOnFailure = true;
    throw DuplicatePreKeyMessageException(alreadySeen: false, refusal: refusal);
  }

  /// The message of [refusal] was shown as lost: later copies of it are dropped silently.
  Future<void> refusalShown(RefusedFirstMessage refusal) => _withPeer(refusal._snowId, (work) async {
        final base = work.base(refusal._baseKeyHash);
        if (base != null) work.putBase(base.withSeen(refusal._digest));
      });

  // ---------------------------------------------------------------------------
  // Internal: Message serialization
  // ---------------------------------------------------------------------------

  /// Serialize an encrypted message for transport.
  /// Pre-key messages include extra headers for X3DH.
  Uint8List _serializeEncryptedMessage(
    EncryptedMessage encrypted, {
    bool isPreKey = false,
    Uint8List? identityKey,
    Uint8List? ephemeralKey,
    int? signedPreKeyId,
    int? oneTimePreKeyId,
    EmbeddedIdentityBinding? identityBinding,
  }) {
    final msgJson = encrypted.toJson();
    if (isPreKey && identityKey != null && ephemeralKey != null) {
      msgJson['identityKey'] = bytesToHexKey(identityKey);
      msgJson['ephemeralKey'] = bytesToHexKey(ephemeralKey);
      if (signedPreKeyId != null) {
        msgJson['signedPreKeyId'] = signedPreKeyId;
      }
      if (oneTimePreKeyId != null) {
        msgJson['oneTimePreKeyId'] = oneTimePreKeyId;
      }
      // B-2: our account-signed binding. Old receivers ignore unknown keys.
      if (identityBinding != null) {
        msgJson['identityBinding'] = identityBinding.toJson();
      }
    }
    return Uint8List.fromList(utf8.encode(jsonEncode(msgJson)));
  }

  /// Parse a pre-key message to extract X3DH params and inner encrypted message. Anything that does not parse (not a
  /// UTF-8 JSON object, a field missing or of the wrong type, bad hex, a wrong key length) is a
  /// [MalformedMessageException] (A1) — never a TypeError, RangeError or FormatException.
  _PreKeyMessageData _deserializePreKeyMessage(Uint8List data) {
    try {
      final json = _decodeObject(data);
      final rawBinding = json['identityBinding'];
      final binding =
          rawBinding == null ? null : EmbeddedIdentityBinding.tryParse(rawBinding);
      final spkId = json['signedPreKeyId'];
      final opkId = json['oneTimePreKeyId'];
      if ((spkId != null && spkId is! int) || (opkId != null && opkId is! int)) {
        throw const FormatException('prekey id is not an integer');
      }
      return _PreKeyMessageData(
        binding: binding,
        bindingUnparseable: rawBinding != null && binding == null,
        identityKey: _strictKey(json['identityKey'], 'identityKey'),
        ephemeralKey: _strictKey(json['ephemeralKey'], 'ephemeralKey'),
        signedPreKeyId: spkId as int? ?? 1,
        oneTimePreKeyId: opkId as int?,
        encryptedMessage: EncryptedMessage.fromJson(json),
      );
    } on FormatException catch (e) {
      throw MalformedMessageException('Malformed pre-key message: ${e.message}');
    }
  }

  /// Parse a normal (non-prekey) encrypted message; anything malformed is a [MalformedMessageException] (A1).
  EncryptedMessage _deserializeNormalMessage(Uint8List data) {
    try {
      return EncryptedMessage.fromJson(_decodeObject(data));
    } on FormatException catch (e) {
      throw MalformedMessageException('Malformed ciphertext: ${e.message}');
    }
  }

  /// [data] as a UTF-8 JSON object, or [FormatException] (not UTF-8, not JSON, not an object).
  static Map<String, dynamic> _decodeObject(Uint8List data) {
    final Object? decoded = jsonDecode(utf8.decode(data));
    if (decoded is! Map<String, dynamic>) throw const FormatException('not a JSON object');
    return decoded;
  }

  /// A 32-byte key as strict hex, or [FormatException].
  static Uint8List _strictKey(Object? value, String field) {
    if (value is! String || value.length != 64) throw FormatException('$field is not a 32-byte hex key');
    return hexToBytesStrict(value);
  }

  /// Recover the Signal message type (1 = normal, 2 = prekey) from an unsealed
  /// Double Ratchet ciphertext WITHOUT trusting any transport-supplied field,
  /// and cross-check the sender's X3DH identity against the Sealed Sender
  /// certificate.
  ///
  /// Why not read messageType off the wire: Sealed Sender deliberately hides the
  /// inner message type from the transport. The server never receives it, does
  /// not relay it, and stores 0 for sealed rows, so the sealed receive path
  /// cannot trust `socketEvent['messageType']` — it must derive the type from
  /// the ciphertext itself. The DR ciphertext is self-describing JSON: a prekey
  /// message (X3DH bootstrap) carries both `identityKey` and `ephemeralKey` (see
  /// [_serializeEncryptedMessage]); a normal message never does
  /// ([EncryptedMessage.toJson] emits only ciphertext/ratchetPublicKey/
  /// messageNumber/previousChainLength — a disjoint key set). Presence of BOTH
  /// keys therefore identifies a prekey message with no false positives.
  ///
  /// Sealed Sender Step 9 (see sealed_sender.dart): for a prekey message the
  /// X25519 identity key embedded in the X3DH header MUST equal [certIdentityKey]
  /// (the identity the server-signed sender certificate vouches for). A mismatch
  /// means the authenticated sender and the X3DH initiator identity disagree —
  /// reject with the same opaque error every other sealed rejection uses
  /// (oracle-safe). Normal messages have no X3DH header to cross-check; their
  /// identity was already bound when the session was first established.
  ///
  /// Robustness: a non-JSON / structurally-unparseable ciphertext degrades to
  /// messageType 1 (treated as a normal message, so it rides the existing
  /// session trial-decrypt + retry path). A structurally-valid prekey header
  /// that fails validation — a malformed-hex `identityKey`, or an identity that
  /// fails the Step 9 cross-check — throws instead: that is a genuine
  /// rejection, not a normal message. Both callers invoke this INSIDE their own
  /// try, so any such throw lands on the normal decrypt-failure (dead-letter /
  /// retry) path, never a new uncaught path.
  int resolveSealedMessageType(
      Uint8List drCiphertext, Uint8List certIdentityKey) {
    final Map<String, dynamic> json;
    try {
      json = jsonDecode(utf8.decode(drCiphertext)) as Map<String, dynamic>;
    } catch (_) {
      // Malformed / non-JSON: treat as normal so it stays on the existing
      // session trial-decrypt + retry path instead of dead-lettering here.
      return 1;
    }
    final idHex = json['identityKey'];
    final ephHex = json['ephemeralKey'];
    if (idHex is! String || ephHex is! String) {
      return 1; // Normal message — no X3DH header present.
    }
    // Prekey message: bind the X3DH initiator identity to the certificate. A header whose identity key is not a
    // 32-byte hex key is a MalformedMessageException (A1).
    final Uint8List x3dhIdentity;
    try {
      x3dhIdentity = _strictKey(idHex, 'identityKey');
    } on FormatException catch (e) {
      throw MalformedMessageException('Malformed pre-key header: ${e.message}');
    }
    if (x3dhIdentity.length != certIdentityKey.length ||
        !constantTimeEquals(x3dhIdentity, certIdentityKey)) {
      throw const SignalProtocolException('Sealed message rejected');
    }
    return 2;
  }

}

/// Why healthy sessions did not open a message: remembered while the others are tried (P-14, P-15).
class _WhyNot {
  MessageGapException? _gap;
  MessageKeyEvictedException? _evicted;

  void note(Object e) {
    if (e is MessageGapException) _gap ??= e;
    if (e is MessageKeyEvictedException) _evicted ??= e;
  }

  /// A dropped key first: that one is this message's own.
  void throwIfKnown() {
    final known = _evicted ?? _gap;
    if (known != null) throw known;
  }
}

/// One-time prekeys made together, as uploaded.
class OneTimePreKeyBatch {
  final int id;

  /// { 'keyId': int, 'publicKey': Uint8List } each.
  final List<Map<String, dynamic>> keys;

  OneTimePreKeyBatch._(this.id, List<OneTimePreKeyRecord> records)
      : keys = [
          for (final r in records) {'keyId': r.key.keyId, 'publicKey': Uint8List.fromList(r.key.publicKey)},
        ];
}

/// A first message this device refused, for [SignalProtocolService.refusalShown].
class RefusedFirstMessage {
  final String _snowId;
  final String _baseKeyHash;
  final String _digest;
  const RefusedFirstMessage._(this._snowId, this._baseKeyHash, this._digest);
}

/// [SealingIdentity] over the service's identity key pair — the private key stays here (design §4).
class _ServiceSealingIdentity implements SealingIdentity {
  _ServiceSealingIdentity(this._pair);

  final X25519KeyPair _pair;

  @override
  Uint8List get publicKey => Uint8List.fromList(_pair.publicKey);

  @override
  Uint8List dh(Uint8List peerPublic) {
    // clearIdentity() zeroes the key of an object handed out before. An all-zero scalar would still give a DH output —
    // one anybody can compute.
    if (_pair.privateKey.every((b) => b == 0)) throw const SignalNotReady();
    return x25519Dh(_pair.privateKey, peerPublic);
  }
}

/// A peer's prekey bundle, checked field by field (L-22).
class _Bundle {
  final Uint8List identityKey;
  final Uint8List ed25519;
  final Uint8List signedPreKey;
  final Uint8List signedPreKeySignature;
  final int signedPreKeyId;
  final Uint8List? oneTimePreKey;
  final int? oneTimePreKeyId;
  final IdentityBinding? binding;

  /// The server sent a binding that did not parse.
  final bool bindingUnparseable;
  final Uint8List? accountPublicKey;

  _Bundle._({
    required this.identityKey,
    required this.ed25519,
    required this.signedPreKey,
    required this.signedPreKeySignature,
    required this.signedPreKeyId,
    required this.oneTimePreKey,
    required this.oneTimePreKeyId,
    required this.binding,
    required this.bindingUnparseable,
    required this.accountPublicKey,
  });

  static Never _bad(String why) =>
      throw SignalProtocolException('Prekey bundle refused: $why',
          code: badPreKeyBundleCode);

  static Uint8List _bytes(Object? value, int length, String field) {
    if (value is! Uint8List || value.length != length) {
      _bad('$field is not a Uint8List of $length bytes');
    }
    return Uint8List.fromList(value);
  }

  static int _id(Object? value, String field) {
    if (value is! int || value < 0) _bad('$field is not a prekey id');
    return value;
  }

  static Map<Object?, Object?> _map(Object? value, String field) {
    if (value is! Map) _bad('$field is not a map');
    return value;
  }

  /// Everything a server controls ends here as one kind of error.
  factory _Bundle.parse(Map<String, dynamic> json) {
    final signed = _map(json['signedPreKey'], 'signedPreKey');
    final oneTime = json['oneTimePreKey'] == null
        ? null
        : _map(json['oneTimePreKey'], 'oneTimePreKey');
    final binding = json['identityBinding'];
    if (binding is! IdentityBinding?) {
      // A raw wire map: never treated as "absent".
      _bad('identityBinding is not an IdentityBinding '
          '(parse the wire form with IdentityBinding.tryParseWire)');
    }
    final account = json['accountPublicKey'];
    return _Bundle._(
      identityKey: _bytes(json['identityKey'], 32, 'identityKey'),
      // The server can leave it out to have the signature not verified.
      ed25519: _bytes(json['identityKeyEd25519'], 32, 'identityKeyEd25519'),
      signedPreKey: _bytes(signed['publicKey'], 32, 'signedPreKey.publicKey'),
      signedPreKeySignature:
          _bytes(signed['signature'], 64, 'signedPreKey.signature'),
      signedPreKeyId: _id(signed['keyId'], 'signedPreKey.keyId'),
      oneTimePreKey: oneTime == null
          ? null
          : _bytes(oneTime['publicKey'], 32, 'oneTimePreKey.publicKey'),
      oneTimePreKeyId:
          oneTime == null ? null : _id(oneTime['keyId'], 'oneTimePreKey.keyId'),
      binding: binding,
      bindingUnparseable: json['identityBindingUnparseable'] == true,
      accountPublicKey:
          account == null ? null : _bytes(account, 32, 'accountPublicKey'),
    );
  }
}

class _PreKeyMessageData {
  /// B-2: sender's embedded binding (null when absent or unparseable).
  final EmbeddedIdentityBinding? binding;

  /// True when an `identityBinding` field was present but malformed.
  final bool bindingUnparseable;
  final Uint8List identityKey;
  final Uint8List ephemeralKey;
  final int signedPreKeyId;
  final int? oneTimePreKeyId;
  final EncryptedMessage encryptedMessage;

  _PreKeyMessageData({
    required this.binding,
    required this.bindingUnparseable,
    required this.identityKey,
    required this.ephemeralKey,
    required this.signedPreKeyId,
    this.oneTimePreKeyId,
    required this.encryptedMessage,
  });
}

/// Exception thrown by [SignalProtocolService] operations.
class SignalProtocolException implements Exception {
  final String message;
  final String? code;
  final dynamic details;

  const SignalProtocolException(this.message, {this.code, this.details});

  @override
  String toString() => 'SignalProtocolException($code): $message';
}

/// SC-38 §1.3-5: a prekey message whose base key already made a state, which
/// could not open it — a replay, or a copy that arrived after the ratchet moved
/// on. Never a new session, a reset or a receipt.
///
/// F-14 (R-09): [alreadySeen] — this exact message was opened (or shown as
/// lost) under its base key before: a plain copy, dropped silently. Otherwise
/// it is a message nobody read: the caller leaves a placeholder and then calls
/// [SignalProtocolService.refusalShown] with [refusal].
class DuplicatePreKeyMessageException extends SignalProtocolException {
  const DuplicatePreKeyMessageException({required this.alreadySeen, this.refusal})
      : super('Duplicate prekey message', code: 'DUPLICATE_PREKEY');

  final bool alreadySeen;
  final RefusedFirstMessage? refusal;
}

/// [SignalProtocolException.code] of a well-formed prekey message that neither a new session nor an archived one
/// can open (A1). The sender's state and this device's disagree; a session reset cannot change what this message
/// was encrypted with, so callers do not reset for it.
const String prekeyNotDecryptedCode = 'PREKEY_NOT_DECRYPTED';

/// A prekey bundle that is not usable: a field missing, of the wrong type or length, a key X3DH refuses, or a signature
/// that does not verify. The server handed it out; no session was made (L-22).
const String badPreKeyBundleCode = 'BAD_PREKEY_BUNDLE';

/// The sender's prekey message names a signed prekey this device does not hold: what the server hands out is not ours.
const String signedPreKeyNotHeldCode = 'SIGNED_PREKEY_NOT_HELD';

/// No session with the sender opens its message: the two sides' states have parted.
const String noSessionOpensCode = 'NO_SESSION_OPENS';

/// A Double Ratchet or prekey message that does not parse (not UTF-8 JSON, a field missing or of the wrong type, bad
/// hex, a wrong key length, a ciphertext shorter than nonce + tag, a counter out of range, an X3DH key X3DH refuses)
/// — A1 of R-06. Nothing moved. It says nothing about its claimed sender: callers treat it as a refused message — no
/// retry, placeholder, record or session reset.
class MalformedMessageException extends SignalProtocolException {
  const MalformedMessageException(super.message) : super(code: 'MALFORMED_MESSAGE');
}
