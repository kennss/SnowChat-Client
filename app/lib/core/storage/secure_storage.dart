/// @file        secure_storage.dart
/// @description flutter_secure_storage wrapper. Secure storage backed by iOS Keychain / Android EncryptedSharedPreferences.
///              Every key, on iOS, is kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
///              (KeychainAccessibility.first_unlock_this_device).
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-03-29
/// @lastUpdated 2026-12-10 (sealedConsumedTagKey — the device key of the consumed-record sender tags). Earlier 2026-12-08 (comment: the notification default is name only). Earlier 2026-12-01 (SC-48: no relaxed-key routing — the iOS `snowchat/keychain_relaxed`
///              channel is gone with the native accept fetch that needed it; those keys were
///              written with the same service, account and accessibility the plugin uses, so the
///              plugin reads them as they are). Earlier 2026-12-01 (read receipts / typing indicators / link previews are persisted — SC-44 §3.1).
///              Earlier 2026-12-01 (protectedDataAvailabilityChanges(): iOS protected-data events, the cue for
///              app startup to read the keychain again after a BFU wait — SC-37). Earlier 2026-11-29 (notification_content — how much a local notification shows; absent = the
///              default for this device, notification_content.dart). Earlier 2026-11-23 (call_show_caller_name — whether system call screens show the
///              caller's name; absent = on). Earlier 2026-11-22 (the PIN API (storePin / getPin / verifyPin / hasPin, unsalted SHA-256) moved to
///              PasscodeStore — salted Argon2id; auto-lock delay and biometric lock persisted).
///              Earlier 2026-04-30 (Phase E-2 v3.1: relaxed-key routing for VoIP
///              accept fetch; auth_refresh_token added to allowlist so BFU
///              JWT refresh after expiry is unblocked)
///
/// @functions
///  - SecureStorageService: secure storage wrapper class
///  - SecureStorageService.read(): read value by key
///  - SecureStorageService.write(): write value by key
///  - SecureStorageService.delete(): delete value by key
///  - SecureStorageService.containsKey(): check whether a key exists
///  - SecureStorageService.deleteAll(): delete everything
///  - SecureStorageService.readAll(): read everything
///  - SecureStorageService.protectedDataAvailabilityChanges(): iOS protected-data events (null elsewhere)
///  - SecureStorageService.storeAutoLockSeconds() / getAutoLockSeconds(): app auto-lock delay
///  - SecureStorageService.storeBiometricLock() / getBiometricLock(): biometric unlock on/off
///  - SecureStorageService.storeCallShowCallerName() / getCallShowCallerName(): caller name on
///    system call screens (default on)
///  - SecureStorageService.storeNotificationContent() / getNotificationContent(): how much a local
///    notification shows (null = never chosen)
///    (the app passcode itself is core/security/passcode.dart — PasscodeStore)
///  - SecureStorageService.storeDisplayName(name): store nickname
///  - SecureStorageService.getDisplayName(): read nickname
///  - SecureStorageService.storePreferredLanguage(name): store translation target language
///  - SecureStorageService.getPreferredLanguage(): read stored translation target language

import 'dart:typed_data';
import 'dart:math';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../notifications/notification_content.dart';

/// Wrapper around flutter_secure_storage.
/// iOS: Keychain (kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly)
/// Android: EncryptedSharedPreferences (Android Keystore backend)
class SecureStorageService {
  late final FlutterSecureStorage _storage;

  /// Perf measurement: isolate the Keystore MasterKey unwrap cost that happens only on first access.
  bool _firstAccessLogged = false;

  SecureStorageService() {
    _storage = const FlutterSecureStorage(
      aOptions: AndroidOptions(encryptedSharedPreferences: true),
      iOptions: IOSOptions(
        accessibility: KeychainAccessibility.first_unlock_this_device,
      ),
    );
  }

  /// iOS: protected data became available (true) or will become
  /// unavailable (false) — a cue to read again, not a statement that the
  /// device is unlocked. Null on other platforms.
  static Stream<bool>? protectedDataAvailabilityChanges() => Platform.isIOS
      ? const FlutterSecureStorage().onCupertinoProtectedDataAvailabilityChanged
      : null;

  void _logFirstAccess(String op, int elapsed) {
    if (!_firstAccessLogged) {
      _firstAccessLogged = true;
      debugPrint('[Perf] 🔑 secure_storage FIRST ACCESS ($op): ${elapsed}ms '
          '(includes Keystore MasterKey unwrap)');
    }
  }

  static const String _sealedConsumedTagKey = 'sealed_consumed_tag_key';

  /// This device's key for the sender tags of the consumed-envelope record (Sealed Sender v3 design §15.7): 32
  /// random bytes, made on first use and kept here. Never logged.
  Future<Uint8List> sealedConsumedTagKey() async {
    final stored = await read(_sealedConsumedTagKey);
    if (stored != null && stored.length == 64) {
      return Uint8List.fromList([for (var i = 0; i < 64; i += 2) int.parse(stored.substring(i, i + 2), radix: 16)]);
    }
    final rng = Random.secure();
    final key = Uint8List.fromList(List<int>.generate(32, (_) => rng.nextInt(256)));
    await write(_sealedConsumedTagKey, key.map((b) => b.toRadixString(16).padLeft(2, '0')).join());
    return key;
  }

  Future<String?> read(String key) async {
    final sw = Stopwatch()..start();
    final result = await _storage.read(key: key);
    _logFirstAccess('read:$key', sw.elapsedMilliseconds);
    return result;
  }

  Future<void> write(String key, String value) async {
    final sw = Stopwatch()..start();
    await _storage.write(key: key, value: value);
    _logFirstAccess('write:$key', sw.elapsedMilliseconds);
  }

  Future<void> delete(String key) async {
    await _storage.delete(key: key);
  }

  Future<bool> containsKey(String key) async {
    return _storage.containsKey(key: key);
  }

  Future<void> deleteAll() async {
    await _storage.deleteAll();
  }

  Future<Map<String, String>> readAll() async {
    return _storage.readAll();
  }

  // --- PIN management ---

  static const _displayNameKey = 'display_name';
  static const _preferredLanguageKey = 'preferred_lang';
  static const _callAlwaysRelayKey = 'call_always_relay';
  static const _callRequirePinKey = 'call_require_pin';
  static const _callShowCallerNameKey = 'call_show_caller_name';
  // SC-44 §3.1: the privacy switches that used to live in memory only.
  static const _readReceiptsKey = 'setting_read_receipts';
  static const _typingIndicatorsKey = 'setting_typing_indicators';
  static const _linkPreviewsKey = 'setting_link_previews';
  static const _autoLockSecondsKey = 'app_auto_lock_seconds';
  static const _biometricLockKey = 'app_biometric_lock';
  static const _notificationContentKey = 'notification_content';

  /// Store display name (nickname).
  Future<void> storeDisplayName(String name) async {
    await write(_displayNameKey, name);
  }

  /// Get stored display name, or null if not set.
  Future<String?> getDisplayName() async {
    return read(_displayNameKey);
  }

  /// Store preferred translation target language (e.g. 'Korean', 'English').
  Future<void> storePreferredLanguage(String name) async {
    await write(_preferredLanguageKey, name);
  }

  /// Get stored preferred translation target language, or null if not set.
  Future<String?> getPreferredLanguage() async {
    return read(_preferredLanguageKey);
  }

  /// Phase F: Store "Always Relay" preference for VoIP calls. When true, the
  /// peer connection is forced through the TURN server (`iceTransportPolicy:
  /// relay`) — IP anonymization. Both sides are OR'd, so if either is true it goes relay.
  Future<void> storeCallAlwaysRelay(bool enabled) async {
    await write(_callAlwaysRelayKey, enabled ? 'true' : 'false');
  }

  /// Phase F: Get the stored "Always Relay" preference. Defaults to false
  /// (P2P preferred — lower latency, lower bandwidth on TURN).
  Future<bool> getCallAlwaysRelay() async {
    final stored = await read(_callAlwaysRelayKey);
    return stored == 'true';
  }

  /// Phase I (§25): whether to require PIN on call accept. default false (Signal/WhatsApp
  /// UX — CallKit Accept bypasses PIN and goes straight into the call). When set to true,
  /// the accept path is held until PIN is unlocked.
  Future<void> storeCallRequirePin(bool enabled) async {
    await write(_callRequirePinKey, enabled ? 'true' : 'false');
  }

  /// Phase I (§25): whether to require PIN on call accept. default false.
  Future<bool> getCallRequirePin() async {
    final stored = await read(_callRequirePinKey);
    return stored == 'true';
  }

  /// Whether the system call screens (iOS CallKit, Android incoming call
  /// notification / full-screen screen / Telecom) show the name this device
  /// knows for the other party, or only "SnowChat Call".
  Future<void> storeCallShowCallerName(bool enabled) async {
    await write(_callShowCallerNameKey, enabled ? 'true' : 'false');
  }

  /// Default on (Signal-like): only a stored 'false' turns it off. Throws
  /// when the store cannot be read (device locked since boot) — the caller
  /// decides what an unknown value means.
  Future<bool> getCallShowCallerName() async {
    final stored = await read(_callShowCallerNameKey);
    return stored != 'false';
  }

  /// SC-44 §3.1: send read receipts (and show the peer's). Default on: only a
  /// stored 'false' turns it off. Throws when the store cannot be read — the
  /// caller treats that as off.
  Future<void> storeReadReceipts(bool enabled) => write(_readReceiptsKey, enabled ? 'true' : 'false');
  Future<bool> getReadReceipts() async => await read(_readReceiptsKey) != 'false';

  /// SC-44 §3.1: send and show typing indicators. Default on; throws when the
  /// store cannot be read.
  Future<void> storeTypingIndicators(bool enabled) => write(_typingIndicatorsKey, enabled ? 'true' : 'false');
  Future<bool> getTypingIndicators() async => await read(_typingIndicatorsKey) != 'false';

  /// SC-44 §3.1: build link previews when sending (SC-39). Default off: only
  /// a stored 'true' turns it on; throws when the store cannot be read.
  Future<void> storeLinkPreviews(bool enabled) => write(_linkPreviewsKey, enabled ? 'true' : 'false');
  Future<bool> getLinkPreviews() async => await read(_linkPreviewsKey) == 'true';

  /// How long the app may stay in the background before it locks again
  /// (seconds; 0 = at once). Null when never set (the default applies).
  Future<void> storeAutoLockSeconds(int seconds) async {
    await write(_autoLockSecondsKey, '$seconds');
  }

  Future<int?> getAutoLockSeconds() async =>
      int.tryParse(await read(_autoLockSecondsKey) ?? '');

  /// Whether the lock screen offers Face ID / Touch ID / fingerprint first.
  Future<void> storeBiometricLock(bool enabled) async {
    await write(_biometricLockKey, enabled ? 'true' : 'false');
  }

  Future<bool> getBiometricLock() async =>
      await read(_biometricLockKey) == 'true';

  /// A-16: how much a local notification shows (the user's choice).
  Future<void> storeNotificationContent(NotificationContent level) async {
    await write(_notificationContentKey, level.stored);
  }

  /// The level the user chose, or null when never chosen (then
  /// defaultNotificationContent — name only). Throws when
  /// the store cannot be read (device locked since boot).
  Future<NotificationContent?> getNotificationContent() async =>
      NotificationContent.fromStored(await read(_notificationContentKey));
}
