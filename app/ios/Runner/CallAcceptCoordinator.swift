//
// @file        CallAcceptCoordinator.swift
// @description The native side of a VoIP CallKit accept (Phase E-2 v3.1,
//              reduced 2026-12-01 — SC-48). It fulfils the CXAnswerCallAction
//              at once and keeps the process alive for Dart: a background task
//              and a 30 s watchdog. The accept itself — fetching the pending
//              envelopes and answering the call — is Dart's
//              (CallNotifier.acceptPendingVoipCall).
//
//              Responsibilities (all idempotent per nonce):
//                1. handleAccept(nonce): fulfill the CXAnswerCallAction
//                   IMMEDIATELY on the calling main thread (P2 — caller is on
//                   main per CXProvider contract; deferring to async risks
//                   exceeding Apple's 5s deadline on cold launches), then
//                   start a background task + 30 s watchdog.
//                2. watchdog / background-task expiry → expirePending: the
//                   task ends; CallKit is dismissed only when it holds no
//                   call at all (active-call guard, +275). The watchdog never
//                   closes the accepted window itself — while it is up it
//                   counts as an active call; a window whose invite is gone is
//                   closed by Dart's 410 branch.
//                3. completedNonces: ledger of (nonce → reason) for
//                   idempotency. action.fulfill | watchdog | bgTaskExpired |
//                   ringerTimeout.
//                4. pruneOld (P5): on each handleAccept entry, drop ledger
//                   entries older than 1 hour to bound memory growth.
//
//              Zero-Trace (§23): only nonce.prefix(8) is logged.
//
// @author      Kennt Kim
// @company     Calida Lab
// @created     2026-04-30
// @lastUpdated 2026-12-01 (SC-48: the native fetch is gone — no URLSession fetch of
//              /calls/pending, no keychain token read (SecureStorageReader), no
//              voipAcceptedEnvelopes drain to Dart, no setBaseUrl, no BFU re-fetch observer,
//              no soft cleanup; 1009's iOS accept never used it (the auth_token it read was
//              never written), and making it work would have raced Dart's own fetch for the
//              one-shot envelopes. Kept: fulfil, background task, watchdog, active-call guard).
//              Earlier 2026-11-30 (the pending-envelope fetch carries X-SnowChat-Build from the
//              bundle's CFBundleVersion). Earlier 2026-05-11 (active-call guard in
//              expirePending_locked — skip endAllCalls when an active call is detected (plugin
//              activeCalls() first, CXCallController() throwaway second); logSafe via
//              os_log("%{public}@") — NSLog interpolation was redacted to <private>.)
//
// @functions
//  - handleAccept(nonce, action, call): fulfill + background task + watchdog
//  - expirePending(nonce, reason): end the background task; dismiss CallKit only when it holds no call
//  - pruneOld_locked(): TTL prune of ledger maps
//  - logSafe(_): nonce.prefix(8) only logger
//

import Foundation
import UIKit
import CallKit
import flutter_callkit_incoming
import os.log

@objc final class CallAcceptCoordinator: NSObject {

    // MARK: – Constants

    /// P3: 30s. Matches the de-facto UIApplication beginBackgroundTask budget
    /// on locked iOS — the window Dart has to start after an accept.
    private static let watchdogTimeout: TimeInterval = 30

    /// P5: ledger prune horizon. Anything older than this on the next
    /// handleAccept entry is dropped from completedNonces and
    /// handleAcceptTimeByNonce so the maps don't grow unbounded.
    private static let ledgerPruneAge: TimeInterval = 3600

    private static let queueLabel = "ai.calidalab.snowchat.voip.coordinator"

    // MARK: – Static shared state (Lock via accessQueue)

    private static let accessQueue = DispatchQueue(label: queueLabel)

    /// nonce → DispatchWorkItem watchdog (30s single-attempt).
    private static var watchdogs: [String: DispatchWorkItem] = [:]

    /// nonce → UIBackgroundTaskIdentifier (kept alive until expire).
    private static var bgTaskByNonce: [String: UIBackgroundTaskIdentifier] = [:]

    /// nonce → ledger ("action.fulfill"|"watchdog"|"bgTaskExpired"|"ringerTimeout").
    /// Any subsequent re-entry on the same nonce is a no-op.
    private static var completedNonces: [String: String] = [:]

    /// nonce → handleAccept timestamp. Used by the prune sweep.
    private static var handleAcceptTimeByNonce: [String: Date] = [:]

    // MARK: – Public entry points

    /// Called from AppDelegate.onAccept (CallkitIncomingAppDelegate). Per
    /// CXProvider contract this fires on the main thread. P2: fulfill
    /// IMMEDIATELY on main BEFORE any async hop so iOS reports the call as
    /// answered within its 5s deadline even on cold launches where the main
    /// thread is busy bootstrapping the Flutter engine.
    @objc public static func handleAccept(nonce: String,
                                          action: CXAnswerCallAction,
                                          call: Call) {
        // P2: fulfill on main (caller is main per CXProvider contract). Setup
        // work below is allowed to slip onto the access queue.
        action.fulfill()

        accessQueue.async {
            // P5: opportunistic ledger prune. Cheap when small, bounds growth.
            pruneOld_locked()

            // Idempotency guard: same accept replayed (e.g. user double-taps).
            // After P2 the action is already fulfilled — second action.fulfill()
            // would be a contract violation, so we just skip setup silently.
            if let prev = completedNonces[nonce] {
                logSafe("handleAccept ignored — already completed:\(prev) nonce=\(nonce.prefix(8))")
                return
            }

            handleAcceptTimeByNonce[nonce] = Date()
            startBackgroundTask(for: nonce)
            startWatchdog(for: nonce)
            completedNonces[nonce] = "action.fulfill"
            logSafe("handleAccept fulfill nonce=\(nonce.prefix(8))")
        }
    }

    // MARK: – Background task + watchdog

    private static func startBackgroundTask(for nonce: String) {
        let task = UIApplication.shared.beginBackgroundTask(withName: "voip-\(nonce.prefix(8))") {
            CallAcceptCoordinator.expirePending(nonce: nonce, reason: "bgTaskExpired")
        }
        bgTaskByNonce[nonce] = task
    }

    private static func endBackgroundTask(for nonce: String) {
        if let task = bgTaskByNonce.removeValue(forKey: nonce),
           task != .invalid {
            UIApplication.shared.endBackgroundTask(task)
        }
    }

    private static func startWatchdog(for nonce: String) {
        let work = DispatchWorkItem {
            CallAcceptCoordinator.accessQueue.async {
                guard CallAcceptCoordinator.completedNonces[nonce] == "action.fulfill" else {
                    return
                }
                logSafe("watchdog fire — expire nonce=\(nonce.prefix(8))")
                expirePending_locked(nonce: nonce, reason: "watchdog")
            }
        }
        watchdogs[nonce] = work
        accessQueue.asyncAfter(deadline: .now() + watchdogTimeout, execute: work)
    }

    // MARK: – P5 ledger prune (caller must hold accessQueue)

    private static func pruneOld_locked() {
        let cutoff = Date().addingTimeInterval(-ledgerPruneAge)
        let stale = handleAcceptTimeByNonce.filter { $0.value < cutoff }.keys
        for nonce in stale {
            handleAcceptTimeByNonce.removeValue(forKey: nonce)
            completedNonces.removeValue(forKey: nonce)
        }
    }

    // MARK: – Expire path

    @objc public static func expirePending(nonce: String, reason: String) {
        accessQueue.async { expirePending_locked(nonce: nonce, reason: reason) }
    }

    /// Caller must hold accessQueue.
    private static func expirePending_locked(nonce: String, reason: String) {
        watchdogs.removeValue(forKey: nonce)?.cancel()
        endBackgroundTask(for: nonce)
        completedNonces[nonce] = reason
        // Dismiss CallKit only when it holds no call at all.
        //
        // Active-call guard (2026-05-11): Dart may have accepted the call by
        // now — iOS clamps the 30 s background task while the user talks, and
        // dismissing then would kill the live call. The accepted window
        // itself also counts while it is up, so this never closes it: a
        // window whose invite is gone is closed by Dart (410 branch, SC-48).
        //
        // Defense-in-depth: two state sources, must both be empty to dismiss.
        // (a) plugin.activeCalls() — reads the fork's PERSISTENT CallController
        //     (alive since launch), so .callObserver.calls is fully synced.
        // (b) CXCallController() throwaway — backup; a cold instance can
        //     race-return empty on first read.
        DispatchQueue.main.async {
            let plugin = SwiftFlutterCallkitIncomingPlugin.sharedInstance
            let pluginCalls = plugin?.activeCalls() ?? []
            let pluginActive = !pluginCalls.isEmpty
            let systemActive = CXCallController().callObserver.calls.contains { !$0.hasEnded }
            if pluginActive || systemActive {
                CallAcceptCoordinator.logSafe(
                    "expirePending \(reason) — active call present "
                    + "(plugin=\(pluginActive) system=\(systemActive)), skip endAllCalls "
                    + "nonce=\(nonce.prefix(8))"
                )
            } else {
                CallAcceptCoordinator.logSafe(
                    "expirePending \(reason) — no active call, dismiss CallKit "
                    + "nonce=\(nonce.prefix(8))"
                )
                plugin?.endAllCalls()
            }
        }
        logSafe("expirePending \(reason) nonce=\(nonce.prefix(8))")
    }

    // MARK: – Logging (Zero-Trace)

    /// Unified-logging channel. Swift NSLog interpolates the message via `%@`
    /// which iOS auto-redacts to `<private>` in Console.app. os_log with
    /// `%{public}@` keeps Zero-Trace (only nonce.prefix(8) ever reaches the
    /// message) while making the trace visible to Console.app filters.
    private static let osLog = OSLog(
        subsystem: "ai.calidalab.snowchat",
        category: "voip.coordinator"
    )

    private static func logSafe(_ msg: String) {
        os_log("[CallAcceptCoordinator] %{public}@", log: osLog, type: .default, msg)
    }
}
