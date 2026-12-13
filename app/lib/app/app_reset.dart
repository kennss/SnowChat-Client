/// @file        app_reset.dart
/// @description Wipe this phone's SnowChat: the tokens, the socket, the E2EE sessions, the encrypted database and its key,
///              share copies and secure storage (identity, PIN, Signal keys) — then log the session out on the server
///              when a token is at hand and restart the app on an empty slate (Welcome). Used by Settings (Reset App,
///              and the last step of Delete Account) and by the "signed out by another phone" screen (QA-5,
///              DeviceReplacedGate) — moved here from settings_screen.dart unchanged.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-11
/// @lastUpdated 2026-12-11
///
/// @functions
///  - resetThisDevice(): the reset, in order (files before keys, the logout last)
///
/// Notes:
///  - On a phone another one signed out (QA-5) there is no token: the reset skips the logout — the server ended
///    that session already.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/network/api_endpoints.dart';
import '../core/network/device_replacement.dart';
import '../core/storage/local_file_protection.dart';
import 'providers.dart';
import 'restart_widget.dart';

/// Wipe this phone's SnowChat and restart the app (see the file comment).
Future<void> resetThisDevice(BuildContext context, WidgetRef ref) async {
  // Everything the reset uses, read once: the screen may go away while it
  // runs (account deletion resets whatever became of it).
  final tokenManager = ref.read(tokenManagerProvider);
  final apiClient = ref.read(apiClientProvider);
  final socketManager = ref.read(socketManagerProvider);
  final sessionManager = ref.read(signalSessionManagerProvider);
  final database = ref.read(snowDatabaseProvider);
  final secureStorage = ref.read(secureStorageProvider);

  // 0. SC-61 (design 2026-12-06-next-app-build §2): the token to log out
  //    with, held in memory only. The logout itself comes last — after the
  //    identity is gone — so that a request refused meanwhile cannot log
  //    this device in again.
  String? logoutToken;
  try {
    final snap = await tokenManager
        .ensureFresh(reason: 'reset-logout')
        .timeout(const Duration(seconds: 3));
    logoutToken = snap.access;
  } catch (_) {
    // R-08: no fresh token in 3 s (offline, a slow refresh) — the token on
    // hand may still be valid; an expired one only earns a 401.
    logoutToken = tokenManager.snapshot?.access;
  }

  // 1. Close the TokenManager, then wipe it (v2 envelope + legacy slots;
  //    emits logout so listeners — sealed sender, push — tear down). From
  //    here no refresh runs, no expiredHard is raised and no login is
  //    stored; a refresh already in flight is dropped when it lands.
  tokenManager.close();
  await tokenManager.clear();

  // 2. Disconnect socket
  socketManager.disconnect();

  // 3. Wipe E2EE session data (sessions + signal_session_store.bin)
  await sessionManager.resetSessionData();

  // 4. Delete the encrypted drift database. Close the connection first to
  //    release the handle, then remove the DB (+ WAL/SHM) and only THEN its
  //    SQLCipher key, so the key never disappears while the database it
  //    belongs to is still on disk. Previously this only close()d the
  //    connection, leaving the file on disk → a new identity reopened it and
  //    inherited the prior account's conversations and messages
  //    (data-isolation leak). Runs before step 5 for that ordering reason.
  await database.close();
  await deleteDriftDatabaseFile(secureStorage);
  // SC-22: no share copy survives the account either.
  await ShareTempFiles.purge();

  // 5. Clear secure storage (identity, PIN, Signal keys — token already
  //    wiped in step 1, DB key in step 4, deleteAll covers everything else).
  //    With the identity gone nothing can sign a login challenge any more.
  await secureStorage.deleteAll();
  // QA-5: the "signed out by another phone" screen goes with the account (its kept fact went with deleteAll).
  deviceReplaced.value = false;

  // 6. SC-45 §3.2 / SC-61: end this device's session on the server with
  //    the token held since step 0 — its refresh state, access tokens and
  //    sockets end there too. Best effort and short: after an account
  //    deletion there is no session left (401), and offline the reset is
  //    done regardless.
  if (logoutToken != null) {
    try {
      await apiClient
          .postWithAccessToken<dynamic>(ApiEndpoints.authLogout,
              accessToken: logoutToken)
          .timeout(const Duration(seconds: 3));
    } catch (_) {}
  }

  // 7. Full in-app restart. Wiping secure storage + the drift file is not
  //    enough on its own: identity-scoped providers (conversation list,
  //    contacts, channels, display name) keep the previous account's data in
  //    memory until the next cold start, so an identity created in the same
  //    session would still see the old chats. Rebuilding the root
  //    ProviderScope disposes all of that — the closed TokenManager too —
  //    and re-runs startup against the now-empty storage → the router lands
  //    on /welcome with a clean slate. From the root, not from this screen's
  //    context: it must happen whatever became of the screen (SC-61).
  if (!RestartWidget.restartRoot() && context.mounted) {
    RestartWidget.restartApp(context);
  }
}
