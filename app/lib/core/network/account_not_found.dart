/// @file        account_not_found.dart
/// @description QA-25: the server's word that an account does not exist — 404 with the code USER_NOT_FOUND (deleted,
///              or suspended: the server answers both the same on purpose). The key routes (POST /keys/prekeys/fetch,
///              /keys/identity/fetch) answer it for such an account, and 404 DEVICE_NOT_FOUND for an account that
///              exists but has no device with keys yet (a sign-up still uploading them) — only the first means gone.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-11
/// @lastUpdated 2026-12-11
///
/// @functions
///  - isAccountNotFoundResponse(e): true for a 404 USER_NOT_FOUND
///  - RecipientAccountNotFound: what setting up a session with such an account throws
library;

import 'package:dio/dio.dart' show DioException;

/// True for the server's 404 USER_NOT_FOUND.
bool isAccountNotFoundResponse(DioException e) {
  if (e.response?.statusCode != 404) return false;
  final data = e.response?.data;
  final error = data is Map ? data['error'] : null;
  return error is Map && error['code'] == 'USER_NOT_FOUND';
}

/// The server says the account a session was to be set up with does not exist.
/// Not retried: no key upload is coming for it.
class RecipientAccountNotFound implements Exception {
  const RecipientAccountNotFound();

  @override
  String toString() => 'RecipientAccountNotFound';
}
