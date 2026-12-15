/// @file        restore_pending.dart
/// @description DR-4 (security delta review 2026-12-13): the mark of a restore that wrote the recovered
///              identity to this device but has not logged in with it yet. Written before the identity,
///              removed when the first login succeeds. While it is there the identity is not this device's
///              account: a failed or abandoned restore removes it, "Create New Identity" never reuses it,
///              and the app does not log in with it at start (an account in use on another phone would be
///              taken from that phone, and its recovery phrase shown here as a new one).
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-14
/// @lastUpdated 2026-12-14
///
/// @functions
///  - RestorePending.mark(storage): a restore is about to write the identity
///  - RestorePending.clear(storage): the restored account logged in (or the restore was undone)
///  - RestorePending.isMarked(storage): whether the identity here is an unfinished restore's
///
/// Notes:
///  - Kept in secure storage, beside the identity: app reset and account deletion clear both.
///  - Builds before this one never write it, so an identity they restored is treated as before.
library;

import '../storage/secure_storage.dart';

class RestorePending {
  RestorePending._();

  /// Secure-storage key of the mark ('1' when set).
  static const String storageKey = 'restore_login_pending';

  static Future<void> mark(SecureStorageService storage) => storage.write(storageKey, '1');

  static Future<void> clear(SecureStorageService storage) => storage.delete(storageKey);

  static Future<bool> isMarked(SecureStorageService storage) => storage.containsKey(storageKey);
}
