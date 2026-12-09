/// @file        account_suspension.dart
/// @description The organisation suspended this account (design 2026-12-08 §6.5, stage 3-3): the server answers a
///              login with 403 ACCOUNT_SUSPENDED. The app then covers itself with the suspension screen
///              (AccountSuspendedGate) and keeps everything on the device — the organisation may resume the account.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-09
/// @lastUpdated 2026-12-09
///
/// @functions
///  - accountSuspended: true while the server says this account is suspended
///  - AccountSuspended: what AuthService.authenticate() throws on that answer
///  - isAccountSuspendedResponse(e): true for a 403 ACCOUNT_SUSPENDED
library;

import 'package:dio/dio.dart' show DioException;
import 'package:flutter/foundation.dart';

final ValueNotifier<bool> accountSuspended = ValueNotifier<bool>(false);

class AccountSuspended implements Exception {
  const AccountSuspended();

  @override
  String toString() => 'AccountSuspended';
}

bool isAccountSuspendedResponse(DioException e) {
  if (e.response?.statusCode != 403) return false;
  final data = e.response?.data;
  final error = data is Map ? data['error'] : null;
  return error is Map && error['code'] == 'ACCOUNT_SUSPENDED';
}
