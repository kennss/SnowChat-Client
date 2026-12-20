/// @file        account_storage_wipe_test.dart
/// @description AccountStorageWipe (design Documentation/TO-DO/2026-12-19-account-switch-isolation-design.md §4.4,
///              account-switch isolation code review F2, re-review R2-1 / N2): a secure storage whose readAll() throws
///              (one Android entry that cannot be decrypted) is still wiped — its device-level values saved to a file,
///              erased whole, the marker and the values written back and read back, the file deleted — and checked by
///              name. Nothing is lost when a write-back fails (a device-level value, the marker) or the process dies
///              between any two steps: the next run (Try again, or the next start — isUnfinished) puts the saved values
///              back first. A device-level value that cannot be read is lost, not a reason to stop for good. A saved
///              value never rolls back a newer one. The check alone cannot vouch for an unlistable store it did not
///              erase. Cancelling the notifications is best effort.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-20
/// @lastUpdated 2026-12-20 (code re-review R2-1 / N2: the saved device-level values — a failed write-back of a value or
///              of the marker, a death after every storage operation, an unreadable device-level value, a stale file)
///
/// @functions
///  - _Crash: what a dead process's storage throws
///  - _UnlistableStorage: the in-memory secure storage whose readAll() throws (until deleteAll, or always); writes
///    that fail once after deleteAll; a death after a given number of operations
///  - main(): the cases
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:snowchat/core/storage/account_storage_wipe.dart';
import 'package:snowchat/core/storage/secure_storage_keys.dart';

import '../crypto/identity_test_support.dart';

/// The process died: nothing reaches the storage any more.
class _Crash implements Exception {
  const _Crash();
}

/// An Android EncryptedSharedPreferences with an entry it cannot decrypt:
/// readAll() throws; reading the other keys by name works. [healsOnDeleteAll]:
/// the bad entry goes with deleteAll (what the platform does) — and so does an
/// entry whose own read throws.
class _UnlistableStorage extends InMemorySecureStorage {
  _UnlistableStorage({required this.healsOnDeleteAll}) {
    failReadAll = true;
  }

  final bool healsOnDeleteAll;
  int deleteAlls = 0;

  /// Keys whose next write after a deleteAll throws (once each).
  final Set<String> failWriteAfterDeleteAll = {};

  /// The operation (0-based, every read, write, delete, readAll and
  /// deleteAll) at which the process dies; null: it does not.
  int? dieAt;
  int operations = 0;
  bool dead = false;

  void _operation() {
    if (dead) throw const _Crash();
    if (dieAt != null && operations >= dieAt!) {
      dead = true;
      throw const _Crash();
    }
    operations++;
  }

  /// The next process on the same phone: the storage is reachable again.
  void revive() {
    dead = false;
    dieAt = null;
  }

  @override
  Future<String?> read(String key) {
    _operation();
    return super.read(key);
  }

  @override
  Future<void> write(String key, String value) async {
    _operation();
    if (deleteAlls > 0 && failWriteAfterDeleteAll.remove(key)) throw StateError('write refused');
    await super.write(key, value);
  }

  @override
  Future<void> delete(String key) {
    _operation();
    return super.delete(key);
  }

  @override
  Future<Map<String, String>> readAll() {
    _operation();
    return super.readAll();
  }

  @override
  Future<void> deleteAll() async {
    _operation();
    deleteAlls++;
    data.clear();
    failReadsFor.clear();
    if (healsOnDeleteAll) failReadAll = false;
  }
}

const _device = {
  'org_key_chain': 'chain',
  'org_key_revoked_carried': '1',
  'terms_agreed_version': '3',
  'voip_fsi_prompt_dismissed': '1',
};

const _account = {
  'snow_chat_id': 'snow0123456789abcdef0123456789abcdef',
  'identity_private_key': 'k',
  'identity_mnemonic': 'words',
  'passcode_v2': 'record',
  'display_name': 'alice',
  'device_id': 'device-a',
  'identity_vouched:snowaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa': '1',
  'verified_identity_v1:snowaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa': 'v',
};

/// What a finished erase leaves: the device-level values and the marker
/// (step 9 clears it).
const _left = {..._device, accountWipePendingStorageKey: '1'};

void main() {
  late Directory docs;

  setUp(() => docs = Directory.systemTemp.createTempSync('account_storage_wipe'));
  tearDown(() => docs.deleteSync(recursive: true));

  File savedFile() => File(p.join(docs.path, savedDeviceKeysFileName));

  AccountStorageWipe wipeOf(InMemorySecureStorage storage, {Future<void> Function()? cancelNotifications}) =>
      AccountStorageWipe(
        storage: storage,
        documentsDirectory: () async => docs,
        deleteIdentity: () async {
          for (final key in ['snow_chat_id', 'identity_private_key', 'identity_mnemonic']) {
            await storage.delete(key);
          }
        },
        deleteDatabase: (_) async => 0,
        purgeTemporaryFiles: () async {},
        cancelNotifications: cancelNotifications ?? () async {},
        deleteMessagingToken: () async {},
      );

  Future<void> fill(InMemorySecureStorage storage) async {
    storage.data
      ..addAll(_device)
      ..addAll(_account);
    await AccountStorageWipe.markPending(storage);
  }

  for (final heals in [true, false]) {
    test('readAll throws${heals ? ' until deleteAll' : ' always'}: erased whole, device-level keys and the marker kept',
        () async {
      final storage = _UnlistableStorage(healsOnDeleteAll: heals);
      await fill(storage);
      await wipeOf(storage).eraseAndVerify();
      expect(storage.deleteAlls, 1);
      expect(storage.data, _left,
          reason: 'every account-level key (the per-peer families too) gone, the device-level ones written back');
      expect(await AccountStorageWipe.isPending(storage), isTrue, reason: 'step 9 clears it, not step 7');
      expect(savedFile().existsSync(), isFalse, reason: 'the saved values are back: the file is gone');
    });
  }

  test('readAll throws and a device-level value cannot be read: it is lost, the wipe finishes (N2)', () async {
    final storage = _UnlistableStorage(healsOnDeleteAll: true);
    await fill(storage);
    storage.failReadsFor.add('org_key_chain'); // the entry that cannot be decrypted
    await wipeOf(storage).eraseAndVerify();
    expect(storage.data, Map.of(_left)..remove('org_key_chain'),
        reason: 'the unreadable value is gone with the bad entry; every other device-level value is back');
    expect(savedFile().existsSync(), isFalse);
    expect(await wipeOf(storage).isUnfinished(), isTrue, reason: 'only the marker: step 9 clears it');
  });

  test('the write-back of a device-level value fails: the wipe is incomplete, the value is not lost (R2-1)', () async {
    final storage = _UnlistableStorage(healsOnDeleteAll: true);
    await fill(storage);
    storage.failWriteAfterDeleteAll.add('org_key_revoked_carried');
    await expectLater(
      wipeOf(storage).eraseAndVerify(),
      throwsA(isA<WipeIncomplete>().having((e) => e.steps, 'steps', contains('secure storage'))),
    );
    expect(storage.data.containsKey('org_key_revoked_carried'), isFalse);
    expect(savedFile().existsSync(), isTrue, reason: 'the saved values stay until they are back');
    final saved = jsonDecode(savedFile().readAsStringSync()) as Map<String, dynamic>;
    expect(saved['keys'], _device);

    // Try again (or the next start) puts it back first.
    await wipeOf(storage).eraseAndVerify();
    expect(storage.data, _left);
    expect(savedFile().existsSync(), isFalse);
  });

  test('the write-back of the marker fails: no marker, but the saved file makes the next start finish (R2-1)',
      () async {
    final storage = _UnlistableStorage(healsOnDeleteAll: true);
    await fill(storage);
    storage.failWriteAfterDeleteAll.add(accountWipePendingStorageKey);
    await expectLater(wipeOf(storage).eraseAndVerify(), throwsA(isA<WipeIncomplete>()));
    expect(await AccountStorageWipe.isPending(storage), isFalse, reason: 'deleteAll took the marker');
    expect(storage.data, isEmpty);

    // The process dies here; the next start.
    final next = wipeOf(storage);
    expect(await next.isUnfinished(), isTrue, reason: 'the saved file counts as an unfinished wipe');
    await next.eraseAndVerify();
    expect(storage.data, _left);
    expect(savedFile().existsSync(), isFalse);
  });

  for (final heals in [true, false]) {
    test('a death after every storage operation${heals ? '' : ' (readAll never heals)'}: the next start finishes, '
        'every device-level value back (R2-1 / N3)', () async {
      // How many operations a whole run makes.
      final dry = _UnlistableStorage(healsOnDeleteAll: heals);
      await fill(dry);
      dry.operations = 0;
      await wipeOf(dry).eraseAndVerify();
      final total = dry.operations;
      expect(total, greaterThan(20));

      for (var dieAt = 0; dieAt <= total; dieAt++) {
        savedFile().parent.listSync().forEach((e) => e.deleteSync(recursive: true));
        final storage = _UnlistableStorage(healsOnDeleteAll: heals);
        await fill(storage);
        storage
          ..operations = 0
          ..dieAt = dieAt;
        try {
          await wipeOf(storage).eraseAndVerify();
        } on WipeIncomplete {
          // The dead process's run: what it reports does not matter.
        }
        storage.revive();

        final next = wipeOf(storage);
        expect(await next.isUnfinished(), isTrue, reason: 'death at operation $dieAt: the next start sees the wipe');
        await next.eraseAndVerify();
        expect(storage.data, _left, reason: 'death at operation $dieAt');
        expect(savedFile().existsSync(), isFalse, reason: 'death at operation $dieAt');
        expect(File('${savedFile().path}.tmp').existsSync(), isFalse, reason: 'death at operation $dieAt');
      }
    });
  }

  test('a saved value never rolls back a newer one; the stale file goes', () async {
    final storage = InMemorySecureStorage();
    await fill(storage);
    storage.data['org_key_chain'] = 'newer';
    savedFile().writeAsStringSync(jsonEncode({
      'v': 1,
      'keys': {'org_key_chain': 'older', 'terms_agreed_version': '3', 'voip_fsi_prompt_dismissed': '1'},
    }));
    storage.data.remove('voip_fsi_prompt_dismissed');
    await wipeOf(storage).eraseAndVerify();
    expect(storage.data, {..._left, 'org_key_chain': 'newer'},
        reason: 'the present value kept, the absent one restored');
    expect(savedFile().existsSync(), isFalse);
  });

  test('a saved file that cannot be parsed is lost (logged), not a wipe that never finishes', () async {
    final storage = InMemorySecureStorage();
    await fill(storage);
    savedFile().writeAsStringSync('{not json');
    await wipeOf(storage).eraseAndVerify();
    expect(storage.data, _left);
    expect(savedFile().existsSync(), isFalse);
  });

  test('the check alone cannot vouch for an unlistable store it did not erase', () async {
    final storage = _UnlistableStorage(healsOnDeleteAll: false);
    storage.data.addAll(_device);
    expect(await wipeOf(storage).verify(), contains('secure storage'));
  });

  test('the check by name finds an account-level key left after the erase', () async {
    final storage = _UnlistableStorage(healsOnDeleteAll: false);
    await fill(storage);
    final wipe = wipeOf(storage);
    await wipe.eraseAndVerify();
    storage.data['display_name'] = 'written meanwhile';
    expect(await wipe.verify(), ['secure storage']);
  });

  test('a listable store: account-level keys deleted one by one, no deleteAll, no file', () async {
    final storage = _UnlistableStorage(healsOnDeleteAll: true)..failReadAll = false;
    await fill(storage);
    await wipeOf(storage).eraseAndVerify();
    expect(storage.deleteAlls, 0);
    expect(storage.data, _left);
    expect(savedFile().existsSync(), isFalse);
  });

  test('isUnfinished: neither the marker nor a saved file — no wipe', () async {
    final storage = InMemorySecureStorage()..data.addAll(_device);
    expect(await wipeOf(storage).isUnfinished(), isFalse);
  });

  test('notifications that cannot be cancelled do not fail the wipe', () async {
    final storage = InMemorySecureStorage();
    await fill(storage);
    await wipeOf(storage, cancelNotifications: () async => throw StateError('plugin')).eraseAndVerify();
    expect(storage.data, _left);
  });
}
