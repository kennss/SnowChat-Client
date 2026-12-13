/// @file        device_replacement.dart
/// @description QA-5: the account logged in on another phone (a restore with the recovery phrase), which signed this
///              phone out — the server refuses this phone's refresh with 403 DEVICE_REPLACED. The app then covers itself
///              with a screen that says so (DeviceReplacedGate) and logs in again only when the user asks: an automatic
///              login would take the account back from the other phone, or warn that phone of an "attempt" it did not
///              see coming. The fact is kept on the phone (secure storage), so a restart does not log in by itself
///              either.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-11
/// @lastUpdated 2026-12-11
///
/// @functions
///  - deviceReplaced: true while this phone was signed out by a login on another one
///  - isDeviceReplacedResponse(e): true for a 403 DEVICE_REPLACED
///  - noteDeviceReplaced() / loadDeviceReplaced() / clearDeviceReplaced(): the kept fact
///
/// Notes:
///  - A server from before QA-5 answers the same refusal with 403 FORBIDDEN: the app then goes the old way
///    (expiredHard), as it always did.
library;

import 'package:dio/dio.dart' show DioException;
import 'package:flutter/foundation.dart';

import '../storage/secure_storage.dart';

/// True while this phone was signed out by a login on another one.
final ValueNotifier<bool> deviceReplaced = ValueNotifier<bool>(false);

/// The secure-storage key of the kept fact ('1' when set).
const String deviceReplacedStorageKey = 'device_replaced_v1';

/// True for the server's 403 DEVICE_REPLACED.
bool isDeviceReplacedResponse(DioException e) {
  if (e.response?.statusCode != 403) return false;
  final data = e.response?.data;
  final error = data is Map ? data['error'] : null;
  return error is Map && error['code'] == 'DEVICE_REPLACED';
}

/// Keep the fact and raise [deviceReplaced]. The screen goes up even when the
/// fact cannot be written (storage locked): only a restart would then forget it.
Future<void> noteDeviceReplaced(SecureStorageService storage) async {
  deviceReplaced.value = true;
  try {
    await storage.write(deviceReplacedStorageKey, '1');
  } catch (e) {
    debugPrint('[DeviceReplaced] not kept: ${e.runtimeType}');
  }
}

/// Whether the fact was kept (raises [deviceReplaced] when it was). Throws what
/// the storage throws (locked before the first unlock).
Future<bool> loadDeviceReplaced(SecureStorageService storage) async {
  final kept = await storage.read(deviceReplacedStorageKey) == '1';
  if (kept) deviceReplaced.value = true;
  return kept;
}

/// The user logged in here again, or reset the phone: the fact goes.
Future<void> clearDeviceReplaced(SecureStorageService storage) async {
  await storage.delete(deviceReplacedStorageKey);
  deviceReplaced.value = false;
}
