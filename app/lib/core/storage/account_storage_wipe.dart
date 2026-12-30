/// @file        account_storage_wipe.dart
/// @description The storage half of the account wipe (design Documentation/TO-DO/2026-12-19-account-switch-isolation-design.md
///              §4.4, steps 5–8): delete the identity, the encrypted database and its key, the attachments, the session
///              store, the temporary copies, every notification, Android's FCM token and every account-level secure-storage
///              key — then check that it is all gone. It uses storage and files only (no TokenManager, socket or call
///              plugin facade), so start-up can finish a wipe a dead process left before any service is read. The
///              live wipe (app_reset.dart wipeAccountData) runs steps 1–4 and 9 around it. The marker
///              account_wipe_pending stands from step 1 to step 9.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-20
/// @lastUpdated 2026-12-30 (comment: a keyless database file is set aside by the next open, not deleted). Earlier 2026-12-22 (the session store of builds up to 1031 goes with its temporary files). Earlier 2026-12-20 (code re-review R2-1 / N2 / N3: the erase of a store that cannot list its keys saves the
///              device-level values to a file first (savedDeviceKeysFileName, written to a temporary name and renamed),
///              and deletes the file only after the marker and those values were written back and read back; the
///              secure-storage step restores what the file holds (keys that are absent) before it erases, and
///              isUnfinished() counts the file as an unfinished wipe — so a death or a failed write at any point loses
///              nothing. A device-level value that cannot be read (the undecryptable entry itself) is lost, not a
///              reason to stop the wipe for good. The comment that overstated the marker's protection is corrected).
///              Earlier the same day (code review F2 / F4: a secure storage whose readAll() fails — one Android entry that
///              cannot be decrypted — is erased whole: the device-level keys read by name, deleteAll(), the marker and
///              those keys written back and checked; the check then reads every account-level key by name. The
///              temporary-files step reports a file it could not delete (ShareTempFiles.purgeChecked). Cancelling the
///              notifications is best effort, like the FCM token: a plugin that throws must not fail every start)
///
/// @functions
///  - WipeIncomplete: a step failed or the check found something left — names the steps, nothing else
///  - AccountStorageWipe.isPending(storage) / markPending(storage) / clearPending(storage): the marker (steps 1 and 9)
///  - AccountStorageWipe.isUnfinished(): the marker, or the device-level values saved by an erase that did not finish
///    — what start-up checks
///  - AccountStorageWipe.eraseAndVerify(): steps 5–8 — every step runs, failures are collected, then the check
///  - AccountStorageWipe.verify(): step 8 alone — no identity, no database key, no attachment, no session store, only
///    device-level keys in secure storage (by name when the storage cannot list its keys)
///  - sessionStoreFileName: the Signal session store in the documents directory
///  - savedDeviceKeysFileName: the device-level values an erase of an unlistable store keeps until they are back
///
/// Notes:
///  - A database file that cannot be deleted is not a failure once its key is gone (crypto-erasure, the
///    rule of encrypted_database.dart): the next open sets keyless files aside. The key is checked.
///  - The attachments are plaintext: the folder must be empty.
///  - Android's FCM token is deleted best effort (3 s): offline it stays, and the server clears it when the next
///    account registers it (design §3.2). Cancelling the notifications is best effort too (3 s): they name no one
///    (the payload is a generic text) and a plugin that keeps throwing would otherwise block every start.
///  - A secure storage that cannot list its keys (readAll throws: on Android one entry that cannot be decrypted makes
///    the whole read fail) is erased whole (deleteAll) with the device-level keys written back. Order: the device-level
///    values (none of them a secret — a terms version, a dismissed prompt, the organisation's signed key statements
///    and revoked public keys) are saved to savedDeviceKeysFileName in the documents directory (written to a
///    temporary name, then renamed: the file is whole or absent), the marker is written, deleteAll, the marker and
///    the values are written back and read back, and only then is the file deleted. Until then the file stands for
///    the marker too (isUnfinished): a death between deleteAll and the marker's write-back leaves no marker, but the
///    file makes the next start finish the wipe, and its first act is to write back what the file holds. Only keys
///    that are absent are restored from the file — a value written since is newer, and an older one must not roll it
///    back (the organisation's key chain).
///  - A device-level value whose read throws is the entry that cannot be decrypted: it is lost already (and
///    deleteAll removes it). It is counted, logged as a count only, and the wipe goes on — refusing would only trap
///    the phone, and clearing the app's data (the user's one way out) would lose every device-level value.
///  - Logs name steps and error types only — never a key, a value or a file name.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../crypto/identity_manager.dart';
import '../crypto/old_signal_store.dart';
import 'database_key_manager.dart';
import 'encrypted_database.dart';
import 'local_file_protection.dart';
import 'secure_storage.dart';
import 'secure_storage_keys.dart';

/// The Signal session store of builds up to 1031 (OldSignalStore); the state
/// is in the database since.
const String sessionStoreFileName = OldSignalStore.fileName;

/// In the documents directory: the device-level secure-storage values an
/// erase of a store that cannot list its keys keeps while the store is empty
/// (JSON: {"v": 1, "keys": {name: value}}) — never a secret. Present only
/// from just before that erase's deleteAll until its values are back.
const String savedDeviceKeysFileName = 'account_wipe_device_keys.json';

/// The format version of [savedDeviceKeysFileName].
const int _savedDeviceKeysVersion = 1;

/// The wipe did not finish: [steps] failed or were found not done. Nothing of
/// a new account may be written; the marker stays, so the next start (or Try
/// again) runs the wipe again.
class WipeIncomplete implements Exception {
  const WipeIncomplete(this.steps);

  /// The step names — no value, key or path.
  final List<String> steps;

  @override
  String toString() => 'WipeIncomplete(${steps.join(', ')})';
}

class AccountStorageWipe {
  AccountStorageWipe({
    required SecureStorageService storage,
    Future<Directory> Function()? documentsDirectory,
    Future<void> Function()? deleteIdentity,
    Future<int> Function(SecureStorageService storage)? deleteDatabase,
    Future<void> Function()? purgeTemporaryFiles,
    Future<void> Function()? cancelNotifications,
    Future<void> Function()? deleteMessagingToken,
  })  : _storage = storage,
        _documentsDirectory = documentsDirectory ?? getApplicationDocumentsDirectory,
        _deleteIdentity = deleteIdentity ?? IdentityManager(storage).deleteIdentity,
        _deleteDatabase = deleteDatabase ?? deleteEncryptedDatabase,
        _purgeTemporaryFiles = purgeTemporaryFiles ?? ShareTempFiles.purgeChecked,
        _cancelNotifications = cancelNotifications ?? _cancelAllNotifications,
        _deleteMessagingToken = deleteMessagingToken ?? _deleteAndroidFcmToken;

  final SecureStorageService _storage;
  final Future<Directory> Function() _documentsDirectory;
  final Future<void> Function() _deleteIdentity;
  final Future<int> Function(SecureStorageService storage) _deleteDatabase;
  final Future<void> Function() _purgeTemporaryFiles;
  final Future<void> Function() _cancelNotifications;
  final Future<void> Function() _deleteMessagingToken;

  /// How long Android's FCM token deletion may take before it is skipped.
  static const Duration messagingTokenTimeout = Duration(seconds: 3);

  /// How long cancelling the notifications may take before it is skipped.
  static const Duration notificationsTimeout = Duration(seconds: 3);

  /// Whether step 7 of the run in progress erased secure storage (either way):
  /// the check's by-name fallback relies on it for the per-peer key families,
  /// which cannot be named.
  bool _secureStorageErased = false;

  /// Whether a wipe started and did not finish. Throws what the storage throws
  /// (a keychain that cannot be read — BFU — is not "no wipe").
  static Future<bool> isPending(SecureStorageService storage) async =>
      (await storage.read(accountWipePendingStorageKey)) != null;

  /// What start-up checks: the marker ([isPending], whose read failure it
  /// throws), or the device-level values an erase saved and did not put back
  /// — a death between its deleteAll and the marker's write-back leaves only
  /// the file. A documents directory that cannot be found counts as no file
  /// (logged): restoring later can never roll a value back (only absent keys
  /// are restored), and nothing else of the app works without that directory.
  Future<bool> isUnfinished() async {
    if (await isPending(_storage)) return true;
    try {
      return (await _savedDeviceKeysFile()).existsSync();
    } catch (e) {
      debugPrint('[AccountWipe] saved device keys not looked for (${e.runtimeType})');
      return false;
    }
  }

  /// Step 1: from here a dead process's wipe is finished by the next start.
  static Future<void> markPending(SecureStorageService storage) =>
      storage.write(accountWipePendingStorageKey, '1');

  /// Step 9: the wipe is done and checked.
  static Future<void> clearPending(SecureStorageService storage) =>
      storage.delete(accountWipePendingStorageKey);

  /// Steps 5–8. Every step runs even when an earlier one failed (each erases
  /// more); then the check. Throws [WipeIncomplete] naming what failed.
  /// [afterSecureStorage] runs after step 7 whatever its outcome (the live
  /// wipe tells the app lock the passcode is gone).
  Future<void> eraseAndVerify({void Function()? afterSecureStorage}) async {
    final failed = <String>[];
    _secureStorageErased = false;
    Future<void> step(String name, Future<void> Function() body) async {
      try {
        await body();
      } catch (e) {
        failed.add(name);
        debugPrint('[AccountWipe] step $name failed (${e.runtimeType})');
      }
    }

    // 5. The identity first: from here nothing can sign a login as it.
    await step('identity', _deleteIdentity);

    // 6. Storage.
    await step('database', () async {
      final left = await _deleteDatabase(_storage);
      if (left > 0) {
        // The key is gone (deleteDatabase throws otherwise): crypto-erased.
        debugPrint('[AccountWipe] $left database file(s) left without their key');
      }
    });
    await step('attachments', _emptyAttachments);
    await step('session store', _deleteSessionStore);
    await step('temporary files', _purgeTemporaryFiles);
    try {
      await _cancelNotifications().timeout(notificationsTimeout);
    } catch (e) {
      // Best effort: a notification names no one, and a plugin that keeps
      // throwing must not make every start fail.
      debugPrint('[AccountWipe] notifications not cancelled (${e.runtimeType}) — skipped');
    }
    try {
      await _deleteMessagingToken().timeout(messagingTokenTimeout);
    } catch (e) {
      // Best effort (§4.4 step 6): the server clears the token when the next
      // account registers it.
      debugPrint('[AccountWipe] push token not deleted (${e.runtimeType}) — skipped');
    }

    // 7. Secure storage: everything but the device-level keys (§4.6) and the
    //    marker.
    await step('secure storage', () async {
      await _eraseSecureStorage();
      _secureStorageErased = true;
    });
    afterSecureStorage?.call();

    // 8. The check.
    try {
      final left = await verify();
      for (final name in left) {
        if (!failed.contains(name)) failed.add(name);
      }
    } catch (e) {
      debugPrint('[AccountWipe] check failed (${e.runtimeType})');
      if (!failed.contains('check')) failed.add('check');
    }
    if (failed.isNotEmpty) throw WipeIncomplete(List.unmodifiable(failed));
  }

  /// Step 8: what is still there — empty when the wipe is complete. Throws
  /// when the storage cannot be read.
  Future<List<String>> verify() async {
    final left = <String>[];
    if ((await _storage.read(IdentityManager.snowIdStorageKey)) != null ||
        (await _storage.read('identity_private_key')) != null ||
        (await _storage.read('identity_mnemonic')) != null) {
      left.add('identity');
    }
    if ((await _storage.read(DatabaseKeyManager.keyName)) != null) {
      left.add('database');
    }
    final docs = await _documentsDirectory();
    if (AttachmentStorage.directories(docs.path).any((d) => d.listSync(followLinks: false).isNotEmpty)) {
      left.add('attachments');
    }
    if (await _sessionStore().hasFiles()) left.add('session store');
    // Device-level values not yet put back are part of the secure-storage step.
    if (await _accountKeysLeft() || File(p.join(docs.path, savedDeviceKeysFileName)).existsSync()) {
      left.add('secure storage');
    }
    return left;
  }

  /// Whether secure storage holds a key that is not device-level. A storage
  /// that cannot list its keys is checked by name: every account-level key
  /// must be absent and every device-level key readable; the per-peer key
  /// families cannot be named, so this succeeds only after step 7 of the same
  /// run erased the storage. A read that throws there is a failure.
  Future<bool> _accountKeysLeft() async {
    final Map<String, String> all;
    try {
      all = await _storage.readAll();
    } catch (e) {
      debugPrint('[AccountWipe] check: secure storage cannot be listed (${e.runtimeType}) — checked by name');
      if (!_secureStorageErased) return true;
      for (final key in SecureStorageKeys.accountLevel) {
        if ((await _storage.read(key)) != null) return true;
      }
      for (final key in SecureStorageKeys.deviceLevel) {
        await _storage.read(key);
      }
      return false;
    }
    return all.keys.any((k) => !SecureStorageKeys.isDeviceLevel(k));
  }

  Future<void> _emptyAttachments() async {
    final docs = await _documentsDirectory();
    var failures = 0;
    for (final dir in AttachmentStorage.directories(docs.path)) {
      for (final entity in dir.listSync(followLinks: false)) {
        try {
          entity.deleteSync(recursive: true);
        } catch (_) {
          failures++;
        }
      }
    }
    if (failures > 0) throw FileSystemException('$failures attachment(s) not deleted');
  }

  /// The old session store with its temporary files (a write that was cut off).
  OldSignalStore _sessionStore() => OldSignalStore(
        path: () async => p.join((await _documentsDirectory()).path, sessionStoreFileName),
        identityPrivateKey: () async => null,
      );

  Future<void> _deleteSessionStore() => _sessionStore().deleteFiles();

  /// Step 7. First the device-level values an earlier erase saved and did not
  /// put back ([_restoreSavedDeviceKeys]). Then every key but the device-level
  /// ones, one by one — no deleteAll while the keys can be listed. A store that
  /// cannot list its keys is erased whole ([_eraseUnlistable]). The saved file
  /// goes last, once its values are back.
  Future<void> _eraseSecureStorage() async {
    final saved = await _restoreSavedDeviceKeys();
    final Map<String, String> all;
    try {
      all = await _storage.readAll();
    } catch (e) {
      debugPrint('[AccountWipe] secure storage cannot be listed (${e.runtimeType}) — erasing it whole');
      await _eraseUnlistable(saved);
      return;
    }
    for (final key in all.keys) {
      if (SecureStorageKeys.isDeviceLevel(key)) continue;
      await _storage.delete(key);
    }
    if (saved != null) await _deleteSavedDeviceKeys();
  }

  /// readAll() failed (code review F2, re-review R2-1): the device-level
  /// values are read by name (one whose read throws is the undecryptable entry
  /// — lost, unless [saved] still holds it), saved to the file, the marker is
  /// written, everything is deleted, the marker and the values are written
  /// back and read back, and only then the file goes. A failure anywhere
  /// throws with the file in place: the next run (Try again, or the next
  /// start — [isUnfinished]) writes its values back first.
  Future<void> _eraseUnlistable(Map<String, String>? saved) async {
    final kept = <String, String>{};
    var lost = 0;
    for (final key in SecureStorageKeys.deviceLevel) {
      if (key == accountWipePendingStorageKey) continue;
      try {
        final value = await _storage.read(key) ?? saved?[key];
        if (value != null) kept[key] = value;
      } catch (_) {
        final fromFile = saved?[key];
        if (fromFile != null) {
          kept[key] = fromFile;
        } else {
          lost++;
        }
      }
    }
    if (lost > 0) {
      // The count only — never a key or a value.
      debugPrint('[AccountWipe] $lost device-level value(s) could not be read — lost with the entry that cannot be decrypted');
    }
    await _saveDeviceKeys(kept);
    await markPending(_storage);
    await _storage.deleteAll();
    await markPending(_storage);
    for (final entry in kept.entries) {
      await _storage.write(entry.key, entry.value);
    }
    await _readBack(kept);
    await _deleteSavedDeviceKeys();
  }

  /// The marker and every value of [expected] are in secure storage.
  Future<void> _readBack(Map<String, String> expected) async {
    if (!await isPending(_storage)) {
      throw StateError('the wipe marker was not written back');
    }
    for (final entry in expected.entries) {
      if ((await _storage.read(entry.key)) != entry.value) {
        throw StateError('a device-level value was not written back');
      }
    }
  }

  Future<File> _savedDeviceKeysFile() async =>
      File(p.join((await _documentsDirectory()).path, savedDeviceKeysFileName));

  /// The values an earlier erase saved — written back where the key is absent
  /// (or unreadable: the saved value is the last good one), after the marker,
  /// then read back. Null when there is no file. A file that cannot be parsed
  /// cannot come from [_saveDeviceKeys] (whole or absent); its values are lost
  /// and it is deleted (logged), like a value that cannot be read. The file
  /// stays until the caller has erased the store.
  Future<Map<String, String>?> _restoreSavedDeviceKeys() async {
    final file = await _savedDeviceKeysFile();
    if (!file.existsSync()) return null;
    Map<String, String> saved;
    try {
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is! Map || decoded['v'] != _savedDeviceKeysVersion || decoded['keys'] is! Map) {
        throw const FormatException('not a saved device keys file');
      }
      saved = {
        for (final entry in (decoded['keys'] as Map).entries)
          if (entry.key is String &&
              entry.value is String &&
              SecureStorageKeys.isDeviceLevel(entry.key as String) &&
              entry.key != accountWipePendingStorageKey)
            entry.key as String: entry.value as String,
      };
    } on FormatException catch (e) {
      debugPrint('[AccountWipe] saved device keys unreadable (${e.runtimeType}) — lost');
      await file.delete();
      return null;
    }
    await markPending(_storage);
    final restored = <String, String>{};
    for (final entry in saved.entries) {
      try {
        // Written since: newer than the file — kept.
        if ((await _storage.read(entry.key)) != null) continue;
      } catch (_) {
        // Unreadable: the saved value is the last good one — written over it.
      }
      await _storage.write(entry.key, entry.value);
      restored[entry.key] = entry.value;
    }
    await _readBack(restored);
    return saved;
  }

  /// [values] to the file: written to a temporary name, flushed, renamed —
  /// whole or absent. Throws when it cannot be written (nothing is deleted
  /// then).
  Future<void> _saveDeviceKeys(Map<String, String> values) async {
    final file = await _savedDeviceKeysFile();
    final temporary = File('${file.path}.tmp');
    await temporary.writeAsString(
      jsonEncode({'v': _savedDeviceKeysVersion, 'keys': values}),
      flush: true,
    );
    await temporary.rename(file.path);
  }

  /// The values are back: the file (and a temporary one a death left) goes.
  Future<void> _deleteSavedDeviceKeys() async {
    final file = await _savedDeviceKeysFile();
    final temporary = File('${file.path}.tmp');
    if (temporary.existsSync()) await temporary.delete();
    if (file.existsSync()) await file.delete();
  }

  /// Every notification of the app, calls included (their records were closed
  /// by step 2 of the live wipe; at start-up none is live). The plugin is a
  /// singleton: no initialisation is needed to cancel.
  static Future<void> _cancelAllNotifications() =>
      FlutterLocalNotificationsPlugin().cancelAll();

  /// Android: a new FCM token for the next account, so this one cannot reach
  /// the phone through the old account's device row (design §3.7). iOS tokens
  /// cannot be changed — the server clears them (§3.2) and the live wipe logs
  /// the old session out.
  static Future<void> _deleteAndroidFcmToken() async {
    if (!Platform.isAndroid) return;
    await FirebaseMessaging.instance.deleteToken();
  }
}
