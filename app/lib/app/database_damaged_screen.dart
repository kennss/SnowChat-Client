/// @file        database_damaged_screen.dart
/// @description The screen of a start whose message database does not open (its first page is damaged, or its key is
///              gone; encrypted_database.dart DatabaseDamagedException). Nothing was changed yet. The user tries again, or
///              starts with an empty message store: the damaged one is then set aside under a name of its own and
///              kept on the phone until the account is removed. Nothing of the account is shown and nothing is wired.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-30
/// @lastUpdated 2026-12-30
///
/// @functions
///  - DatabaseDamagedScreen(onRetry, onStartEmpty): the message and the two ways on; starting empty asks first
library;

import 'package:flutter/material.dart';

import '../core/errors/device_failure.dart';
import '../shared/constants/colors.dart';

class DatabaseDamagedScreen extends StatefulWidget {
  const DatabaseDamagedScreen({super.key, required this.onRetry, required this.onStartEmpty});

  /// Run app startup again.
  final VoidCallback onRetry;

  /// Set the damaged database aside and run app startup again.
  final Future<void> Function() onStartEmpty;

  @override
  State<DatabaseDamagedScreen> createState() => _DatabaseDamagedScreenState();
}

class _DatabaseDamagedScreenState extends State<DatabaseDamagedScreen> {
  bool _busy = false;
  bool _failed = false;

  Future<void> _startEmpty() async {
    final go = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: SnowColors.surface,
        title: const Text('Start with no messages?', style: TextStyle(color: SnowColors.textPrimary)),
        content: const Text(
          'Your account and recovery phrase stay. The messages, chats and groups kept on this phone will not be '
          'shown any more.',
          style: TextStyle(color: SnowColors.textSecondary, height: 1.4),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(context).pop(false), child: const Text('Cancel')),
          TextButton(
            key: const Key('database_damaged_confirm'),
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Start empty', style: TextStyle(color: SnowColors.error)),
          ),
        ],
      ),
    );
    if (go != true || !mounted) return;
    setState(() {
      _busy = true;
      _failed = false;
    });
    try {
      await widget.onStartEmpty();
    } catch (e) {
      debugPrint('[DatabaseDamaged] not set aside: ${errorLabel(e)}');
      if (mounted) setState(() => _failed = true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: SnowColors.background,
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 48),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Icon(Icons.error_outline_rounded, size: 56, color: SnowColors.error),
                const SizedBox(height: 24),
                const Text(
                  "SnowChat can't open the messages on this phone.",
                  key: Key('database_damaged_text'),
                  textAlign: TextAlign.center,
                  style: TextStyle(color: SnowColors.textPrimary, fontSize: 20, fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 12),
                const Text(
                  'The message store is damaged. Nothing was deleted, and your account is still here. Restart the '
                  'phone and try again. If it stays like this, you can start with an empty message store; the '
                  'damaged one is kept on this phone.',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: SnowColors.textSecondary, fontSize: 14, height: 1.4),
                ),
                const SizedBox(height: 32),
                ElevatedButton(
                  key: const Key('database_damaged_retry'),
                  onPressed: _busy ? null : widget.onRetry,
                  style: ElevatedButton.styleFrom(
                    backgroundColor: SnowColors.primary,
                    foregroundColor: SnowColors.bubbleOutText,
                    padding: const EdgeInsets.symmetric(vertical: 14),
                  ),
                  child: const Text('Try again'),
                ),
                const SizedBox(height: 8),
                TextButton(
                  key: const Key('database_damaged_start_empty'),
                  onPressed: _busy ? null : _startEmpty,
                  child: const Text('Start with no messages', style: TextStyle(color: SnowColors.error)),
                ),
                if (_failed) ...[
                  const SizedBox(height: 16),
                  const Text(
                    'That did not work. Check that the phone has free space, then try again.',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: SnowColors.error, fontSize: 14),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
