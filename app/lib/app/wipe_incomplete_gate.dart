/// @file        wipe_incomplete_gate.dart
/// @description The screen of an account wipe that did not finish (design
///              Documentation/TO-DO/2026-12-19-account-switch-isolation-design.md §4.4, WipeIncomplete): "SnowChat could not
///              finish erasing this phone's data." and Try again — which runs the wipe again. There is no way back to the
///              account that was being erased (its identity may be gone already). The marker stays, so closing and
///              opening the app finishes the wipe too. Shown over everything, the app lock included (the wipe removed
///              the passcode — a lock here could not be opened).
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-20
/// @lastUpdated 2026-12-20 (code re-review R2-2: a retry's onLeave runs when the retry itself is dropped —
///              accountWipeIncomplete cleared, or replaced by another wipe's retry with a different onLeave — no longer
///              when the screen's widget is disposed: a root restart rebuilds the screen, and the restore's words must
///              survive it for Try again). Earlier the same day (code review F1: the retry is a WipeRetry — Try again plus onLeave, which runs when the
///              screen goes away so the caller drops what it kept for the retry, such as a restore's words)
///
/// @functions
///  - WipeRetry: Try again (run) and what to drop when the screen goes away (onLeave)
///  - accountWipeIncomplete: process-wide — the retry of a live wipe that failed, or null; dropping a retry runs its
///    onLeave (WipeRetryNotifier)
///  - WipeRetryNotifier: the notifier type of accountWipeIncomplete
///  - WipeIncompleteGate: MaterialApp.builder wrapper; shows WipeIncompleteScreen instead of the app while set
///  - WipeIncompleteScreen(onRetry): the message and Try again (busy while it runs)
///
/// Notes:
///  - Nothing of the account is shown: the text names no one.
///  - The screen replaces the app's navigator (it does not cover it): every screen under it is disposed. Try again
///    therefore runs on the root provider container mounted when it is tapped (app_reset.dart runAccountWipe), never
///    on a screen's ref.
///  - The screen's widget may be rebuilt (a root restart rebuilds MaterialApp and its builder): what is kept for the
///    retry lives as long as the retry in accountWipeIncomplete, not as long as one widget.
library;

import 'package:flutter/material.dart';

import '../shared/constants/colors.dart';

/// The retry of a live wipe that ended in WipeIncomplete (app_reset.dart
/// runAccountWipe).
@immutable
class WipeRetry {
  const WipeRetry({required this.run, this.onLeave});

  /// Runs the wipe again; resolves whether it finished.
  final Future<bool> Function() run;

  /// Runs when this retry is dropped — the wipe finished, or the retry was
  /// cleared or replaced by another wipe's without it: what was kept for the
  /// retry is dropped.
  final void Function()? onLeave;
}

/// [accountWipeIncomplete]'s notifier: setting a value that drops the current
/// retry runs that retry's onLeave — unless the new retry carries the same
/// onLeave (a Try again that failed again keeps what it kept).
class WipeRetryNotifier extends ValueNotifier<WipeRetry?> {
  WipeRetryNotifier() : super(null);

  @override
  set value(WipeRetry? next) {
    final previous = super.value;
    if (identical(previous, next)) return;
    super.value = next;
    final leave = previous?.onLeave;
    if (leave != null && !identical(leave, next?.onLeave)) leave();
  }
}

/// The retry of a live wipe that failed; null while no wipe failed.
/// Process-wide: it outlives a restart of the root provider container.
final WipeRetryNotifier accountWipeIncomplete = WipeRetryNotifier();

class WipeIncompleteGate extends StatelessWidget {
  const WipeIncompleteGate({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<WipeRetry?>(
      valueListenable: accountWipeIncomplete,
      builder: (context, retry, _) => retry == null ? child : WipeIncompleteScreen(onRetry: retry.run),
    );
  }
}

class WipeIncompleteScreen extends StatefulWidget {
  const WipeIncompleteScreen({super.key, required this.onRetry});

  /// Runs the wipe again; resolves whether it finished.
  final Future<bool> Function() onRetry;

  @override
  State<WipeIncompleteScreen> createState() => _WipeIncompleteScreenState();
}

class _WipeIncompleteScreenState extends State<WipeIncompleteScreen> {
  bool _busy = false;

  Future<void> _retry() async {
    setState(() => _busy = true);
    try {
      await widget.onRetry();
    } catch (e) {
      debugPrint('[WipeIncomplete] retry failed (${e.runtimeType})');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Material(
      color: SnowColors.background,
      child: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 48),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Icon(Icons.error_outline_rounded, size: 56, color: SnowColors.error),
                const SizedBox(height: 24),
                const Text(
                  "SnowChat could not finish erasing this phone's data.",
                  key: Key('wipe_incomplete_text'),
                  textAlign: TextAlign.center,
                  style: TextStyle(color: SnowColors.textPrimary, fontSize: 20, fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 32),
                ElevatedButton(
                  key: const Key('wipe_incomplete_retry'),
                  onPressed: _busy ? null : _retry,
                  style: ElevatedButton.styleFrom(
                    backgroundColor: SnowColors.primary,
                    foregroundColor: SnowColors.bubbleOutText,
                    padding: const EdgeInsets.symmetric(vertical: 14),
                  ),
                  child: const Text('Try again'),
                ),
                if (_busy) ...[
                  const SizedBox(height: 24),
                  const Center(child: CircularProgressIndicator(color: SnowColors.primary)),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
