/// @file        device_replaced_gate.dart
/// @description QA-5: covers the app while a login on another phone has signed this one out (device_replacement.dart):
///              says so, and leaves the next step to the user — "Sign in here again" (a login that the other phone, if
///              connected, refuses; if not, this phone takes the account back and the other one is signed out) or
///              "Reset this phone" (erase SnowChat here; the account lives on the other phone). Nothing logs in by
///              itself. Each button asks once more on the screen itself (the gate sits above the app's navigator, so
///              no dialog).
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-11
/// @lastUpdated 2026-12-20 (code re-review N4: Reset this phone leaves the buttons usable whatever happens — the busy
///              state ends in a finally, and a reset that cannot start (the root container cannot be found) says so on
///              this screen instead of leaving a spinner). Earlier the same day (Reset this phone runs the account wipe (account-switch isolation §4.4) on the root
///              ProviderContainer: a wipe that fails shows WipeIncompleteGate's error screen, which replaces the app —
///              this screen is disposed — and whose Try again runs the wipe again on that container (code review F1)). Earlier 2026-12-14 (DR-9, security delta review 2026-12-13: the text says what the server reported, not that the
///              recovery phrase was used — a server or a front that lies can raise this screen too; this phone's chats
///              stay until the user resets it)
///
/// @functions
///  - DeviceReplacedGate: MaterialApp.builder wrapper; shows DeviceReplacedScreen above the app
///  - DeviceReplacedScreen: the message, the two choices and their confirmations
///
/// Notes:
///  - Under AppLockGate: the phone's passcode comes first, as for Settings → Reset App.
library;

import 'package:dio/dio.dart' show DioException;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/network/account_suspension.dart';
import '../core/network/device_replacement.dart';
import '../shared/constants/colors.dart';
import 'app_reset.dart';
import 'providers.dart';

class DeviceReplacedGate extends StatelessWidget {
  const DeviceReplacedGate({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<bool>(
      valueListenable: deviceReplaced,
      builder: (context, replaced, _) => Stack(
        children: [
          child,
          if (replaced) const Positioned.fill(child: DeviceReplacedScreen()),
        ],
      ),
    );
  }
}

/// Which choice waits for its confirmation.
enum _Asking { none, signIn, reset }

class DeviceReplacedScreen extends ConsumerStatefulWidget {
  const DeviceReplacedScreen({super.key});

  @override
  ConsumerState<DeviceReplacedScreen> createState() => _DeviceReplacedScreenState();
}

class _DeviceReplacedScreenState extends ConsumerState<DeviceReplacedScreen> {
  bool _busy = false;
  String? _note;
  _Asking _asking = _Asking.none;

  Future<void> _signIn() async {
    setState(() {
      _busy = true;
      _note = null;
      _asking = _Asking.none;
    });
    try {
      final snapshot = await ref.read(authServiceProvider).authenticate();
      await ref.read(tokenManagerProvider).setFromLogin(snapshot);
      await clearDeviceReplaced(ref.read(secureStorageProvider));
    } on AccountSuspended {
      // The suspension screen takes over (AccountSuspendedGate).
    } on DioException catch (e) {
      debugPrint('[DeviceReplaced] sign-in refused: ${e.response?.statusCode}');
      if (!mounted) return;
      setState(() => _note = e.response?.statusCode == 403
          ? 'The other phone is still signed in to this account. Sign out there first, or reset this phone.'
          : 'The server could not be reached. Try again later.');
    } catch (e) {
      debugPrint('[DeviceReplaced] sign-in failed: ${e.runtimeType}');
      if (mounted) setState(() => _note = 'The server could not be reached. Try again later.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _reset() async {
    setState(() {
      _busy = true;
      _asking = _Asking.none;
    });
    // A wipe that fails shows its own error screen (WipeIncompleteGate) in
    // place of the app — this screen is disposed, so the wipe and its Try
    // again run on the root container; a wipe that finishes restarts the app.
    // Anything that throws before the wipe starts leaves this screen usable.
    try {
      await resetThisDevice(ProviderScope.containerOf(context, listen: false));
    } catch (e) {
      debugPrint('[DeviceReplaced] reset not started: ${e.runtimeType}');
      if (mounted) setState(() => _note = 'This phone could not be reset. Try again.');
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
        child: SingleChildScrollView(
          padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 48),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Icon(Icons.phonelink_erase_rounded, size: 56, color: SnowColors.error),
              const SizedBox(height: 24),
              const Text(
                'This account is now on another phone',
                textAlign: TextAlign.center,
                style: TextStyle(color: SnowColors.textPrimary, fontSize: 22, fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 12),
              // DR-9: what the server reported — this phone cannot check it.
              const Text(
                'The server reports that this account signed in on another phone, so this phone was signed out. '
                'If you did not sign in elsewhere, someone else may have your recovery phrase. '
                'Your chats stay on this phone until you reset it.',
                textAlign: TextAlign.center,
                style: TextStyle(color: SnowColors.textSecondary, fontSize: 15, height: 1.5),
              ),
              if (note != null) ...[
                const SizedBox(height: 16),
                Text(note,
                    key: const Key('replaced_note'),
                    textAlign: TextAlign.center,
                    style: const TextStyle(color: SnowColors.error, fontSize: 14)),
              ],
              const SizedBox(height: 32),
              if (_asking == _Asking.none) ...[
                ElevatedButton(
                  key: const Key('replaced_sign_in'),
                  onPressed: _busy ? null : () => setState(() => _asking = _Asking.signIn),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: SnowColors.primary,
                    foregroundColor: SnowColors.bubbleOutText,
                    padding: const EdgeInsets.symmetric(vertical: 14),
                  ),
                  child: const Text('Sign in here again'),
                ),
                const SizedBox(height: 12),
                OutlinedButton(
                  key: const Key('replaced_reset'),
                  onPressed: _busy ? null : () => setState(() => _asking = _Asking.reset),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: SnowColors.error,
                    padding: const EdgeInsets.symmetric(vertical: 14),
                  ),
                  child: const Text('Reset this phone'),
                ),
              ] else
                _confirmation(),
              if (_busy) ...[
                const SizedBox(height: 24),
                const Center(child: CircularProgressIndicator(color: SnowColors.primary)),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _confirmation() {
    final signIn = _asking == _Asking.signIn;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          signIn
              ? 'Sign in on this phone? If the other phone is not connected right now, it will be signed out.'
              : 'Erase SnowChat on this phone? Its chats and keys are deleted here. The account stays on the '
                  'other phone.',
          key: const Key('replaced_confirm_text'),
          textAlign: TextAlign.center,
          style: const TextStyle(color: SnowColors.textPrimary, fontSize: 15, height: 1.5),
        ),
        const SizedBox(height: 16),
        ElevatedButton(
          key: const Key('replaced_confirm'),
          onPressed: _busy ? null : (signIn ? _signIn : _reset),
          style: ElevatedButton.styleFrom(
            backgroundColor: signIn ? SnowColors.primary : SnowColors.error,
            foregroundColor: SnowColors.bubbleOutText,
            padding: const EdgeInsets.symmetric(vertical: 14),
          ),
          child: Text(signIn ? 'Sign in' : 'Erase and reset'),
        ),
        const SizedBox(height: 8),
        TextButton(
          key: const Key('replaced_cancel'),
          onPressed: _busy ? null : () => setState(() => _asking = _Asking.none),
          child: const Text('Cancel'),
        ),
      ],
    );
  }
}
