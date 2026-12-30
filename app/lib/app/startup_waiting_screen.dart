/// @file        startup_waiting_screen.dart
/// @description The screen while app startup cannot read secure storage: iOS
///              before the first unlock after a boot (BFU; SC-37), Android when
///              its key store does not answer (F-01). It shows no content and
///              wires nothing (no router, calls or notification taps); it asks
///              startup to run again when iOS says protected data became
///              available, on every resume, and with [keyStoreFailed] also by
///              itself and by a button — nothing else would tell it.
///              Only this state runs startup again — a normal resume never
///              does (that would repeat the login and E2EE setup).
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-01
/// @lastUpdated 2026-12-30 (F-01: Android — a key store that does not answer: its own words, a button and retries by itself). Earlier 2026-12-01
///
/// @functions
///  - StartupWaitingScreen: the waiting screen; onRetry on protected data / resume / time / button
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
    this.keyStoreFailed = false,
  });

  /// The wait before the first retry by itself; doubled each time up to
  /// [maxRetryDelay].
  static const Duration firstRetryDelay = Duration(seconds: 2);
  static const Duration maxRetryDelay = Duration(minutes: 1);

  /// Android: the app runs only after the first unlock, so storage that cannot
  /// be read there is a key store that failed, not a locked phone.
  final bool keyStoreFailed;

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
  Timer? _timer;
  Duration _delay = StartupWaitingScreen.firstRetryDelay;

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
    if (widget.keyStoreFailed) _schedule();
  }

  void _schedule() {
    _timer = Timer(_delay, () {
      final next = _delay * 2;
      _delay = next > StartupWaitingScreen.maxRetryDelay ? StartupWaitingScreen.maxRetryDelay : next;
      _schedule();
      _retry();
    });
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
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: SnowColors.background,
      body: SafeArea(
        child: Center(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 32),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.lock_rounded, size: 40, color: SnowColors.primary),
                const SizedBox(height: 16),
                Text(
                  widget.keyStoreFailed
                      ? "SnowChat can't open its secure storage."
                      : 'Unlock your device to open SnowChat.',
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    color: SnowColors.textPrimary,
                    fontSize: 17,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  widget.keyStoreFailed
                      ? "This phone's key store did not answer. Nothing was deleted. SnowChat keeps trying; "
                          'if this stays, restart the phone.'
                      : 'SnowChat keeps its data locked until this device has been '
                          'unlocked once since it was turned on.',
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: SnowColors.textTertiary, fontSize: 14),
                ),
                if (widget.keyStoreFailed) ...[
                  const SizedBox(height: 24),
                  TextButton(
                    key: const Key('startup_waiting_retry'),
                    onPressed: _retry,
                    child: const Text('Try again'),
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
