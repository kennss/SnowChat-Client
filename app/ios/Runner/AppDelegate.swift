//
// @file        AppDelegate.swift
// @description iOS app entry point: Flutter engine setup and the app's own
//              MethodChannel bridges (AI, translation, downloads, VoIP, device
//              capability, file protection). Phase E-2 v3.1: CallkitIncomingAppDelegate
//              conform → CXAnswerCallAction handoff to CallAcceptCoordinator.
//              VoipNativeBridge registration mirrored in both engine-bridge paths
//              (CM-2 audit fix).
// @author      Kennt Kim
// @company     Calida Lab
// @created     2026-03-29
// @lastUpdated 2026-12-10 (R-06 F-40: the APNs registration line carries no token bytes — os_log with a fixed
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
//  - AppDelegate.application(_:didFinishLaunchingWithOptions:): launch setup + APNs alert registration
//  - AppDelegate.didInitializeImplicitFlutterEngine(_:): plugin registration and the app's bridges once the engine is up
//  - AppDelegate.onAccept(_:_:): CallKit accept hand-off to CallAcceptCoordinator (nonce in lower case)
//  - AppDelegate.onDecline(_:_:) / onEnd(_:_:) / onTimeOut(_:): CallKit lifecycle
//  - AppDelegate.didActivate/DeactivateAudioSession(_:): CallKit audio session → Dart bridge
//  - AppDelegate.providerDidReset(): CallKit system reset → Dart cleanup
//  - AppDelegate.application(_:didRegisterForRemoteNotificationsWithDeviceToken:): APNs alert token → FirebaseMessaging forward (v215)
//  - AppDelegate.application(_:didFailToRegisterForRemoteNotificationsWithError:): APNs register failure log (v215)
//  - AppDelegate.registerFileProtectionChannel(messenger:): snowchat/file_protection (backup exclusion, CompleteUnlessOpen)
//  - AppDelegate.registerSecureClipboardChannel(messenger:): snowchat/secure_clipboard (localOnly, expirationDate)
//  - AppDelegate.application(_:shouldAllowExtensionPointIdentifier:): no App Store keyboards while the switch is on
//  - AppDelegate.registerKeyboardExtensionsChannel(messenger:): snowchat/keyboard_extensions (the switch's value)
//

import AVFoundation
import os.log
import CallKit
import FirebaseMessaging
import Flutter
import UIKit
import UniformTypeIdentifiers
import flutter_callkit_incoming
import flutter_local_notifications

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate, CallkitIncomingAppDelegate {

  /// Phase 10: llama.cpp AI bridge
  private var llamaBridge: LlamaBridge?
  /// Phase 10: Apple Translation API bridge
  private var translationBridge: AnyObject?
  /// Phase 10: Foreground URLSession downloader for large AI models
  private var foregroundDownloader: IOSForegroundDownloader?
  /// Phase E-2 (2026-04-29): PushKit VoIP — wakes the app on incoming call
  /// when backgrounded/locked. Registered after Flutter engine init so the
  /// plugin's sharedInstance is available.
  private var voipPushBridge: VoipPushBridge?

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    // Required for flutter_local_notifications to display notifications
    // while the app is in the foreground. FlutterAppDelegate already
    // conforms to UNUserNotificationCenterDelegate — this line activates it.
    UNUserNotificationCenter.current().delegate = self as UNUserNotificationCenterDelegate

    // 2026-04-29 reverted: starting voipPushBridge here ran BEFORE
    // GeneratedPluginRegistrant, so SwiftFlutterCallkitIncomingPlugin.sharedInstance
    // was nil when PKPushRegistry's didUpdate fired → token was silent-dropped
    // by Optional chaining → DB never received voipPushToken → push gate
    // disabled for the device. start() is re-deferred to
    // didInitializeImplicitFlutterEngine (after plugin load). Cold-launch-by-push
    // race is a separate concern blocked by sandbox unreliability anyway.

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

    // Register the AI bridge + Translation bridge + VoIP bridge
    if let controller = window?.rootViewController as? FlutterViewController {
      let messenger = controller.binaryMessenger
      llamaBridge = LlamaBridge.register(with: messenger)
      if #available(iOS 18.0, *) {
        translationBridge = TranslationBridge.register(with: messenger)
      }
      foregroundDownloader = IOSForegroundDownloader.register(with: messenger)
      // Phase E-2 v3.1: native VoIP bridge (audio session / reset events,
      // the PushKit nonce → call id map).
      VoipNativeBridge.register(with: messenger)
      // Phase E-2: VoIP PushKit. Must come AFTER GeneratedPluginRegistrant so
      // SwiftFlutterCallkitIncomingPlugin.sharedInstance is initialized — else
      // PKPushRegistry's didUpdate silently drops the token (Optional chaining).
      voipPushBridge = VoipPushBridge()
      voipPushBridge?.start()
      // Phase 10 RAM gate (2026-05-06): physical memory query for the AI
      // tile gating in DeviceCapability (Dart). Read once on demand from
      // ProcessInfo.physicalMemory and return raw bytes; conversion to MB
      // and the 7000 MB cutoff live on the Dart side so iOS + Android stay
      // identical.
      registerDeviceCapabilityChannel(messenger: messenger)
      // At-rest level 1 (2026-11-11): backup exclusion + attachment
      // data-protection class for the Dart storage layer.
      registerFileProtectionChannel(messenger: messenger)
      // W-18 (2026-12-08): what the user copies, marked (localOnly, expirationDate).
      registerSecureClipboardChannel(messenger: messenger)
      // 2026-12-08: the "Block third-party keyboards" switch.
      registerKeyboardExtensionsChannel(messenger: messenger)
      NSLog("[AppDelegate] All bridges registered via FlutterViewController")
    } else if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "LlamaBridge") {
      let messenger = registrar.messenger()
      llamaBridge = LlamaBridge.register(with: messenger)
      if #available(iOS 18.0, *) {
        translationBridge = TranslationBridge.register(with: messenger)
      }
      foregroundDownloader = IOSForegroundDownloader.register(with: messenger)
      // Phase E-2 v3.1: mirror the native VoIP bridge in the fallback path
      // too (audit CM-2 — fallback fires on some launches).
      VoipNativeBridge.register(with: messenger)
      // Phase E-2: VoIP PushKit fallback path (engineBridge case — actual
      // code path per field logs). Same plugin-readiness rationale.
      voipPushBridge = VoipPushBridge()
      voipPushBridge?.start()
      // Phase 10 RAM gate (2026-05-06) — mirror in fallback path so cold
      // launches via the engineBridge route still expose the channel.
      registerDeviceCapabilityChannel(messenger: messenger)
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

  // MARK: – CallkitIncomingAppDelegate (Phase E-2 v3.1)
  //
  // Plugin's CXAnswerCallAction handler calls onAccept exactly once per accept.
  // We hand off to CallAcceptCoordinator immediately. Coordinator owns:
  //   - action.fulfill (must happen ≤5s for iOS — coordinator does it on main)
  //   - background task (~30s continued execution, the time Dart has to start)
  //   - 30s watchdog (single-attempt cap, P3 v3.1)
  // The accept itself (fetching the invite, answering) is Dart's (SC-48).
  // uuidString is upper case; the nonce is lower case everywhere else (the
  // server makes it, Dart's pattern takes only that form).
  func onAccept(_ call: Call, _ action: CXAnswerCallAction) {
    let nonce = call.uuid.uuidString.lowercased()
    NSLog("[AppDelegate] onAccept")
    CallAcceptCoordinator.handleAccept(nonce: nonce, action: action, call: call)
  }

  func onDecline(_ call: Call, _ action: CXEndCallAction) {
    NSLog("[AppDelegate] onDecline")
    VoipPushBridge.forget(nonce: call.uuid.uuidString)
    action.fulfill()
  }

  func onEnd(_ call: Call, _ action: CXEndCallAction) {
    NSLog("[AppDelegate] onEnd")
    VoipPushBridge.forget(nonce: call.uuid.uuidString)
    action.fulfill()
  }

  func onTimeOut(_ call: Call) {
    let nonce = call.uuid.uuidString.lowercased()
    NSLog("[AppDelegate] onTimeOut")
    VoipPushBridge.forget(nonce: nonce)
    CallAcceptCoordinator.expirePending(nonce: nonce, reason: "ringerTimeout")
  }

  // Phase 8.2 v2.1 — Audio session CallKit delegation, path B (backup channel).
  // Path A is SwiftFlutterCallkitIncomingPlugin.sendEvent → Dart EventChannel.
  // We use VoipNativeBridge MethodChannel as a second source so Dart's CallService
  // can complete its _audioSessionActivatedCompleter on whichever fires first.
  // Dual-source ensures cold-launch / hot-restart edges are covered.
  func didActivateAudioSession(_ audioSession: AVAudioSession) {
    NSLog("[AppDelegate] didActivateAudioSession sr=\(audioSession.sampleRate)")
    VoipNativeBridge.notifyAudioSessionActivated(sampleRate: audioSession.sampleRate)
  }

  func didDeactivateAudioSession(_ audioSession: AVAudioSession) {
    NSLog("[AppDelegate] didDeactivateAudioSession")
    VoipNativeBridge.notifyAudioSessionDeactivated()
  }

  // Phase 8.2 v2.1 — CallKit system reset hook (airplane mode toggle, callservicesd
  // restart). Triggers Dart-side cleanup of any in-flight call state to avoid
  // dangling CallService / alias map / Completer leaks.
  func providerDidReset() {
    NSLog("[AppDelegate] providerDidReset (system reset) — notifying Dart for cleanup")
    VoipPushBridge.forgetAll()
    VoipNativeBridge.notifySystemReset()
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
    // `Foundation.Data` spelled out — `import flutter_callkit_incoming` exposes
    // its own `Data` class, so an unqualified `Data` is ambiguous.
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

  // MARK: – Device capability (Phase 10 RAM gate, 2026-05-06)
  //
  // Returns ProcessInfo.physicalMemory raw bytes to Dart's
  // DeviceCapability.totalRamMB(). Dart applies the 7000 MB cutoff and
  // surfaces the AI-unavailable dialog on the SnowChat AI tile. iOS
  // reports physicalMemory close to the actual installed RAM (e.g.
  // iPhone 13 4 GB → ~3.74 GB, iPhone 15 Pro 8 GB → ~7.4 GB), so the
  // bytes value passed back is faithful enough to gate on directly.
  private func registerDeviceCapabilityChannel(messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(
      name: "snowchat/device_capability",
      binaryMessenger: messenger
    )
    channel.setMethodCallHandler { call, result in
      switch call.method {
      case "getTotalRamBytes":
        let bytes = ProcessInfo.processInfo.physicalMemory
        // UInt64 → Int64 — iPhone 5s+ is all 64-bit, max physicalMemory
        // we will see on shipping hardware is ~12 GB which fits in Int64.
        result(NSNumber(value: bytes))
      default:
        result(FlutterMethodNotImplemented)
      }
    }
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
