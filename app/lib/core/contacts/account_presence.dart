/// @file        account_presence.dart
/// @description QA-31: whether an account still exists, asked of the identity directory (POST
///              /keys/identity/fetch — 404 for an account that was deleted or is suspended). A
///              deleted friend stayed on the friend list and in the group pickers, and an invite to
///              it was taken into the group's log and waited for an answer for good. A group
///              invite asks first; the community screen asks for the accounts its invites wait on.
///              An account found gone is marked on the friend list (ContactStore.noteAccountNotFound).
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-11
/// @lastUpdated 2026-12-11 (QA-25: only 404 USER_NOT_FOUND is "not found" — a 404 DEVICE_NOT_FOUND (no device keys yet) is not; QA-25: check(fresh:) asks anew)
///
/// @functions
///  - AccountPresence: exists / notFound
///  - AccountPresenceCheck.check(): ask (answers kept for [AccountPresenceCheck.keep]; `fresh` asks
///    anew — QA-25, after a send was refused); throws when the directory cannot be reached
///
/// Notes:
///  - The directory's word is the server's: "not found" is a deleted or a suspended account, which
///    the server answers the same way on purpose. Nothing is removed on it — the row on the friend
///    list stays, an invite waits for the user's Take back.
///  - Nothing here logs an account.
library;

import 'package:dio/dio.dart';

import '../network/account_not_found.dart';

/// What the identity directory says of an account.
enum AccountPresence { exists, notFound }

class AccountPresenceCheck {
  AccountPresenceCheck({
    required Future<Object?> Function(String snowId) lookup,
    Future<void> Function(String snowId)? onNotFound,
    this.keep = const Duration(minutes: 5),
    int Function()? nowMs,
  })  : _lookup = lookup,
        _onNotFound = onNotFound,
        _nowMs = nowMs ?? (() => DateTime.now().millisecondsSinceEpoch);

  /// How long an answer is used without asking again.
  final Duration keep;

  final Future<Object?> Function(String snowId) _lookup;
  final Future<void> Function(String snowId)? _onNotFound;
  final int Function() _nowMs;
  final Map<String, ({AccountPresence presence, int atMs})> _answers = {};
  final Map<String, Future<AccountPresence>> _asking = {};

  /// Whether [snowId] exists. Throws what the lookup throws when the
  /// directory could not answer (no network, a server error). [fresh]: a
  /// kept answer is not used (the server just refused a send to the account,
  /// so an "exists" of a few minutes ago may be out of date).
  Future<AccountPresence> check(String snowId, {bool fresh = false}) {
    final kept = _answers[snowId];
    if (!fresh && kept != null && _nowMs() - kept.atMs < keep.inMilliseconds) {
      return Future.value(kept.presence);
    }
    return _asking[snowId] ??= _ask(snowId).whenComplete(() {
      _asking.remove(snowId);
    });
  }

  Future<AccountPresence> _ask(String snowId) async {
    AccountPresence presence;
    try {
      await _lookup(snowId);
      presence = AccountPresence.exists;
    } on DioException catch (e) {
      // Only USER_NOT_FOUND is gone: a 404 DEVICE_NOT_FOUND is an account
      // with no device keys yet (a sign-up still uploading them).
      if (!isAccountNotFoundResponse(e)) rethrow;
      presence = AccountPresence.notFound;
    }
    _answers[snowId] = (presence: presence, atMs: _nowMs());
    if (presence == AccountPresence.notFound) {
      try {
        await _onNotFound?.call(snowId);
      } catch (_) {
        // The mark on the friend list is a convenience; the answer stands.
      }
    }
    return presence;
  }
}
