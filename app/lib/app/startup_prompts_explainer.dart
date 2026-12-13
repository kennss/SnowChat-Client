/// @file        startup_prompts_explainer.dart
/// @description QA-1: before the first notification and microphone prompts, a short word on why — shown once, by the
///              main screen, to an install that has an account but never asked (core/permissions/
///              microphone_permission.dart). The microphone is still asked up front, not at the first call: a call
///              answered from the lock screen cannot show a prompt (core/call/CLAUDE.md).
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-11
/// @lastUpdated 2026-12-11
///
/// @functions
///  - allowStartupPromptsFromShell(): allow the prompts — at once, or after the explanation
///  - showStartupPromptsExplainer(): the explanation dialog
library;

import 'package:flutter/material.dart';

import '../core/permissions/microphone_permission.dart';
import '../shared/constants/colors.dart';

/// Allow the start prompts: at once when this install asked them before,
/// otherwise after [showStartupPromptsExplainer]. Does nothing once allowed.
Future<void> allowStartupPromptsFromShell(BuildContext context) async {
  if (startupPromptsAllowed) return;
  if (await startupPromptsAsked()) {
    allowStartupPrompts();
    return;
  }
  if (!context.mounted) return;
  await showStartupPromptsExplainer(context);
  allowStartupPrompts();
}

/// The explanation; closes with "Continue" only.
Future<void> showStartupPromptsExplainer(BuildContext context) => showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        backgroundColor: SnowColors.surface,
        title: const Text(
          'Two permissions',
          style: TextStyle(color: SnowColors.textPrimary),
        ),
        content: const Text(
          'SnowChat will ask for:\n\n'
          '• Notifications — so you hear about messages and calls.\n\n'
          '• Microphone — for calls and voice messages. It is asked now so a call '
          'can be answered even from the lock screen.',
          style: TextStyle(color: SnowColors.textSecondary, height: 1.4),
        ),
        actions: [
          TextButton(
            key: const Key('startup_prompts_continue'),
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('Continue'),
          ),
        ],
      ),
    );
