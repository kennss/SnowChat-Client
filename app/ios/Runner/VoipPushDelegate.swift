//
// @file        VoipPushDelegate.swift
// @description The app's half of an incoming VoIP push (design Documentation/TO-DO/2026-12-18-native-callkit-design.md
//              §6.1, §8, §8.1). flutter_native_callkit owns the PKPushRegistry, the CallKit report and the push
//              rules 1–4; this delegate only decides, synchronously on the plugin queue, whether a push can
//              become a call: the payload must carry a call id and a push nonce, both UUIDs, and the device must
//              have been unlocked since it started (SC-48 BFU, KeychainUnlockProbe). Anything else is
//              .reportAndFail — the plugin reports it and ends it at once (or reuses the live call's UUID), so
//              PushKit's report duty is met without a window that can never connect.
//              Replaces the decision part of VoipPushBridge.swift (created 2026-04-29, deleted 2026-12-19); the
//              unlock probe is moved here unchanged.
// @author      Kennt Kim
// @company     Calida Lab
// @created     2026-12-19
// @lastUpdated 2026-12-19
//
// @functions
//  - VoipPushDelegate.start(): writes the unlock probe now and on every protected-data cue (call once at launch)
//  - VoipPushDelegate.nativeCallKitDecide(_:): .report(callId, extra [pushNonce]) or .reportAndFail
//  - VoipPushDelegate.decision(for:beforeFirstUnlock:): the payload rules with the BFU test passed in (unit-tested)
//  - VoipPushDelegate.lowercaseUuid(_:): a lower-cased 8-4-4-4-12 hex UUID string, or nil
//  - KeychainUnlockProbe.ensure() / isBeforeFirstUnlock(): the BFU test (attributes only, no secret is read)
//
// Notes:
//  - Server payload (Zero-Knowledge, core/call/CLAUDE.md §2.6.1): { type: "incoming_call", nonce, expiresAt,
//    callId } — no caller. callId is optional on the server (voipPushMessage.ts) but every supported sender
//    (build 1019+) sends it; a push without one cannot ring (I-1: the CallKit window id is the call id).
//  - Ids are lower-cased here: the plugin takes only lowercase UUIDs (I-1) and the server makes them lowercase.
//  - pushNonceKey is "pushNonce", the same extra key as on Android (voip_push_handler.dart).
//  - Nothing about a push (ids, nonce, payload) is logged — fixed text and keychain status codes only.
//  - The keychain lookups are attributes-only and run inside PushKit's report deadline; design §6.1 rule 1
//    puts the BFU test in this delegate (1016 on device: 0.18 s from push to the ended report).
//

import Foundation
import Security
import UIKit
import flutter_native_callkit
import os.log

/// Tells whether the device has been unlocked since it started (SC-48 BFU,
/// design 2026-11-30-audit-1130-fixes-design.md §3.5-1).
///
/// Before the first unlock a keychain lookup that has to open an item of the
/// AfterFirstUnlock classes fails with errSecInteractionNotAllowed (-25308);
/// after it such items open, locked or not (1016 on device: -25308 in BFU,
/// the call reported and ended in 0.18 s). Two lookups, both returning
/// attributes only — no secret value is ever read:
///  1. the probe's own item (a single byte, not a secret), written the
///     first time protected data is available;
///  2. when that item does not exist yet (an update installed and the device
///     restarted before the app ran — 1016 on device: the lookup said "not
///     found" in BFU and the call rang as before), any generic-password item
///     of this app with the accessibility every app key has
///     (AfterFirstUnlockThisDeviceOnly, secure_storage.dart).
/// UIApplication.isProtectedDataAvailable cannot tell this — it is false on
/// any locked device, also after the first unlock.
private enum KeychainUnlockProbe {
    // The service and account names are unchanged from VoipPushBridge, so the
    // item written by earlier builds is found.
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
            os_log("[VoipPush] unlock probe not written status=%{public}d", log: log, type: .default, status)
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
            os_log("[VoipPush] unlock probe own=%{public}d — before first unlock", log: log, type: .default, own)
            return true
        }
        if own != errSecItemNotFound {
            os_log("[VoipPush] unlock probe own=%{public}d", log: log, type: .default, own)
            return false
        }
        let any = lookup(anyAppKey)
        os_log("[VoipPush] unlock probe own=%{public}d any=%{public}d", log: log, type: .default, own, any)
        return any == errSecInteractionNotAllowed
    }
}

/// Decides each VoIP push for flutter_native_callkit. Held strongly by the
/// plugin from NativeCallKit.start on (and by AppDelegate).
final class VoipPushDelegate: NativeCallKitPushDelegate {

    /// The key of the push nonce in the call's extra — the same key on
    /// Android, so the Dart facade reads one key on both platforms.
    static let pushNonceKey = "pushNonce"

    private static let log = OSLog(subsystem: "ai.calidalab.snowchat", category: "voip.push")

    /// The protectedDataDidBecomeAvailable observer (kept for the process).
    private var unlockObserver: NSObjectProtocol?

    /// SC-48 BFU: the unlock probe exists from the first launch on; a launch
    /// before the first unlock (a PushKit cold start) writes it on the first
    /// unlock. Main thread, once, from didFinishLaunching.
    func start() {
        KeychainUnlockProbe.ensure()
        guard unlockObserver == nil else { return }
        unlockObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.protectedDataDidBecomeAvailableNotification,
            object: nil,
            queue: .main
        ) { _ in
            KeychainUnlockProbe.ensure()
        }
    }

    // MARK: NativeCallKitPushDelegate

    /// On the plugin queue, synchronously, for every VoIP push.
    func nativeCallKitDecide(_ payload: [AnyHashable: Any]) -> NativeCallKitPushDecision {
        return VoipPushDelegate.decision(for: payload, beforeFirstUnlock: KeychainUnlockProbe.isBeforeFirstUnlock)
    }

    // MARK: Rules

    /// The payload checks first (no keychain work for a push that cannot ring
    /// anyway), then the BFU test (SC-48: before the first unlock the app can
    /// read none of its keys — nothing could open the invite or answer it, so
    /// a ringing window could only be accepted into a call that never
    /// connects).
    static func decision(
        for payload: [AnyHashable: Any],
        beforeFirstUnlock: () -> Bool
    ) -> NativeCallKitPushDecision {
        guard let callId = lowercaseUuid(payload["callId"]),
              let nonce = lowercaseUuid(payload["nonce"]) else {
            os_log("[VoipPush] push without a valid call id and nonce — not a call", log: log, type: .default)
            return .reportAndFail
        }
        if beforeFirstUnlock() {
            os_log("[VoipPush] before first unlock — not a call", log: log, type: .default)
            return .reportAndFail
        }
        return .report(callId: callId, extra: [pushNonceKey: nonce])
    }

    /// [value] lower-cased when it is a UUID string (8-4-4-4-12 hex digits),
    /// else nil.
    static func lowercaseUuid(_ value: Any?) -> String? {
        guard let s = (value as? String)?.lowercased() else { return nil }
        let bytes = Array(s.utf8)
        guard bytes.count == 36 else { return nil }
        for (i, b) in bytes.enumerated() {
            switch i {
            case 8, 13, 18, 23:
                if b != UInt8(ascii: "-") { return nil }
            default:
                let digit = b >= UInt8(ascii: "0") && b <= UInt8(ascii: "9")
                let hex = b >= UInt8(ascii: "a") && b <= UInt8(ascii: "f")
                if !digit && !hex { return nil }
            }
        }
        return s
    }
}
