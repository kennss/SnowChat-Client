/// @file        account_switch.dart
/// @description The Welcome decision of the account-switch isolation design
///              (Documentation/TO-DO/2026-12-19-account-switch-isolation-design.md §4.3, §4.5): before a restore, a sign-up
///              or an organisation enrolment writes anything, compare the account it brings with the account this phone's
///              data belongs to (DeviceDataOwner), the identity on the device and whether the phone holds account data
///              (AccountDataProbe). Another account's data is erased first — after the user confirms when there is data
///              to lose, silently when there is none (AS-9) — by the one wipe (app_reset.dart), and the onboarding
///              starts in the restarted container. Cancel changes nothing.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-20
/// @lastUpdated 2026-12-20 (a sign-up or enrolment uses the identity on the phone again only when it is an
///              unfinished sign-up's (SignupPending); a restored or finished account is another account — before, a
///              restore, Back to Welcome and Create logged in to the restored account and renamed it). Earlier the same
///              day (code re-review R2-2: the wipe's continuation reads storage and the identity manager from the
///              container the wipe ran on — Try again may run on a root container restarted since the first attempt).
///              Earlier the same day (code review F1: checkAccountSwitch takes the root ProviderContainer, so the wipe's Try
///              again still reads after the error screen disposed the calling screen; the restore's words are dropped
///              as soon as its continuation has run or the error screen goes away)
///
/// @functions
///  - AccountSwitchIntent: restore / signUp / orgEnroll
///  - AccountSwitchVerdict: newDevice / sameAccount / reuseIdentity / otherAccount
///  - decideAccountSwitch(...): the table of §4.3 — the first row that matches
///  - AccountGateOutcome: proceed / cancelled / switching
///  - checkAccountSwitch(container, intent:, phrase:, confirm:): read the phone, decide, ask, wipe and hand over
///  - showAccountSwitchConfirm(context): the confirmation of §4.5 (Erase and continue / Cancel)
///
/// Notes:
///  - The restored account's id is derived from the phrase only (IdentityManager.snowIdForRecoveryPhrase — no key
///    kept); its keys are derived again when they are written, after the wipe was checked.
///  - Nothing here is logged but the verdict's name — never an id.
///  - The restore's words are kept only for its continuation (Try again runs the same one): dropped once it ran, or
///    when the error screen goes away without it. Dart strings cannot be zeroed; this drops the last reference.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/crypto/restore_pending.dart';
import '../core/storage/device_data_owner.dart';
import '../features/onboarding/signup_pending.dart';
import '../shared/constants/colors.dart';
import 'device_account.dart';
import 'app_reset.dart';
import 'providers.dart';
import 'restart_widget.dart';

enum AccountSwitchIntent { restore, signUp, orgEnroll }

enum AccountSwitchVerdict {
  /// No owner, no identity, no data: go on as on a new phone.
  newDevice,

  /// A restore of the account the data belongs to: go on, the data stays.
  sameAccount,

  /// A sign-up or enrolment with the identity of an unfinished sign-up on
  /// the device (SignupPending): it is used again — the same sign-up goes on.
  reuseIdentity,

  /// Another account's data, or an owner that cannot be known: erase first.
  otherAccount,
}

/// §4.3, the first row that matches ([restoring]: the account a restore
/// brings; [owner]: DeviceDataOwner; [identity]: the snowId on the device;
/// [hasData]: AccountDataProbe; [signupPending]: the identity is an
/// unfinished sign-up's, SignupPending).
AccountSwitchVerdict decideAccountSwitch({
  required AccountSwitchIntent intent,
  String? restoring,
  String? owner,
  String? identity,
  required bool hasData,
  bool signupPending = false,
}) {
  // Any: nothing of an account here (the new-device row comes before the
  // "owner unknown" row, §11.2 N7).
  if (owner == null && identity == null && !hasData) return AccountSwitchVerdict.newDevice;
  if (intent == AccountSwitchIntent.restore) {
    if (restoring == null) {
      throw ArgumentError('a restore needs the account it restores');
    }
    if (owner != null) {
      return owner == restoring ? AccountSwitchVerdict.sameAccount : AccountSwitchVerdict.otherAccount;
    }
    if (identity != null) {
      return identity == restoring ? AccountSwitchVerdict.sameAccount : AccountSwitchVerdict.otherAccount;
    }
    // No owner, no identity, but data: whose it is cannot be known.
    return AccountSwitchVerdict.otherAccount;
  }
  // Sign-up / enrolment: only an unfinished sign-up's identity goes on. A
  // restored or finished account is another account — used again, Create
  // logged in to it and renamed it (2026-12-20, iPad: a restore, Back to
  // Welcome, Create).
  if (identity != null && signupPending) return AccountSwitchVerdict.reuseIdentity;
  return AccountSwitchVerdict.otherAccount; // an owner, data or a finished account's identity
}

enum AccountGateOutcome {
  /// Go on with the flow as before (nothing was written).
  proceed,

  /// The user cancelled: nothing changed.
  cancelled,

  /// The other account's data is being erased: the app restarts into the
  /// next step, or the wipe's error screen covers it. The caller stops.
  switching,
}

/// Read this phone, decide (§4.3) and, for another account, ask when there is
/// data to lose ([confirm], §4.5) and run the wipe with the next account's
/// start after it (§4.4). [phrase] is the restore's recovery phrase (valid
/// BIP39 — the screen checked it). [container] is the root provider container
/// (ProviderScope.containerOf(context, listen: false)): the wipe's Try again
/// runs after the calling screen is gone. Throws what the storage throws (the
/// phone cannot be read: nothing is decided, nothing changes).
Future<AccountGateOutcome> checkAccountSwitch(
  ProviderContainer container, {
  required AccountSwitchIntent intent,
  List<String>? phrase,
  required Future<bool> Function() confirm,
  bool Function() restart = RestartWidget.restartRoot,
}) async {
  final storage = container.read(secureStorageProvider);
  final identityManager = container.read(identityManagerProvider);
  final restoring = intent == AccountSwitchIntent.restore
      ? await identityManager.snowIdForRecoveryPhrase(phrase ?? const [])
      : null;
  final owner = await DeviceDataOwner.read(storage);
  final stored = await identityManager.getSnowChatId();
  final identity = stored == null || stored.isEmpty ? null : stored;
  final hasData = await container.read(deviceAccountProvider.notifier).refreshAccountData();
  final signupPending = intent != AccountSwitchIntent.restore && await SignupPending.isMarked(storage);

  final verdict = decideAccountSwitch(
    intent: intent,
    restoring: restoring,
    owner: owner,
    identity: identity,
    hasData: hasData,
    signupPending: signupPending,
  );
  debugPrint('[AccountSwitch] verdict: ${verdict.name}');
  if (verdict != AccountSwitchVerdict.otherAccount) return AccountGateOutcome.proceed;

  // AS-9: a confirmation only when there is something to lose — a warning on
  // every new or empty phone would be clicked through by habit.
  if (hasData && !await confirm()) return AccountGateOutcome.cancelled;

  final Future<void> Function(ProviderContainer container) afterWipe;
  void Function()? onLeave;
  switch (intent) {
    case AccountSwitchIntent.restore:
      // Kept for the continuation only: taken by it, or dropped when the
      // error screen goes away without it.
      List<String>? words = List<String>.unmodifiable(phrase!);
      onLeave = () => words = null;
      afterWipe = (wiped) async {
        final taken = words;
        words = null;
        if (taken == null) throw StateError('the restore continuation already ran');
        // The wipe is checked: now the restored account, storage only (the
        // wiped container's services are closed). Marked first (DR-4) — the
        // next container logs it in, resumeRestore; its owner record is
        // awaited before it is hosted (§11.2 N12). Read from the container the
        // wipe ran on: Try again may run on a root restarted since.
        final wipedStorage = wiped.read(secureStorageProvider);
        await RestorePending.mark(wipedStorage);
        final snowId = await wiped.read(identityManagerProvider).restoreIdentity(taken);
        await DeviceDataOwner.write(wipedStorage, snowId);
        handOverOnboarding(OnboardingResume.restore(snowId));
      };
    case AccountSwitchIntent.signUp:
      afterWipe = (_) async => handOverOnboarding(const OnboardingResume.startSignUp());
    case AccountSwitchIntent.orgEnroll:
      afterWipe = (_) async => handOverOnboarding(const OnboardingResume.startOrgEnroll());
  }
  await runAccountWipe(container, afterWipe: afterWipe, onLeave: onLeave, restart: restart);
  return AccountGateOutcome.switching;
}

/// §4.5 (AS-2): resolves true for "Erase and continue".
Future<bool> showAccountSwitchConfirm(BuildContext context) async {
  final erase = await showDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => AlertDialog(
      backgroundColor: SnowColors.surface,
      content: const Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            "This phone holds another SnowChat account's chats, contacts and settings.",
            key: Key('account_switch_text'),
            style: TextStyle(color: SnowColors.textPrimary, fontSize: 16, fontWeight: FontWeight.w600),
          ),
          SizedBox(height: 12),
          Text(
            'Continuing erases them from this phone. They cannot be brought back unless that account is '
            'restored from its recovery phrase — and even then, chats are not on the server.',
            style: TextStyle(color: SnowColors.textSecondary, height: 1.4),
          ),
        ],
      ),
      actions: [
        TextButton(
          key: const Key('account_switch_cancel'),
          onPressed: () => Navigator.pop(ctx, false),
          child: const Text('Cancel'),
        ),
        TextButton(
          key: const Key('account_switch_erase'),
          onPressed: () => Navigator.pop(ctx, true),
          child: const Text('Erase and continue', style: TextStyle(color: SnowColors.error)),
        ),
      ],
    ),
  );
  return erase ?? false;
}
