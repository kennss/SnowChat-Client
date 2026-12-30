/// @file        providers.dart
/// @description Global Riverpod providers. DI for auth, crypto, network, storage, messaging, calls.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-03-29
/// @lastUpdated 2026-12-30 (F-07: a message database that does not open is a start-up outcome; secure storage is purged as a fresh install only when the phone holds no message database). Earlier 2026-12-22 (design 2026-12-22-audit-fixes-design §3.1: the message queue and the session manager are woken on resume and on every socket connect). Earlier 2026-12-22 (the Signal layer writes its own state: DriftSignalStateStore, OldSignalStore; sessionStoreProvider is gone). Earlier 2026-12-20 (the idle call notifier's stand-in is UnavailableCallService (core/call/unavailable_call_service.dart),
///              every member written out — the old _UnavailableCallService forwarded unknown members to a throwing
///              noSuchMethod, so reconnectingEvents (added 2026-12-17) threw when _IdleCallNotifier subscribed: no
///              session = callProvider failed = an ErrorWidget over the lock's keypad, found in the emulator test of
///              the account switch). Earlier 2026-12-20 (code re-review R2-1 / R2-2: start-up finishes a wipe when its marker stands OR an erase left
///              device-level values saved in a file (AccountStorageWipe.isUnfinished — a death between that erase's
///              deleteAll and the marker's write-back leaves only the file), and a finished wipe clears a live wipe's
///              stored Try again (accountWipeIncomplete), which no longer has anything to do). Earlier the same day
///              (account-switch isolation, design Documentation/TO-DO/2026-12-19-account-switch-isolation-design.md:
///              start-up finishes a wipe a dead process left (account_wipe_pending) with storage and files only, before
///              the passcode or any service is read — AppStartupOutcome.wipeIncomplete when it cannot (§4.4); the no-identity
///              branch takes a sign-up / enrolment that starts after a wipe (takeOnboardingStart); the hosted identity is
///              recorded as the data's owner after the DR-4 check (DeviceDataOwner, §4.1); the identity's presence goes to
///              deviceAccountProvider for the app lock (§4.7); accountStorageWipeProvider; voipPushServiceProvider gives
///              the service the TokenManager's events — the VoIP token goes up again after every login (§3.5);
///              deleteDriftDatabaseFile returns the files left). Earlier 2026-12-19 (device test P4, review round 9, R9-1: tokenManagerProvider's onDispose ends the manager for
///              good — TokenManager.dispose() is terminal like close() for every local effect, so a refresh of the old
///              account in flight at an account-change restart can no longer write over the new account's session).
///              Earlier 2026-12-19 (device test P4, review round 8, R8-4: start-up's hand-over branch reads a sign-up's stored
///              display name into currentDisplayNameProvider — setProfile set it in the container the restart threw
///              away. Review round 7 — one provider container hosts one account for its whole life:
///              hostedAccountProvider (HostedAccount) holds that account, fixed at start-up from the identity on the
///              device (also when the login is refused or the token gone) or by the first sign-up / restore of a fresh
///              install; callSessionNowProvider gives it (CallSessionNow.hosted) to the call notifiers, and
///              callSignalingProvider binds every call signal to the account at its start (CallSignaling
///              actingAccount). Start-up takes the onboarding resume a restart for another account left
///              (takeOnboardingResume — onboardingResumeProvider): the identity the restore / sign-up wrote is the
///              container's account and nothing of it logs in here — onboarding continues it. Review round 6:
///              callSessionNowProvider also reads the account the session
///              is signed in as — the snowchatId claim of the current access token (TokenSnapshot.accountOf), decoded
///              once per token; callProvider and _IdleCallNotifier pass it to CallNotifier, which binds a call's end
///              state to it (R6-1). Review round 5: callSessionNowProvider — readers of the current call
///              session (signaling, CallService, pending-invite fetch) that live as long as the engine; callProvider
///              passes them to CallNotifier, whose window take and pending end read the session current at each step,
///              also past a sign-in state flip that disposes the notifier with its CallService and signaling).
///              Earlier same day (the system call through flutter_native_callkit — design
///              Documentation/TO-DO/2026-12-18-native-callkit-design.md §8: voipNativeBridgeProvider is gone (the plugin's
///              events replace the iOS audio-session bridge — CallService hears CallKitManager.audioSessionActivated
///              itself), callServiceProvider no longer passes the Android call foreground service (the plugin's call
///              service holds the microphone) nor wires the bridge, voipPushServiceProvider reads the VoIP token through
///              CallKitManager.voipToken); P4 review round 2: callProvider passes the V3 in-app incoming screen's
///              ringer (AppInAppRinger, core/audio/in_app_ringer.dart)). Earlier 2026-12-17 (callServiceProvider passes the call's foreground service (Android, phoneCall +
///              microphone — core/call/call_foreground.dart) to CallService: design
///              Documentation/TO-DO/2026-12-17-android-call-mic-background-design.md). Earlier 2026-12-17 (callServiceProvider passes the socket's connection state and changes, and the reconnect
///              cue, to CallService — design Documentation/TO-DO/2026-12-17-call-reconnect-design.md). Earlier 2026-12-15 (in-app AI removed — aiMessageDaoProvider gone). Earlier 2026-12-15 (W-20 D1: AuthService replaces the Signal identity through the session manager when the server
///              says another account holds its key). Earlier 2026-12-14 (DR-4: app start removes an identity a restore wrote and never logged in with
///              (RestorePending) and starts at onboarding — no login with it). Earlier 2026-12-13 (I-1: the call notifier hears the socket (re)connect and whether it is connected — a system call
///              window that rings unread gets its invite read before the answer). Earlier 2026-12-11 (QA-25: a send refused with USER_NOT_FOUND is checked with the identity directory at once (accountPresenceProvider, fresh) — an account it does not know either is unavailable without two more refusals; QA-31: accountPresenceProvider / accountPresenceOfProvider — the identity directory says
///              whether an account still exists; the group runtime asks it before an invite. QA-19: the group runtime pump after a kept join request is a MainIsolateProbe phase). Earlier 2026-12-11 (R-03 — design 2026-12-10-r02-r03-org-key-state-proofs: orgKeysRefresherProvider refreshes
///              the organisation key state at start, on resume, on every socket (re)connect and for a proof that does
///              not verify (OrgProofService.refreshKeys); the start-up block only starts it; the group runtime asks
///              the organisation status of a join requester — F-02). Earlier 2026-12-10
///              (message queue gets the consumed-record tag key — Sealed Sender v3 §15.7). Earlier 2026-12-09 (the call notifier marks callers the organisation has not confirmed — §6.4; TokenManager ends a
///              session refused after close() — R-08). Earlier 2026-12-09 (start-up of an organisation build syncs the organisation's key state — stage 3-5; a
///              suspended account starts as offline under the suspension screen — stage 3-3).
///              Earlier 2026-12-09 (B-1: sealedSenderServiceProvider is derived — present while an account is signed in and this build pins the server's keys; nothing writes it. sealedSenderAutoInitProvider is gone: it wrote that provider while it was being built (a Riverpod debug assert since the keys were pinned, 7a882d0); start-up no longer awaits it; the idle call notifier no longer invalidates it. Design 2026-12-09-sealed-sender-provider-design). Earlier 2026-12-08 (community join requests are kept by the queue and handled by the runtime — onJoinRequest / onJoinRequestKept; communityAvatarBytesProvider is gone — a community's picture is its group avatar; gv2RuntimeProvider: the name certificate for the member payload and the keys join names are read with). Earlier 2026-12-07 (nameCertServiceProvider: a peer's changed name writes a rename line in its 1:1 room
///              — not for a blocked account, not where there is no room; this account's own certificate
///              sets the name this device shows for itself (the server's, as others see it); a changed
///              alias makes the contact backup due soon — design 2026-12-07-nickname-rename-notice-alias).
///              Earlier 2026-12-06 (injectVoipEnvelope hands the queue row's server time on to
///              CallSignaling.injectEnvelope(queuedAt) — §3.5-1 of the 1130 fixes design). Earlier 2026-12-06
///              (voipPushServiceProvider takes the VoIP token from CallKitManager.voipTokenUpdates —
///              the plugin keeps one native event sink, and VoipPushService's own listener took it from
///              CallKitManager). Earlier 2026-12-01 (comments translated to English). Earlier 2026-12-01 (SC-36 / SC-43 / SC-48: CallService gets isVouched; CallSignaling's
///              knownCallPeer is CallService.isCallPeer; the native accept fetch is gone — no
///              voipNativeBaseUrlPushProvider; the idle placeholder service has an empty unboundEnds).
///              Earlier 2026-12-01 (the socket's refused handshake token goes to ensureFresh — SC-45 §3.2). Earlier 2026-12-01 (SC-37: no isLockedProvider — the app lock is AppLockController alone;
///              startup decides it first, right after the fresh-install purge (passcode set →
///              locked; locked until decided), asks the Android keyguard overlay value there, and
///              returns waitingForUnlock — never /welcome — when a keychain read fails (BFU); the
///              call notifier is made at the end of startup instead of in a build).
///              Earlier 2026-11-30 (minimum-build gate: the refresh Dio carries ClientBuildInterceptor; a 426 CLIENT_UPGRADE_REQUIRED on refresh throws RefreshUpgradeRequired — no retry, tokens kept). Earlier 2026-11-29 (A-15: the message queue gets a DeliveryReceiptBatcher — sealed delivery
///              receipts to accounts this user chose; the 1:1 outbox reads no server status events).
///              Earlier 2026-11-29 (A-10: the refresh call sends the TokenManager's attemptId with the refresh token).
///              Earlier 2026-11-29 (startup deletes the pre-1006 passcode records (SC-24) and the share copies a
///              dead process left (SC-22); notificationServiceProvider gives NotificationService the
///              notification content reader (A-16)). Earlier 2026-11-27 (wallet removed: no solanaNetworkProvider, no transferEventBusProvider,
///              no transfer recovery at startup; the message handler takes no transfer bus).
///              Earlier 2026-11-23 (callProvider gets the "Show caller name on calls" reader — SettingsNotifier.callShowCallerNameForCall). Earlier 2026-11-22 (notificationServiceProvider no longer asks the microphone — askStartupPrompts in PushService owns the start prompts). Earlier 2026-11-22 (review fixes: contactSyncProvider runs a ContactSyncRunner — one run at a
///              time, one timer, cancelled on dispose, re-armed when a block / unblock makes the
///              backup write due sooner (writeSoon, 1–10 minutes later); a contact notice is handed
///              on with its answer mark; the queue names an unnamed sender from this device's names
///              (peerName); a peer's prekey message makes the next message to it carry the name
///              certificate again (onNewInboundSession → NameCertService.forgetAnnounced); the outbox
///              reads the server's status events (statusEvents — the delivered mark); community
///              avatars through communityAvatarBytesProvider — authHeaderProvider is gone (no file
///              is fetched by a URL any more). No account or
///              conversation id in a log line — logRef). Earlier 2026-11-22 (friend graph off the server — design 2026-11-22: contactDaoProvider,
///              nameCertServiceProvider, contactStoreProvider, contactLookupProvider,
///              contactBackupProvider and contactSyncProvider (restore once, block tags replaced,
///              the periodic backup write — on every connect and on a timer); the queue hands
///              contact notices to the contact store (a local notification while the app is open)
///              and name certificates to NameCertService; a block / unblock writes the backup at
///              once; the outbox attaches name certificates; pendingFriendBadgeProvider counts the
///              received requests on this device; no presenceServiceProvider (no presence);
///              contactRestoreNoticeProvider — the restore notice not shown yet; the outbox tells
///              the contact store what the server said about a recipient (onRecipientChecked)).
///              Earlier 2026-11-22 (appBadgeUpdaterProvider writes the unread sum again on every resume — a pushed badge stayed after the message was read as it arrived; the microphone is asked once on the first run, right after the notification prompt — askMicrophoneOnce; a first call answered from the lock screen could not show the prompt and never connected. SC-18: after a group message is sent while the socket is down, the queue is fetched — this device's own row is acknowledged before the server's push grace runs out, so the sender's phone shows no notification of its own message. Also: sealedSenderAutoInitProvider builds SealedSenderService from the server
///              keys pinned in the build — no /auth/server-key fetch, SC-06; the session manager's
///              sessionResetNotifier is the handler's sealed sendSealedSessionReset, SC-05; CallService
///              gets the fingerprint signing seed and the peer's bound Ed25519 key, SC-10). Earlier 2026-11-22 (passcodeStoreProvider — the app passcode, salted Argon2id; startup asks it
///              whether a passcode is set). Earlier 2026-11-21 (directOutboxProvider — the 1:1 outbox). Earlier 2026-11-21 (X1: blockListProvider — the accounts this user blocked, on this device, synced on connect; wired into the decrypt and the call signaling; P5.6: the status of a sent group message is written by the sink in the outbox's transaction, not by a listener afterwards; sealed sender init no longer gives up for the session — past its quick retries it tries again on the next socket connect or every 3 minutes; groups and calls stood on it; P5.6: no automatic accept of group invites — both conditions it stood on were the server's to make; a group invite is kept on disk by the 1:1 queue before it is acknowledged, whether or not the group runtime is up). Earlier 2026-11-21 (identity: no verifiedLookup wiring, no Safety Number v1 row drop at startup (old data), the identity-change handler is instantiated instead of assigned to unused fields). Earlier 2026-11-20 (group protocol v2 has no build flag — it runs wherever the server keys are pinned. v1 groups removed: no groupSessionManagerProvider; the message router takes no E2EE handler or account id; PushService takes no socket manager. Group protocol v2: no runtime without server keys trusted for the environment — gv2_trusted_keys.dart; the outbox's send results are written to the message rows, and the Chats list is told when a group changes; the runtime gets the group key backup — Gv2BackupClient and IdentityManager.deriveGroupBackupKey). Earlier 2026-11-13 (group protocol v2: gv2RuntimeProvider — built behind AppConfig.enableGroupsV2 once an account is signed in and the sealed sender service is up; group actions (create, invite, accept) with the invite message on the sealed 1:1 path and the friend + confirmed-identity rule for accepting without asking; takes the rows of the group queue from the socket and from MessageQueue.fetchPending, acknowledges them, and stores verified group messages through Gv2AppMessageSink). Earlier 2026-11-11 (At-rest protection level 1: snowDatabaseProvider opens the drift DB through SQLCipher via openEncryptedDatabase (random 256-bit key in secure storage, key creation main-isolate only, retry after a locked keychain); deleteDriftDatabaseFile(storage) deletes the DB files then the key; the iOS fresh-install keychain purge moved into ensureFreshInstallSecureStoragePurge() (memoized) and is awaited by the DB opener before the key is read; startup applies the attachments-dir protection). Earlier 2026-11-10 (B-2 Identity Binding v1: identityPinStoreProvider → verifiedIdentityStoreProvider (wired to IdentityVerificationDao for the verified-peer lookup and to IdentityChangeHandler for user-visible identity events); app startup drops pre-v2 Safety Number rows once per launch (idempotent)). Earlier 2026-11-08 (ENABLE_WALLET=false hardening: TransferService is no longer instantiated at startup when AppConfig.enableWallet is false, so incoming transfer requests cannot raise a confirm dialog). Earlier 2026-08-04 (deleteDriftDatabaseFile(): remove snowchat.db + WAL/SHM on app reset / account delete so a newly created identity does not inherit the prior account's conversations — path co-located with _openDb). Earlier 2026-05-03 (Phase 11 — TokenManager introduced. authTokenProvider →
///              derived as tokenSnapshotProvider. tokenManagerProvider KeepAlive
///              SSoT. AuthService's onTokenRefresh callback dropped. socket /
///              push token sync also listen on the events stream)
///
/// @functions
///  - isOnboardedProvider: onboarding completion state provider
///  - appStartupProvider / AppStartupOutcome: startup — the app lock first (SC-37), waiting while the keychain is unreadable
///  - secureStorageProvider: SecureStorageService provider
///  - signalProtocolServiceProvider: SignalProtocolService provider
///  - identityManagerProvider: IdentityManager provider
///  - currentSnowIdProvider: current user SnowChat ID state provider
///  - HostedAccount / hostedAccountProvider: the one account this provider container hosts (review 7)
///  - onboardingResumeProvider: what onboarding continues after a restart for another account (review 7)
///  - apiClientProvider: ApiClient provider
///  - authServiceProvider: AuthService provider
///  - tokenManagerProvider: SSoT for JWT lifecycle (Phase 11, KeepAlive)
///  - tokenSnapshotProvider: derived sync StateProvider exposing current TokenSnapshot
///  - authTokenProvider: legacy compat — projects tokenSnapshot.access (read-only)
///  - socketManagerProvider: SocketManager provider
///  - snowDatabaseProvider: SnowDatabase provider (SQLCipher-encrypted, see encrypted_database.dart)
///  - ensureFreshInstallSecureStoragePurge(): memoized iOS fresh-install keychain purge (startup + DB opener)
///  - deleteDriftDatabaseFile(storage): reset / account delete — DB files, then the DB key (throws when the key stays)
///  - accountStorageWipeProvider: the storage half of the account wipe (account-switch isolation §4.4)
///  - messageDaoProvider: MessageDao provider (drift DB SSoT)
///  - conversationDaoProvider: ConversationDao provider (drift DB SSoT)
///  - signalSessionManagerProvider: SignalSessionManager provider
///  - fileServiceProvider: FileService provider
///  - encryptedMessageHandlerProvider: EncryptedMessageHandler provider
///  - notificationServiceProvider: NotificationService provider
///  - pushServiceProvider: PushService provider
///  - pushTokenAutoSyncProvider: auto-registers the FCM token whenever authToken transitions to non-null (fresh signup / restore / login / restart)
///  - contactDaoProvider / contactStoreProvider / nameCertServiceProvider / contactLookupProvider /
///    contactBackupProvider / contactSyncProvider: the friend list on this device (core/contacts)
///  - pendingFriendBadgeProvider: received friend requests on this device (Friends tab badge)
///  - contactRestoreNoticeProvider: the restore notice not shown yet (the main shell shows it)
///  - communityAvatarBytesProvider: a community avatar's image (POST /files/fetch), per file id
///  - linkPreviewServiceProvider: LinkPreviewService provider

import '../core/audio/in_app_ringer.dart';
import '../core/security/app_lock.dart';
import '../core/security/keyguard_overlay.dart';
import '../core/security/passcode.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:drift/drift.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';
import 'package:path/path.dart' as p;
import '../core/blocking/block_list.dart';
import '../core/contacts/contact_backup.dart';
import '../core/contacts/contact_lookup.dart';
import '../core/contacts/contact_notice.dart';
import '../core/contacts/contact_store.dart';
import '../core/contacts/contact_sync_runner.dart';
import '../core/contacts/name_cert_service.dart';
import '../core/call/call_cue.dart';
import '../core/call/call_service.dart';
import '../core/call/call_signaling.dart';
import '../core/call/unavailable_call_service.dart';
import '../core/call/callkit_manager.dart';
import '../core/call/turn_credential_manager.dart';
import '../core/crypto/sealed_trusted_keys.dart' show sealedTrustedServerKeys;
import '../core/crypto/encrypted_message_handler.dart';
import '../core/crypto/identity_change_handler.dart';
import '../features/call/providers/call_provider.dart';

// Phase 8.2: re-export CallState/CallStatus/CallNotifier so screens don't need
// to import call_provider.dart directly.
export '../features/call/providers/call_provider.dart' show CallState, CallStatus, CallNotifier;
import '../core/crypto/sealed_sender.dart';
import '../core/crypto/sender_certificate_manager.dart';
import '../features/chat/providers/expiring_message_manager.dart';
import '../features/chat/providers/mark_read_helper.dart';
import '../core/group_v2/gv2_outbox.dart' show Gv2MessageGivenUp;
import '../core/group_v2/gv2_pairwise_crypto.dart';
import '../core/group_v2/gv2_runtime.dart';
import '../core/group_v2/gv2_trusted_keys.dart';
import '../core/errors/device_failure.dart' show errorLabel;
import '../core/messaging/attachment_downloader.dart';
import '../core/messaging/delivery_receipts.dart';
import '../core/messaging/direct_outbox.dart';
import '../core/messaging/global_message_router.dart';
import '../core/messaging/gv2_message_sink.dart';
import '../core/messaging/message_queue.dart';
import '../core/call/voip_push_service.dart';
import '../core/notifications/notification_service.dart';
import '../shared/services/badge_service.dart';
import '../core/notifications/push_service.dart';
import '../core/crypto/identity_manager.dart';
import '../core/crypto/restore_pending.dart';
import '../core/crypto/verified_identity_store.dart';
import '../core/crypto/old_signal_store.dart';
import '../core/crypto/signal_state_store.dart';
import '../core/crypto/signal_protocol_service.dart';
import '../core/crypto/signal_session_manager.dart';
import '../core/network/api_client.dart';
import '../core/network/client_build.dart';
import '../core/network/api_endpoints.dart';
import '../core/network/file_service.dart';
import '../core/network/contact_backup_client.dart';
import '../core/network/gv2_backup_client.dart';
import '../core/network/link_preview_service.dart';
import '../core/network/socket_manager.dart';
import '../core/network/auth_service.dart';
import '../core/network/account_suspension.dart';
import '../core/network/device_replacement.dart';
import '../core/org/org_keys_sync.dart';
import '../core/org/org_proof_service.dart';
import '../core/config/server_profile.dart';
import '../core/network/token_manager.dart';
import '../core/storage/database.dart';
import '../core/storage/daos/message_dao.dart';
import '../core/storage/daos/conversation_dao.dart';
import '../core/storage/daos/attachment_dao.dart';
import '../core/storage/daos/identity_verification_dao.dart';
import '../core/storage/daos/contact_dao.dart';
import '../core/storage/secure_storage.dart';
import '../core/storage/encrypted_database.dart';
import '../core/storage/account_storage_wipe.dart';
import '../core/storage/device_data_owner.dart';
import '../core/storage/local_file_protection.dart';
import '../features/settings/settings_provider.dart';
import '../core/diagnostics/log_ref.dart';
import '../core/diagnostics/main_isolate_probe.dart';
import 'device_account.dart' show deviceAccountProvider;
import 'app_reset.dart' show OnboardingResume, OnboardingResumeKind, takeOnboardingResume, takeOnboardingStart;
import 'wipe_incomplete_gate.dart' show accountWipeIncomplete;
import '../core/contacts/account_presence.dart';
import '../core/contacts/recipient_refusal.dart';

// --- Onboarding state ---
final isOnboardedProvider = StateProvider<bool>((ref) => false);

/// Phase 8.7 round 5: true when this device has an identity but no PIN
/// stored in secure storage. The router redirects such devices to the
/// PIN-setup screen instead of /chat — without this guard, restoring an
/// existing identity (where the restore flow already skips setup-profile)
/// landed straight in the main app with no PIN, and every subsequent
/// process restart bypassed the lock screen.
final requiresPinSetupProvider = StateProvider<bool>((ref) => false);

/// Step 0 of app startup, also awaited by the database opener before it reads
/// the database key: iOS Keychain fresh-install detection (Phase 8.7 TODO #8).
/// Memoized per process so both callers share one run.
Future<void>? _freshInstallPurge;
Future<void> ensureFreshInstallSecureStoragePurge(
        SecureStorageService secureStorage) =>
    _freshInstallPurge ??= _runFreshInstallSecureStoragePurge(secureStorage);

Future<void> _runFreshInstallSecureStoragePurge(
    SecureStorageService secureStorage) async {
  try {
    await purgeIfFreshInstall(secureStorage, (await getApplicationDocumentsDirectory()).path);
  } catch (e) {
    // path_provider itself failing is rare; proceed without cleanup rather
    // than blocking onboarding. Real fresh-install still behaves correctly
    // because identity / PIN are absent on Android, and iOS will just
    // retry on next launch.
    debugPrint('[AppStartup] install marker check failed '
        '(non-fatal): ${errorLabel(e)}');
  }
}

/// Purge secure storage when this is the first start of an install. The
/// marker file being away is not enough to say so (F-07: a first start that
/// could not write it made the second one erase the account): the documents
/// folder of a fresh install holds no message database either.
@visibleForTesting
Future<void> purgeIfFreshInstall(SecureStorageService secureStorage, String documentsPath) async {
  final markerFile = File(p.join(documentsPath, 'install_marker'));
  if (!await markerFile.exists()) {
    if (Directory(EncryptedDatabasePaths(documentsPath).directory).existsSync()) {
      debugPrint('[AppStartup] install marker missing on an install in use — written again, nothing purged');
    } else {
      // Before we let appStartup observe stale identity, purge secure
      // storage. On Android this is a no-op (secure storage is already
      // empty after uninstall). On iOS this is the actual cleanup.
      try {
        await secureStorage.deleteAll();
        debugPrint('[AppStartup] Fresh install detected — '
            'secure storage purged (iOS Keychain cleanup)');
      } catch (e) {
        // Without the marker the next start purges again.
        debugPrint('[AppStartup] deleteAll during fresh-install '
            'cleanup failed (non-fatal): ${errorLabel(e)}');
        return;
      }
    }
    // Write the marker so subsequent launches are recognised as normal
    // restarts, not fresh installs.
    try {
      await markerFile.writeAsString(
        DateTime.now().toUtc().toIso8601String(),
        flush: true,
      );
    } catch (e) {
      debugPrint('[AppStartup] install_marker write failed '
          '(non-fatal): ${errorLabel(e)}');
    }
  }
}

// --- App startup initialization ---
/// What app startup came to.
enum AppStartupOutcome {
  /// Started: the router, calls and notification taps may be wired.
  ready,

  /// Secure storage could not be read: iOS before the first unlock after a
  /// boot (BFU), Android when its key store fails. The app shows a
  /// content-free waiting screen and runs startup again when protected data
  /// becomes available, the app resumes or (Android) by itself; it never goes
  /// to /welcome from here (that would offer to create an account over an
  /// existing one).
  waitingForUnlock,

  /// F-07: the account's message database does not open. Nothing was changed;
  /// the app shows DatabaseDamagedScreen, where the user tries again or
  /// starts with an empty message store.
  databaseDamaged,

  /// Account-switch isolation §4.4: a wipe a dead process left could not be
  /// finished. The app shows only the wipe's error screen; its Try again runs
  /// startup again (the marker stays).
  wipeIncomplete,
}

/// Decides the app lock FIRST (SC-37), then checks secure storage for an
/// existing identity, authenticates with the server, and only then hydrates
/// app state (isOnboarded, requiresPinSetup). Must complete before the
/// router is created.
///
/// Flow:
///   0. fresh-install purge, then the lock: a passcode is set → locked
///      (AppLockController starts locked, so a failure before this point
///      leaves it locked); any keychain read that fails → waitingForUnlock
///   1. hasIdentity? → false → /welcome (fresh install)
///   2. authenticate() → 404 → /welcome (server DB reset) — still locked
///   3. authenticate() → 403 → /welcome (multi-device block) — still locked
///   4. authenticate() → network error → offline mode (show chat, can't send)
///   5. authenticate() → success → set isOnboarded → initialize E2EE
///   6. the call notifier is made here, not in a build (a cold decline
///      recovery runs behind the keyguard, where no frame comes)
final appStartupProvider = FutureProvider<AppStartupOutcome>((ref) async {
  final identityManager = ref.read(identityManagerProvider);
  final secureStorage = ref.read(secureStorageProvider);

  // Step 0: iOS Keychain fresh-install detection (Phase 8.7 TODO #8).
  //
  // Apple's Keychain preserves items across app uninstall for every
  // accessibility class — deliberate Apple behavior that breaks our
  // "uninstall = wipe all sensitive data" assumption. Android's
  // EncryptedSharedPreferences does NOT preserve, so this is a no-op there.
  //
  // Technique: the application documents directory IS wiped on uninstall
  // on both platforms. We drop a plain-text install marker there. If the
  // marker file is missing on startup but Keychain has stale entries from
  // a previous install, we know this is a fresh install and must clear
  // the Keychain before the flow below reads any stored identity / PIN.
  //
  // Without this, a malicious holder of a lost iPhone could:
  //   (1) uninstall the app to bypass PIN,
  //   (2) reinstall — Keychain still has identity + PIN,
  //   (3) brute-force the PIN (6-digit, 30s lockout after 5 attempts),
  //   (4) walk into the full chat history + mnemonic.
  // With this, step (2) restarts the user in a true fresh-install state.
  await ensureFreshInstallSecureStoragePurge(secureStorage);

  // Account-switch isolation §4.4: a wipe that started (account_wipe_pending)
  // and did not finish — the process died, or the wipe failed — is finished
  // here, with storage and files only, BEFORE any service (TokenManager, the
  // call plugin facade, the socket) is read: reading one would close it and
  // this container could not log in (§11.2 H2). No logout here — that needs
  // the services. And before the passcode is read: the wipe removes it, so
  // the old account's passcode never locks the next one (§11.2 M1).
  // An erase that saved the device-level values to a file and died before
  // the marker was written back counts too (isUnfinished): the finish writes
  // those values back first.
  try {
    final storageWipe = ref.read(accountStorageWipeProvider);
    if (await storageWipe.isUnfinished()) {
      debugPrint('[AppStartup] an account wipe did not finish — finishing it');
      try {
        await storageWipe.eraseAndVerify();
        await AccountStorageWipe.clearPending(secureStorage);
        // A live wipe's Try again (its error screen) has nothing left to do:
        // the wipe is finished and checked (code re-review R2-2).
        accountWipeIncomplete.value = null;
      } catch (e) {
        debugPrint('[AppStartup] account wipe still incomplete (${e.runtimeType})');
        return AppStartupOutcome.wipeIncomplete;
      }
    }
  } catch (e) {
    debugPrint('[AppStartup] wipe marker unreadable (${e.runtimeType}) — '
        'waiting for the device unlock');
    return AppStartupOutcome.waitingForUnlock;
  }

  if (ref.read(attachmentFilesAtStartProvider) == null) {
    try {
      ref.read(attachmentFilesAtStartProvider.notifier).state = await AttachmentStorage.fileNames();
    } catch (e) {
      debugPrint('[AppStartup] attachment files not listed: ${errorLabel(e)}');
    }
  }

  // SC-37: the lock is decided before anything else reads an identity or
  // talks to the server. A read that fails is not "no passcode": the
  // keychain is unavailable (BFU) and startup waits.
  final lock = ref.read(appLockProvider.notifier);
  final bool hasPasscode;
  try {
    hasPasscode = await ref.read(passcodeStoreProvider).has();
  } catch (e) {
    debugPrint('[AppStartup] passcode store unreadable (${e.runtimeType}) — '
        'waiting for the device unlock');
    return AppStartupOutcome.waitingForUnlock;
  }
  lock.decideAtStartup(hasPasscode: hasPasscode);
  // Android: is the app over the keyguard for a call right now? Asked here
  // because a value sent before this isolate ran was dropped by the engine.
  await KeyguardOverlayChannel.attach(lock.setKeyguardOverlay);

  // Level-1 at-rest protection: create / protect the attachments directory
  // (iOS backup exclusion + CompleteUnlessOpen, sweep of existing files).
  unawaited(AttachmentStorage.ensureDirectory().then((_) {},
      onError: (Object e) =>
          debugPrint('[AppStartup] attachments dir protection failed: ${errorLabel(e)}')));

  // SC-24: what builds before 1006 stored for the passcode (an unsalted PIN
  // hash, a wall-clock wait) is deleted — never read.
  try {
    await ref.read(passcodeStoreProvider).discardOldRecords();
  } catch (e) {
    debugPrint('[AppStartup] old passcode records not deleted: ${e.runtimeType}');
  }

  // SC-22: share copies a process left behind (it died while a share sheet
  // was open) are deleted — a share copy never outlives its share.
  unawaited(ShareTempFiles.purge());

  // Phase 11 (2026-05-04 fresh-install fix): wire authTokenSyncProvider
  // BEFORE the no-identity early return. Previously the wire happened only
  // on the existing-identity branch (line moved here), so a fresh install
  // returned with the bridge inert → tokenManager.setFromLogin() during
  // onboarding updated tokenSnapshotProvider but the bridge never propagated
  // to authTokenProvider → the sealed sender service (then made by an
  // auto-init provider watching authTokenProvider; now derived from it) never
  // activated → callSignalingProvider null → callServiceProvider null →
  // callProvider became `_IdleCallNotifier` → `_UnavailableCallService`
  // throws on startCall: "VoIP not initialized — SealedSender service
  // unavailable". Messaging worked because the legacy non-sealed E2EE path
  // does not require sealedSenderService. App restart "fixed" it because the
  // identity now exists and the original line-212 wire fires. User-reported
  // 2026-05-04 (fresh iPhone 13 install + Kennt onboarding + call failure).
  ref.read(authTokenSyncProvider);

  // Step 1: Check local identity exists
  final bool hasId;
  final String? snowId;
  try {
    hasId = await identityManager.hasIdentity();
    snowId = hasId ? await identityManager.getSnowChatId() : null;
  } catch (e) {
    debugPrint('[AppStartup] identity unreadable (${e.runtimeType}) — '
        'waiting for the device unlock');
    return AppStartupOutcome.waitingForUnlock;
  }
  ref.read(deviceAccountProvider.notifier).setIdentityPresent(hasId);
  if (!hasId) {
    debugPrint('[AppStartup] No identity found — fresh install');
    // §4.4: a sign-up or organisation enrolment that erased another account
    // starts here (Set Up Profile / enrolment) — nothing of it was written
    // before the wipe was checked.
    final start = takeOnboardingStart();
    if (start != null) {
      ref.read(onboardingResumeProvider.notifier).state = start;
      debugPrint('[AppStartup] Restarted after an account wipe — onboarding starts');
    }
    return AppStartupOutcome.ready;
  }

  // Review round 7: this container was started for another account by an
  // onboarding (a restore or sign-up of another identity in the container
  // before): the identity it wrote is this container's account, and nothing
  // of it logs in here — onboarding continues it (its login, keys and
  // registration run in this container only). The restore's mark stays until
  // that login succeeds.
  final resume = snowId == null ? null : takeOnboardingResume(snowId);
  if (snowId != null && resume != null) {
    ref.read(hostedAccountProvider).host(snowId);
    ref.read(onboardingResumeProvider.notifier).state = resume;
    // Review round 8 (R8-4): a sign-up's nickname was stored by setProfile in
    // the container before the restart — the one that set the in-memory name
    // and is gone. Read here, as Step 3 does on a cold start, so this
    // container shows it (Settings, the profile header, the call invite's
    // sender name). NameCertService.onOwnName sets it only when the stored
    // name differs, so it would stay empty until a cold start. A restore's
    // stored name is the previous account's: its own comes from its steps
    // (setProfile, or its name certificate).
    if (resume.kind == OnboardingResumeKind.signUp) {
      try {
        ref.read(currentDisplayNameProvider.notifier).state = await secureStorage.getDisplayName();
      } catch (e) {
        // Read a moment ago (the identity): left empty, the name
        // certificate sets it.
        debugPrint('[AppStartup] display name unreadable (${e.runtimeType})');
      }
    }
    debugPrint('[AppStartup] Restarted for another account — onboarding continues');
    return AppStartupOutcome.ready;
  }

  // DR-4: an identity a restore wrote and never logged in with is not this
  // device's account — it is removed and onboarding starts over. No login
  // with it: an account in use on another phone would be taken from it.
  try {
    final storage = ref.read(secureStorageProvider);
    if (await RestorePending.isMarked(storage)) {
      debugPrint('[AppStartup] Unfinished restore — its identity is removed');
      await identityManager.deleteIdentity();
      await RestorePending.clear(storage);
      ref.read(deviceAccountProvider.notifier).setIdentityPresent(false);
      return AppStartupOutcome.ready;
    }
  } catch (e) {
    debugPrint('[AppStartup] restore mark unreadable (${e.runtimeType}) — '
        'waiting for the device unlock');
    return AppStartupOutcome.waitingForUnlock;
  }

  // F-07: the account's message database opens before anything of the account
  // runs — a login and the E2EE setup on an empty store would replace keys the
  // damaged one still holds. Any other failure is met by the later queries.
  try {
    await ref.read(snowDatabaseProvider).customSelect('SELECT 1').get();
  } on DatabaseDamagedException catch (e) {
    debugPrint('[AppStartup] the message database does not open (${e.reason})');
    return AppStartupOutcome.databaseDamaged;
  } catch (e) {
    debugPrint('[AppStartup] message database not opened yet: ${errorLabel(e)}');
  }

  // Account-switch isolation §4.1: the identity hosted here owns this phone's
  // data — recorded now, after the DR-4 check (a marked restore never becomes
  // the owner of the data it landed on, §11 L6); a phone that came from a
  // build before 1030 gets it here. Never logged.
  if (snowId != null) {
    try {
      await DeviceDataOwner.write(secureStorage, snowId);
    } catch (e) {
      // The identity just read: the next start records it. Without an owner
      // the Welcome decision compares with the identity (§4.3).
      debugPrint('[AppStartup] data owner not recorded (${e.runtimeType})');
    }
  }

  debugPrint('[AppStartup] Identity found: ${logRef(snowId)}');

  // Review round 7: the identity on the device is this container's account
  // for its whole life — also when the login below is refused or the session
  // has ended (Welcome): another identity signs in only in a new container.
  // An identity whose id cannot be read leaves it unknown (the call path then
  // acts for nothing — fails closed).
  if (snowId != null) ref.read(hostedAccountProvider).host(snowId);

  // Step 1.5 (Phase 11): hydrate TokenManager from storage. Restores a
  // previously-saved snapshot (v2 envelope or legacy slot migration) so the
  // ensureFresh path can pick up where we left off without forcing a full
  // re-authenticate.
  final tokenManager = ref.read(tokenManagerProvider);
  try {
    await tokenManager.hydrateFromStorage();
  } catch (e) {
    debugPrint('[AppStartup] token store unreadable (${e.runtimeType}) — '
        'waiting for the device unlock');
    return AppStartupOutcome.waitingForUnlock;
  }

  // QA-5: a login on another phone signed this one out — nothing logs in by
  // itself; the screen that says so (DeviceReplacedGate) covers the app and
  // the app state is set as for an offline start.
  var replacedHere = false;
  try {
    replacedHere = await loadDeviceReplaced(ref.read(secureStorageProvider));
  } catch (e) {
    debugPrint('[AppStartup] replacement mark unreadable (${e.runtimeType})');
  }

  // Step 2: Authenticate with server (BEFORE setting any app state)
  // Skip if a token already exists (hydrated or previously set by onboarding).
  final existingSnap = tokenManager.snapshot;
  if (replacedHere) {
    debugPrint('[AppStartup] Signed out by a login on another phone — no automatic login');
  } else if (existingSnap != null) {
    debugPrint('[AppStartup] Auth snapshot present — skipping authenticate '
        '(prefix=${existingSnap.accessPrefix})');
  } else {
    try {
      final authService = ref.read(authServiceProvider);
      final snap = await authService.authenticate();
      await tokenManager.setFromLogin(snap);
      debugPrint('[AppStartup] Auth restored');
    } on AccountSuspended {
      // Stage 3-3: AccountSuspendedGate covers the app; the app state is set
      // as for an offline start, so a resumed account opens where it stopped.
      debugPrint('[AppStartup] Account suspended — the suspension screen covers the app');
    } catch (e) {
      debugPrint('[AppStartup] Auth restore failed: ${errorLabel(e)}');
      final statusCode = e is DioException ? e.response?.statusCode : null;

      if (statusCode == 404 || statusCode == 403) {
        // 404: Server DB reset — user doesn't exist → re-onboard
        // 403: Multi-device block — can't proceed → re-onboard
        // The lock decided above stays: the app is locked over /welcome.
        debugPrint('[AppStartup] Server rejected ($statusCode) — resetting to onboarding');
        return AppStartupOutcome.ready;
      }

      // Network error or other: proceed in offline mode
      // User can view old messages but can't send until reconnected
      debugPrint('[AppStartup] Proceeding in offline mode');
    }
  }

  // Step 3: Auth succeeded (or offline fallback) → NOW set app state
  final String? displayName;
  try {
    displayName = await secureStorage.getDisplayName();
  } catch (e) {
    debugPrint('[AppStartup] display name unreadable (${e.runtimeType}) — '
        'waiting for the device unlock');
    return AppStartupOutcome.waitingForUnlock;
  }
  ref.read(currentSnowIdProvider.notifier).state = snowId;
  // displayName initialization — attached as sender on VoIP call_invite payload.
  ref.read(currentDisplayNameProvider.notifier).state = displayName;
  ref.read(isOnboardedProvider.notifier).state = true;
  // Phase 8.7 round 5: if the identity exists but no PIN was set on this
  // device (restore flow could skip setup-profile when the user already
  // exists on the server), the router will redirect to /setup-profile so
  // the user MUST establish a PIN before reaching the main app.
  ref.read(requiresPinSetupProvider.notifier).state = !hasPasscode;

  // Step 3.5 (B-2): instantiate the identity-change handler so identity
  // store events emitted during the cold-start queue drain are rendered.
  ref.read(identityChangeHandlerProvider);

  // Step 4: Initialize E2EE (ensures identity key is on server)
  // Phase 11 fix: check tokenManager.snapshot directly. authTokenProvider is
  // microtask-deferred sync glue over the tokenManagerProvider.events broadcast Stream,
  // so at a sync read right after hydrate it may still be null → this branch is
  // skipped entirely → sealedSenderAutoInit does not fire → SealedSender unavailable
  // → on a VoIP attempt _UnavailableCallService throws "Bad state: VoIP not
  // initialized — SealedSender service unavailable" — regression.
  if (tokenManager.snapshot != null) {
    try {
      await ref.read(signalSessionManagerProvider).initialize();
      debugPrint('[AppStartup] E2EE initialized');
    } catch (e) {
      debugPrint('[AppStartup] E2EE init failed (non-fatal): ${errorLabel(e)}');
    }

    // Step 4.5 — FCM token registration is handled by pushTokenAutoSyncProvider,
    // which watches authTokenProvider and re-registers whenever the token transitions
    // to non-null. Reading it here is the existing-session fallthrough so the same
    // path triggers on cold-boot with a restored session (mirrors sealedSender below).
    ref.read(pushTokenAutoSyncProvider);

    // Step 5 — Sealed Sender needs nothing here: sealedSenderServiceProvider
    // is derived from authTokenProvider (hydrated above) and made where it is
    // first read.

    // Stage 3-5 — an organisation build: the organisation's key statements,
    // and a carry-over proof if this account's proof was signed by a key the
    // organisation revoked. In the background. R-03: the refresher also runs
    // on resume, on every socket (re)connect and for a proof that does not
    // verify — a failure here waits for the next of those, not the next start.
    final orgKeys = ref.read(orgKeysRefresherProvider);
    if (orgKeys != null) unawaited(orgKeys.refresh(force: true));
  }

  // Step 6 (SC-37 / §1.2-6): make the call notifier here, at the end of
  // startup, not in SnowChatApp.build — a rebuild needs a frame, and behind
  // the keyguard none comes, so the cold decline recovery
  // (_consumePendingVoipDecline in the CallNotifier constructor) never ran.
  // The sealed sender service is derived from the token hydrated above, so
  // the notifier made here is the real one when an account is signed in.
  ref.read(callProvider);

  return AppStartupOutcome.ready;
});

// --- Secure storage ---
final secureStorageProvider = Provider<SecureStorageService>((ref) {
  return SecureStorageService();
});

/// The app passcode (salted Argon2id record; core/security/passcode.dart).
final passcodeStoreProvider = Provider<PasscodeStore>((ref) {
  return PasscodeStore(ref.read(secureStorageProvider));
});

// --- Verified Identity Store (B-2 Identity Binding v1) ---
final verifiedIdentityStoreProvider = Provider<VerifiedIdentityStore>((ref) {
  final store = VerifiedIdentityStore(ref.read(secureStorageProvider));
  ref.onDispose(store.dispose);
  return store;
});

// --- Signal Protocol Service (Pure Dart) ---
final signalProtocolServiceProvider = Provider<SignalProtocolService>((ref) {
  return SignalProtocolService(
    identityStore: ref.read(verifiedIdentityStoreProvider),
    stateStore: DriftSignalStateStore(ref.read(snowDatabaseProvider)),
    oldStore: OldSignalStore(
      path: () async => p.join((await getApplicationDocumentsDirectory()).path, OldSignalStore.fileName),
      identityPrivateKey: () => IdentityManager(ref.read(secureStorageProvider)).getSignalPrivateKey(),
    ),
  );
});

// --- Identity ---
final identityManagerProvider = Provider<IdentityManager>((ref) {
  final manager = IdentityManager(ref.read(secureStorageProvider));
  manager.setSignalService(ref.read(signalProtocolServiceProvider));
  return manager;
});

// --- Current user SnowChat ID ---
final currentSnowIdProvider = StateProvider<String?>((ref) => null);

/// Device test P4, review round 7 — the invariant: one provider container
/// hosts exactly one account for its whole life. [id] is fixed when the
/// container first learns one — the identity on the device at start-up (known
/// also while logged out, or when the server refused the login), or the first
/// sign-up / restore of a fresh install — and never changes: another identity
/// is served only by a new container (onboarding restarts it first,
/// app_reset.dart restartForAccountChange). Every call-path account check
/// compares with it. Memory only (the user's own snowId), never logged.
class HostedAccount {
  String? _id;

  /// The account this container hosts — null while it knows none.
  String? get id => _id;

  /// This container hosts [snowId] — only when it hosts none yet; a different
  /// one is refused (false): it needs a new container.
  bool host(String snowId) {
    final current = _id;
    if (current == null) {
      _id = snowId;
      return true;
    }
    return current == snowId;
  }
}

final hostedAccountProvider = Provider<HostedAccount>((ref) => HostedAccount());

/// Review round 7: what onboarding still has to do for the identity a restart
/// for another account brought in (a restore's login, a sign-up's
/// registration) — set by start-up from the restart's hand-over
/// (takeOnboardingResume), read by the router and the onboarding screens.
final onboardingResumeProvider = StateProvider<OnboardingResume?>((ref) => null);

/// Current user displayName (nickname). Loaded by appStartupProvider from
/// secureStorage. Also updated via setDisplayName during onboarding.
/// Use site: sender identifier on VoIP call_invite payload (for receiver UI).
final currentDisplayNameProvider = StateProvider<String?>((ref) => null);

// --- Currently active (open) conversation ID ---
// Used to suppress unread badge while user is viewing the chat.
final activeConversationProvider = StateProvider<String?>((ref) => null);

// --- API client ---
final apiClientProvider = Provider<ApiClient>((ref) {
  // Phase 11: ApiClient now reads tokenManager via callback so it can pre-flight
  // ensureFresh() before every request and handle 401 retry without circular
  // provider creation.
  final client = ApiClient();
  client.tokenProvider = () => ref.read(tokenManagerProvider);
  return client;
});

// --- Auth ---
//
// Phase 11: AuthService no longer owns refresh logic. authenticate() returns a
// TokenSnapshot which the caller hands to TokenManager.setFromLogin(). All
// refresh / 401 / socket reconnect routes through TokenManager.ensureFresh().
final authServiceProvider = Provider<AuthService>((ref) {
  return AuthService(
    apiClient: ref.read(apiClientProvider),
    identityManager: ref.read(identityManagerProvider),
    secureStorage: ref.read(secureStorageProvider),
    // W-20 D1: read when needed — the session manager is not built for every login.
    replaceSignalIdentity: () => ref.read(signalSessionManagerProvider).replaceSignalIdentity(),
  );
});

// --- TokenManager (Phase 11 SSoT, KeepAlive) ---
//
// Single source of truth for JWT lifecycle. Created once at app start; survives
// authToken null transitions (logout → re-login uses the same instance). The
// underlying refresh implementation hits POST /auth/refresh via Dio directly
// (separate Dio so we don't recurse through the interceptor).
//
// KeepAlive is critical: if a transient watcher disposes us mid-flight, the
// `_inflight` mutex disappears and a follow-up call would race a fresh refresh.
final tokenManagerProvider = Provider<TokenManager>((ref) {
  // Use a separate Dio instance for /auth/refresh so we never re-enter the
  // ApiClient interceptor (which itself would call ensureFresh and deadlock).
  final refreshDio = Dio(BaseOptions(
    baseUrl: ApiEndpoints.getBaseUrl(),
    connectTimeout: const Duration(seconds: 15),
    receiveTimeout: const Duration(seconds: 15),
    headers: {'Content-Type': 'application/json', 'Accept': 'application/json'},
  ));
  // The minimum-build gate covers /auth/refresh too (client_build.dart).
  refreshDio.interceptors.add(ClientBuildInterceptor());

  // Late binding lets the closure read `mgr.snapshot` without having to look
  // the provider up via `ref.read(tokenManagerProvider)` (which would form a
  // self-reference cycle and break Riverpod's type inference).
  late final TokenManager mgr;
  mgr = TokenManager(
    storage: ref.read(secureStorageProvider),
    // R-08: a login that lands after the app reset closed the manager is
    // logged out with its own token (short, best effort — the reset goes on).
    endRefusedSession: (refused) async {
      await refreshDio
          .post<dynamic>(
            ApiEndpoints.authLogout,
            options: Options(headers: {'Authorization': 'Bearer ${refused.access}'}),
          )
          .timeout(const Duration(seconds: 3));
    },
    refreshFn: (refresh, attemptId) async {
      // 2026-05-07 — failure classification lives here so token_manager.dart
      // stays HTTP-library-agnostic. Transient (network unreachable / 5xx /
      // request cancel) → RefreshTransientFailure (manager retries without
      // counting toward exhaustion, only wall-clock cap trips expiredHard).
      // Server-explicit reject (4xx) → RefreshHardReject (counts toward
      // _kMaxAttempts). Anything else falls through as RefreshHardReject by
      // default (defensive). Pre-this-fix every DioException was treated
      // identically and 3× network blip in 7s wrongly bounced users to
      // /welcome — pajooman003 incident 2026-05-07 UTC 10:55.
      Response<dynamic> res;
      try {
        res = await refreshDio.post(
          ApiEndpoints.authRefresh,
          // attemptId: the same on this refresh's retries only (A-10 / SC-21).
          data: {'refreshToken': refresh, 'attemptId': attemptId},
        );
      } on DioException catch (e, st) {
        final code = e.response?.statusCode;
        // This build is below the server's minimum: no retry, no logout —
        // the update screen takes over and the tokens stay for the new build.
        final minBuild = upgradeRequiredMinBuild(e.response);
        if (minBuild != null) {
          throw RefreshUpgradeRequired(minBuild);
        }
        if (e.response == null) {
          // No HTTP response landed at all — pure network-side failure.
          throw RefreshTransientFailure(e, st);
        }
        if (code != null && code >= 500 && code < 600) {
          // 5xx — server reachable but in trouble; retry as transient.
          throw RefreshTransientFailure(e, st);
        }
        // QA-5: a login on another device took the account — not a token
        // to retry, and nothing logs in again by itself.
        if (isDeviceReplacedResponse(e)) throw const RefreshDeviceReplaced();
        // 4xx (or any other status) — server explicitly refused. Hard reject.
        throw RefreshHardReject(e, statusCode: code, causeStack: st);
      }
      try {
        final data = Map<String, dynamic>.from(res.data as Map);
        final access = data['token'] as String;
        final newRefresh = data['refreshToken'] as String;
        final prev = mgr.snapshot;
        return TokenSnapshot.fromTokens(
          access: access,
          refresh: newRefresh,
          version: (prev?.version ?? 0) + 1,
        );
      } catch (e, st) {
        // The case where a 200 OK came but the body is not the expected shape — a server contract
        // violation, so classified as a hard reject (a transient retry is pointless).
        throw RefreshHardReject(e,
            statusCode: res.statusCode, causeStack: st);
      }
    },
  );

  // Bridge events → tokenSnapshotProvider so widgets/legacy code that watch
  // authTokenProvider stay in sync.
  final sub = mgr.events.listen((event) {
    final next = mgr.snapshot;
    final notifier = ref.read(tokenSnapshotProvider.notifier);
    if (notifier.state?.version != next?.version ||
        notifier.state?.access != next?.access) {
      notifier.state = next;
    }
  });

  ref.onDispose(() {
    sub.cancel();
    // R9-1: terminal — a refresh still in flight (the old account's, at an
    // account-change restart) stores, clears and re-arms nothing; the next
    // container owns the shared token slot. No server request here: a logout
    // sent as the next account signs in would link the two by its timing.
    mgr.dispose();
  });
  return mgr;
});

// --- Token snapshot (sync, derived) ---
//
// Phase 11: replaces the raw `authTokenProvider` with a typed snapshot.
// Sync read — widgets that just need "am I logged in?" check `state != null`.
// NOT autoDispose; lifetime matches tokenManagerProvider.
final tokenSnapshotProvider = StateProvider<TokenSnapshot?>((ref) => null);

// --- Auth token (legacy compat alias) ---
//
// Phase 11: kept as a writable StateProvider<String?> so legacy watchers
// (sealedSenderServiceProvider, pushTokenAutoSyncProvider, socketManager
// listener, conversation_list_provider, contact_provider) keep functioning
// without a sweeping rename. The init function seeds from tokenSnapshotProvider
// and the bridge listener (set up in authTokenSyncProvider below) keeps the
// two in sync going forward.
//
// Direct writes (`ref.read(authTokenProvider.notifier).state = token`) still
// work — they propagate "downstream" but do NOT update the SSoT TokenManager
// state. New code MUST call `tokenManager.setFromLogin(snapshot)` instead so
// the bridge listener pushes the snapshot through this provider too.
final authTokenProvider = StateProvider<String?>(
  (ref) => ref.read(tokenSnapshotProvider)?.access,
);

// One-shot sync glue — listens to tokenSnapshotProvider and rewrites
// authTokenProvider on every change. Keep alive (KeepAlive) for the app
// lifetime so listeners never see stale values. Wired via app.dart's
// `ref.read(authTokenSyncProvider)`.
final authTokenSyncProvider = Provider<void>((ref) {
  ref.listen<TokenSnapshot?>(tokenSnapshotProvider, (prev, next) {
    final prevAccess = ref.read(authTokenProvider);
    final nextAccess = next?.access;
    if (prevAccess != nextAccess) {
      ref.read(authTokenProvider.notifier).state = nextAccess;
    }
  }, fireImmediately: true);
});

// --- Socket ---
//
// Phase 11: token state is owned by TokenManager. SocketManager exposes a
// `tokenProvider` callback so connect() can synchronously read the current
// access string. Refresh is delegated entirely to TokenManager — the socket's
// onConnectError JWT branch calls `tokenManager.ensureFresh()` and reconnects.
// expiredHard event drives logout via the events stream listener below.
final socketManagerProvider = Provider<SocketManager>((ref) {
  final tokenManager = ref.read(tokenManagerProvider);
  final initialSnap = ref.read(tokenSnapshotProvider);
  final manager = SocketManager(
    tokenProvider: () => tokenManager.snapshot?.access,
    ensureFreshToken: ({String? rejectedAccess}) async {
      try {
        final s = await tokenManager.ensureFresh(
            reason: 'socket-connect', rejectedAccess: rejectedAccess);
        return s.access;
      } catch (e) {
        debugPrint('[Socket] ensureFreshToken failed: ${errorLabel(e)}');
        return null;
      }
    },
  );

  // Auto-connect if we already have a snapshot at creation (cold-boot path
  // when hydrateFromStorage ran first).
  if (initialSnap != null) {
    manager.connect();
  }

  // Listen for snapshot transitions (login / logout) to drive connect/disconnect.
  ref.listen<TokenSnapshot?>(tokenSnapshotProvider, (previous, next) {
    if (next != null && previous?.access != next.access) {
      if (!manager.isConnected) {
        manager.connect();
      }
    } else if (next == null) {
      manager.disconnect();
    }
  });

  // expiredHard from TokenManager: the session is over (tokenManager.clear()
  // already ran inside _doRefresh). No request can be authorized any more —
  // the server drops this device's push tokens itself when it refuses the
  // expired refresh token.
  // QA-5: so does deviceReplaced (another device took the account).
  final eventSub = tokenManager.events.listen((event) {
    if (event.type == TokenEventType.expiredHard ||
        event.type == TokenEventType.deviceReplaced) {
      manager.disconnect();
    }
  });

  ref.onDispose(() {
    eventSub.cancel();
    manager.dispose();
  });

  return manager;
});

// --- Local Database (Drift) ---
// File-based persistent database, encrypted at rest with SQLCipher (level 1,
// 2026-11-11). Location, key handling, legacy-plaintext removal and the
// retry-after-locked-keychain behaviour live in encrypted_database.dart.
QueryExecutor _openDb(SecureStorageService storage) {
  return openEncryptedDatabase(
    storage: storage,
    // Only the isolate that ran main() may CREATE the key; any other isolate
    // can only read it. Combined with the per-isolate serialization and the
    // read-after-write in DatabaseKeyManager, one database never gets two keys.
    allowKeyCreation: TokenManager.isMainIsolateOwnerSync(),
    // A stale key left in the iOS Keychain by a previous install must be
    // purged before it could be adopted for a new database.
    awaitBeforeKeyAccess: () => ensureFreshInstallSecureStoragePurge(storage),
  );
}

/// Delete the encrypted drift database (+ WAL/SHM, the copies set aside and
/// legacy plaintext files) and THEN its key. Used by the app-reset / account-delete
/// flow so that a newly created identity does NOT inherit the previous
/// account's conversations and messages. The SnowDatabase connection must be
/// close()d BEFORE calling this; afterwards invalidate [snowDatabaseProvider]
/// so the next access opens a fresh, empty database under a fresh key.
Future<int> deleteDriftDatabaseFile(SecureStorageService storage) =>
    deleteEncryptedDatabase(storage);

/// The storage half of the account wipe (account-switch isolation §4.4) —
/// storage and files only, so start-up can run it before any service is read.
/// Its identity deletion is the container's IdentityManager (it also forgets
/// the Signal identity in memory).
final accountStorageWipeProvider = Provider<AccountStorageWipe>((ref) => AccountStorageWipe(
      storage: ref.read(secureStorageProvider),
      deleteIdentity: ref.read(identityManagerProvider).deleteIdentity,
    ));

final snowDatabaseProvider = Provider<SnowDatabase>((ref) {
  final db = SnowDatabase(_openDb(ref.read(secureStorageProvider)));
  ref.onDispose(() => db.close());
  return db;
});

// --- DAOs (drift DB SSoT access) ---
// Phase 1 Step 2a: DAO providers for direct drift DB access.
// These replace MessageStore as the primary data access layer.
final messageDaoProvider = Provider<MessageDao>((ref) {
  return ref.read(snowDatabaseProvider).messageDao;
});

final conversationDaoProvider = Provider<ConversationDao>((ref) {
  return ref.read(snowDatabaseProvider).conversationDao;
});

/// Subscribes to the drift unread-sum stream and pushes the value to the
/// OS launcher badge (iOS aps.badge from server pushes covers the killed /
/// BG path; this provider keeps the badge accurate while the app is alive
/// — read-receipts, navigations, and any drift mutation that changes
/// unread counts flow through here). app.dart must `ref.watch` this for
/// the subscription to stay live.
///
/// The badge has a second writer: a push's aps.badge (the server's count of
/// rows not yet acknowledged when it pushed). A message read as it arrived
/// (its chat open — opened by tapping that very push) never moves the drift
/// sum, so nothing here would correct the pushed count: on every resume the
/// current sum is written again, whatever was written last.
final appBadgeUpdaterProvider = Provider<void>((ref) {
  final dao = ref.read(conversationDaoProvider);
  var latest = 0;
  final sub = dao.watchTotalUnreadCount().listen((count) {
    latest = count;
    BadgeService.instance.setCount(count);
  });
  final lifecycle = AppLifecycleListener(
    onResume: () => BadgeService.instance.setCount(latest, force: true),
  );
  ref.onDispose(() {
    lifecycle.dispose();
    unawaited(sub.cancel());
  });
});

final attachmentDaoProvider = Provider<AttachmentDao>((ref) {
  return ref.read(snowDatabaseProvider).attachmentDao;
});

// --- Identity Verification DAO (P0-2: Safety Number 60-digit verification) ---
final identityVerificationDaoProvider = Provider<IdentityVerificationDao>((ref) {
  return ref.read(snowDatabaseProvider).identityVerificationDao;
});

// --- Identity Change Handler (B-2) ---
//
// Renders VerifiedIdentityStore events (a bound peer's device keys changed;
// an identity binding rejected or missing): latches the rejection in
// IdentityVerificationDao, inserts a system message, and broadcasts an event
// for the chat banner.
final identityChangeHandlerProvider = Provider<IdentityChangeHandler>((ref) {
  final handler = IdentityChangeHandler(
    dao: ref.read(identityVerificationDaoProvider),
    messageDao: ref.read(messageDaoProvider),
    conversationDao: ref.read(conversationDaoProvider),
  );
  // B-2: identity events (device keys changed, binding rejected) are
  // rendered from the store stream.
  handler.attachStore(ref.read(verifiedIdentityStoreProvider));
  ref.onDispose(handler.dispose);
  return handler;
});

// --- Expiring Message Manager (Signal pattern) ---
final expiringMessageManagerProvider =
    Provider<ExpiringMessageManager>((ref) {
  return ExpiringMessageManager(messageDao: ref.read(messageDaoProvider));
});

// --- Signal Session Manager ---
final signalSessionManagerProvider = Provider<SignalSessionManager>((ref) {
  return SignalSessionManager(
    signalService: ref.read(signalProtocolServiceProvider),
    apiClient: ref.read(apiClientProvider),
    secureStorage: ref.read(secureStorageProvider),
    identityManager: ref.read(identityManagerProvider),
  );
});

// --- File Service ---
final fileServiceProvider = Provider<FileService>((ref) {
  return FileService(apiClient: ref.read(apiClientProvider));
});

// --- Attachments of received messages ---
final attachmentDownloaderProvider = Provider<AttachmentDownloader>((ref) {
  return AttachmentDownloader(
    attachments: ref.read(attachmentDaoProvider),
    messages: ref.read(messageDaoProvider),
    fetch: ref.read(fileServiceProvider).downloadEncryptedFile,
    myId: () => ref.read(currentSnowIdProvider) ?? '',
    unmetered: () async {
      final now = await Connectivity().checkConnectivity();
      return !now.contains(ConnectivityResult.mobile) &&
          (now.contains(ConnectivityResult.wifi) || now.contains(ConnectivityResult.ethernet));
    },
  );
});

/// The attachment files that were on this device when the app started, before
/// anything could be sent or downloaded: only these can be left over
/// (AttachmentDownloader.maintain). Null until startup has looked.
final attachmentFilesAtStartProvider = StateProvider<List<String>?>((_) => null);

// --- Phase 10.1: Sealed Sender Service ---
// Present while an account is signed in and this build pins the server's
// verify keys (sealed_trusted_keys.dart, SC-06 of the 2026-11-10 report — no
// /auth/server-key fetch: a key the server hands out at run time is never
// trusted, and an app started offline has Sealed Sender at once). Derived from
// those two facts — nothing writes it (B-1, 2026-12-09: the auto-init provider
// that wrote it did so while it was being built). While null, 1:1 sends wait
// (no non-sealed fallback, A-4), calls are unavailable and group protocol v2
// does not run. callSignalingProvider / callServiceProvider / callProvider and
// gv2RuntimeProvider watch it: they rebuild when an account signs in or out —
// swapping _IdleCallNotifier for the real CallNotifier without a restart.
//
// Only signing in or out changes it, not a refreshed token
// (authTokenProvider.select): the service — and everything built on it — keeps
// its instance across token refreshes.
final sealedSenderServiceProvider = Provider<SealedSenderService?>((ref) {
  final signedIn = ref.watch(authTokenProvider.select((t) => t != null));
  if (!signedIn) return null;
  final keys = sealedTrustedServerKeys;
  if (keys == null || keys.isEmpty) {
    // A build for an environment it pins no key for (the release scripts
    // refuse to build one — tool/require_server_keys.dart).
    debugPrint('[SealedSender] no server key pinned for this environment — '
        'Sealed Sender stays off');
    return null;
  }
  debugPrint('[SealedSender] activated (pinned server keys)');
  return SealedSenderService(trustedServerKeys: keys);
});

// --- Phase 10.1: Sender Certificate Manager ---
final senderCertificateManagerProvider = Provider<SenderCertificateManager?>((ref) {
  try {
    final apiClient = ref.read(apiClientProvider);
    return SenderCertificateManager(apiClient: apiClient);
  } catch (_) {
    return null;
  }
});

// --- Blocked accounts (X1) ---
// The accounts this user blocked, on this device: read once, and brought in
// step with the server now and on every connect (BlockList.sync). What a
// blocked account sends is refused where it is decrypted.
final blockListProvider = Provider<BlockList>((ref) {
  final list = BlockList(
    store: ref.read(snowDatabaseProvider).blockListDao,
    api: ref.read(apiClientProvider),
    mySnowId: () => ref.read(currentSnowIdProvider) ?? '',
  );
  unawaited(list.load());
  unawaited(list.sync());
  final connection = ref.read(socketManagerProvider).onConnectionChange.listen(
    (connected) {
      if (connected) unawaited(list.sync());
    },
  );
  ref.onDispose(() {
    unawaited(connection.cancel());
    list.dispose();
  });
  return list;
});

/// The accounts this user blocked, as they change (after the stored list
/// was read).
final blockedAccountsProvider = StreamProvider<Set<String>>((ref) async* {
  final list = ref.watch(blockListProvider);
  await list.load();
  yield list.blocked;
  yield* list.changes;
});

// --- The friend list on this device (design 2026-11-22-friend-graph-off-server) ---

final contactDaoProvider = Provider<ContactDao>(
    (ref) => ref.read(snowDatabaseProvider).contactDao);

/// Names from name certificates: this account's own (fetched, cached) and
/// the peers' (verified offline against the pinned Sealed Sender keys).
// Typed: it and contactBackupProvider read each other (lazily, inside
// closures), which top-level inference cannot follow.
final Provider<NameCertService> nameCertServiceProvider =
    Provider<NameCertService>((ref) {
  final api = ref.read(apiClientProvider);
  final service = NameCertService(
    dao: ref.read(contactDaoProvider),
    conversations: ref.read(conversationDaoProvider),
    fetchOwn: () async {
      final res = await api.post<dynamic>(ApiEndpoints.nameCert, data: {});
      final data = res.data;
      final cert = data is Map ? data['cert'] : null;
      if (cert is! String) throw const FormatException('name certificate');
      return base64Decode(cert);
    },
    trustedKeys: sealedTrustedServerKeys,
    mySnowId: () => ref.read(currentSnowIdProvider) ?? '',
  );
  // A peer renamed itself: one line in its 1:1 room (design
  // 2026-12-07-nickname-rename-notice-alias §3). The words are drawn by
  // SystemMessageBubble from the metadata; the text is what a screen without
  // it shows.
  service.onPeerRenamed = (peer, from, to) async {
    if (await ref.read(blockListProvider).isBlocked(peer)) return;
    if (await ref.read(conversationDaoProvider).getConversation(peer) == null) {
      return;
    }
    await ref.read(messageDaoProvider).insertLocalSystemMessage(
      conversationId: peer,
      text: to == null
          ? '$from removed their name'
          : '$from changed their name to $to',
      eventType: peerRenamedEventType,
      idKey: peer,
      metadata: {'from': from, 'to': to},
    );
  };
  // The name the server keeps for this account (its own certificate) is the
  // one this device shows for itself — not what was typed.
  service.onOwnName = (name) async {
    if (name == null || name.isEmpty) return;
    final storage = ref.read(secureStorageProvider);
    if (await storage.getDisplayName() == name) return;
    await storage.storeDisplayName(name);
    ref.read(currentDisplayNameProvider.notifier).state = name;
  };
  service.onAliasChanged = () => unawaited(ref.read(contactBackupProvider).writeSoon());
  // The names an incoming call reads synchronously (cachedName).
  unawaited(service.warmUp());
  return service;
});

/// The rows and rules of the friend list; notices go through the 1:1
/// outbox, the user's own choices are vouched for.
// Typed: it and directOutboxProvider read each other (lazily, inside
// closures), which top-level inference cannot follow.
final Provider<ContactStore> contactStoreProvider =
    Provider<ContactStore>((ref) {
  return ContactStore(
    dao: ref.read(contactDaoProvider),
    send: (peer, notice) =>
        ref.read(directOutboxProvider).enqueueNotice(peer: peer, notice: notice),
    vouch: ref.read(verifiedIdentityStoreProvider).vouch,
  );
});

/// Finding an account by nickname or snowId (key checked against the id).
final contactLookupProvider =
    Provider<ContactLookup>((ref) => ContactLookup(ref.read(apiClientProvider)));

/// The sealed contact backup. A block or an unblock writes it at once.
final Provider<ContactBackup> contactBackupProvider =
    Provider<ContactBackup>((ref) {
  final blocks = ref.read(blockListProvider);
  final verified = ref.read(verifiedIdentityStoreProvider);
  final backup = ContactBackup(
    dao: ref.read(contactDaoProvider),
    api: ContactBackupClient(ref.read(apiClientProvider)),
    key: ref.read(identityManagerProvider).deriveContactBackupKey,
    hooks: ContactBackupHooks(
      blockedAccounts: blocks.blockedWithNames,
      mergeBlocks: blocks.mergeRestored,
      replaceServerBlocks: blocks.replaceOnServer,
      restoredInMyList: (snowId, accountPub) async {
        await verified.vouch(snowId, VouchSource.restored);
        if (accountPub != null) await verified.pinAccountKey(snowId, accountPub);
      },
      // Restored names (and the names this user gives accounts) reach the
      // names an incoming call reads synchronously.
      afterRestore: () => ref.read(nameCertServiceProvider).warmUp(),
    ),
  );
  blocks.onUserChange = () => unawaited(backup.writeSoon());
  // A block tag key version that changed replaces the server's tags once.
  blocks.onKeyVersion = (v) => unawaited(backup.noteBlockKeyVersion(v));
  ref.onDispose(() {
    blocks.onUserChange = null;
    blocks.onKeyVersion = null;
  });
  return backup;
});

/// Runs the contact backup while an account is signed in: restore once on a
/// new install, replace the server's block tags when due, and the periodic
/// write — at start, on every connect, when the next write is due and when
/// a block / unblock made it due sooner (ContactSyncRunner). Watched by
/// app.dart.
final contactSyncProvider = Provider<void>((ref) {
  final snowId = ref.watch(currentSnowIdProvider);
  final token = ref.watch(authTokenProvider);
  if (snowId == null || snowId.isEmpty || token == null) return;
  final runner = ContactSyncRunner(
    backup: ref.read(contactBackupProvider),
    connectionChanges: ref.read(socketManagerProvider).onConnectionChange,
  )..start();
  ref.onDispose(runner.dispose);
});

/// The restore notice not shown yet (design §5.10): what the restore of this
/// install found — a backup and its date, or none — until the user saw it
/// (ContactBackup.dismissRestoreNotice). Null otherwise. The main shell
/// shows it once.
final contactRestoreNoticeProvider =
    StreamProvider<ContactRestoreReport?>((ref) {
  final snowId = ref.watch(currentSnowIdProvider);
  if (snowId == null || snowId.isEmpty) return Stream.value(null);
  return ref.watch(contactBackupProvider).watchRestoreNotice();
});

/// What a sealed contact notice does here: the contact store takes it, the
/// name certificate it carried names the sender, and — while the app is in
/// the foreground — a request or an acceptance gets a local notification
/// (in the background the server's "New message" push covers it).
Future<void> _applyContactNotice(
  Ref ref,
  String sender,
  String notice,
  String? nameCert,
  bool isAnswer,
) async {
  final store = ref.read(contactStoreProvider);
  final names = ref.read(nameCertServiceProvider);
  if (notice == contactRemovedType) {
    await store.onContactRemoved(sender);
    return;
  }
  if (notice != contactAddedType) return;
  final effect = await store.onContactAdded(sender, isAnswer: isAnswer);
  if (nameCert != null) await names.receive(sender, nameCert);
  if (effect == ContactNoticeEffect.none) return;
  if (WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
    return;
  }
  final name = await names.nameOf(sender) ?? shortSnowId(sender);
  await NotificationService().showFriendNotification(
    name: name,
    peer: sender,
    accepted: effect == ContactNoticeEffect.requestAccepted,
  );
}

/// A snowId shortened for display when no name is known.
String shortSnowId(String snowId) => snowId.length > 12
    ? '${snowId.substring(0, 8)}…${snowId.substring(snowId.length - 4)}'
    : snowId;

// --- Organisation account proofs (design 2026-12-08 §6.4, stage 4) ---
/// This account's proof to attach, the proofs other accounts sent, and their
/// status with the organisation keys in force. Inert on a public build.
final Provider<OrgProofService> orgProofServiceProvider = Provider<OrgProofService>((ref) {
  final service = OrgProofService(
    db: ref.read(snowDatabaseProvider),
    storage: ref.read(secureStorageProvider),
    // The account key identity binding confirmed for a 1:1 peer.
    confirmedAccountKey: (snowId) async =>
        (await ref.read(verifiedIdentityStoreProvider).get(snowId))?.accountPublicKey,
    // R-03 (F-03): a proof that does not verify may be signed by a key this
    // device has not learnt yet — refresh the key state first.
    refreshKeys: () async => ref.read(orgKeysRefresherProvider)?.forProof(),
  );
  ref.onDispose(service.dispose);
  return service;
});

/// R-03 (design 2026-12-10-r02-r03-org-key-state-proofs, F-03): keeps the
/// organisation key state current — a start (forced, from appStartup), every
/// resume and socket (re)connect (at most every five minutes) and a proof that
/// does not verify (at most once a minute). Null on a public build.
final Provider<OrgKeysRefresher?> orgKeysRefresherProvider = Provider<OrgKeysRefresher?>((ref) {
  if (!activeServerProfile.isOrganisation) return null;
  final refresher = OrgKeysRefresher(
    sync: () async => syncOrgKeys(ref.read(apiClientProvider), ref.read(secureStorageProvider),
        accountPub: await ref.read(identityManagerProvider).getPublicKey()),
    // Statuses are judged again with the keys in force (§6.4).
    onKeysChanged: () => ref.read(orgProofServiceProvider).keysChanged(),
    // A carry-over proof replaced this account's own: every peer gets it
    // again with the name certificate (which is announced anew).
    onOwnProofReplaced: () => ref.read(nameCertServiceProvider).invalidateOwn(),
  );
  final connection = ref.read(socketManagerProvider).onConnectionChange.listen((connected) {
    if (connected) unawaited(refresher.refresh());
  });
  final lifecycle = _OnResume(() => unawaited(refresher.refresh()));
  WidgetsBinding.instance.addObserver(lifecycle);
  ref.onDispose(() {
    unawaited(connection.cancel());
    WidgetsBinding.instance.removeObserver(lifecycle);
  });
  return refresher;
});

/// Runs [_onResume] when the app comes to the foreground.
class _OnResume with WidgetsBindingObserver {
  _OnResume(this._onResume);
  final void Function() _onResume;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _onResume();
  }
}

// --- Encrypted Message Handler ---
final encryptedMessageHandlerProvider =
    Provider<EncryptedMessageHandler>((ref) {
  final handler = EncryptedMessageHandler(
    sessionManager: ref.read(signalSessionManagerProvider),
    socketManager: ref.read(socketManagerProvider),
    sealedSenderService: ref.read(sealedSenderServiceProvider),
    senderCertificateManager: ref.read(senderCertificateManagerProvider),
    isBlocked: ref.read(blockListProvider).isBlocked,
    // A peer started a new session (it may have reinstalled): its next
    // message from this account carries the name certificate again.
    onNewInboundSession: (peer) =>
        ref.read(nameCertServiceProvider).forgetAnnounced(peer),
    // Stage 4 (§6.4): this account's organisation proof goes with its name
    // certificate and its invites; a peer's is checked and kept.
    ownOrgProof: () => ref.read(orgProofServiceProvider).ownProofB64(),
    onPeerOrgProof: (peer, proof) =>
        ref.read(orgProofServiceProvider).receive(peer, proof),
    // ORG_UNPROVEN_POLICY block: what an unconfirmed account sends is dropped.
    refuseUnconfirmed: (peer) => ref.read(orgProofServiceProvider).refuses(peer),
  );
  // B-2: instantiating the handler subscribes it to identity store events.
  ref.read(identityChangeHandlerProvider);
  // SC-05: the session manager's session_reset notice goes sealed, through
  // the handler (never a non-sealed private_message).
  ref.read(signalSessionManagerProvider).sessionResetNotifier =
      handler.sendSealedSessionReset;

  // Sealed Sender lazy-wire — sealedSenderServiceProvider flips from null
  // to an activated service once an account is signed in (it is derived
  // from authTokenProvider). The handler was built with
  // the still-null snapshot (read above), so without this listener
  // _sealedSenderService stayed null forever and isSealedSenderAvailable
  // returned false — observed 2026-05-13 +287: chat_provider's sealed
  // branch logic was correct but every send fell through to regular DR
  // because the runtime check kept seeing null. callSignalingProvider
  // already uses ref.watch so VoIP was fine; switching the message
  // handler to watch would force rebuild + dispose churn across every
  // consumer (messageQueue, chat_provider family, ...). The setter
  // approach updates the single live instance in-place.
  ref.listen<SealedSenderService?>(sealedSenderServiceProvider,
      (prev, next) {
    if (prev != null || next == null) return;
    final certMgr = ref.read(senderCertificateManagerProvider);
    handler.wireSealedSender(service: next, manager: certMgr);
    debugPrint('[Providers] Sealed Sender wired into EncryptedMessageHandler '
        '(certMgr=${certMgr != null})');
  });

  return handler;
});

// --- Phase 6: Message Queue (single source of truth for incoming messages) ---
final messageQueueProvider = Provider<MessageQueue>((ref) {
  final queue = MessageQueue(
    sessionManager: ref.read(signalSessionManagerProvider),
    e2eeHandler: ref.read(encryptedMessageHandlerProvider),
    messageDao: ref.read(messageDaoProvider),
    conversationDao: ref.read(conversationDaoProvider),
    attachmentDao: ref.read(attachmentDaoProvider),
    downloader: ref.read(attachmentDownloaderProvider),
    expiringManager: ref.read(expiringMessageManagerProvider),
    database: ref.read(snowDatabaseProvider),
    apiClient: ref.read(apiClientProvider),
    socketManager: ref.read(socketManagerProvider),
    myIdResolver: () => ref.read(currentSnowIdProvider) ?? '',
    // Sealed Sender v3 §15.7: the device key of the consumed-record sender tags.
    consumedTagKey: () => ref.read(secureStorageProvider).sealedConsumedTagKey(),
    // 2026-05-04 — Phase 8.2 Signal-style VoIP signaling persistence.
    // Server enqueues mid-call sealed envelopes with metadata.voip=true.
    // Route them to CallSignaling.injectEnvelope on offline-recovery fetch.
    // ref.read inside the lambda so we resolve callSignalingProvider lazily
    // (it depends on SignalSessionManager + SealedSenderService which may
    // not be ready at messageQueueProvider construction).
    injectVoipEnvelope: (envelopeBase64, queuedAt) async {
      final signaling = ref.read(callSignalingProvider);
      if (signaling == null) return;
      await signaling.injectEnvelope(envelopeBase64, queuedAt: queuedAt);
    },
  );
  // Group protocol v2 invites are kept on disk here, before their message
  // is acknowledged — whether or not the group runtime is up yet. The
  // runtime takes them in when it drains (it is told at once when it runs).
  final database = ref.read(snowDatabaseProvider);
  queue.onGv2Invite = (sender, invite, messageId) async {
    final stored = await database.gv2InboxStore.storeInvite(
      serverRowId: messageId,
      senderSnowId: sender,
      invite: invite,
      nowMs: DateTime.now().millisecondsSinceEpoch,
    );
    if (stored) queue.onGv2InviteKept?.call();
  };
  // Community join requests (design 2026-12-08 §3.5) likewise: kept before
  // the message is acknowledged, handled by the group runtime on a pump.
  queue.onJoinRequest = (sender, link, messageId) async {
    final stored = await database.gv2LinkStore.storeRequest(
      serverRowId: messageId,
      requester: sender,
      link: link,
      nowMs: DateTime.now().millisecondsSinceEpoch,
    );
    if (stored) queue.onJoinRequestKept?.call();
  };
  // Contact notices go to the contact store (before the ack); a message's
  // name certificate names its sender (before it is stored and notified).
  queue.onContactNotice = (sender, notice, nameCert, isAnswer) =>
      _applyContactNotice(ref, sender, notice, nameCert, isAnswer);
  // A message from a sender whose room has no name yet: the name this
  // device knows (the list, certificates) before the short snowId.
  queue.peerName = (snowId) => ref.read(nameCertServiceProvider).nameOf(snowId);
  queue.onPeerNameCert = (sender, cert) async {
    await ref.read(nameCertServiceProvider).receive(sender, cert);
  };
  // A-15: the delivered mark is this device's to give — a sealed delivery
  // receipt for each stored message, only to accounts this user chose.
  final receipts = DeliveryReceiptBatcher(
    send: (peer, ids) => ref
        .read(encryptedMessageHandlerProvider)
        .sendSealedDeliveryReceipt(recipientId: peer, deliveredIds: ids),
    isChosen: (peer) => ref.read(verifiedIdentityStoreProvider).isVouched(peer),
  );
  queue.deliveryReceipts = receipts;
  // Receipts that could not go while the socket was down leave on connect.
  final receiptsOnConnect = ref
      .read(socketManagerProvider)
      .onConnectionChange
      .listen((connected) {
    if (connected) unawaited(receipts.flush());
  });
  // What waits for this device — the Signal layer, messages it could not
  // store — is tried again when the app or the connection comes back.
  final sessions = ref.read(signalSessionManagerProvider);
  void wake() {
    sessions.wake();
    queue.wake();
  }

  final wakeOnConnect = ref.read(socketManagerProvider).onConnectionChange.listen((connected) {
    if (!connected) return;
    wake();
    // After the messages that waited; null when startup could not look.
    final filesAtStart = ref.read(attachmentFilesAtStartProvider);
    if (filesAtStart != null) {
      unawaited(queue.waitForIdle().then((_) => ref.read(attachmentDownloaderProvider).maintain(filesAtStart)));
    }
  });
  final lifecycle = _OnResume(wake);
  WidgetsBinding.instance.addObserver(lifecycle);
  ref.onDispose(() {
    unawaited(receiptsOnConnect.cancel());
    receipts.dispose();
    unawaited(wakeOnConnect.cancel());
    WidgetsBinding.instance.removeObserver(lifecycle);
    queue.dispose();
  });
  // B-2: instantiating the handler subscribes it to identity store events.
  ref.read(identityChangeHandlerProvider);
  return queue;
});

// --- The 1:1 outbox ---
// Sends outgoing 1:1 messages whenever the socket is connected and keeps them
// until the server acks them (core/messaging/direct_outbox.dart). Started
// with the global router (app.dart); one instance for the app.
final Provider<DirectOutbox> directOutboxProvider =
    Provider<DirectOutbox>((ref) {
  final socket = ref.read(socketManagerProvider);
  final db = ref.read(snowDatabaseProvider);
  final outbox = DirectOutbox(
    jobs: db.directOutboxDao,
    messages: ref.read(messageDaoProvider),
    attachments: ref.read(attachmentDaoProvider),
    // Read at each send: the handler is rebuilt when sealed sender comes up.
    handler: () => ref.read(encryptedMessageHandlerProvider),
    isConnected: () => socket.isReadyToSend,
    connectionChanges: socket.onConnectionChange,
    upload: (data, hash) =>
        ref.read(fileServiceProvider).uploadEncryptedFile(data, hash),
    documentsPath: () async => (await getApplicationDocumentsDirectory()).path,
    expiring: ref.read(expiringMessageManagerProvider),
    // This account's name goes with a contact notice and with the first
    // message to a peer (and the next one after a rename).
    nameCerts: ref.read(nameCertServiceProvider),
    // The server's word on a recipient goes to the friend list: an account
    // it refuses again and again as not existing shows as unavailable.
    // QA-25: one refusal is checked at once with the identity directory — a
    // second, separate answer — and an account it does not know either is
    // marked unavailable then (friend list, the chat's bar, the failed
    // bubble); without an answer from it only the refusal is counted.
    onRecipientChecked: (peer, notFound) => noteRecipientAnswer(
      store: ref.read(contactStoreProvider),
      presence: ref.read(accountPresenceProvider),
      peer: peer,
      notFound: notFound,
    ),
  );
  ref.onDispose(() => unawaited(outbox.stop()));
  return outbox;
});

/// QA-31: whether an account still exists (the identity directory). An
/// account found gone reads "Account unavailable" on the friend list at
/// once, so the group pickers leave it out.
final accountPresenceProvider = Provider<AccountPresenceCheck>((ref) {
  final sessions = ref.watch(signalSessionManagerProvider);
  return AccountPresenceCheck(
    lookup: sessions.fetchIdentityDirectory,
    onNotFound: (snowId) => ref.read(contactStoreProvider).noteAccountNotFound(snowId),
  );
});

/// [accountPresenceProvider] for one account, for a screen: null while the
/// directory cannot be reached.
final accountPresenceOfProvider =
    FutureProvider.autoDispose.family<AccountPresence?, String>((ref, snowId) async {
  try {
    return await ref.read(accountPresenceProvider).check(snowId);
  } catch (_) {
    return null;
  }
});

// --- Phase 6: Global Message Router (socket → queue) ---
final globalMessageRouterProvider = Provider<GlobalMessageRouter>((ref) {
  final router = GlobalMessageRouter(
    socketManager: ref.read(socketManagerProvider),
    queue: ref.read(messageQueueProvider),
    sessionManager: ref.read(signalSessionManagerProvider),
  );
  ref.onDispose(router.stop);
  return router;
});

// --- Group protocol v2 ---
//
// Null while this build pins no server keys for its environment, nobody is
// signed in, or the sealed sender
// service is not up yet: until then the rows of the group queue stay on the
// server (nothing takes them from the REST fetch, and a `gv2_message` from
// the socket is not acknowledged). Once built, it takes both and works on
// every connect. Watched by app.dart so that it is rebuilt when what it
// depends on changes.
final gv2RuntimeProvider = Provider<Gv2Runtime?>((ref) {
  // No server keys trusted for this environment (a build whose keys are not
  // pinned yet): group protocol v2 does not run.
  final trustedKeys = gv2TrustedServerKeys;
  if (trustedKeys == null) return null;
  final snowId = ref.watch(currentSnowIdProvider);
  final sealed = ref.watch(sealedSenderServiceProvider);
  final certificates = ref.watch(senderCertificateManagerProvider);
  if (snowId == null || snowId.isEmpty || sealed == null || certificates == null) {
    return null;
  }

  final db = ref.read(snowDatabaseProvider);
  final api = ref.read(apiClientProvider);
  final socket = ref.read(socketManagerProvider);
  final sessions = ref.read(signalSessionManagerProvider);
  final identity = ref.read(identityManagerProvider);
  final verified = ref.read(verifiedIdentityStoreProvider);
  final queue = ref.read(messageQueueProvider);
  final e2ee = ref.read(encryptedMessageHandlerProvider);

  final sink = Gv2AppMessageSink(
    mySnowId: snowId,
    groups: db.gv2Store,
    messages: ref.read(messageDaoProvider),
    conversations: ref.read(conversationDaoProvider),
    attachments: ref.read(attachmentDaoProvider),
    viewing: MarkReadHelper.isConversationActive,
    onStored: (m) => queue.gv2MessageStored(
      groupId: m.groupId,
      messageId: m.messageId,
      senderSnowId: m.senderSnowId,
      plaintext: m.payload.text,
      type: m.payload.type,
      metadata: m.payload.metadata,
      ttlSeconds: m.payload.ttlSeconds,
      viewing: m.viewing,
      groupName: m.groupName,
      // The name this user gives the sender comes first (design
      // 2026-12-07-nickname-rename-notice-alias §4).
      senderName:
          ref.read(nameCertServiceProvider).cachedAlias(m.senderSnowId) ?? m.senderName,
      receivedAtMs: m.receivedAtMs,
    ),
    onRemoved: queue.gv2MessagesRemoved,
    // The Chats list follows a group that changed on this device (created,
    // joined, renamed, left); the open chat shows new rows by itself.
    onGroupChanged: (groupId, _) => queue.gv2GroupChanged(groupId),
    // System lines name an account as the screens do (I-8): the name this
    // user knows it by first.
    knownName: ref.read(nameCertServiceProvider).nameOf,
  );
  final runtime = Gv2Runtime(
    db: db,
    mySnowId: snowId,
    // QA-31: an account the identity directory does not know is not invited.
    accountGone: (peer) async =>
        await ref.read(accountPresenceProvider).check(peer) == AccountPresence.notFound,
    authenticatedPost: (path) async => (await api.post<Object?>(path)).data,
    // The account key this device already holds for a peer (Identity
    // Binding v1): a member claiming that snowId must show the same key.
    pinnedAccountKey: (peer) async => (await verified.get(peer))?.accountPublicKey,
    crypto: Gv2SealedPairwiseCrypto(
      sealed: sealed,
      certificate: (key) async => certificates.certificateFor(key, await sessions.ownAddress()),
      sessions: Gv2SessionManagerSessions(sessions),
    ),
    sessionsReady: () => sessions.isInitialized,
    myDeviceId: sessions.getDeviceId,
    memberKey: identity.deriveGroupMemberKey,
    listingKey: identity.deriveListingKey,
    memberCert: (groupId, issuedAtMs) => identity.signGroupMemberCert(
      groupId: groupId,
      issuedAtMs: issuedAtMs,
    ),
    accountPublicKey: () async {
      final key = await identity.getPublicKey();
      if (key == null) throw StateError('No identity key available');
      return key;
    },
    // The invite message travels the ordinary sealed 1:1 path.
    sendInvite: (recipient, invite) =>
        e2ee.sendSealedGroupInvite(recipientId: recipient, invite: invite),
    // Every invite waits for the user (no automatic accept — P5.6).
    // Over the socket when it is up, else with the 1:1 acknowledgements'
    // REST route. Throws when neither took it: the inbox tries again.
    ack: (ids) async {
      if (socket.isConnected) {
        try {
          await socket.sendGv2Ack(ids);
          return;
        } catch (_) {
          // Fall through to REST.
        }
      }
      await api.post<Object?>(ApiEndpoints.ackMessages, data: {'gv2Ids': ids});
    },
    sink: sink,
    // The list of this account's groups, sealed under a key from the
    // recovery phrase (design §9.8): a reinstall finds its groups there.
    backupApi: Gv2BackupClient(api),
    backupKey: identity.deriveGroupBackupKey,
    trustedKeys: trustedKeys,
    // The name certificate in this account's member payload, and the keys
    // the other members' join names are read with (design
    // 2026-12-08-enterprise-admin-hidden-communities §3.3).
    nameCertificate: () async =>
        (await ref.read(nameCertServiceProvider).ownCertificate())?.bytes,
    nameCertKeys: sealedTrustedServerKeys ?? const [],
    // Stage 4 (§6.4): this account's organisation proof in its member payload;
    // a confirmed member's, checked for its confirmed key.
    orgProof: () async {
      final b64 = await ref.read(orgProofServiceProvider).ownProofB64();
      return b64 == null ? null : base64Decode(b64);
    },
    memberOrgProof: (snowId, accountPub, proof) => ref
        .read(orgProofServiceProvider)
        .receive(snowId, base64Encode(proof), accountPub: accountPub),
    // R-03 (F-02): an organisation build's automatic links invite only an
    // account the organisation confirmed; null on a public build.
    orgUnconfirmed: activeServerProfile.isOrganisation
        ? (snowId) async =>
            await ref.read(orgProofServiceProvider).statusOf(snowId) != OrgPeerStatus.confirmed
        : null,
    // X1: an invite from an account this user blocked is dropped.
    isBlocked: ref.read(blockListProvider).isBlocked,
  );

  queue.onGv2Rows = runtime.receive;
  // An invite the 1:1 queue kept (an inbox row) is taken in on a drain.
  queue.onGv2InviteKept = () => unawaited(runtime.pump());
  // A join request the 1:1 queue kept is handled on a pump.
  queue.onJoinRequestKept =
      () => unawaited(MainIsolateProbe.phase('gv2.pump', runtime.pump));
  final rows = socket.onGv2Row.listen(
    (row) => unawaited(runtime.receive([row])),
  );
  final connection = socket.onConnectionChange.listen((connected) {
    if (connected) unawaited(runtime.pump());
  });
  // SC-18: a message to a group comes back to this account too (the
  // recipient set is the roster), and the server pushes every row not
  // acknowledged a few seconds after the send — it is not told which row is
  // the sender's. Over the socket that row arrives and is acknowledged at
  // once; without one it is fetched here, so this phone shows no
  // notification of its own message.
  final sent = runtime.sendEvents.listen((event) {
    if (event is! Gv2MessageGivenUp && !socket.isConnected) {
      unawaited(queue.fetchPending());
    }
  });
  // What became of the messages this account queued (the row of a message
  // the server took reads "sent", one that will never go reads "failed", one
  // that missed members to the end "partly_sent" —
  // a group shows no "delivered", design §12) is written by the sink in the
  // outbox's own transaction (Gv2AppMessageSink.outgoing).
  // What waited — on the server while this was not running, and on this
  // device from the last run.
  unawaited(queue.fetchPending());
  unawaited(sessions.whenReady.then((_) => runtime.pump()));
  ref.onDispose(() {
    queue.onGv2Rows = null;
    queue.onGv2InviteKept = null;
    unawaited(rows.cancel());
    unawaited(connection.cancel());
    unawaited(sent.cancel());
    runtime.dispose();
  });
  return runtime;
});

// --- Notification Service ---
final notificationServiceProvider = Provider<NotificationService>((ref) {
  final service = NotificationService();
  // A-16: every local notification is worded at the level read just before
  // it is shown.
  service.contentLevel = () =>
      ref.read(settingsProvider.notifier).notificationContentForDisplay();
  // Initialize async — callers should await initialize() before showing
  // notifications. The prompts (notifications, then the microphone) are
  // PushService's, through askStartupPrompts.
  unawaited(service.initialize());
  return service;
});

// --- VoIP Push Service (iOS PushKit, Phase E-2) ---
final voipPushServiceProvider = Provider<VoipPushService>((ref) {
  debugPrint('[VoipPush] provider closure executed');
  final svc = VoipPushService(
    apiClient: ref.read(apiClientProvider),
    secureStorage: ref.read(secureStorageProvider),
    // The token through CallKitManager — the app's only listener on the
    // plugin's events (design §8.1: one facade per engine).
    voipTokenUpdates: ref.read(callKitManagerProvider).voipTokenUpdates,
    readVoipToken: ref.read(callKitManagerProvider).voipToken,
    // §3.5 (account-switch isolation): upload the token again after every
    // login of this container — the server clears it when a session ends.
    sessionEvents: ref.read(tokenManagerProvider).events,
  );
  unawaited(svc.start());
  ref.onDispose(svc.dispose);
  return svc;
});

// --- Push Service ---
final pushServiceProvider = Provider<PushService>((ref) {
  final pushService = PushService(
    notificationService: ref.read(notificationServiceProvider),
    apiClient: ref.read(apiClientProvider),
    secureStorage: ref.read(secureStorageProvider),
  );
  // Set current user ID for own-message filtering
  pushService.mySnowId = ref.read(currentSnowIdProvider);
  ref.listen<String?>(currentSnowIdProvider, (_, next) {
    pushService.mySnowId = next;
  });
  // Start listening to socket events for notifications
  pushService.initialize();
  ref.onDispose(() => pushService.dispose());
  return pushService;
});

// Auto-syncs FCM push token whenever the user authenticates (login) or a
// stored snapshot is hydrated on cold boot.
//
// Phase 11: previously this watched `authTokenProvider` and re-fired on every
// transition (including refresh, which caused the 4-6× register storm logged
// 2026-05-03). Now it listens to TokenManager.events and dedups so login OR
// hydrated triggers a single registration pass; refreshed events are ignored
// (the FCM token didn't change just because the JWT rotated).
//
// Fresh-signup gap fix (2026-04-28) is preserved: hydrate happens before
// onboarding completes, so login fires after onboarding -> registration runs
// on the SAME app launch as the signup, not waiting for the next cold boot.
final pushTokenAutoSyncProvider = Provider<void>((ref) {
  final tokenManager = ref.read(tokenManagerProvider);
  bool registered = false;
  Future<void> trigger(String reason) async {
    if (registered) return;
    registered = true;
    try {
      await ref.read(pushServiceProvider).retryTokenRegistration();
      debugPrint('[PushTokenAutoSync] registration via $reason succeeded');
    } catch (e) {
      registered = false; // allow retry on next event
      debugPrint('[PushTokenAutoSync] registration ($reason) failed (non-fatal): ${errorLabel(e)}');
    }
  }

  // If a snapshot is already loaded by the time this provider mounts (cold
  // boot path), trigger immediately.
  if (tokenManager.snapshot != null) {
    unawaited(trigger('initial'));
  }

  final sub = tokenManager.events.listen((event) {
    if (event.type == TokenEventType.login ||
        event.type == TokenEventType.hydrated) {
      unawaited(trigger(event.type.name));
    } else if (event.type == TokenEventType.logout ||
        event.type == TokenEventType.expiredHard ||
        event.type == TokenEventType.deviceReplaced) {
      registered = false; // re-arm for next login
    }
  });
  ref.onDispose(sub.cancel);
});

// --- Link Preview Service ---
final linkPreviewServiceProvider = Provider<LinkPreviewService>((ref) {
  return LinkPreviewService();
});

// --- Friend Request Badge ---
/// The received friend requests on this device (contact rows the account
/// added this user to, not added back, not declined). The router shows it
/// on the Friends tab.
final pendingFriendBadgeProvider = StreamProvider<int>((ref) {
  return ref.watch(contactStoreProvider).watch().map((rows) => rows
      .where((r) => r.isVisible && r.label == ContactLabel.requestReceived)
      .length);
});

// =====================================================================
// Phase 8.2 VoIP — voice calls (WebRTC P2P + Sealed Sender signaling)
// =====================================================================

/// Cloudflare Realtime TURN credentials cache (§14.5).
final turnCredentialManagerProvider = Provider<TurnCredentialManager>((ref) {
  return TurnCredentialManager(apiClient: ref.read(apiClientProvider));
});

/// VoIP signaling Sealed Sender wrapper (§24.2).
/// Null until SealedSenderService / SenderCertificateManager are initialized.
///
/// **Important**: on provider rebuild the previous instance must be disposed.
/// Otherwise socket listeners accumulate and a single incoming signal gets
/// processed N times (prior diagnosis: RouterListen FIRE 6× / TURN credentials
/// 6× calls → 429 rate limit).
final Provider<CallSignaling?> callSignalingProvider = Provider<CallSignaling?>((ref) {
  final sealed = ref.watch(sealedSenderServiceProvider);
  // watch (not read) — even if certMgr initializes later than sealed, this
  // ensures callSignaling rebuilds so the listener gets registered.
  final certMgr = ref.watch(senderCertificateManagerProvider);
  if (sealed == null || certMgr == null) return null;
  final signaling = CallSignaling(
    sessionManager: ref.read(signalSessionManagerProvider),
    sealedSenderService: sealed,
    senderCertificateManager: certMgr,
    socketManager: ref.read(socketManagerProvider),
    // 2026-05-04 fix: self-sender envelope leak guard. Abort when CallSignaling's
    // _onIncoming receives its own envelope. providers wire
    // currentSnowIdProvider as a closure — a sync read, so BG isolate
    // safe.
    mySnowchatIdResolver: () => ref.read(currentSnowIdProvider),
    // Stage 4 (§6.4): the organisation proof a call_invite carries.
    onPeerOrgProof: (peer, proof) =>
        ref.read(orgProofServiceProvider).receive(peer, proof),
    refuseUnconfirmed: (peer) => ref.read(orgProofServiceProvider).refuses(peer),
    // X1: a blocked account's call signals go nowhere.
    isBlocked: ref.read(blockListProvider).isBlocked,
    // Review round 7: every signal is bound to the account it was started
    // for — the session's, when it is the container's (else none: the signal
    // does not go). Read through the container-lifetime readers, never this
    // provider's ref (a signal outlives this build).
    actingAccount: actingCallAccount(ref.read(callSessionNowProvider)),
  );
  ref.onDispose(signaling.dispose);
  return signaling;
});

/// WebRTC PeerConnection manager (§3.3).
/// Null until CallSignaling is ready — UI stays in the disabled state.
final callServiceProvider = Provider<CallService?>((ref) {
  final signaling = ref.watch(callSignalingProvider);
  if (signaling == null) return null;
  final service = CallService(
    signaling: signaling,
    turnManager: ref.read(turnCredentialManagerProvider),
    // Stage 4 (§6.4): a call_invite carries this account's organisation proof.
    ownOrgProof: () => ref.read(orgProofServiceProvider).ownProofB64(),
    // v204 (2026-05-03): inject CallKitManager so outbound startCall on iOS
    // can drive CXStartCallAction → didActivate (Apple-recommended pattern).
    // Pre-v204 outbound bypassed CallKit, leaving AURemoteIO without
    // PhoneCall priority → silent two-way audio failure.
    callKit: ref.read(callKitManagerProvider),
    // SC-10: DTLS fingerprints are signed with this device's Signal-layer
    // Ed25519 key and checked against the peer's account-bound one.
    fingerprintSigningSeed: () =>
        signaling.sessionManager.signal.signingKeySeed,
    peerFingerprintKey: signaling.sessionManager.getPeerEd25519PublicKey,
    // An incoming call is named by this device (contact, then certificate),
    // never by the name the caller puts in its invite.
    peerName: ref.read(nameCertServiceProvider).cachedName,
    // SC-43 §2.5-6: automatic busy / ended replies only to a vouched account.
    isVouched: signaling.sessionManager.signal.isVouched,
    // Call reconnect (design 2026-12-17 §6.4-6.5): an ICE restart only with
    // a signaling connection, the next one as soon as it is back; the cue
    // while a call reconnects.
    signalingConnected: () => ref.read(socketManagerProvider).isConnected,
    signalingConnectionChanges: ref.read(socketManagerProvider).onConnectionChange,
    playReconnectCue: playCallReconnectCue,
  );
  // SC-43 §2.5-1: the bound peer of the call in progress counts as known for
  // the call path's automatic decrypt-failure recovery.
  signaling.knownCallPeer = service.isCallPeer;
  ref.onDispose(() => signaling.knownCallPeer = null);
  ref.onDispose(service.dispose);
  return service;
});

/// Phase E-1: CallKit / ConnectionService Self-Managed system UI manager.
/// Single instance (app lifetime). dispose registered via ref.onDispose.
final callKitManagerProvider = Provider<CallKitManager>((ref) {
  final mgr = CallKitManager();
  ref.onDispose(mgr.dispose);
  return mgr;
});

/// Device test P4, review round 5: the call session of the current provider
/// build — signaling, CallService, pending-invite fetch — read at each step of
/// a window take and a pending end. This provider watches nothing, so its ref
/// never goes stale and it lives as long as the container (the engine): a
/// CallNotifier, its CallService and its signaling are disposed together when
/// the sign-in state flips, and a pending end that outlived them reads the
/// session current then through these readers — never a disposed one, never
/// through the disposed notifier's own ref.
///
/// Review round 6 (R6-1): also the account the session is signed in as — the
/// snowId in the access token the requests and the socket are authenticated
/// with (the session's own identity, not currentSnowIdProvider, which a
/// restore sets only when its onboarding completes). Decoded once per token.
final Provider<CallSessionNow> callSessionNowProvider = Provider<CallSessionNow>((ref) {
  String? lastAccess;
  String? lastAccount;
  // Review round 7: the container's account — the object, read without a ref.
  final hosted = ref.read(hostedAccountProvider);
  return CallSessionNow(
    hosted: () => hosted.id,
    signaling: () => ref.read(callSignalingProvider),
    callService: () => ref.read(callServiceProvider),
    fetchPending: (windowId) => fetchPendingCallEnvelopes(ref.read(apiClientProvider), windowId),
    account: () {
      final access = ref.read(tokenManagerProvider).snapshot?.access;
      if (access == null) return null;
      if (access != lastAccess) {
        lastAccess = access;
        lastAccount = TokenSnapshot.accountOf(access);
      }
      return lastAccount;
    },
  );
});

/// CallNotifier — call state subscribed by the UI (§2).
/// family forbidden: concurrent-call policy allows only a single instance.
final callProvider = StateNotifierProvider<CallNotifier, CallState>((ref) {
  final service = ref.watch(callServiceProvider);
  if (service == null) {
    // Until CallService is ready, replace with an idle-state dummy notifier.
    // Phase I (§25): _IdleCallNotifier still needs callKitManager injected so
    // it can receive FCM Voice Push Accept events and stash the nonce.
    // Later, once SealedSender initializes → this provider rebuilds → the real
    // CallNotifier resumes the pending nonce in its constructor.
    return _IdleCallNotifier(ref);
  }
  final session = ref.read(callSessionNowProvider);
  return CallNotifier(
    callService: service,
    callKitManager: ref.read(callKitManagerProvider),
    ref: ref, // V1.0.1: dao access for inserting missed-call system messages
    // "Show caller name on calls": waits for the stored value, false while
    // it cannot be read — a system call UI stays "SnowChat Call" then.
    showCallerNameOnSystemUi: () =>
        ref.read(settingsProvider.notifier).callShowCallerNameForCall(),
    // Stage 4 (§6.4): "⚠ Unconfirmed" on the system call line under
    // ORG_UNPROVEN_POLICY warn (under block such a call never rings).
    orgUnconfirmed: (snowId) async {
      final proofs = ref.read(orgProofServiceProvider);
      return proofs.policy == OrgUnprovenPolicy.warn &&
          await proofs.statusOf(snowId) != OrgPeerStatus.confirmed;
    },
    // I-1 / review round 5: the pending invites are fetched and read, and the
    // pending ends answered, with the session current at each step.
    takePendingEnvelopes: session.fetchPending,
    pendingSignaling: session.signaling,
    pendingCallService: session.callService,
    // Review round 6 (R6-1): the account of the current session, read with it;
    // review round 7: the container's account it must be (fails closed).
    sessionAccount: session.account,
    hostedAccount: session.hosted,
    // I-1: a ringing system call window's invite is read before the answer
    // only with the socket up (the call's later signals come over it).
    socketConnection: ref.read(socketManagerProvider).onConnectionChange,
    socketConnected: () => ref.read(socketManagerProvider).isConnected,
    // N-4 (P4 review round 2): the V3 in-app incoming screen rings — it has
    // no system call (core/audio/in_app_ringer.dart).
    inAppRinger: AppInAppRinger(),
  );
});

/// Fallback — used when SealedSender is not yet initialized.
///
/// Phase I (§25): inject callKitManager so Accept events can still be received.
/// However, pass `ref` as null to super so `_onCallKitEvent` branches into the
/// "ref==null path" and only stashes the nonce (decrypt/acceptCall are resumed
/// by the real CallNotifier later).
class _IdleCallNotifier extends CallNotifier {
  _IdleCallNotifier(Ref ref)
      : super(
          callService: UnavailableCallService(),
          callKitManager: ref.read(callKitManagerProvider),
          // Review round 6 (R6-1) / 7: an accept stashed here carries the
          // container's account — resumed only by a container of that account.
          sessionAccount: ref.read(callSessionNowProvider).account,
          hostedAccount: ref.read(callSessionNowProvider).hosted,
        );

  /// No call service: no account is signed in, or this build pins no server
  /// keys — the sealed sender service is derived from those (B-1, 2026-12-09;
  /// the Bug D self-heal that re-ran a failed key fetch is gone with the fetch:
  /// nothing here can be retried). A clear error, not the placeholder's throw;
  /// we intentionally do NOT transition to `outgoing` (no phantom
  /// OutgoingCallScreen for a call that never started).
  @override
  Future<void> startCall({
    required String recipientSnowchatId,
    String? remoteDisplayName,
  }) async {
    throw StateError(
        'Call service is still starting up — please try again in a moment.');
  }
}

