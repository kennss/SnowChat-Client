/// @file        call_permission_helper.dart
/// @description Android USE_FULL_SCREEN_INTENT permission handling for incoming
///              calls. On Android 14+ (API 34) the full-screen-intent permission
///              is NOT auto-granted to non-default-dialer apps, so a locked-screen
///              incoming call is downgraded from the full-screen call UI to a
///              heads-up notification the user must tap (and can swipe away with
///              no way to answer). This helper checks the grant state and, once,
///              prompts the user to enable it (the request opens the system
///              Settings toggle — there is no way to grant it programmatically).
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-08-07
///
///              D-11 (design Documentation/TO-DO/2026-12-18-native-callkit-design.md §7): with the app's
///              notifications off, or the call plugin's incoming channel (nck_incoming_v1) set to no
///              importance, some Android builds (Galaxy, Android 17) show no ringing UI at all — the bell
///              rings with nothing to answer on. The settings screen says so (CallsHiddenNotice) and
///              points to the system settings.
/// @lastUpdated 2026-12-19 (flutter_native_callkit replaces the flutter_callkit_incoming fork: the full-screen
///              intent is read and opened through NativeCallKit; D-11: callsHiddenByNotifications /
///              CallsHiddenNotice)
///
/// @functions
///  - hasFullScreenIntent(): whether the full-screen-intent permission is granted (true on iOS / Android < 14)
///  - openFullScreenIntentSettings(): open the system settings toggle for the permission (Android 14+)
///  - maybePromptOnLaunch(): one-shot launch-time prompt (skips if granted or previously dismissed)
///  - promptFromSettings(): always-available entry point (Settings tile) to enable it
///  - callsHiddenByNotifications(): D-11 — notifications off, or the incoming call channel at no importance (Android)
///  - showNotificationsOffGuidance(context): D-11 — what to turn on, and the system's notification prompt
///  - CallsHiddenNotice: D-11 — the settings line shown while calls cannot appear on screen

import 'dart:io' show Platform;

import 'package:flutter/material.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_native_callkit/flutter_native_callkit.dart';

import '../../shared/constants/colors.dart';
import '../storage/secure_storage.dart';

class CallPermissionHelper {
  CallPermissionHelper._();

  /// Secure-storage flag: the user explicitly dismissed the launch prompt with
  /// "Later" — don't auto-prompt again (the Settings tile still lets them enable
  /// it). "Allow" does NOT set this, so a gentle re-prompt happens next launch
  /// until the permission is actually granted (canUseFullScreenIntent → true).
  static const _dismissedKey = 'voip_fsi_prompt_dismissed';

  /// True when incoming calls can show the full-screen UI over the lock screen.
  /// iOS uses CallKit (unaffected) and Android < 14 auto-grants the declared
  /// permission, so both return true; only Android 14+ can return false.
  static Future<bool> hasFullScreenIntent() async {
    if (!Platform.isAndroid) return true;
    try {
      // The plugin answers true below Android 14 (granted with the manifest).
      return await NativeCallKit.canUseFullScreenIntent();
    } on CallKitException {
      // Unreadable: no nagging on a guess.
      return true;
    }
  }

  /// Open the system Settings toggle for the full-screen-intent permission.
  /// No-op on iOS / Android < 14 (the plugin guards internally).
  static Future<void> openFullScreenIntentSettings() async {
    if (!Platform.isAndroid) return;
    try {
      await NativeCallKit.openFullScreenIntentSettings();
    } on CallKitException {
      // best-effort — the settings deep-link can be missing on some OEMs
    }
  }

  /// D-11: the call plugin's incoming call channel (its notification channel
  /// id — the plugin's own, CallNotifications.CHANNEL_INCOMING).
  static const String incomingCallChannelId = 'nck_incoming_v1';

  /// D-11: the line the settings screen shows while calls cannot appear.
  static const String callsHiddenText =
      "Calls can't appear on screen while notifications are off.";

  /// D-11 (Android): true when this app's notifications are off, or the call
  /// plugin's incoming channel is set to no importance — then some devices
  /// show no ringing UI at all. False elsewhere and when it cannot be read.
  static Future<bool> callsHiddenByNotifications() async {
    if (!Platform.isAndroid) return false;
    final android = FlutterLocalNotificationsPlugin()
        .resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();
    if (android == null) return false;
    try {
      if (await android.areNotificationsEnabled() == false) return true;
      final channels = await android.getNotificationChannels() ?? const [];
      for (final c in channels) {
        if (c.id == incomingCallChannelId && c.importance == Importance.none) {
          return true;
        }
      }
      return false;
    } catch (e) {
      debugPrint('[CallPermission] notification state unreadable (${e.runtimeType})');
      return false;
    }
  }

  /// D-11: say what to turn on. "Allow" asks the system's notification
  /// prompt where Android still allows asking (Android 13+, not refused for
  /// good); otherwise the switch is in the system settings.
  static Future<void> showNotificationsOffGuidance(BuildContext context) async {
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: SnowColors.surface,
        title: const Text(
          callsHiddenText,
          style: TextStyle(color: SnowColors.textPrimary),
        ),
        content: const Text(
          'Your phone can ring, but there is nothing on screen to answer with. '
          'Turn on notifications for SnowChat, including its "SnowChat Calls" '
          'category: Settings → Apps → SnowChat → Notifications.',
          style: TextStyle(color: SnowColors.textSecondary),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Later'),
          ),
          TextButton(
            onPressed: () async {
              Navigator.pop(ctx);
              try {
                await FlutterLocalNotificationsPlugin()
                    .resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>()
                    ?.requestNotificationsPermission();
              } catch (e) {
                debugPrint('[CallPermission] notification prompt failed (${e.runtimeType})');
              }
            },
            child: const Text(
              'Allow',
              style: TextStyle(color: SnowColors.primary),
            ),
          ),
        ],
      ),
    );
  }

  /// One-shot, launch-time prompt. Shows the explanation dialog only when the
  /// permission is genuinely missing (Android 14+, not granted) AND the user
  /// hasn't dismissed it before. Safe to call on every home-screen mount — it
  /// self-guards and returns immediately in the common (granted) case.
  static Future<void> maybePromptOnLaunch(
    BuildContext context,
    SecureStorageService storage,
  ) async {
    if (!Platform.isAndroid) return;
    if (await hasFullScreenIntent()) return; // already grantable/granted
    final dismissed = await storage.read(_dismissedKey);
    if (dismissed == 'true') return;
    if (!context.mounted) return;
    await _showDialog(context, storage: storage, allowLater: true);
  }

  /// Always-available entry point (Settings tile). If already granted, shows a
  /// short confirmation; otherwise opens the enable dialog (no "Later" gate).
  static Future<void> promptFromSettings(BuildContext context) async {
    if (!Platform.isAndroid) return;
    if (await hasFullScreenIntent()) {
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        content: Text('Lock-screen calls are already enabled.'),
        behavior: SnackBarBehavior.floating,
      ));
      return;
    }
    if (!context.mounted) return;
    await _showDialog(context, storage: null, allowLater: false);
  }

  static Future<void> _showDialog(
    BuildContext context, {
    required SecureStorageService? storage,
    required bool allowLater,
  }) async {
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: SnowColors.surface,
        title: const Text(
          'Show calls on the lock screen',
          style: TextStyle(color: SnowColors.textPrimary),
        ),
        content: const Text(
          'Android needs your permission to show incoming SnowChat calls '
          'full-screen while your phone is locked. Without it, a locked-screen '
          'call only appears as a small notification that’s easy to miss.\n\n'
          'Tap Enable, then turn on the switch on the next screen.',
          style: TextStyle(color: SnowColors.textSecondary),
        ),
        actions: [
          if (allowLater)
            TextButton(
              onPressed: () async {
                await storage?.write(_dismissedKey, 'true');
                if (ctx.mounted) Navigator.pop(ctx);
              },
              child: const Text('Later'),
            ),
          TextButton(
            onPressed: () {
              Navigator.pop(ctx);
              openFullScreenIntentSettings();
            },
            child: const Text(
              'Enable',
              style: TextStyle(color: SnowColors.primary),
            ),
          ),
        ],
      ),
    );
  }
}

/// D-11 (Android): a settings line shown only while calls cannot appear on
/// screen ([CallPermissionHelper.callsHiddenByNotifications]); read when shown
/// and again whenever the app comes back (the user may have changed it in
/// the system settings). Tapping it explains what to turn on.
class CallsHiddenNotice extends StatefulWidget {
  const CallsHiddenNotice({super.key});

  @override
  State<CallsHiddenNotice> createState() => _CallsHiddenNoticeState();
}

class _CallsHiddenNoticeState extends State<CallsHiddenNotice> with WidgetsBindingObserver {
  bool _hidden = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _read();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState lifecycle) {
    if (lifecycle == AppLifecycleState.resumed) _read();
  }

  Future<void> _read() async {
    final hidden = await CallPermissionHelper.callsHiddenByNotifications();
    if (mounted && hidden != _hidden) setState(() => _hidden = hidden);
  }

  @override
  Widget build(BuildContext context) {
    if (!_hidden) return const SizedBox.shrink();
    return ListTile(
      leading: const Icon(Icons.notifications_off_rounded, color: SnowColors.error),
      title: const Text(
        CallPermissionHelper.callsHiddenText,
        style: TextStyle(color: SnowColors.textPrimary),
      ),
      subtitle: const Text(
        'Turn on notifications for SnowChat',
        style: TextStyle(color: SnowColors.textSecondary),
      ),
      trailing: const Icon(Icons.chevron_right_rounded, color: SnowColors.textSecondary),
      onTap: () => CallPermissionHelper.showNotificationsOffGuidance(context),
    );
  }
}
