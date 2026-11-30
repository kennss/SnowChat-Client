/// @file        update_required_gate.dart
/// @description Covers the whole app with an "update required" screen once the server has
///              refused this build (client_build.dart: 426 CLIENT_UPGRADE_REQUIRED or the socket
///              error of the same name). Nothing is deleted — the account, keys and chats stay,
///              and the updated app opens where this one stopped.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-11-30
/// @lastUpdated 2026-11-30
///
/// @functions
///  - UpdateRequiredGate: MaterialApp.builder wrapper; shows UpdateRequiredScreen above the app
///  - UpdateRequiredScreen: the message and a button to the download page
///
/// Notes:
///  - Above AppLockGate: the screen shows no chat content, and an app the server refuses cannot be
///    used either way.
library;

import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../core/network/client_build.dart';
import '../shared/constants/colors.dart';

class UpdateRequiredGate extends StatelessWidget {
  const UpdateRequiredGate({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<int?>(
      valueListenable: clientUpgradeRequired,
      builder: (context, minBuild, _) => Stack(
        children: [
          child,
          if (minBuild != null)
            Positioned.fill(child: UpdateRequiredScreen(minBuild: minBuild)),
        ],
      ),
    );
  }
}

class UpdateRequiredScreen extends StatelessWidget {
  const UpdateRequiredScreen({super.key, required this.minBuild});

  /// The minimum build the server named; 0 when it did not say.
  final int minBuild;

  Future<void> _openDownloadPage() async {
    try {
      await launchUrl(downloadPageUri(), mode: LaunchMode.externalApplication);
    } catch (e) {
      debugPrint('[UpdateRequired] could not open the download page: ${e.runtimeType}');
    }
  }

  @override
  Widget build(BuildContext context) {
    final which = minBuild > 0 ? 'build $minBuild or later' : 'the latest version';
    return Material(
      color: SnowColors.background,
      child: SafeArea(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 32),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Icon(Icons.system_update, size: 56, color: SnowColors.primary),
              const SizedBox(height: 24),
              const Text(
                'Update SnowChat',
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: SnowColors.textPrimary,
                  fontSize: 22,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 12),
              Text(
                'This version is no longer supported by the server. '
                'Install $which to keep using SnowChat — your account, '
                'keys and chats stay on this phone and carry over.',
                textAlign: TextAlign.center,
                style: const TextStyle(color: SnowColors.textSecondary, fontSize: 15, height: 1.5),
              ),
              const SizedBox(height: 32),
              ElevatedButton(
                onPressed: _openDownloadPage,
                style: ElevatedButton.styleFrom(
                  backgroundColor: SnowColors.primary,
                  foregroundColor: SnowColors.bubbleOutText,
                  padding: const EdgeInsets.symmetric(vertical: 14),
                ),
                child: const Text('Get the update'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
