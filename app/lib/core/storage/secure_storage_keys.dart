/// @file        secure_storage_keys.dart
/// @description Every secure-storage key of the app sorted into account-level (erased with the account: the account
///              wipe and Reset App delete everything that is not device-level) and device-level (kept: about this
///              phone, not about an account — design 2026-12-19-account-switch-isolation §4.6, AS-6 / AS-10). A test
///              (secure_storage_keys_test.dart) finds every key constant in app/lib and fails on one this file does
///              not classify.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-20
/// @lastUpdated 2026-12-22 (identity_latch_keys:, the proven epoch of the account, when a binding was refused). Earlier 2026-12-20
///
/// @functions
///  - deviceDataOwnerStorageKey: the snowId of the account this phone's data belongs to (§4.1)
///  - accountWipePendingStorageKey: an account wipe started and has not finished (§4.4)
///  - SecureStorageKeys.deviceLevel / accountLevel / accountPrefixes: the classification
///  - SecureStorageKeys.isDeviceLevel(key): kept by the wipe
///  - SecureStorageKeys.isClassified(key): named by this file (the test)
///  - SecureStorageKeys.accountDataEvidencePrefixes / accountDataEvidenceKeys: keys that are the account's data (AccountDataProbe)
///
/// Notes:
///  - device_data_owner holds a snowId: as sensitive as the identity, never logged.
///  - Outside secure storage, so neither kept nor erased here: the iOS reinstall marker (file install_marker), the
///    microphone-asked marker (file), the third-party keyboard switch (iOS UserDefaults).
library;

/// The snowId of the account whose data is on this phone (§4.1): written when
/// a provider container hosts an identity, erased only by the account wipe.
/// Never logged.
const String deviceDataOwnerStorageKey = 'device_data_owner';

/// '1' while an account wipe has started and not finished (§4.4): the next
/// start finishes it before anything reads the account.
const String accountWipePendingStorageKey = 'account_wipe_pending';

/// The classification of every secure-storage key (§4.6).
abstract final class SecureStorageKeys {
  /// Kept by the account wipe and by Reset App: about this phone, not an
  /// account.
  static const Set<String> deviceLevel = {
    // The organisation's key history (R-02 / DR-10): a revoked key must stay
    // revoked on this phone whatever account uses it. org_key_state is the
    // list before R-02, carried into the other two only when it is loaded.
    'org_key_chain',
    'org_key_revoked_carried',
    'org_key_state',
    // Erased on its own, last (step 9 of the wipe).
    accountWipePendingStorageKey,
    // The Terms of Use this phone's user agreed to at Welcome (written before
    // the account decision; a sign-up after a wipe does not ask again).
    'terms_agreed_version',
    // The Android full-screen-call permission explanation was dismissed — a
    // phone permission (AS-10).
    'voip_fsi_prompt_dismissed',
  };

  /// Erased with the account. The wipe erases every key that is not
  /// [deviceLevel] (a key missing here is erased too); this list is what the
  /// classification test checks against.
  static const Set<String> accountLevel = {
    // Identity (IdentityManager).
    'identity_mnemonic',
    'identity_private_key',
    'identity_public_key',
    'snow_chat_id',
    // Signal identity and its binding (IdentityManager, SignalSessionManager).
    'signal_identity_public_key',
    'signal_identity_private_key',
    'signal_signing_seed',
    'signal_verify_key',
    'signal_registration_id',
    'identity_binding_v1_local',
    'identity_binding_v1_last_epoch',
    'identity_binding_v1_account_max',
    'identity_binding_v1_account_max_proven',
    'identity_binding_refused_at',
    'signal_next_prekey_id',
    'signal_next_signed_prekey_id',
    'signal_displaced_archive_done',
    'signal_pending_peer_archives',
    // This install's device row on the server.
    'device_id',
    // Session tokens (TokenManager: v2 envelope and the legacy slots).
    'auth_tokens_v2',
    'auth_token',
    'auth_refresh_token',
    // Onboarding state.
    'restore_login_pending',
    'signup_new_account_pending',
    'device_replaced_v1',
    // The app passcode (PasscodeStore) and the records before 1006.
    'passcode_v2',
    'passcode_failures',
    'passcode_wait',
    'pin_hash',
    'passcode_locked_until',
    // The account's name.
    'display_name',
    // Organisation enrolment and this account's proof.
    'org_enrollment_pending',
    'org_account_proof',
    // Chats removed on this phone only.
    'locally_deleted_conversation_ids',
    // The database key (and its readability probe) and the consumed-record
    // tag key that pairs with the database.
    'snowchat_db_key_v1',
    'snowchat_db_key_probe',
    'sealed_consumed_tag_key',
    // Settings (SecureStorageService).
    'preferred_lang',
    'call_always_relay',
    'call_require_pin',
    'call_show_caller_name',
    'setting_read_receipts',
    'setting_typing_indicators',
    'setting_link_previews',
    'app_auto_lock_seconds',
    'app_biometric_lock',
    'notification_content',
    // The VoIP policy acknowledgement is a person's consent (AS-10).
    'voip_policy_acknowledged',
    // Whose data this is (§4.1) — written again for the next account.
    deviceDataOwnerStorageKey,
  };

  /// Families of account-level keys, one key per peer (VerifiedIdentityStore).
  static const List<String> accountPrefixes = [
    'verified_identity_v1:',
    'identity_bound_latch:',
    'identity_latch_keys:',
    'identity_vouched:',
  ];

  /// Keys that are the account's data in themselves — evidence for
  /// AccountDataProbe (§4.2): the verification records of peers, and chats
  /// removed on this phone.
  static const List<String> accountDataEvidencePrefixes = accountPrefixes;
  static const Set<String> accountDataEvidenceKeys = {'locally_deleted_conversation_ids'};

  /// Whether the account wipe keeps [key].
  static bool isDeviceLevel(String key) => deviceLevel.contains(key);

  /// Whether this file classifies [key] (one of the lists or a prefix family).
  static bool isClassified(String key) =>
      deviceLevel.contains(key) ||
      accountLevel.contains(key) ||
      accountPrefixes.any(key.startsWith);
}
