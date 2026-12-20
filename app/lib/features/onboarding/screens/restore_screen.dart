/// @file        restore_screen.dart
/// @description Identity-restore screen — paste all 24 words at once or enter via text input to restore.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-03-29
/// @lastUpdated 2026-12-20 (code review F1: the decision and its wipe run on the root ProviderContainer, not this
///              screen's ref — the wipe's error screen disposes this screen, and its Try again (with the restore's
///              continuation) must still work). Earlier the same day (account-switch isolation §4.3: the words are compared with this phone's account before
///              anything is written — checkAccountSwitch; another account's data is erased first (asked when there is
///              data, Cancel changes nothing) and the restore continues in the restarted app).
///              Earlier 2026-12-19 (device test P4, review round 7: in a provider container restarted for the restored account
///              the screen continues the restore by itself (OnboardingNotifier.resumeRestore) and goes on as after the
///              words; a restore that restarts the container does nothing more here — OnboardingState.restarting).
///              Earlier 2026-12-11 (QA-28: the phrase field turns autocorrect and suggestions off and uses the
///              visible-password keyboard — Gboard turned a right word into another one and a correct phrase
///              failed as "Invalid mnemonic"; a word that is not a recovery-phrase word is marked in the preview
///              and named before anything is sent, and a checksum failure says to check the order).
///              Earlier 2026-12-09 (on an organisation build an account the server does not know goes to /org-enroll —
///              stage 3-2). Earlier 2026-12-08 (text fields ask the keyboard not to learn what is typed — enableIMEPersonalizedLearning: false, W-16). Earlier 2026-11-22 (asks PasscodeStore whether a passcode is set). Earlier 2026-05-11 (Removed per-screen ScreenProtector wiring — now
///              applied app-wide in main.dart. Earlier 2026-04-26 header +
///              inline English translation.)
///
/// @functions
///  - RestoreScreen: identity-restore ConsumerStatefulWidget
///  - _RestoreScreenState._phraseProblem(): what is wrong with the words before they are tried (null: nothing)
///  - _RestoreScreenState._restore(): the words checked, the account-switch decision (§4.3), then the restore
///  - _RestoreScreenState._resume(): review 7 — the restore handed over by a restart for its account continues
///  - _RestoreScreenState._afterRestore(stopwatch): where the restore goes on (setup-profile, org-enroll, or /chat)
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../../shared/constants/colors.dart';
import '../../../shared/constants/sizes.dart';
import '../../../shared/widgets/loading_overlay.dart';
import '../../../shared/widgets/toast.dart';
import '../../../app/providers.dart';
import '../../../core/config/server_profile.dart';
import '../../../core/crypto/key_derivation.dart';
import '../onboarding_provider.dart';
import '../../../app/account_switch.dart';
import '../../../app/app_reset.dart' show OnboardingResumeKind;

class RestoreScreen extends ConsumerStatefulWidget {
  const RestoreScreen({super.key});

  @override
  ConsumerState<RestoreScreen> createState() => _RestoreScreenState();
}

class _RestoreScreenState extends ConsumerState<RestoreScreen> {
  final _controller = TextEditingController();
  List<String> _words = [];
  String? _validationError;

  /// The account-switch decision is reading the phone (§4.3).
  bool _checking = false;

  bool get _isValidWordCount =>
      _words.length == 12 || _words.length == 24;

  // Screen capture protection (audit P1 A-7) is applied app-wide in main.dart
  // — no per-screen wiring needed here.

  @override
  void initState() {
    super.initState();
    // Review round 7: a container restarted for the restored account
    // continues the restore that restarted it.
    if (ref.read(onboardingResumeProvider)?.kind == OnboardingResumeKind.restore) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) unawaited(_resume());
      });
    }
  }

  Future<void> _resume() async {
    final sw = Stopwatch()..start();
    await ref.read(onboardingProvider.notifier).resumeRestore();
    if (!mounted) return;
    await _afterRestore(sw);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _parseWords(String text) {
    final words = text
        .trim()
        .split(RegExp(r'[\s,\n]+'))
        .where((w) => w.isNotEmpty)
        .map((w) => w.toLowerCase())
        .toList();
    setState(() {
      _words = words;
      _validationError = null;
    });
  }

  Future<void> _pasteFromClipboard() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    if (data?.text != null && data!.text!.isNotEmpty) {
      _controller.text = data.text!;
      _parseWords(data.text!);
    } else {
      if (mounted) {
        SnowToast.show(context, message: 'Clipboard is empty', type: ToastType.warning);
      }
    }
  }

  /// What is wrong with [_words] before they are tried, or null. Names the
  /// words that are not recovery-phrase words (a typo, a keyboard's
  /// correction); when every word is one, a failed checksum means a word is
  /// wrong or out of order.
  String? _phraseProblem() {
    if (_words.length != 12 && _words.length != 24) {
      return 'Please enter 12 or 24 words (currently ${_words.length})';
    }
    final unknown = [
      for (var i = 0; i < _words.length; i++)
        if (!KeyDerivation.isPhraseWord(_words[i])) i + 1,
    ];
    if (unknown.isNotEmpty) {
      return unknown.length == 1
          ? 'Word ${unknown.single} is not a recovery-phrase word. Check its spelling.'
          : 'Words ${unknown.join(', ')} are not recovery-phrase words. Check their spelling.';
    }
    if (!KeyDerivation.isValidMnemonic(_words)) {
      return 'These words are not a recovery phrase. Check that each word is right and in order.';
    }
    return null;
  }

  Future<void> _restore() async {
    final problem = _phraseProblem();
    if (problem != null) {
      setState(() => _validationError = problem);
      return;
    }

    // Account-switch isolation §4.3: before anything is written (the session
    // store, the restore mark, the identity), compare the account these words
    // restore with the account this phone's data belongs to. Another account's
    // data is erased first — asked when there is data to lose — and the
    // restore goes on in the restarted app. Cancel changes nothing.
    setState(() => _checking = true);
    final AccountGateOutcome outcome;
    try {
      outcome = await checkAccountSwitch(
        // The root container: the wipe's Try again outlives this screen.
        ProviderScope.containerOf(context, listen: false),
        intent: AccountSwitchIntent.restore,
        phrase: _words,
        confirm: () async {
          // The question stands alone: no spinner under it. The wipe that
          // follows "Erase and continue" shows the spinner again.
          setState(() => _checking = false);
          final erase = await showAccountSwitchConfirm(context);
          if (erase && mounted) setState(() => _checking = true);
          return erase;
        },
      );
    } catch (e) {
      debugPrint('[Restore] account decision failed (${e.runtimeType})');
      if (mounted) {
        setState(() => _checking = false);
        SnowToast.show(context,
            message: "This phone's data could not be read. Try again.", type: ToastType.error);
      }
      return;
    }
    if (!mounted) return;
    setState(() => _checking = false);
    if (outcome != AccountGateOutcome.proceed) return;

    final notifier = ref.read(onboardingProvider.notifier);
    final restoreSw = Stopwatch()..start();
    debugPrint('[Perf] ▶️ restore button pressed');
    await notifier.restoreIdentity(_words);
    debugPrint('[Perf] ▶️ restoreIdentity returned at '
        '${restoreSw.elapsedMilliseconds}ms');
    if (!mounted) return;
    await _afterRestore(restoreSw);
  }

  /// Where the restore goes on once its login step returned — the words'
  /// restore or the one a restart handed over. Nothing when the container
  /// restarts for the restored account (review round 7: it goes on there).
  Future<void> _afterRestore(Stopwatch restoreSw) async {
    final notifier = ref.read(onboardingProvider.notifier);
    final state = ref.read(onboardingProvider);
    if (state.restarting) return;
    if (state.error != null) {
      if (mounted) {
        SnowToast.show(context, message: state.error!, type: ToastType.error);
      }
    } else {
      if (state.isNewUserFromRestore) {
        // New user via restore — needs nickname setup
        if (mounted) {
          debugPrint('[Perf] ▶️ go /setup-profile (new user) at '
              '${restoreSw.elapsedMilliseconds}ms');
          // An account this organisation's server does not know joins it
          // with an invite first (stage 3-2).
          context.go(activeServerProfile.isOrganisation
              ? '/org-enroll?restore=true'
              : '/setup-profile?restore=true');
        }
      } else {
        // Phase 8.7 round 5: existing user on the server, but the local
        // device has no PIN yet (this restore is on a fresh install).
        // Force the setup-profile screen instead of /chat — otherwise the
        // user reaches the main app with no PIN lock at all and every
        // subsequent process restart bypasses the lock screen.
        final pinSw = Stopwatch()..start();
        final hasPin = await ref.read(passcodeStoreProvider).has();
        debugPrint('[Perf] ▶️ passcode has: '
            '${pinSw.elapsedMilliseconds}ms');
        if (!mounted) return;
        if (!hasPin) {
          debugPrint('[Perf] ▶️ go /setup-profile (existing user, no PIN) at '
              '${restoreSw.elapsedMilliseconds}ms');
          context.go('/setup-profile?restore=true');
        } else {
          notifier.completeVerification();
          debugPrint('[Perf] ▶️ go /chat at ${restoreSw.elapsedMilliseconds}ms');
          context.go('/chat');
        }
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(onboardingProvider);

    return Scaffold(
      backgroundColor: SnowColors.background,
      appBar: AppBar(
        leading: IconButton(
          icon: const Icon(Icons.arrow_back_rounded),
          onPressed: () => context.go('/welcome'),
        ),
        title: const Text('Restore Identity'),
      ),
      body: LoadingOverlay(
        isLoading: state.isLoading || _checking,
        message: 'Restoring identity...',
        child: SafeArea(
          child: Column(
            children: [
              Expanded(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.all(SnowSizes.lg),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        'Enter your recovery phrase',
                        style: TextStyle(
                          color: SnowColors.textPrimary,
                          fontSize: 20,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: SnowSizes.sm),
                      const Text(
                        'Paste or type your 12 or 24 words separated by spaces.',
                        style: TextStyle(
                          color: SnowColors.textTertiary,
                          fontSize: 14,
                        ),
                      ),
                      const SizedBox(height: SnowSizes.lg),

                      // Paste button
                      SizedBox(
                        width: double.infinity,
                        child: OutlinedButton.icon(
                          onPressed: _pasteFromClipboard,
                          icon: const Icon(Icons.paste_rounded, size: 20),
                          label: const Text('Paste from Clipboard'),
                          style: OutlinedButton.styleFrom(
                            foregroundColor: SnowColors.primary,
                            side: BorderSide(
                              color: SnowColors.primary.withValues(alpha: 0.5),
                            ),
                            padding: const EdgeInsets.symmetric(vertical: 14),
                          ),
                        ),
                      ),

                      const SizedBox(height: SnowSizes.lg),

                      // Single text area for all 24 words
                      TextField(
                        key: const ValueKey('restore-phrase'),
                        enableIMEPersonalizedLearning: false,
                        // QA-28: no keyboard correction — it turned a right
                        // word into another (Gboard: a 7-letter word gained a
                        // letter) and a correct phrase failed. The visible-
                        // password type is what Gboard honours on Android.
                        autocorrect: false,
                        enableSuggestions: false,
                        keyboardType: TextInputType.visiblePassword,
                        textCapitalization: TextCapitalization.none,
                        controller: _controller,
                        onChanged: _parseWords,
                        maxLines: 6,
                        style: const TextStyle(
                          color: SnowColors.textPrimary,
                          fontSize: 16,
                          height: 1.8,
                          fontFamily: 'monospace',
                        ),
                        decoration: InputDecoration(
                          hintText: 'fortune knee forum web interest cry sausage basket orient broken fork jacket...',
                          hintStyle: TextStyle(
                            color: SnowColors.textTertiary.withValues(alpha: 0.3),
                            fontSize: 14,
                          ),
                          filled: true,
                          fillColor: SnowColors.surfaceVariant,
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(16),
                            borderSide: BorderSide.none,
                          ),
                          focusedBorder: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(16),
                            borderSide: const BorderSide(
                              color: SnowColors.primary,
                              width: 1.5,
                            ),
                          ),
                          contentPadding: const EdgeInsets.all(16),
                        ),
                      ),

                      const SizedBox(height: SnowSizes.md),

                      // Word count indicator
                      Row(
                        children: [
                          Icon(
                            _isValidWordCount
                                ? Icons.check_circle_rounded
                                : Icons.info_outline_rounded,
                            size: 16,
                            color: _isValidWordCount
                                ? SnowColors.primary
                                : SnowColors.textTertiary,
                          ),
                          const SizedBox(width: 6),
                          Text(
                            '${_words.length} words${_isValidWordCount ? ' ✓' : ' (12 or 24)'}',
                            style: TextStyle(
                              color: _isValidWordCount
                                  ? SnowColors.primary
                                  : SnowColors.textTertiary,
                              fontSize: 13,
                              fontWeight: _isValidWordCount
                                  ? FontWeight.w600
                                  : FontWeight.normal,
                            ),
                          ),
                        ],
                      ),

                      // Parsed words preview
                      if (_words.isNotEmpty) ...[
                        const SizedBox(height: SnowSizes.md),
                        Wrap(
                          spacing: 6,
                          runSpacing: 6,
                          children: _words.asMap().entries.map((e) {
                            final maxWords = _words.length <= 12 ? 12 : 24;
                            // A word past the count or not a phrase word.
                            final bad = e.key >= maxWords ||
                                !KeyDerivation.isPhraseWord(e.value);
                            return Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10, vertical: 6,
                              ),
                              decoration: BoxDecoration(
                                color: SnowColors.surface,
                                borderRadius: BorderRadius.circular(8),
                                border: Border.all(
                                  color: !bad
                                      ? SnowColors.primary.withValues(alpha: 0.2)
                                      : SnowColors.error.withValues(alpha: 0.3),
                                ),
                              ),
                              child: Text(
                                '${e.key + 1}. ${e.value}',
                                style: TextStyle(
                                  color: !bad
                                      ? SnowColors.textPrimary
                                      : SnowColors.error,
                                  fontSize: 12,
                                  fontFamily: 'monospace',
                                ),
                              ),
                            );
                          }).toList(),
                        ),
                      ],

                      // Validation error
                      if (_validationError != null) ...[
                        const SizedBox(height: SnowSizes.md),
                        Text(
                          _validationError!,
                          style: const TextStyle(
                            color: SnowColors.error,
                            fontSize: 13,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),

              // Restore button
              Padding(
                padding: const EdgeInsets.all(SnowSizes.lg),
                child: SizedBox(
                  width: double.infinity,
                  child: ElevatedButton(
                    onPressed: _isValidWordCount && !_checking ? _restore : null,
                    style: ElevatedButton.styleFrom(
                      backgroundColor: _isValidWordCount
                          ? SnowColors.primary
                          : SnowColors.surfaceLight,
                      foregroundColor: _isValidWordCount
                          ? SnowColors.background
                          : SnowColors.textTertiary,
                      padding: const EdgeInsets.symmetric(vertical: 16),
                    ),
                    child: const Text(
                      'Restore',
                      style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
