/// @file        device_account.dart
/// @description What this phone holds of an account, in memory for the app lock's synchronous decision (design
///              Documentation/TO-DO/2026-12-19-account-switch-isolation-design.md §4.7, AS-7): whether an identity is on
///              the device and whether it holds an account's data (AccountDataProbe, §4.2). Set by start-up (the
///              identity), computed once the database is open (the data), refreshed when onboarding writes an identity
///              and when the Welcome decision reads the phone.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-20
/// @lastUpdated 2026-12-20
///
/// @functions
///  - DeviceAccount: identityPresent / hasAccountData (null = not known yet) and present (unknown counts)
///  - DeviceAccountNotifier.setIdentityPresent(value) / refreshAccountData(): the updates
///  - accountDataProbeProvider: the probe on this container's storage and database
///  - deviceAccountProvider: the notifier
///  - accountDataProbeAtStartProvider: the probe once per container (app.dart)
///
/// Notes:
///  - Unknown is "present": the lock applies until the phone is known to hold nothing.
library;

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/storage/account_data_probe.dart';
import 'providers.dart' show secureStorageProvider, snowDatabaseProvider;

@immutable
class DeviceAccount {
  const DeviceAccount({this.identityPresent, this.hasAccountData});

  /// An identity is on the device. Null until start-up read it.
  final bool? identityPresent;

  /// The phone holds an account's data (§4.2). Null until computed.
  final bool? hasAccountData;

  /// For the app lock: an identity or data — or not known yet.
  bool get present => (identityPresent ?? true) || (hasAccountData ?? true);

  DeviceAccount copyWith({bool? identityPresent, bool? hasAccountData}) => DeviceAccount(
        identityPresent: identityPresent ?? this.identityPresent,
        hasAccountData: hasAccountData ?? this.hasAccountData,
      );
}

class DeviceAccountNotifier extends StateNotifier<DeviceAccount> {
  DeviceAccountNotifier(this._probe) : super(const DeviceAccount());

  final AccountDataProbe Function() _probe;

  void setIdentityPresent(bool value) {
    if (state.identityPresent != value) state = state.copyWith(identityPresent: value);
  }

  /// Runs the probe and keeps its answer. Returns it.
  Future<bool> refreshAccountData() async {
    final found = await _probe().hasAccountData();
    if (mounted && state.hasAccountData != found) state = state.copyWith(hasAccountData: found);
    return found;
  }
}

final accountDataProbeProvider = Provider<AccountDataProbe>((ref) => AccountDataProbe(
      storage: ref.read(secureStorageProvider),
      database: () async => ref.read(snowDatabaseProvider),
    ));

final deviceAccountProvider = StateNotifierProvider<DeviceAccountNotifier, DeviceAccount>(
  (ref) => DeviceAccountNotifier(() => ref.read(accountDataProbeProvider)),
);

/// Runs the probe once per container (app.dart, once the database opens).
final accountDataProbeAtStartProvider = Provider<void>((ref) {
  unawaited(ref.read(deviceAccountProvider.notifier).refreshAccountData());
});
