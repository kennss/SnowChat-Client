/// @file        backup_screen.dart
/// @description Recovery-phrase view screen (settings) — the app passcode is asked first
///              (PasscodeStore.check: the same store and wait policy as the lock screen), then
///              tap-to-reveal. Leaving the app locks the screen again and drops the words.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-03-29
/// @lastUpdated 2026-12-14 (DR-12, security delta review 2026-12-13: leaving the app while the passcode is being checked
///              (about half a second of Argon2id) or the words are being read drops that check and that read — before,
///              the lock found the screen not open yet and did nothing, and the check then opened it in the
///              background). Earlier 2026-12-11 (QA-22: the gate checks the app passcode — it let anyone through before;
///              no biometrics for this screen; going to the background forgets the words and locks
///              again). Earlier 2026-12-08 (copies go through SecureClipboard — marked sensitive, a recovery phrase cleared after 2 minutes, W-18). Earlier 2026-05-11 (Removed per-screen ScreenProtector wiring — now
///              applied app-wide in main.dart. Earlier 2026-04-26 header +
///              inline English translation.)
///
/// @functions
///  - BackupScreen: ConsumerStatefulWidget that shows the recovery phrase from settings
///  - _BackupScreenState._checkPasscode(): verify the app passcode, then read the phrase
///  - _BackupScreenState._lock(): forget the words and ask for the passcode again; a check or read in flight
///    is dropped (DR-12, _epoch)
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../../app/providers.dart';
import '../../../core/privacy/secure_clipboard.dart';
import '../../../core/security/passcode.dart';
import '../../../shared/constants/colors.dart';
import '../../../shared/constants/sizes.dart';
import '../../../features/onboarding/widgets/phrase_grid.dart';
import '../../../features/onboarding/widgets/passcode_input.dart';

class BackupScreen extends ConsumerStatefulWidget {
  const BackupScreen({super.key});

  @override
  ConsumerState<BackupScreen> createState() => _BackupScreenState();
}

class _BackupScreenState extends ConsumerState<BackupScreen>
    with WidgetsBindingObserver {
  bool _revealed = false;
  bool _authenticated = false;
  List<String>? _mnemonic;
  bool _isLoadingMnemonic = false;

  /// The passcode entry. Only the app passcode opens this screen: the phrase
  /// is the whole account, and a biometric match only shows that the owner's
  /// finger or face was near the phone (asleep, forced) — the same rule as
  /// Change Passcode, which asks for the current passcode only.
  final _passcode = TextEditingController();
  PasscodeKind _kind = PasscodeKind.numeric;
  bool _checking = false;
  String? _error;

  /// DR-12: moves on every lock. A passcode check or a read of the words that
  /// began before the lock answers nothing after it.
  int _epoch = 0;

  // Screen capture protection (audit P1 A-7) is applied app-wide in main.dart
  // — no per-screen wiring needed here.

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    ref.read(passcodeStoreProvider).kind().then((kind) {
      if (mounted && kind != null) setState(() => _kind = kind);
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _passcode.dispose();
    _mnemonic = null;
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Leaving the app (switcher, home, screen off) locks this screen again:
    // the words are not kept while someone else may pick the phone up.
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden) {
      _lock();
    }
  }

  /// Forget the words and ask for the passcode again. A check or a read still
  /// running is dropped (DR-12): it answers into the screen as it was.
  void _lock() {
    _epoch++;
    if (!mounted) return;
    if (!_authenticated && !_checking && !_isLoadingMnemonic && _mnemonic == null) return;
    setState(() {
      _checking = false;
      _authenticated = false;
      _revealed = false;
      _mnemonic = null;
      _isLoadingMnemonic = false;
    });
  }

  /// Check the passcode with the lock screen's store: a wrong entry counts
  /// toward the same waits, and nothing is checked while a wait runs.
  Future<void> _checkPasscode() async {
    if (_passcode.text.isEmpty || _checking) return;
    final epoch = _epoch;
    setState(() => _checking = true);
    final result = await ref.read(passcodeStoreProvider).check(_passcode.text);
    if (!mounted) return;
    _passcode.clear();
    // DR-12: the app was left while the passcode was checked — nothing opens.
    if (epoch != _epoch) return;
    switch (result) {
      case PasscodeAccepted():
        setState(() {
          _checking = false;
          _error = null;
          _authenticated = true;
        });
        await _loadMnemonic();
      case PasscodeRejected(:final wait, :final attemptsLeft):
        setState(() {
          _checking = false;
          _error = wait > Duration.zero
              ? 'Too many attempts. Try again in ${_waitText(wait)}.'
              : 'Wrong passcode. $attemptsLeft '
                  '${attemptsLeft == 1 ? 'attempt' : 'attempts'} left.';
        });
      case PasscodeLockedOut(:final wait):
        setState(() {
          _checking = false;
          _error = 'Too many attempts. Try again in ${_waitText(wait)}.';
        });
    }
  }

  static String _waitText(Duration wait) => wait.inSeconds >= 60
      ? '${(wait.inSeconds / 60).ceil()} min'
      : '${wait.inSeconds} s';

  Future<void> _loadMnemonic() async {
    final epoch = _epoch;
    setState(() => _isLoadingMnemonic = true);
    try {
      final identityManager = ref.read(identityManagerProvider);
      final words = await identityManager.getMnemonic();
      // DR-12: locked while the words were read — they are not kept.
      if (epoch != _epoch) return;
      if (mounted) {
        setState(() {
          _mnemonic = words;
          _isLoadingMnemonic = false;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() => _isLoadingMnemonic = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: SnowColors.background,
      appBar: AppBar(
        leading: IconButton(
          icon: const Icon(Icons.arrow_back_rounded),
          onPressed: () => context.pop(),
        ),
        title: const Text('Recovery Phrase'),
      ),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(SnowSizes.lg),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Warning
              Container(
                padding: const EdgeInsets.all(SnowSizes.md),
                decoration: BoxDecoration(
                  color: SnowColors.error.withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: SnowColors.error.withValues(alpha: 0.3),
                  ),
                ),
                child: const Row(
                  children: [
                    Icon(Icons.security_rounded,
                        color: SnowColors.error, size: 24),
                    SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        'Never share your recovery phrase with anyone.\n'
                        'SnowChat will never ask for it.',
                        style: TextStyle(
                          color: SnowColors.error,
                          fontSize: 13,
                          height: 1.4,
                        ),
                      ),
                    ),
                  ],
                ),
              ),

              const SizedBox(height: SnowSizes.xl),

              if (!_authenticated) ...[
                // Auth gate
                Center(
                  child: Column(
                    children: [
                      const Icon(
                        Icons.lock_rounded,
                        size: 48,
                        color: SnowColors.textTertiary,
                      ),
                      const SizedBox(height: SnowSizes.md),
                      const Text(
                        'Enter your passcode to view your recovery phrase',
                        style: TextStyle(
                          color: SnowColors.textSecondary,
                          fontSize: 14,
                        ),
                        textAlign: TextAlign.center,
                      ),
                      const SizedBox(height: SnowSizes.lg),
                      TextField(
                        key: const ValueKey('backup-passcode'),
                        enableIMEPersonalizedLearning: false,
                        controller: _passcode,
                        autofocus: true,
                        onChanged: (_) => setState(() {}),
                        onSubmitted: (_) => _checkPasscode(),
                        obscureText: true,
                        autocorrect: false,
                        enableSuggestions: false,
                        maxLength: _kind.maxLength,
                        keyboardType: passcodeKeyboard(_kind),
                        inputFormatters: passcodeFormatters(_kind),
                        style: const TextStyle(
                          color: SnowColors.textPrimary,
                          fontSize: 18,
                        ),
                        decoration: InputDecoration(
                          hintText: 'Passcode',
                          hintStyle:
                              const TextStyle(color: SnowColors.textTertiary),
                          errorText: _error,
                          errorMaxLines: 2,
                          filled: true,
                          fillColor: SnowColors.surfaceVariant,
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(12),
                            borderSide: BorderSide.none,
                          ),
                        ),
                      ),
                      const SizedBox(height: SnowSizes.md),
                      ElevatedButton.icon(
                        onPressed: _checking || _passcode.text.isEmpty
                            ? null
                            : _checkPasscode,
                        icon: const Icon(Icons.lock_open_rounded),
                        label: const Text('Show recovery phrase'),
                        style: ElevatedButton.styleFrom(
                          minimumSize: const Size(200, 48),
                        ),
                      ),
                    ],
                  ),
                ),
              ] else ...[
                // Phrase display
                if (!_revealed)
                  GestureDetector(
                    onTap: () => setState(() => _revealed = true),
                    child: Container(
                      width: double.infinity,
                      padding: const EdgeInsets.symmetric(vertical: 60),
                      decoration: BoxDecoration(
                        color: SnowColors.surfaceVariant,
                        borderRadius: BorderRadius.circular(16),
                      ),
                      child: const Column(
                        children: [
                          Icon(Icons.visibility_rounded,
                              color: SnowColors.primary, size: 32),
                          SizedBox(height: 12),
                          Text(
                            'Tap to reveal',
                            style: TextStyle(
                              color: SnowColors.textSecondary,
                              fontSize: 14,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),

                if (_revealed)
                  _isLoadingMnemonic
                      ? const Center(child: CircularProgressIndicator())
                      : _mnemonic != null
                          ? Column(
                              children: [
                                PhraseGrid(words: _mnemonic!),
                                const SizedBox(height: SnowSizes.lg),
                                SizedBox(
                                  width: double.infinity,
                                  child: OutlinedButton.icon(
                                    onPressed: () async {
                                      final phrase = _mnemonic!.join(' ');
                                      final copied = await SecureClipboard.copy(
                                        phrase,
                                        sensitive: true,
                                        lifetime: SecureClipboard
                                            .recoveryPhraseLifetime,
                                      );
                                      if (!context.mounted) return;
                                      ScaffoldMessenger.of(context).showSnackBar(
                                        SnackBar(
                                          content: Text(copied
                                              ? 'Recovery phrase copied — it is '
                                                  'cleared from the clipboard in '
                                                  '2 minutes'
                                              : 'Could not copy the recovery '
                                                  'phrase'),
                                          duration: const Duration(seconds: 3),
                                        ),
                                      );
                                    },
                                    icon: const Icon(Icons.copy_rounded,
                                        size: 18),
                                    label: const Text('Copy to Clipboard'),
                                    style: OutlinedButton.styleFrom(
                                      foregroundColor: SnowColors.textSecondary,
                                      side: const BorderSide(
                                          color: SnowColors.surfaceLight),
                                      padding: const EdgeInsets.symmetric(
                                          vertical: 14),
                                    ),
                                  ),
                                ),
                              ],
                            )
                          : const Center(
                              child: Text(
                                'No recovery phrase found',
                                style: TextStyle(
                                  color: SnowColors.textTertiary,
                                  fontSize: 14,
                                ),
                              ),
                            ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
