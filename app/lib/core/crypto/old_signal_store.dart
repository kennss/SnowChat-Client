/// @file        old_signal_store.dart
/// @description The Signal state of builds up to 1031 — one encrypted file, signal_session_store.bin — moved into SignalStateStore
///              (design Documentation/TO-DO/2026-12-22-audit-fixes-design.md §2.4).
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-22
/// @lastUpdated 2026-12-22
///
/// @functions
///  - OldSignalStore.moveInto(store): move the file, once per file; throws when it could not be read or written now
///  - OldSignalStore.deleteRefused(store): delete a file that does not open, 16 days after it was first seen
///  - OldSignalStore.deleteFiles() / hasFiles(): delete, or look for, the file and its temporary files
///  - OldSignalStore.decode(raw, key): the file's content, or null
///  - OldSignalStore.keyOf(identityPrivateKey): the file's key
///  - mergeOldStore(old, existing): the records of a file and of the database as one batch
///
/// Notes:
///  - A file that comes later is of build 1031 installed again: it started empty, so it holds only what was made since.
///    It is merged, never put in place of what the database has.
///  - A file that does not open (another identity, damaged) is left as it is for 16 days, never written over.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto_hash;
import 'package:flutter/foundation.dart' show debugPrint, visibleForTesting;
import 'package:pinenacl/x25519.dart' as nacl_api;

import '../errors/device_failure.dart' show errorLabel;
import '../time/trusted_time.dart';
import 'hkdf.dart' show hkdfDerive;
import 'signal_state_records.dart';
import 'signal_state_store.dart';

class OldSignalStore {
  static const String fileName = 'signal_session_store.bin';

  /// How long a file that does not open is left.
  static const Duration refusedFor = Duration(days: 16);

  static const String _movedKey = 'movedFile';
  static const String _refusedKey = 'refusedFile';

  final Future<String> Function() _path;
  final Future<Uint8List?> Function() _identityPrivateKey;

  /// [identityPrivateKey]: from secure storage; throws when it cannot be read now.
  OldSignalStore({
    required Future<String> Function() path,
    required Future<Uint8List?> Function() identityPrivateKey,
  })  : _path = path,
        _identityPrivateKey = identityPrivateKey;

  /// Called at each step of a move (tests stop there).
  @visibleForTesting
  void Function(String step)? onStep;

  Future<void> moveInto(SignalStateStore store) async {
    final file = File(await _path());
    if (!await file.exists()) {
      // What a cut-off delete, or a first write that never ended, left beside it.
      await _deleteOrLater();
      return;
    }
    final raw = await file.readAsBytes();
    onStep?.call('read');
    final sha = crypto_hash.sha256.convert(raw).toString();
    final meta = await store.loadKeys(StateKind.meta, [_movedKey, _refusedKey]);
    String? of(String key) => meta.where((r) => r.key == key).firstOrNull?.value;
    if (of(_movedKey) != sha) {
      final privateKey = await _identityPrivateKey();
      final old = privateKey == null ? null : decode(raw, keyOf(privateKey));
      if (old == null) {
        final refused = of(_refusedKey);
        if (refused == null || (jsonDecode(refused) as Map)['sha'] != sha) {
          await _writeRefused(store, sha, Stamp.now());
          debugPrint('[OldSignalStore] the file does not open — left where it is');
        }
        return;
      }
      final (batch, bad) = mergeOldStore(old, await store.loadAll());
      batch
        ..put(StateKind.meta, _movedKey, sha)
        ..delete(StateKind.meta, _refusedKey);
      onStep?.call('merged');
      await store.apply(batch, generation: store.generation);
      debugPrint('[OldSignalStore] moved: ${batch.puts.length} records, $bad did not parse');
      onStep?.call('committed');
    }
    await _deleteOrLater();
    onStep?.call('deleted');
  }

  /// The next start tries again: a file that was moved is known by its hash.
  Future<void> _deleteOrLater() async {
    try {
      await deleteFiles();
    } on FileSystemException catch (e) {
      debugPrint('[OldSignalStore] not deleted yet: ${errorLabel(e)}');
    }
  }

  Future<void> deleteRefused(SignalStateStore store) async {
    final row = (await store.loadKeys(StateKind.meta, [_refusedKey])).firstOrNull;
    if (row == null) return;
    final json = jsonDecode(row.value) as Map<String, dynamic>;
    final written = Stamp(json['at'] as int, sure: json['unsure'] != true), at = written.settled();
    if (at.olderThan(refusedFor)) {
      await deleteFiles();
      await store.apply(StateBatch()..delete(StateKind.meta, _refusedKey), generation: store.generation);
    } else if (at.ms != written.ms || at.sure != written.sure) {
      await _writeRefused(store, json['sha'] as String, at);
    }
  }

  Future<void> _writeRefused(SignalStateStore store, String sha, Stamp at) => store.apply(
      StateBatch()
        ..put(StateKind.meta, _refusedKey, jsonEncode({'sha': sha, 'at': at.ms, if (!at.sure) 'unsure': true})),
      generation: store.generation);

  Future<void> deleteFiles() async {
    for (final file in await _files()) {
      await file.delete();
    }
  }

  Future<bool> hasFiles() async => (await _files()).isNotEmpty;

  /// The file and what a write of it that was cut off left.
  Future<List<File>> _files() async {
    final file = File(await _path());
    if (!await file.parent.exists()) return const [];
    final name = file.uri.pathSegments.last;
    return [
      await for (final f in file.parent.list(followLinks: false))
        if (f is File)
          if (f.uri.pathSegments.last case final other
              when other == name || (other.startsWith('$name.') && other.endsWith('.tmp')))
            f,
    ];
  }

  static Uint8List keyOf(Uint8List identityPrivateKey) => hkdfDerive(
        ikm: identityPrivateKey,
        salt: Uint8List.fromList(utf8.encode('SnowChat_StoreKey')),
        info: Uint8List.fromList(utf8.encode('session_store_encryption')),
        length: 32,
      );

  static Map<String, dynamic>? decode(Uint8List raw, Uint8List key) {
    try {
      const nonceLength = nacl_api.EncryptedMessage.nonceLength;
      final open = nacl_api.SecretBox(key).decrypt(nacl_api.EncryptedMessage(
          nonce: raw.sublist(0, nonceLength), cipherText: raw.sublist(nonceLength)));
      return jsonDecode(utf8.decode(open)) as Map<String, dynamic>;
    } catch (_) {
      return null;
    }
  }
}

/// The changes that bring [old] (a decoded file) into a database that holds [existing], and how many items of the
/// file did not parse. Where both have sessions with one device, the file's are active and the database's archived.
/// Base keys, prekeys and opened plaintexts are the union; of two prekeys with one id the file's stays.
(StateBatch, int) mergeOldStore(Map<String, dynamic> old, List<StateRecord> existing) {
  final batch = StateBatch();
  var bad = 0;
  final had = {for (final r in existing) (r.kind, r.key): r.value};

  void each(Object? map, void Function(String key, Object? value) use) {
    if (map is! Map) return;
    for (final e in map.entries) {
      try {
        use(e.key as String, e.value);
      } catch (_) {
        bad++;
      }
    }
  }

  String peerOf(String sessionKey) => sessionKey.substring(0, sessionKey.indexOf(':'));

  // The second name of the base keys that are still there (L-04).
  final points = <String, String?>{};
  void notePoint(SessionJson? session) {
    final hex = session?['remoteBaseKey'];
    if (hex is! String) return;
    final key = hexToBytesStrict(hex);
    points.putIfAbsent(baseKeyHash(key), () => baseKeyPoint(key));
  }

  final active = <String, List<SessionJson>>{}, archived = <String, List<ArchivedSession>>{};
  each(old['sessions'], (key, value) {
    peerOf(key);
    final (good, n) = decodeSessions(value);
    bad += n;
    if (good.isNotEmpty) active[key] = good;
    good.forEach(notePoint);
  });
  each(old['archivedSessions'], (key, value) {
    peerOf(key);
    final (good, n) = ArchivedSession.decodeAll(value);
    bad += n;
    if (good.isNotEmpty) archived[key] = good;
    for (final a in good) {
      notePoint(a.session);
    }
  });
  final now = Stamp.now();
  for (final key in {...active.keys, ...archived.keys}) {
    final before = had[(StateKind.session, key)], beforeArchived = had[(StateKind.archive, key)];
    final under = [
      if (beforeArchived != null) ...ArchivedSession.decodeAll(jsonDecode(beforeArchived)).$1,
      if (before != null && active.containsKey(key))
        for (final s in decodeSessions(jsonDecode(before)).$1) ArchivedSession(s, now),
      ...?archived[key],
    ];
    final sessions = active[key];
    if (sessions != null) batch.put(StateKind.session, key, encodeSessions(sessions), peer: peerOf(key));
    if (under.isNotEmpty) batch.put(StateKind.archive, key, jsonEncode(under), peer: peerOf(key));
  }

  each(old['retainedBaseKeys'], (key, value) {
    final peer = peerOf(key), device = key.substring(key.indexOf(':') + 1);
    for (final item in value as List) {
      try {
        final json = Map<String, dynamic>.from(item as Map);
        notePoint(json['sessionJson'] == null ? null : Map<String, dynamic>.from(json['sessionJson'] as Map));
        var record = BaseKeyRecord.fromJson(json, device: device, point: points[json['hash']]);
        final rowKey = baseRowKey(peer, record.hash);
        final before = had[(StateKind.base, rowKey)];
        if (before != null) {
          for (final digest in BaseKeyRecord.decode(before).seen) {
            record = record.withSeen(digest);
          }
        }
        batch.put(StateKind.base, rowKey, record.encode(), peer: peer);
      } catch (_) {
        bad++;
      }
    }
  });

  for (final item in old['openedJournal'] as List? ?? const []) {
    try {
      final json = item as Map;
      final record = OpenedPlaintext(base64Decode(json['p'] as String), Stamp(json['t'] as int));
      batch.put(StateKind.opened, json['k'] as String, record.encode());
    } catch (_) {
      bad++;
    }
  }

  final dates = old['signedPreKeyMeta'] as Map? ?? const {};
  each(old['signedPreKeys'], (key, value) {
    final record = SignedPreKeyRecord.fromJson(
        int.parse(key), {...(value as Map).cast<String, dynamic>(), ...?(dates[key] as Map?)?.cast<String, dynamic>()});
    batch.put(StateKind.spk, key, record.encode());
  });

  // The server's one-time prekeys are those of the build that ran last: the file's.
  final batchesBefore = had[(StateKind.meta, preKeyBatchesKey)];
  final batches = batchesBefore == null ? const <PreKeyBatch>[] : PreKeyBatch.decodeAll(batchesBefore);
  final id = batches.fold(PreKeyBatch.moved - 1, (max, b) => b.id > max ? b.id : max) + 1;
  var keys = 0;
  each(old['oneTimePreKeys'], (key, value) {
    final record = OneTimePreKeyRecord.fromJson(int.parse(key), (value as Map).cast<String, dynamic>());
    batch.put(StateKind.opk, key, OneTimePreKeyRecord(record.key, id).encode());
    keys++;
  });
  if (keys > 0) {
    batch.put(
        StateKind.meta,
        preKeyBatchesKey,
        PreKeyBatch.encodeAll([
          for (final b in batches) PreKeyBatch(b.id, PreKeyBatchState.replaced),
          PreKeyBatch(id, PreKeyBatchState.confirmed),
        ]));
  }

  each(old['remoteIdentityKeys'], (key, value) {
    if (hexToBytesStrict(value as String).length != 32) throw const FormatException('not a 32-byte key');
    batch.put(StateKind.remote, key, value, peer: key);
  });
  final identity = old['identityPublicKey'];
  if (identity is String) batch.put(StateKind.meta, identityKeyName, identity);
  return (batch, bad);
}
