/// @file        account_suspended_gate.dart
/// @description Covers the whole app while the organisation has suspended this account (design 2026-12-08 §6.5,
///              stage 3-3; account_suspension.dart). Nothing is deleted — the account, keys and chats stay on this
///              phone; "Try again" logs in once more and, if the organisation resumed the account, the app opens where
///              it stopped.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-09
/// @lastUpdated 2026-12-09
///
/// @functions
///  - AccountSuspendedGate: MaterialApp.builder wrapper; shows AccountSuspendedScreen above the app
///  - AccountSuspendedScreen: the message and "Try again"
///
/// Notes:
///  - Above AppLockGate, below UpdateRequiredGate: the screen shows no chat content.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/network/account_suspension.dart';
import '../shared/constants/colors.dart';
import 'providers.dart';

class AccountSuspendedGate extends StatelessWidget {
  const AccountSuspendedGate({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<bool>(
      valueListenable: accountSuspended,
      builder: (context, suspended, _) => Stack(
        children: [
          child,
          if (suspended) const Positioned.fill(child: AccountSuspendedScreen()),
        ],
      ),
    );
  }
}

class AccountSuspendedScreen extends ConsumerStatefulWidget {
  const AccountSuspendedScreen({super.key});

  @override
  ConsumerState<AccountSuspendedScreen> createState() => _AccountSuspendedScreenState();
}

class _AccountSuspendedScreenState extends ConsumerState<AccountSuspendedScreen> {
  bool _busy = false;
  String? _note;

  Future<void> _tryAgain() async {
    setState(() {
      _busy = true;
      _note = null;
    });
    try {
      final snapshot = await ref.read(authServiceProvider).authenticate();
      await ref.read(tokenManagerProvider).setFromLogin(snapshot);
      accountSuspended.value = false;
    } on AccountSuspended {
      if (mounted) setState(() => _note = 'The account is still suspended.');
    } catch (e) {
      debugPrint('[AccountSuspended] retry failed: ${e.runtimeType}');
      if (mounted) setState(() => _note = 'The server could not be reached. Try again later.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final note = _note;
    return Material(
      color: SnowColors.background,
      child: SafeArea(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 32),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Icon(Icons.block_rounded, size: 56, color: SnowColors.error),
              const SizedBox(height: 24),
              const Text(
                'Account suspended',
                textAlign: TextAlign.center,
                style: TextStyle(color: SnowColors.textPrimary, fontSize: 22, fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 12),
              const Text(
                'Your organisation has suspended this account. Contact your administrator. '
                'Your chats stay on this phone; if the account is resumed, SnowChat opens where you left it.',
                textAlign: TextAlign.center,
                style: TextStyle(color: SnowColors.textSecondary, fontSize: 15, height: 1.5),
              ),
              if (note != null) ...[
                const SizedBox(height: 16),
                Text(note,
                    textAlign: TextAlign.center,
                    style: const TextStyle(color: SnowColors.textSecondary, fontSize: 14)),
              ],
              const SizedBox(height: 32),
              ElevatedButton(
                key: const Key('suspended_try_again'),
                onPressed: _busy ? null : _tryAgain,
                style: ElevatedButton.styleFrom(
                  backgroundColor: SnowColors.primary,
                  foregroundColor: SnowColors.bubbleOutText,
                  padding: const EdgeInsets.symmetric(vertical: 14),
                ),
                child: const Text('Try again'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
