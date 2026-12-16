/// @file        welcome_screen.dart
/// @description Onboarding entry screen — SnowChat logo, intro text, the Terms of Use agreement, create-identity/restore
///              buttons.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-03-29
/// @lastUpdated 2026-12-16 (the line reads "I am an adult and agree to …" — adults only). Earlier 2026-12-15 (both buttons wait for "I agree to the Terms of Use and the Privacy Policy"; the agreement
///              is kept before the flow starts — design 2026-12-15-app-review-1028 §4.3). Earlier 2026-12-11 (QA-29: both buttons clear the onboarding error first — a failed restore's message
///              stayed on top of Set Up Profile when the user went on to create an identity). Earlier 2026-12-09 (an organisation build's "Create New Identity" goes to /org-enroll first — stage 3-2).
///              Earlier 2026-11-27 (wallet removed: one subtitle, no AppConfig). Earlier 2026-11-22 (the
///              subtitle names the wallet only when AppConfig.enableWallet — the beta builds have none). Earlier 2026-04-26 (header English translation)
///
/// @functions
///  - WelcomeScreen: onboarding entry screen (each way in starts without an earlier flow's error, after the terms
///    were agreed to)

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../../app/providers.dart' show secureStorageProvider;
import '../../../core/config/server_profile.dart';
import '../../legal/terms_agreement.dart';
import '../../../shared/constants/colors.dart';
import '../../../shared/constants/sizes.dart';
import '../onboarding_provider.dart';

class WelcomeScreen extends ConsumerStatefulWidget {
  const WelcomeScreen({super.key});

  @override
  ConsumerState<WelcomeScreen> createState() => _WelcomeScreenState();
}

class _WelcomeScreenState extends ConsumerState<WelcomeScreen> {
  /// "I am an adult and agree to the Terms of Use and the Privacy Policy" is checked.
  bool _agreed = false;

  @override
  Widget build(BuildContext context) {
    // QA-29: a flow starts clean — the error of one that failed (a restore
    // refused with 403) must not show on top of the next one. The terms
    // agreement is kept first (an account made or restored here agreed).
    Future<void> start(String route) async {
      await recordTermsAgreement(ref.read(secureStorageProvider));
      if (!mounted) return;
      ref.read(onboardingProvider.notifier).clearError();
      context.go(route);
    }

    return Scaffold(
      backgroundColor: SnowColors.background,
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: SnowSizes.lg),
          child: Column(
            children: [
              const Spacer(flex: 2),

              // Logo / Icon
              Container(
                width: 100,
                height: 100,
                decoration: BoxDecoration(
                  color: SnowColors.primaryBg,
                  shape: BoxShape.circle,
                  border: Border.all(
                    color: SnowColors.primary.withValues(alpha: 0.3),
                    width: 2,
                  ),
                ),
                child: const Icon(
                  Icons.ac_unit_rounded,
                  size: 48,
                  color: SnowColors.primary,
                ),
              ),

              const SizedBox(height: SnowSizes.xl),

              // Title
              const Text(
                'SnowChat',
                style: TextStyle(
                  color: SnowColors.textPrimary,
                  fontSize: 32,
                  fontWeight: FontWeight.bold,
                  letterSpacing: -0.5,
                ),
              ),

              const SizedBox(height: SnowSizes.md),

              // Subtitle
              const Text(
                'End-to-end encrypted messaging',
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: SnowColors.textSecondary,
                  fontSize: 16,
                  height: 1.5,
                ),
              ),

              const Spacer(flex: 3),

              TermsAgreementLine(
                value: _agreed,
                onChanged: (v) => setState(() => _agreed = v),
              ),

              const SizedBox(height: SnowSizes.sm),

              // Create Identity button
              ElevatedButton(
                // An organisation build joins with an invite first (stage 3-2).
                onPressed: !_agreed
                    ? null
                    : () => start(activeServerProfile.isOrganisation ? '/org-enroll' : '/setup-profile'),
                child: const Text('Create New Identity'),
              ),

              const SizedBox(height: SnowSizes.md),

              // Restore button
              OutlinedButton(
                onPressed: !_agreed ? null : () => start('/restore'),
                child: const Text('Restore from Backup'),
              ),

              const SizedBox(height: SnowSizes.xxl),
            ],
          ),
        ),
      ),
    );
  }
}
