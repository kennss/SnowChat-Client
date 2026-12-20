/// @file        device_data_owner.dart
/// @description The owner of this phone's account data (design 2026-12-19-account-switch-isolation §4.1): the
///              snowId of the account whose chats, contacts and settings are on the phone. Written when a provider
///              container hosts an identity (onboarding's _hostIdentity, start-up after the DR-4 check), erased only
///              by the account wipe — DR-4 keeps it (the data stays). The Welcome decision compares it with the account
///              a restore names (account_switch.dart).
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-20
/// @lastUpdated 2026-12-20
///
/// @functions
///  - DeviceDataOwner.read(storage): the owner, or null (throws what the storage throws)
///  - DeviceDataOwner.write(storage, snowId): record the owner (no write when it is already the one)
///
/// Notes:
///  - The value is a snowId: never logged.
library;

import 'secure_storage.dart';
import 'secure_storage_keys.dart';

abstract final class DeviceDataOwner {
  /// The account this phone's data belongs to, or null when none was ever
  /// recorded (a new phone, a build before 1030, or a wiped phone).
  static Future<String?> read(SecureStorageService storage) async {
    final value = await storage.read(deviceDataOwnerStorageKey);
    return value == null || value.isEmpty ? null : value;
  }

  /// Record [snowId] as the owner. Awaited before the identity is hosted
  /// (§11.2 N12).
  static Future<void> write(SecureStorageService storage, String snowId) async {
    if (await read(storage) == snowId) return;
    await storage.write(deviceDataOwnerStorageKey, snowId);
  }
}
