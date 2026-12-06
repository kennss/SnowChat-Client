/// @file        privacy_switches.dart
/// @description The privacy switches as the code that acts on them reads them (SC-44, design
///              2026-11-30-audit-1130-fixes §3.1): read receipts, typing indicators and link previews, read from the
///              store each time — never an in-memory default — and "off" whenever the store cannot be read (device
///              locked since boot). The settings screen writes them (SettingsNotifier).
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-01
/// @lastUpdated 2026-12-01
///
/// @functions
///  - PrivacySwitches.readReceipts(): send read receipts and show the peer's (D8: off = neither)
///  - PrivacySwitches.typingIndicators(): send typing indicators and show the peer's
///  - PrivacySwitches.linkPreviews(): build link previews when sending
library;

import '../storage/secure_storage.dart';

class PrivacySwitches {
  PrivacySwitches._();

  /// The store the switches are read from (tests replace it).
  static SecureStorageService Function() storage = SecureStorageService.new;

  static Future<bool> _read(Future<bool> Function(SecureStorageService s) get) async {
    try {
      return await get(storage());
    } catch (_) {
      return false;
    }
  }

  static Future<bool> readReceipts() => _read((s) => s.getReadReceipts());
  static Future<bool> typingIndicators() => _read((s) => s.getTypingIndicators());
  static Future<bool> linkPreviews() => _read((s) => s.getLinkPreviews());
}
