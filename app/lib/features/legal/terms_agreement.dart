/// @file        terms_agreement.dart
/// @description Agreement to the server operator's Terms of Use (design 2026-12-15-app-review-1028 §4.3): a new
///              account agrees on the welcome screen before it is made or restored (TermsAgreementLine); an account
///              that agreed to an older version — or to none, made before the terms existed — is asked once, on
///              the main screen, before it goes on (askUpdatedTermsIfNeeded). The version agreed to is kept on
///              this device; the version in force is the build's profile's TERMS_VERSION.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-15
/// @lastUpdated 2026-12-16 (adults only: the welcome line reads "I am an adult and agree to …", the dialog says SnowChat is
///              for adults)
///
/// @functions
///  - termsAgreedVersionKey: the storage key of the version agreed to
///  - termsAgreementNeeded(): whether this device has not agreed to the version in force
///  - recordTermsAgreement(): keep the version in force as agreed
///  - askUpdatedTermsIfNeeded(): the one-time dialog for an existing account (no way past it but Agree)
///  - TermsAgreementLine: the welcome screen's checkbox — the user states they are an adult and agrees — with the
///    two links
///
/// Notes:
///  - The agreement is the device's record of the user's choice; nothing is sent to the server.
///  - A profile with no TERMS_VERSION (a development build given none) asks nothing.
library;

import 'package:flutter/material.dart';

import '../../core/config/server_profile.dart';
import '../../core/storage/secure_storage.dart';
import '../../shared/constants/colors.dart';
import 'legal_links.dart';

const String termsAgreedVersionKey = 'terms_agreed_version';

Future<bool> termsAgreementNeeded(SecureStorageService storage) async {
  final inForce = activeServerProfile.termsVersion;
  if (inForce.isEmpty) return false;
  return await storage.read(termsAgreedVersionKey) != inForce;
}

Future<void> recordTermsAgreement(SecureStorageService storage) async {
  final inForce = activeServerProfile.termsVersion;
  if (inForce.isEmpty) return;
  await storage.write(termsAgreedVersionKey, inForce);
}

/// An existing account that has not agreed to the version in force: a dialog it cannot dismiss, with the Terms
/// to read and Agree. Returns once agreed (at once when nothing is needed).
Future<void> askUpdatedTermsIfNeeded(BuildContext context, SecureStorageService storage) async {
  if (!await termsAgreementNeeded(storage) || !context.mounted) return;
  await showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => PopScope(
      canPop: false,
      child: AlertDialog(
        backgroundColor: SnowColors.surface,
        title: const Text('Terms of Use', style: TextStyle(color: SnowColors.textPrimary)),
        content: const Text(
          'To keep using SnowChat, read and agree to the Terms of Use. SnowChat is for adults only. There is no '
          'tolerance for objectionable content or abusive users: you can block and report any account, and '
          'reports are reviewed within 24 hours.',
          style: TextStyle(color: SnowColors.textSecondary),
        ),
        actions: [
          TextButton(
            onPressed: () => openTermsOfUse(ctx),
            child: const Text('Read the Terms'),
          ),
          TextButton(
            key: const ValueKey('terms:agree'),
            onPressed: () async {
              await recordTermsAgreement(storage);
              if (ctx.mounted) Navigator.of(ctx).pop();
            },
            child: const Text('I am an adult — Agree'),
          ),
        ],
      ),
    ),
  );
}

/// "I am an adult and agree to the Terms of Use and the Privacy Policy" with a checkbox; the two names open their
/// pages. "Adult": 18, or the age of majority where the user lives if higher (Terms §2). No birth date is asked or
/// kept.
class TermsAgreementLine extends StatelessWidget {
  final bool value;
  final ValueChanged<bool> onChanged;

  const TermsAgreementLine({super.key, required this.value, required this.onChanged});

  @override
  Widget build(BuildContext context) {
    const text = TextStyle(color: SnowColors.textSecondary, fontSize: 13);
    Widget link(String label, Future<void> Function(BuildContext) open) => InkWell(
          onTap: () => open(context),
          child: Text(
            label,
            style: const TextStyle(
              color: SnowColors.primary,
              fontSize: 13,
              decoration: TextDecoration.underline,
              decorationColor: SnowColors.primary,
            ),
          ),
        );
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Checkbox(
          key: const ValueKey('terms:checkbox'),
          value: value,
          onChanged: (v) => onChanged(v ?? false),
          activeColor: SnowColors.primary,
        ),
        Expanded(
          child: Wrap(
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              GestureDetector(onTap: () => onChanged(!value), child: const Text('I am an adult and agree to the ', style: text)),
              link('Terms of Use', openTermsOfUse),
              const Text(' and the ', style: text),
              link('Privacy Policy', openPrivacyPolicy),
            ],
          ),
        ),
      ],
    );
  }
}
