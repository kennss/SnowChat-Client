/// @file        secure_storage_keys_test.dart
/// @description Account-switch isolation §4.6: every secure-storage key constant in app/lib is classified as
///              account-level or device-level (SecureStorageKeys) — a new key nobody sorted fails here; the strings that
///              look like keys but are not secure-storage keys are listed below by name. No key is both.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-20
/// @lastUpdated 2026-12-22 (names of the Signal state store are not secure-storage keys). Earlier 2026-12-20 (code re-review R2-1 / R2-3: the saved device keys file name and the image_picker file prefix
///              are not secure-storage keys)
///
/// @functions
///  - _keyLiterals(): the key-like constants and the literal keys of storage calls in app/lib
///  - main(): the cases
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:snowchat/core/storage/secure_storage_keys.dart';

/// Strings that match the key pattern but are not secure-storage keys: wire
/// fields, server error codes, API paths, environment names, link prefixes.
const _notSecureStorage = {
  'pushNonce', // the call plugin's record extra
  'snowchat://user/', // a link prefix
  '_workSolved', // a request extra
  'presetAuthorization', // a request extra
  'gv2MessageId', // a message field
  'linkPreview', // a message field
  'nameCert', // a payload field (a Map's containsKey)
  'route:', // a notification payload prefix
  'to', // a payload field
  'BAD_PREKEY_BUNDLE', // an error code
  'PREKEY_NOT_DECRYPTED', // an error code
  'SIGNED_PREKEY_NOT_HELD', // an error code
  'RECIPIENT_KEY_CHANGED', // a server code
  'GV2_HEAD_PUBLIC_KEY', // a dart-define name
  'ORG_KEYS',
  'ORG_RECOVERY_KEY',
  'ORG_RESERVE_KEYS',
  'ORG_REVOKED_KEYS',
  'SEALED_SERVER_KEYS',
  '/org/keys', // API paths
  '/keys/prekey-count',
  '/keys/prekeys',
  '/keys/prekeys/fetch',
  'account_wipe_device_keys.json', // a file name (the wipe's saved device-level values)
  'image_picker_', // a file name prefix (iOS tmp/)
  'movedFile', // names in the Signal state store (the database)
  'refusedFile',
  'preKeyBatches',
  'identityPublicKey',
  'skippedAt', // a field of a stored session
};

final _constant = RegExp(
    r"(?:const|final)\s+(?:String\s+)?(\w*(?:[Kk]ey|KEY|[Pp]refix|PREFIX)\w*)\s*=\s*'([^'$]*)'");
final _storageCall = RegExp(r"\.(?:read|write|delete|containsKey)\(\s*(?:key:\s*)?'([^'$]+)'");

Map<String, String> _keyLiterals() {
  final found = <String, String>{};
  for (final entity in Directory('lib').listSync(recursive: true)) {
    if (entity is! File || !entity.path.endsWith('.dart') || entity.path.endsWith('.g.dart')) continue;
    final text = entity.readAsStringSync();
    for (final m in _constant.allMatches(text)) {
      found[m.group(2)!] = entity.path;
    }
    for (final m in _storageCall.allMatches(text)) {
      found[m.group(1)!] = entity.path;
    }
  }
  return found;
}

void main() {
  test('every key constant in app/lib is classified (account or device level)', () {
    final found = _keyLiterals();
    expect(found, isNotEmpty);
    final unclassified = {
      for (final e in found.entries)
        if (!_notSecureStorage.contains(e.key) && !SecureStorageKeys.isClassified(e.key)) e.key: e.value,
    };
    expect(unclassified, isEmpty,
        reason: 'add each to SecureStorageKeys.accountLevel or .deviceLevel (account-switch isolation §4.6), '
            'or to _notSecureStorage here when it is not a secure-storage key');
  });

  test('the scan sees the keys it must (identity, passcode, the per-peer families)', () {
    final found = _keyLiterals().keys.toSet();
    for (final key in ['snow_chat_id', 'identity_mnemonic', 'passcode_v2', 'org_key_chain', 'terms_agreed_version',
      'voip_policy_acknowledged', 'voip_fsi_prompt_dismissed', 'identity_vouched:', 'device_id']) {
      expect(found, contains(key));
    }
  });

  test('no key is both; the device-level list is the design\'s (§4.6, AS-10)', () {
    expect(SecureStorageKeys.deviceLevel.intersection(SecureStorageKeys.accountLevel), isEmpty);
    expect(SecureStorageKeys.deviceLevel, {
      'org_key_chain',
      'org_key_revoked_carried',
      'org_key_state',
      'account_wipe_pending',
      'terms_agreed_version',
      'voip_fsi_prompt_dismissed',
    });
    expect(SecureStorageKeys.accountLevel, contains('voip_policy_acknowledged'));
    expect(SecureStorageKeys.accountLevel, contains(deviceDataOwnerStorageKey));
    for (final prefix in SecureStorageKeys.accountPrefixes) {
      expect(SecureStorageKeys.isDeviceLevel('${prefix}x'), isFalse);
      expect(SecureStorageKeys.isClassified('${prefix}x'), isTrue);
    }
  });
}
