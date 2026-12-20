/// @file        signup_pending.dart
/// @description The mark of a sign-up that has not finished on this phone (secure storage key
///              signup_new_account_pending, unchanged since QA-26). Written before a sign-up or an enrolment
///              creates its identity and again when the server registers it; removed when the sign-up finishes
///              (its contact backup written) or a restore takes the phone. Two readers: the onboarding treats an
///              identity the server already knows as a new account (QA-26), and the Welcome decision
///              (account_switch.dart) uses an identity on the phone again for Create only when it carries this mark
///              — a restored or finished account is another account, never renamed into a "new" one.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-20
/// @lastUpdated 2026-12-20
///
/// @functions
///  - SignupPending.mark(storage) / isMarked(storage) / clear(storage)
///
/// Notes:
///  - The value is '1', as builds since QA-26 write it; only its presence is read.
///  - Account-level: the wipe removes it with the rest of the account (secure_storage_keys.dart).
library;

import '../../core/storage/secure_storage.dart';

abstract final class SignupPending {
  /// The key builds since QA-26 use; renaming it would forget the mark of a
  /// sign-up an older build left unfinished.
  static const String key = 'signup_new_account_pending';

  static Future<void> mark(SecureStorageService storage) => storage.write(key, '1');

  static Future<bool> isMarked(SecureStorageService storage) => storage.containsKey(key);

  static Future<void> clear(SecureStorageService storage) => storage.delete(key);
}
