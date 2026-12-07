//
// @file        VoipPushBridge.swift
// @description PushKit (VoIP) registry + handoff to flutter_callkit_incoming.
//              iOS only. Phase E-2 (Apple Dev cert activated 2026-04-28,
//              .p8 + APNs key in prod).
//
//              Flow:
//                1. AppDelegate instantiates this bridge after Flutter engine init.
//                2. PKPushRegistry registers for type=.voIP.
//                3. didUpdate(pushCredentials) → forward token to plugin via
//                   setDevicePushTokenVoIP — triggers Dart onEvent
//                   actionDidUpdateDevicePushTokenVoip → Dart side uploads to server.
//                4. didReceiveIncomingPushWith(payload) → build CallKit Data dict +
//                   call SwiftFlutterCallkitIncomingPlugin.sharedInstance.showCallkitIncoming
//                   with fromPushKit:true. completion() must fire within ~5s or iOS kills app.
//
//              Zero-Knowledge / §2.6.1: payload from server is nonce-only.
//              CallKit displays "SnowChat Call" anonymous. Once the main
//              isolate has decrypted the invite, CallNotifier may rename the
//              window with the name this phone knows for the caller
//              (updateCallerName; setting "Show caller name on calls").
//              The push's callId (Z-fix, core/call/CLAUDE.md §2.6.2) is held in
//              memory against the window's nonce (SC-36) — the narrowed Fix B
//              and the accept routing need to know a window's call.
//              includesCallsInRecents is false (core/call/CLAUDE.md §7.1): this
//              report is often the first CallKit call of the process, and it
//              is the one that creates the plugin's CXProvider configuration.
//
// @author      Kennt Kim
// @company     Calida Lab
// @created     2026-04-29
// @lastUpdated 2026-12-06 (KeychainUnlockProbe also looks at the app's own keys when its item does
//              not exist yet — an update installed and the device restarted before the app ran rang as
//              before on 1016; the probe's status codes go to os_log as public values).
//              Earlier 2026-12-06 (SC-48 BFU: a push that arrives before the first unlock after a
//              boot is reported and at once ended as failed (fork reportUnanswerableIncoming) —
//              the app can read none of its keys then, and the accepted-looking window it used
//              to leave neither reached the caller nor closed when the caller hung up. Told by
//              KeychainUnlockProbe: a one-byte, non-secret keychain item of this bridge with the
//              same accessibility as the app's keys; errSecInteractionNotAllowed = before the
//              first unlock). Earlier 2026-12-01 (SC-36: the call id the push carries is kept in process memory per
//              nonce (callIdByNonce) — Dart reads it over snowchat/voip_native (pushCallIds) to
//              know which call a PushKit window belongs to; dropped when that call ends
//              (AppDelegate onDecline / onEnd / onTimeOut), all of it on a CallKit reset; never
//              put in CallKit's extra (the plugin folds extra into the handle); the nonce is
//              not logged). Earlier 2026-11-23 (ios.includesCallsInRecents = false — the PushKit report
//              created the CXProvider with the plugin's default (true), so calls went to
//              the Phone app's Recents)
//

import Foundation
import PushKit
import Security
import UIKit
import flutter_callkit_incoming
import os.log

/// Tells whether the device has been unlocked since it started (SC-48 BFU,
/// design 2026-11-30-audit-1130-fixes-design.md §3.5-1).
///
/// Before the first unlock a keychain lookup that has to open an item of the
/// AfterFirstUnlock classes fails with errSecInteractionNotAllowed (-25308);
/// after it such items open, locked or not (1016 on device: -25308 in BFU,
/// the call reported and ended in 0.18 s). Two lookups, both returning
/// attributes only — no secret value is ever read:
///  1. this bridge's own item (a single byte, not a secret), written the
///     first time protected data is available;
///  2. when that item does not exist yet (an update installed and the device
///     restarted before the app ran — 1016 on device: the lookup said "not
///     found" in BFU and the call rang as before), any generic-password item
///     of this app with the accessibility every app key has
///     (AfterFirstUnlockThisDeviceOnly, secure_storage.dart).
/// UIApplication.isProtectedDataAvailable cannot tell this — it is false on
/// any locked device, also after the first unlock.
private enum KeychainUnlockProbe {
    private static let ownItem: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "ai.calidalab.snowchat.unlock-probe",
        kSecAttrAccount as String: "probe",
    ]

    private static let anyAppKey: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
    ]

    private static let log = OSLog(subsystem: "ai.calidalab.snowchat", category: "voip.push")

    /// Writes the own item when it is missing. A no-op before the first
    /// unlock (the write fails there and is tried again on the next cue).
    static func ensure() {
        var lookup = ownItem
        lookup[kSecMatchLimit as String] = kSecMatchLimitOne
        guard SecItemCopyMatching(lookup as CFDictionary, nil) == errSecItemNotFound else { return }
        var item = ownItem
        item[kSecValueData as String] = Data([1])
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(item as CFDictionary, nil)
        if status != errSecSuccess && status != errSecDuplicateItem {
            os_log("[VoipPushBridge] unlock probe not written status=%{public}d", log: log, type: .default, status)
        }
    }

    /// Attributes-only lookup of one item matching [query].
    private static func lookup(_ query: [String: Any]) -> OSStatus {
        var q = query
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        q[kSecReturnAttributes as String] = true
        var result: CFTypeRef?
        return SecItemCopyMatching(q as CFDictionary, &result)
    }

    /// True only when the keychain says the device was not unlocked since it
    /// started. Any other answer (found, nothing to look at, an other error)
    /// is false: the push takes the normal path. Only status codes are
    /// logged.
    static func isBeforeFirstUnlock() -> Bool {
        let own = lookup(ownItem)
        if own == errSecInteractionNotAllowed {
            os_log("[VoipPushBridge] unlock probe own=%{public}d — before first unlock", log: log, type: .default, own)
            return true
        }
        if own != errSecItemNotFound {
            os_log("[VoipPushBridge] unlock probe own=%{public}d", log: log, type: .default, own)
            return false
        }
        let any = lookup(anyAppKey)
        os_log("[VoipPushBridge] unlock probe own=%{public}d any=%{public}d", log: log, type: .default, own, any)
        return any == errSecInteractionNotAllowed
    }
}

@objc class VoipPushBridge: NSObject, PKPushRegistryDelegate {

    private var registry: PKPushRegistry?

    // MARK: SC-36 — PushKit window → call id (main thread only)

    /// lower-case PushKit nonce (the CallKit window id) → the call id the
    /// push carried (lower-case UUID), or "" when it carried none. Process
    /// memory only, never persisted, never logged. Bounded: at most
    /// [maxCallIds] entries, the oldest dropped first (a call ends long
    /// before that many ring).
    private static var callIdByNonce: [String: String] = [:]
    private static var nonceOrder: [String] = []
    private static let maxCallIds = 16

    private static let uuidPattern = try! NSRegularExpression(
        pattern: "^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$"
    )

    private static func isLowerUuid(_ s: String) -> Bool {
        let range = NSRange(s.startIndex..<s.endIndex, in: s)
        return uuidPattern.firstMatch(in: s, range: range) != nil
    }

    private static func remember(nonce: String, callId: String) {
        let key = nonce.lowercased()
        if callIdByNonce[key] == nil {
            nonceOrder.append(key)
        }
        callIdByNonce[key] = callId
        while nonceOrder.count > maxCallIds {
            let oldest = nonceOrder.removeFirst()
            callIdByNonce.removeValue(forKey: oldest)
        }
    }

    /// The call of this window ended — its entry goes. Main thread.
    @objc static func forget(nonce: String) {
        let key = nonce.lowercased()
        guard callIdByNonce.removeValue(forKey: key) != nil else { return }
        nonceOrder.removeAll { $0 == key }
    }

    /// CallKit reset every call. Main thread.
    @objc static func forgetAll() {
        callIdByNonce.removeAll()
        nonceOrder.removeAll()
    }

    /// Read by Dart (VoipNativeBridge "pushCallIds"). Main thread.
    @objc static func pushCallIds() -> [String: String] {
        return callIdByNonce
    }

    /// Dedicated serial queue for PKPushRegistry callbacks (Signal pattern,
    /// `org.signal.push-registration`). iOS 15+ has been observed to silently
    /// drop voip pushes when the registry is bound to `.main` — reports across
    /// Signal-iOS, Apple Forum thread/690569, and react-native-callkeep #148.
    /// Plugin calls (showCallkitIncoming) are dispatched back to main inside
    /// the delegate body since CallKit / CXProvider must run on main.
    private static let pushKitQueue = DispatchQueue(label: "com.calidalab.snowchat.pushkit")

    @objc public func start() {
        let registry = PKPushRegistry(queue: VoipPushBridge.pushKitQueue)
        registry.delegate = self
        registry.desiredPushTypes = [.voIP]
        self.registry = registry
        NSLog("[VoipPushBridge] PKPushRegistry started (queue=com.calidalab.snowchat.pushkit)")

        // SC-48 BFU: the unlock probe exists from the first launch on; a
        // launch before the first unlock (a PushKit cold start) writes it on
        // the first unlock.
        KeychainUnlockProbe.ensure()
        NotificationCenter.default.addObserver(
            forName: UIApplication.protectedDataDidBecomeAvailableNotification,
            object: nil,
            queue: .main
        ) { _ in
            KeychainUnlockProbe.ensure()
        }

        // Diagnostic: poll for an existing token (set on a previous launch).
        // PKPushRegistry can return the cached token here even before
        // didUpdate fires for the new session. Helpful to distinguish
        // "never registered" from "registered but didUpdate not fired yet".
        DispatchQueue.main.asyncAfter(deadline: .now() + 5.0) { [weak self] in
            guard let self = self else { return }
            if let cred = self.registry?.pushToken(for: .voIP) {
                let hex = cred.map { String(format: "%02x", $0) }.joined()
                NSLog("[VoipPushBridge] poll(5s): cached voIP token len=\(hex.count) — pushing to plugin")
                SwiftFlutterCallkitIncomingPlugin.sharedInstance?.setDevicePushTokenVoIP(hex)
            } else {
                NSLog("[VoipPushBridge] poll(5s): no cached voIP token (registry didn't deliver yet)")
            }
        }
    }

    // MARK: PKPushRegistryDelegate

    /// PushKit token published — forward to plugin so Dart side uploads to server.
    public func pushRegistry(_ registry: PKPushRegistry,
                             didUpdate pushCredentials: PKPushCredentials,
                             for type: PKPushType) {
        NSLog("[VoipPushBridge] didUpdate FIRED (type=\(type.rawValue))")
        guard type == .voIP else { return }
        let tokenHex = pushCredentials.token
            .map { String(format: "%02x", $0) }
            .joined()
        NSLog("[VoipPushBridge] didUpdate voIP token len=\(tokenHex.count)")
        // The plugin stores the token + emits ACTION_DID_UPDATE_DEVICE_PUSH_TOKEN_VOIP
        // event on Dart side, which we listen to in voip_push_service.dart and
        // POST /devices/:deviceId/voip-token.
        if SwiftFlutterCallkitIncomingPlugin.sharedInstance == nil {
            NSLog("[VoipPushBridge] WARN: plugin sharedInstance nil — token will not reach Dart")
        }
        SwiftFlutterCallkitIncomingPlugin.sharedInstance?.setDevicePushTokenVoIP(tokenHex)
    }

    public func pushRegistry(_ registry: PKPushRegistry,
                             didInvalidatePushTokenFor type: PKPushType) {
        guard type == .voIP else { return }
        NSLog("[VoipPushBridge] PushKit token invalidated")
        // Tell Dart so it can clear the server-side voipPushToken (best-effort).
        SwiftFlutterCallkitIncomingPlugin.sharedInstance?.setDevicePushTokenVoIP("")
    }

    /// Incoming VoIP push. iOS gives us ~5s in the same run loop to call
    /// reportNewIncomingCall, otherwise callservicesd silently throttles us.
    /// Apple Forum thread/758973: repeated misses → "VoIP push for app dropped
    /// on the floor" until reinstall / reboot / 24h cool-down.
    public func pushRegistry(_ registry: PKPushRegistry,
                             didReceiveIncomingPushWith payload: PKPushPayload,
                             for type: PKPushType,
                             completion: @escaping () -> Void) {
        guard type == .voIP else { completion(); return }

        // Server payload (Zero-Knowledge): { type:"incoming_call", nonce, expiresAt }
        let dict = payload.dictionaryPayload
        let nonce = (dict["nonce"] as? String ?? UUID().uuidString).lowercased()
        // The invite's call id (Z-fix echo). Kept only when UUID-shaped.
        let pushedCallId = (dict["callId"] as? String)?.lowercased() ?? ""
        let callId = VoipPushBridge.isLowerUuid(pushedCallId) ? pushedCallId : ""
        NSLog("[VoipPushBridge] didReceive incoming call push")

        // Build the plugin's expected NSDictionary. The same dict on every
        // path, the BFU one included: the plugin creates its CXProvider once
        // per process from the first call it is given (initCallkitProvider).
        // Anonymous display per §2.6.1 ("SnowChat Call" / handle:"").
        // The push carries no caller; the main
        // isolate names the window after it decrypts the invite, if the user
        // lets it (CallNotifier → CallKitManager.updateCallerName).
        // iconName intentionally OMITTED — `Unable to load icon` warning during
        // the deadline window slows the cold-launch path. CallKit falls back
        // to default icon, which is fine for nonce-only display.
        let params: [String: Any] = [
            "id": nonce,
            "nameCaller": "SnowChat Call",
            "appName": "SnowChat",
            "handle": "",
            "type": 0, // 0 = audio
            "duration": 60000,
            "textAccept": "Accept",
            "textDecline": "Decline",
            "missedCallNotification": [
                "showNotification": false,
                "isShowCallback": false,
                "subtitle": ""
            ],
            "ios": [
                "handleType": "generic",
                "supportsVideo": false,
                "maximumCallGroups": 1,
                "maximumCallsPerCallGroup": 1,
                "audioSessionMode": "voiceChat",
                "audioSessionActive": true,
                "audioSessionPreferredSampleRate": 44100.0,
                "audioSessionPreferredIOBufferDuration": 0.005,
                "supportsDTMF": false,
                "supportsHolding": false,
                "supportsGrouping": false,
                "supportsUngrouping": false,
                // §7.1: never write SnowChat calls to the Phone app's Recents.
                "includesCallsInRecents": false,
                "ringtonePath": "system_ringtone_default"
            ]
        ]

        // SC-48 BFU (§3.5-1): before the first unlock the app can read none of
        // its keys — Dart startup waits, nothing can open the invite or answer
        // it. A ringing window there could only be accepted into a call that
        // never connects (the caller keeps ringing, and a hang-up cannot close
        // it). iOS still wants the push reported: report it, end it as failed.
        // The caller's no-answer timeout ends its side; after the unlock the
        // queued call_end adds the missed-call row. Not remembered in
        // callIdByNonce — there is no window to match.
        if KeychainUnlockProbe.isBeforeFirstUnlock() {
            NSLog("[VoipPushBridge] before first unlock — call reported and ended")
            DispatchQueue.main.sync {
                let data = flutter_callkit_incoming.Data(args: params as NSDictionary)
                SwiftFlutterCallkitIncomingPlugin.sharedInstance?.reportUnanswerableIncoming(data)
            }
            completion()
            return
        }

        // CallKit / CXProvider must run on the main thread. We're on the
        // dedicated pushKitQueue here, so dispatch synchronously to main and
        // hold the PushKit completion until showCallkitIncoming returns.
        // `sync` (not `async`) keeps us inside the same run-loop window iOS
        // measures, so reportNewIncomingCall fires within the deadline.
        DispatchQueue.main.sync {
            VoipPushBridge.remember(nonce: nonce, callId: callId)
            let data = flutter_callkit_incoming.Data(args: params as NSDictionary)
            SwiftFlutterCallkitIncomingPlugin.sharedInstance?.showCallkitIncoming(data, fromPushKit: true)
        }
        completion()
    }
}
