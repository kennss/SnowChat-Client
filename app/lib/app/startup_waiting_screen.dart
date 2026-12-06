/// @file        startup_waiting_screen.dart
/// @description The screen while app startup cannot read the device keychain
///              (iOS before the first unlock after a boot — BFU; SC-37). It
///              shows no content and wires nothing (no router, calls or
///              notification taps); it asks startup to run again when iOS
///              says protected data became available, and on every resume.
///              Only this state runs startup again — a normal resume never
///              does (that would repeat the login and E2EE setup).
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-01
/// @lastUpdated 2026-12-01
///
/// @functions
///  - StartupWaitingScreen: the waiting screen; onRetry on protected data / resume
///
/// Notes:
///  - The protected-data event is only a reason to read again; it is not
///    trusted as "unlocked" (isProtectedDataAvailable is false whenever the
///    device is locked, also after the first unlock).
library;

import 'dart:async';

import 'package:flutter/material.dart';

import '../shared/constants/colors.dart';

class StartupWaitingScreen extends StatefulWidget {
  const StartupWaitingScreen({
    super.key,
    required this.onRetry,
    this.protectedDataAvailable,
  });

  /// Run app startup again.
  final VoidCallback onRetry;

  /// iOS protected-data availability changes (flutter_secure_storage); null
  /// where the platform has none.
  final Stream<bool>? protectedDataAvailable;

  @override
  State<StartupWaitingScreen> createState() => _StartupWaitingScreenState();
}

class _StartupWaitingScreenState extends State<StartupWaitingScreen> {
  StreamSubscription<bool>? _protectedData;
  late final AppLifecycleListener _lifecycle;

  @override
  void initState() {
    super.initState();
    _protectedData = widget.protectedDataAvailable?.listen(
      (available) {
        if (available) _retry();
      },
      onError: (Object _) {},
    );
    _lifecycle = AppLifecycleListener(onResume: _retry);
  }

  /// Every cue reads again: a startup that still cannot read the keychain
  /// comes back to this same screen and waits for the next cue.
  void _retry() {
    if (mounted) widget.onRetry();
  }

  @override
  void dispose() {
    unawaited(_protectedData?.cancel());
    _lifecycle.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return const Scaffold(
      backgroundColor: SnowColors.background,
      body: SafeArea(
        child: Center(
          child: Padding(
            padding: EdgeInsets.symmetric(horizontal: 32),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.lock_rounded, size: 40, color: SnowColors.primary),
                SizedBox(height: 16),
                Text(
                  'Unlock your device to open SnowChat.',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: SnowColors.textPrimary,
                    fontSize: 17,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                SizedBox(height: 8),
                Text(
                  'SnowChat keeps its data locked until this device has been '
                  'unlocked once since it was turned on.',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: SnowColors.textTertiary, fontSize: 14),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
