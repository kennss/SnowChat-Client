//
// @file        AppDelegate.swift
// @description iOS app entry point: starts flutter_native_callkit (CallKit + PushKit) before the Flutter
//              engine, then the engine setup and the app's own MethodChannel bridges (translation, reconnect
//              cue, file protection, secure clipboard, keyboard extensions). The call decisions live in
//              VoipPushDelegate (which push may ring) and CallHostDelegate (RTCAudioSession, background task).
//              VoipNativeBridge registration mirrored in both engine-bridge paths (CM-2 audit fix).
// @author      Kennt Kim
// @company     Calida Lab
// @created     2026-03-29
// @lastUpdated 2026-12-19 (flutter_native_callkit replaces flutter_callkit_incoming — design
//              Documentation/TO-DO/2026-12-18-native-callkit-design.md §6.1–§6.3, §8, §8.1:
//              NativeCallKit.start(pushDelegate:hostDelegate:) before super in didFinishLaunching, with
//              RTCAudioSession manual audio set first; the CallkitIncomingAppDelegate callbacks
//              (onAccept / onDecline / onEnd / onTimeOut, audio activation, provider reset), VoipPushBridge and
//              CallAcceptCoordinator are gone; SEC-13: the fork's UserDefaults VoIP token entry is removed at
//              launch). Earlier 2026-12-15 (in-app AI removed — the llama.cpp bridge, the model downloader and the snowchat/device_capability channel are gone; the fallback registrar key is SnowChatRunnerBridges). Earlier 2026-12-10 (R-06 F-40: the APNs registration line carries no token bytes — os_log with a fixed
//              text; the token prefix NSLog is gone). Earlier 2026-12-08 ("Block third-party keyboards": application(_:shouldAllowExtensionPointIdentifier:)
//              refuses the keyboard extension point while the switch is on — the value in
//              UserDefaults, set through snowchat/keyboard_extensions, registered in both paths;
//              snowchat/secure_clipboard — a copy marked sensitive stays on this
//              device (UIPasteboard localOnly: not handed to other devices through Universal
//              Clipboard), a lifetime becomes the pasteboard expirationDate; registered in both
//              engine-bridge paths; W-18). Earlier 2026-12-01 (SC-29: the native Signal Protocol bridge (SignalBridge /
//              SignalStore, MethodChannel com.snowchat/signal) is gone — messaging E2EE is
//              Pure Dart; SC-48: no relaxed keychain channel (nothing native reads the
//              tokens any more); onAccept passes the nonce in lower case (the form Dart and
//              the server use); SC-36: a call's PushKit nonce → call id entry is dropped when
//              the call ends (onDecline / onEnd / onTimeOut) and all of them on a CallKit
//              reset; header in English). Earlier 2026-11-11 (snowchat/file_protection MethodChannel — at-rest
//              level 1: backup exclusion for the database / attachments
//              directories and NSFileProtectionCompleteUnlessOpen for
//              attachments; registered in both engine-bridge paths).
//              Earlier 2026-05-06 (snowchat/device_capability MethodChannel — exposes
//              ProcessInfo.physicalMemory to Dart so the SnowChat AI tile
//              can RAM-gate the Gemma 4 E2B download/load. iPhone 13 (4 GB)
//              OOMs on model load, so denial happens before the user
//              triggers the 2.9 GB fetch. Earlier 2026-05-03 v215: APNs
//              alert token registration. During the cert-era VoIP-only focus the
//              general message push (alert APNs) path was left out.
//              FirebaseAppDelegateProxyEnabled=false (PushKit token
//              interception guard) means Firebase gets no register callback,
//              so the APNs token went nowhere → DB pushToken=NULL → server
//              sendPush skip → zero BG/Lock notifications. Implementing
//              didRegisterForRemoteNotificationsWithDeviceToken directly + a
//              Messaging.apnsToken forward makes fcm.getToken/getAPNSToken work. Earlier
//              Phase 8.2 v2.1: audio session CallKit delegation —
//              didActivate/Deactivate stub → VoipNativeBridge.notify* bridge,
//              providerDidReset hook neu für system reset cleanup)
//
// @functions
//  - AppDelegate.application(_:didFinishLaunchingWithOptions:): launch setup — the fork's leftover token entry,
//    manual audio, the unlock probe, NativeCallKit.start (before the engine), APNs alert registration
//  - AppDelegate.didInitializeImplicitFlutterEngine(_:): plugin registration and the app's bridges once the engine is up
//  - AppDelegate.application(_:didRegisterForRemoteNotificationsWithDeviceToken:): APNs alert token → FirebaseMessaging forward (v215)
//  - AppDelegate.application(_:didFailToRegisterForRemoteNotificationsWithError:): APNs register failure log (v215)
//  - AppDelegate.registerFileProtectionChannel(messenger:): snowchat/file_protection (backup exclusion, CompleteUnlessOpen)
//  - AppDelegate.registerSecureClipboardChannel(messenger:): snowchat/secure_clipboard (localOnly, expirationDate)
//  - AppDelegate.application(_:shouldAllowExtensionPointIdentifier:): no App Store keyboards while the switch is on
//  - AppDelegate.registerKeyboardExtensionsChannel(messenger:): snowchat/keyboard_extensions (the switch's value)
//

import os.log
import FirebaseMessaging
import Flutter
import UIKit
import UniformTypeIdentifiers
import flutter_local_notifications
import flutter_native_callkit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {

  /// Phase 10: Apple Translation API bridge
  private var translationBridge: AnyObject?
  /// Decides each VoIP push (BFU, payload) for flutter_native_callkit. The
  /// plugin holds it strongly too.
  private let voipPushDelegate = VoipPushDelegate()
  /// The audio steps and the answered call's background task.
  private let callHost = CallHostDelegate()

  /// SEC-13: the UserDefaults key under which flutter_callkit_incoming kept
  /// the VoIP push token (its devicePushTokenVoIP). Nothing reads it any more.
  private static let forkVoipTokenKey = "DevicePushTokenVoIP"

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    // Required for flutter_local_notifications to display notifications
    // while the app is in the foreground. FlutterAppDelegate already
    // conforms to UNUserNotificationCenterDelegate — this line activates it.
    UNUserNotificationCenter.current().delegate = self as UNUserNotificationCenterDelegate

    // SEC-13: the fork's copy of the VoIP token goes (idempotent, every
    // launch — a no-op once it is gone).
    UserDefaults.standard.removeObject(forKey: AppDelegate.forkVoipTokenKey)

    // Calls (design §6.1, §6.3). Order matters:
    //  1. manual audio before anything can make a WebRTC track — the audio
    //     unit starts only when CallKit's activation reaches CallHostDelegate;
    //  2. the unlock probe (SC-48) before the first push can be decided;
    //  3. NativeCallKit.start before this method returns and before the
    //     engine: it creates the CXProvider and the PKPushRegistry, and PushKit
    //     delivers a pending push (a cold start for a call) right after. The
    //     VoIP token and every call event wait in the plugin's queue until
    //     Dart listens.
    callHost.prepareAudio()
    voipPushDelegate.start()
    NativeCallKit.start(pushDelegate: voipPushDelegate, hostDelegate: callHost)

    // v215 (2026-05-03): APNs alert push registration trigger. With the
    // Firebase swizzle off, firebase_messaging.requestPermission alone gets no
    // register callback. Explicit call + Messaging.apnsToken forward in the
    // AppDelegate didRegisterForRemoteNotificationsWithDeviceToken callback.
    // Without permission it fails silently (no error, no callback) — it cycles
    // automatically after push_service.dart's requestPermission. Called on
    // every cold launch so the token is refreshed.
    application.registerForRemoteNotifications()

    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    // Required for flutter_local_notifications action isolate communication
    FlutterLocalNotificationsPlugin.setPluginRegistrantCallback { (registry) in
      GeneratedPluginRegistrant.register(with: registry)
    }

    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)

    // Register the Translation bridge + VoIP bridge
    if let controller = window?.rootViewController as? FlutterViewController {
      let messenger = controller.binaryMessenger
      if #available(iOS 18.0, *) {
        translationBridge = TranslationBridge.register(with: messenger)
      }
      // snowchat/voip_native: the reconnect cue.
      VoipNativeBridge.register(with: messenger)
      // At-rest level 1 (2026-11-11): backup exclusion + attachment
      // data-protection class for the Dart storage layer.
      registerFileProtectionChannel(messenger: messenger)
      // W-18 (2026-12-08): what the user copies, marked (localOnly, expirationDate).
      registerSecureClipboardChannel(messenger: messenger)
      // 2026-12-08: the "Block third-party keyboards" switch.
      registerKeyboardExtensionsChannel(messenger: messenger)
      NSLog("[AppDelegate] All bridges registered via FlutterViewController")
    } else if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "SnowChatRunnerBridges") {
      // The key only names this registrar; it must not be a plugin's key.
      let messenger = registrar.messenger()
      if #available(iOS 18.0, *) {
        translationBridge = TranslationBridge.register(with: messenger)
      }
      // Mirror the reconnect-cue channel in the fallback path too (audit
      // CM-2 — fallback fires on some launches).
      VoipNativeBridge.register(with: messenger)
      // At-rest level 1 — mirror in the fallback path (cold launches).
      registerFileProtectionChannel(messenger: messenger)
      // W-18 — mirror in the fallback path (cold launches).
      registerSecureClipboardChannel(messenger: messenger)
      registerKeyboardExtensionsChannel(messenger: messenger)
      NSLog("[AppDelegate] Bridges registered via engineBridge fallback")
    } else {
      NSLog("[AppDelegate] WARNING: Could not register bridges")
    }
  }

  // MARK: – APNs alert push registration (v215, 2026-05-03)
  //
  // Path: didFinishLaunching's application.registerForRemoteNotifications() →
  //   iOS APNs handshake → this callback → forwarded to Messaging.apnsToken →
  //   FirebaseMessaging.instance.getToken() or getAPNSToken() returns a valid
  //   token → push_service.dart sends server PUT /devices/:id/push-token →
  //   DB UserDevice.pushToken is filled → server PushNotificationService.sendPush
  //   finds the device → APNs HTTP/2 alert goes out → BG/Lock notification shown.
  //
  // Why direct forward (not Firebase swizzle): Info.plist's
  //   FirebaseAppDelegateProxyEnabled=false (Phase E-2 §25.7 pitfall #4 —
  //   disabled so the VoIP PushKit token is not intercepted). With the
  //   Firebase swizzle off, firebase never gets the APNs register callback and
  //   the token goes nowhere. AppDelegate receives it directly and sets it on
  //   Messaging.
  override func application(
    _ application: UIApplication,
    didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Foundation.Data
  ) {
    // `Foundation.Data` spelled out — written when a call plugin exported its
    // own `Data` class; kept so no plugin module's type can make it ambiguous.
    // F-40 (R-06): no part of the token in the log — whether the unified log
    // redacts an interpolated value is not relied on.
    os_log("[AppDelegate] APNs alert token registered", type: .info)
    Messaging.messaging().apnsToken = deviceToken
    super.application(application, didRegisterForRemoteNotificationsWithDeviceToken: deviceToken)
  }

  override func application(
    _ application: UIApplication,
    didFailToRegisterForRemoteNotificationsWithError error: Error
  ) {
    NSLog("[AppDelegate] APNs alert register FAILED: \(error.localizedDescription)")
    super.application(application, didFailToRegisterForRemoteNotificationsWithError: error)
  }

  // MARK: – At-rest file protection (level 1, 2026-11-11)
  //
  // MethodChannel `snowchat/file_protection`, driven by
  // lib/core/storage/local_file_protection.dart.
  //  - excludeFromBackup(path): NSURLIsExcludedFromBackupKey on a file or
  //    directory. Set on the database DIRECTORY so SQLite -wal / -shm files
  //    created later are covered as well.
  //  - protectAttachmentDirectory(path): backup exclusion + default
  //    data-protection class NSFileProtectionCompleteUnlessOpen for files
  //    created inside the directory, then converts the files already there.
  //    Returns the number of files that could not be converted (retried by
  //    Dart on a later call — e.g. when the device is locked right now).
  //  - protectAttachmentFile(path): CompleteUnlessOpen on one file.
  // CompleteUnlessOpen: a file created while the device is locked stays
  // writable while it is open (background message receipt keeps working);
  // once closed it cannot be read until the user unlocks. NEVER used for the
  // database, which must open in the background while locked after the first
  // unlock (it keeps the container default, CompleteUntilFirstUserAuthentication).
  private func registerFileProtectionChannel(messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(
      name: "snowchat/file_protection",
      binaryMessenger: messenger
    )
    channel.setMethodCallHandler { call, result in
      guard let args = call.arguments as? [String: Any],
            let path = args["path"] as? String, !path.isEmpty else {
        result(FlutterError(code: "BAD_ARG", message: "path missing", details: nil))
        return
      }
      DispatchQueue.global(qos: .utility).async {
        let reply: Any
        switch call.method {
        case "excludeFromBackup":
          reply = AppDelegate.excludeFromBackup(path: path)
        case "protectAttachmentDirectory":
          reply = AppDelegate.protectAttachmentDirectory(path: path)
        case "protectAttachmentFile":
          reply = AppDelegate.setCompleteUnlessOpen(path: path)
        default:
          reply = FlutterMethodNotImplemented
        }
        DispatchQueue.main.async { result(reply) }
      }
    }
  }

  // 2026-12-08: "Block third-party keyboards" (Settings → Privacy, off by default). The value is a
  // plain boolean in this app's UserDefaults so the delegate below can answer synchronously.
  static let blockThirdPartyKeyboardsKey = "snowchat.blockThirdPartyKeyboards"

  // Refuses keyboard extensions (App Store keyboards) app-wide while the switch is on: inside
  // SnowChat only the system keyboard shows. Other extension points are allowed as before.
  // `override` only because Swift sees the optional UIApplicationDelegate method through the
  // Objective-C superclass; FlutterAppDelegate does not implement it (engine source), so super
  // is not called — UIKit's documented default for an unimplemented method is "allow".
  override func application(
    _ application: UIApplication,
    shouldAllowExtensionPointIdentifier extensionPointIdentifier: UIApplication.ExtensionPointIdentifier
  ) -> Bool {
    if extensionPointIdentifier == .keyboard {
      return !UserDefaults.standard.bool(forKey: AppDelegate.blockThirdPartyKeyboardsKey)
    }
    return true
  }

  // snowchat/keyboard_extensions: isBlocked / setBlocked(blocked) for the settings switch.
  private func registerKeyboardExtensionsChannel(messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(
      name: "snowchat/keyboard_extensions",
      binaryMessenger: messenger
    )
    channel.setMethodCallHandler { call, result in
      let defaults = UserDefaults.standard
      switch call.method {
      case "isBlocked":
        result(defaults.bool(forKey: AppDelegate.blockThirdPartyKeyboardsKey))
      case "setBlocked":
        guard let args = call.arguments as? [String: Any],
              let blocked = args["blocked"] as? Bool else {
          result(FlutterError(code: "BAD_ARG", message: "blocked missing", details: nil))
          return
        }
        defaults.set(blocked, forKey: AppDelegate.blockThirdPartyKeyboardsKey)
        result(defaults.bool(forKey: AppDelegate.blockThirdPartyKeyboardsKey))
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  // W-18 (2026-12-08): snowchat/secure_clipboard. Flutter's Clipboard.setData sets
  // UIPasteboard.general.string with no options, so a copied recovery phrase went to the
  // user's other Apple devices and stayed until something else was copied. "copy" takes
  // text, sensitive (→ localOnly) and lifetimeMs (→ expirationDate). The text is never logged.
  private func registerSecureClipboardChannel(messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(
      name: "snowchat/secure_clipboard",
      binaryMessenger: messenger
    )
    channel.setMethodCallHandler { call, result in
      guard call.method == "copy" else {
        result(FlutterMethodNotImplemented)
        return
      }
      guard let args = call.arguments as? [String: Any],
            let text = args["text"] as? String else {
        result(false)
        return
      }
      var options: [UIPasteboard.OptionsKey: Any] = [:]
      if (args["sensitive"] as? Bool) == true {
        options[.localOnly] = true
      }
      if let lifetimeMs = (args["lifetimeMs"] as? NSNumber)?.doubleValue, lifetimeMs > 0 {
        options[.expirationDate] = Date().addingTimeInterval(lifetimeMs / 1000)
      }
      UIPasteboard.general.setItems(
        [[UTType.utf8PlainText.identifier: text]],
        options: options
      )
      result(true)
    }
  }

  private static func excludeFromBackup(path: String) -> Bool {
    var url = URL(fileURLWithPath: path)
    var values = URLResourceValues()
    values.isExcludedFromBackup = true
    do {
      try url.setResourceValues(values)
      return true
    } catch {
      os_log("[FileProtection] excludeFromBackup failed: %{public}@",
             error.localizedDescription)
      return false
    }
  }

  private static func setCompleteUnlessOpen(path: String) -> Bool {
    do {
      try FileManager.default.setAttributes(
        [.protectionKey: FileProtectionType.completeUnlessOpen],
        ofItemAtPath: path
      )
      return true
    } catch {
      os_log("[FileProtection] setCompleteUnlessOpen failed: %{public}@",
             error.localizedDescription)
      return false
    }
  }

  /// Returns the number of failures (directory attributes count as one each,
  /// plus one per file that could not be converted).
  private static func protectAttachmentDirectory(path: String) -> Int {
    var failed = 0
    if !excludeFromBackup(path: path) { failed += 1 }
    // Directory class = default class of files created inside it later.
    if !setCompleteUnlessOpen(path: path) { failed += 1 }
    let fm = FileManager.default
    let names = (try? fm.contentsOfDirectory(atPath: path)) ?? []
    var converted = 0
    for name in names {
      let filePath = (path as NSString).appendingPathComponent(name)
      var isDir: ObjCBool = false
      guard fm.fileExists(atPath: filePath, isDirectory: &isDir), !isDir.boolValue else {
        continue
      }
      let current = (try? fm.attributesOfItem(atPath: filePath))?[.protectionKey]
        as? FileProtectionType
      if current == .completeUnlessOpen { continue }
      if setCompleteUnlessOpen(path: filePath) { converted += 1 } else { failed += 1 }
    }
    os_log("[FileProtection] attachments dir: %{public}d file(s) converted, %{public}d failure(s)",
           converted, failed)
    return failed
  }
}
