/// @file        main.dart
/// @description App entry point. DNS cache override, Firebase init, system UI setup, ProviderScope init
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-03-29
/// @lastUpdated 2026-12-20 (RootContainerScope under the root ProviderScope: work that outlives a restart — the account
///              wipe's Try again — resolves the root container current when it runs; code re-review R2-2). Earlier
///              2026-12-19 (the FCM background isolate reports calls through flutter_native_callkit — VoipPushHandler
///              never throws; design Documentation/TO-DO/2026-12-18-native-callkit-design.md §8). Earlier 2026-12-15 (removeRetiredAiFiles() at start — the in-app AI's downloaded model and downloader records leave a device upgraded from a build that had it). Earlier 2026-12-11 (QA-19: MainIsolateProbe.start() — debug and profile builds report what holds the main
///              isolate). Earlier 2026-12-09 (F-15: a call_cancel push ends a window only through VoipPushHandler.handleCancel — id and nonce).
///              Earlier 2026-12-01 (SC-08 / D4: debugPrint is silent in release builds at both entry points; the FCM
///              background isolate's diagnostic _bgLog and its listener are gone, and a push's data is never logged;
///              SC-49: a release build without its release page does not start). Earlier 2026-12-01 (SC-37: DeeplinkHandler starts here, once per process — it was started from
///              every build of SnowChatApp and re-read the launch link each time). Earlier 2026-11-21 (QA_DISABLE_SCREEN_PROTECT now also calls preventScreenshotOff on iOS — at start, after the first frame and on every resume — the plugin wraps the Flutter view in a secure text field when it registers, which blanked screenshots and hid the UI from XCUITest even with the flag set, and it can unwrap only once the scene is foreground-active). Earlier 2026-08-04 (wrap root ProviderScope in RestartWidget so "Reset App" / "Delete Account" can rebuild the whole app + provider tree in-session — clears identity-scoped in-memory state that survived storage/drift wipes). Earlier 2026-08-02 (QA_DISABLE_SCREEN_PROTECT dart-define guard around ScreenProtector — lets a headless-emulator QA build screencap the UI; prod/release keep FLAG_SECURE, default off). Earlier 2026-05-11 (App-wide screen capture protection — moved
///              ScreenProtector.protectDataLeakageOn() + preventScreenshotOn()
///              from per-screen wiring (5 screens) to single one-shot init in
///              main() before runApp. Never toggled off — every SnowChat
///              screen is sensitive by policy (Zero-Knowledge + Sovereignty
///              Stack narrative). Side benefit: the iOS "Off() at dispose
///              races with audio session teardown → 30s freeze after end
///              button" workaround (active_call_screen 2026-04-17) no longer
///              needed because Off() is never called. Android FLAG_SECURE
///              blocks capture + recording + thumbnails. iOS uses screen_protector
///              UISecureTextField wrap — Flutter widget capture shows black,
///              but texture-backed GPU surfaces (WebRTC video, raw bitmap
///              renders) may bypass — verify visually after install. Earlier
///              2026-05-06 (Fix E — _firebaseBackgroundHandler now branches on
///              type='call_cancel' to dismiss Telecom Connection from the BG
///              isolate without booting the main engine. Solves the cold-start
///              "Galaxy keeps ringing after iPhone cancels" matrix that only
///              reproduces when callee is locked / swipe-dismissed). Earlier
///              2026-05-03 (Phase 11 — TokenManager.registerMainIsolateOwner()
///              call so BG isolates can detect main isolate presence and refuse
///              token refresh. Pairs with TokenManager.isMainIsolateOwnerSync().)
///
/// @functions
///  - main(): app initialization and run
///  - _firebaseBackgroundHandler(): FCM background message handler
///  - _CachedDnsHttpOverrides: workaround for Dart DNS bug — resolve once at app start, then cache

import 'dart:async';
import 'dart:io';

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart' show kReleaseMode;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:screen_protector/screen_protector.dart';
import 'app/app.dart';
import 'app/deeplink_handler.dart';
import 'app/restart_widget.dart';
import 'app/root_container.dart';
import 'core/call/voip_push_handler.dart';
import 'core/network/api_endpoints.dart';
import 'core/network/client_build.dart' show assertReleaseDownloadInfo;
import 'core/network/token_manager.dart';
import 'core/diagnostics/main_isolate_probe.dart';
import 'core/storage/retired_ai_files.dart';

/// Workaround for Dart VM DNS resolver failing on some Android devices
/// (OS-level DNS works, but Dart's InternetAddress.lookup() returns empty).
/// Pre-resolves the production hostname at app startup and injects the IP
/// via HttpClient.connectionFactory. SNI uses original hostname for SSL.
class _CachedDnsHttpOverrides extends HttpOverrides {
  final String _host;
  final String _ip;
  _CachedDnsHttpOverrides(this._host, this._ip);

  @override
  HttpClient createHttpClient(SecurityContext? context) {
    final client = super.createHttpClient(context);
    client.connectionFactory =
        (Uri uri, String? proxyHost, int? proxyPort) async {
      final targetHost = (uri.host == _host) ? _ip : uri.host;
      final port = uri.port != 0
          ? uri.port
          : (uri.scheme == 'https' ? 443 : 80);
      // Connect raw TCP to resolved IP
      final socket = await Socket.connect(targetHost, port,
          timeout: const Duration(seconds: 15));
      if (uri.scheme == 'https') {
        // Upgrade to TLS with original hostname for SNI (certificate match)
        final secure = SecureSocket.secure(socket, host: uri.host);
        return ConnectionTask.fromSocket(secure, () => socket.destroy());
      }
      return ConnectionTask.fromSocket(Future.value(socket), () => socket.destroy());
    };
    return client;
  }
}

/// FCM background message handler — must be top-level function.
@pragma('vm:entry-point')
Future<void> _firebaseBackgroundHandler(RemoteMessage message) async {
  // SC-08 / D4: this isolate does not pass through main() — silence
  // debugPrint here too in release builds.
  _silenceDebugPrintInRelease();
  await Firebase.initializeApp();
  final type = message.data['type'];
  // Phase I (Phase 8.2 §25): FCM Voice Push — show CallKit incoming UI even
  // when the app is killed/backgrounded. Zero plaintext metadata leak, anonymous display.
  if (type == 'incoming_call') {
    // Never throws: a refused report is logged by its error code inside.
    await VoipPushHandler.handleIncomingCall(message.data);
    return;
  }
  // Fix E (2026-05-06) — caller-cancel cold-start path.
  // Server (callHandler.ts reuse-branch) fires this FCM data-only when a caller
  // cancels and the callee process is dead. Dismiss the Telecom Connection
  // raised by the original 'incoming_call' push so the phone stops ringing
  // immediately instead of waiting for the plugin's ring time to run out.
  // The missed-call system message inserts later when the user opens SnowChat
  // and the queued call_end envelope (Fix C) surfaces via socket reconnect →
  // CallSignaling.injectEnvelope → _onIncoming → CallService fallback.
  //
  // BG isolate can end the call through the plugin directly
  // (NativeCallKit.endCall) — its Android implementation routes through
  // Telecom regardless of main engine presence. iOS does not reach this branch (Apple PushKit only delivers
  // 'incoming_call' type pushes; we never send 'call_cancel' to iOS).
  // F-15 (R-07): only the window this device raised for the push's nonce
  // ends — VoipPushHandler.handleCancel checks the id and the nonce.
  if (type == 'call_cancel') {
    try {
      await VoipPushHandler.handleCancel(message.data);
    } catch (e) {
      debugPrint('[FCM] call_cancel endCall failed: ${e.runtimeType}');
    }
    return;
  }
  // SC-08: the data of a push is never logged.
  debugPrint('[FCM] Background message of another type');
}

/// SC-08 / D4: release builds print nothing through debugPrint — set at every
/// Dart entry point (main(), the FCM background isolate).
void _silenceDebugPrintInRelease() {
  if (kReleaseMode) debugPrint = (String? message, {int? wrapWidth}) {};
}

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // QA-19: what holds the main isolate (debug and profile builds only).
  MainIsolateProbe.start();
  _silenceDebugPrintInRelease();
  // SC-49 §3.6: a release build without its release page does not start.
  assertReleaseDownloadInfo(isAndroid: Platform.isAndroid);

  // Pre-resolve production DNS at startup (workaround for Dart VM DNS bug).
  // Some Android devices fail InternetAddress.lookup() while OS DNS works.
  await ApiEndpoints.resolveProductionDns();
  if (ApiEndpoints.resolvedIp != null) {
    HttpOverrides.global = _CachedDnsHttpOverrides(
      ApiEndpoints.prodHost,
      ApiEndpoints.resolvedIp!,
    );
    debugPrint('[DNS] Override active: ${ApiEndpoints.prodHost} → ${ApiEndpoints.resolvedIp}');
  }

  // Phase 8.1: Firebase initialization
  await Firebase.initializeApp();
  FirebaseMessaging.onBackgroundMessage(_firebaseBackgroundHandler);

  // Phase 11: register the main-isolate marker port. BG isolates (FCM bg
  // handler etc.) lookup this port — absence = "I'm not main, refuse to
  // refresh JWT". Without this, a parallel isolate could trigger a refresh
  // that wins the server-side jti CAS and clobbers main isolate's snapshot.
  TokenManager.registerMainIsolateOwner();

  // App-wide screen capture protection — one-shot init, never toggled off.
  // Every SnowChat screen is sensitive by policy; rather than per-screen wiring
  // (which the codebase had on 5 screens until 2026-05-11) we apply protection
  // globally. Recipients are also protected automatically: when both sides run
  // SnowChat the sent messages are blocked from screenshot on the receiving
  // device too. Side-channel attacks (camera-of-another-phone) remain unblockable
  // — communicate that honestly in marketing copy.
  //
  // Android: FLAG_SECURE — blocks screenshot, screen recording, recents
  // thumbnail. Official Android API, fully reliable.
  // iOS: UISecureTextField wrap (screen_protector implementation) — Flutter
  // widget content renders black in screenshots / screen recording / AirPlay
  // mirroring. Undocumented Apple behavior used by Signal, Bitwarden, 1Password.
  // Texture-backed GPU surfaces (WebRTC video, raw bitmap renders) may bypass —
  // those code paths need explicit verification post-install. CLAUDE.md §6.
  // QA/automation escape hatch: a headless emulator can only screencap the UI
  // when FLAG_SECURE is off. Guarded by a dart-define that defaults false, so
  // shipped/release builds always keep full screen protection — only an
  // explicit `--dart-define=QA_DISABLE_SCREEN_PROTECT=true` QA build disables it.
  const disableScreenProtect =
      bool.fromEnvironment('QA_DISABLE_SCREEN_PROTECT', defaultValue: false);
  if (!disableScreenProtect) {
    await ScreenProtector.protectDataLeakageOn();
    await ScreenProtector.preventScreenshotOn();
  } else {
    // iOS: the plugin puts the Flutter view inside a secure text field when
    // it registers, which also hides the screen from UI automation, so the
    // QA build turns it off. The plugin finds the Flutter view only once the
    // window scene is foreground-active — at cold start main() runs before
    // that and the call does nothing — so it is made again on every resume.
    await ScreenProtector.preventScreenshotOff();
    // The binding holds the listener for the life of the app.
    AppLifecycleListener(
      onResume: () => unawaited(ScreenProtector.preventScreenshotOff()),
    );
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => unawaited(ScreenProtector.preventScreenshotOff()),
    );
  }

  // Force dark status bar
  SystemChrome.setSystemUIOverlayStyle(
    const SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      statusBarBrightness: Brightness.dark,
      statusBarIconBrightness: Brightness.light,
    ),
  );

  // Lock to portrait mode
  await SystemChrome.setPreferredOrientations([
    DeviceOrientation.portraitUp,
    DeviceOrientation.portraitDown,
  ]);

  // The in-app AI is gone (2026-12-15): a device upgraded from a build that
  // had it still holds the downloaded model (2.6-2.9 GB). Not awaited.
  unawaited(removeRetiredAiFiles());

  // Deeplinks: once per process, outside any build. Links go to the
  // navigation queue, which opens them only once the app is set up and
  // unlocked (SC-37).
  DeeplinkHandler.instance.start();

  runApp(
    const RestartWidget(
      child: ProviderScope(
        child: RootContainerScope(
          child: SnowChatApp(),
        ),
      ),
    ),
  );
}
