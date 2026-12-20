//
// @file        CallHostDelegate.swift
// @description The app's native call hooks for flutter_native_callkit (design
//              Documentation/TO-DO/2026-12-18-native-callkit-design.md §6.2, §6.3, §8.1): the four audio steps go
//              to WebRTC's RTCAudioSession in manual-audio mode, and each call holds one background task from
//              its answer or its end (whichever comes first) until the app has acknowledged its end. The plugin
//              decides when each step comes (its pairing rule); this class only forwards. Replaces the fork's audio delegate callbacks in AppDelegate and CallAcceptCoordinator
//              (its watchdog, double guard and endAllCalls are gone — design §6.2).
// @author      Kennt Kim
// @company     Calida Lab
// @created     2026-12-19
// @lastUpdated 2026-12-19 (P4 review 3: why the lock is held across beginBackgroundTask, noted at beginTaskIfNone;
//              device test P4, background end: the task also covers a call's end until the app
//              acknowledged it — nativeCallKitEndAcknowledged; before, a decline of a backgrounded app was suspended
//              165 ms after the end, before its call_end left)
//
// @functions
//  - CallHostDelegate.prepareAudio(): useManualAudio = true — call before NativeCallKit.start
//  - CallHostDelegate.nativeCallKitAudio(_:callId:): activate / enableWithoutActivation / deactivate /
//    disableWithoutDeactivation → RTCAudioSession; schedules the activation-count check after a deactivate
//  - CallHostDelegate.nativeCallKitDidAnswer(callId:): begins the call's background task (one per call)
//  - CallHostDelegate.nativeCallKitCallDidEnd(callId:): keeps that task, or begins one before it returns
//  - CallHostDelegate.nativeCallKitEndAcknowledged(callId:): ends the task — the app handled the end (or the
//    plugin dropped it after 35 s)
//  - CallHostDelegate.reportUnbalancedCount(_:): the release diagnostic line and the debug assertion
//  - CallAudioSession: the RTCAudioSession members used here (RTCAudioSession conforms; tests use a fake)
//  - BackgroundTaskPort / ApplicationBackgroundTasks: UIApplication background tasks behind a protocol
//
// Notes:
//  - Threads: every hook runs on the plugin's serial queue (the CXProvider delegate queue, not main). A
//    background task's expiration handler runs on main, the count check on checkQueue — the task table and the
//    audio generation are guarded by lock.
//  - useManualAudio = true is required: without the fork's fake interruption notification WebRTC in automatic
//    mode would start its audio unit (and call setActive itself) before CallKit activates the session — the
//    I-8 / v200 race. With manual audio the unit starts only once isAudioEnabled is true.
//  - Activation-count check (design §6.3): once the session went off, RTCAudioSession.activationCount must
//    come back to 0. It is read deactivationSettleSeconds after the deactivate step, not at once: isAudioEnabled
//    = false stops WebRTC's audio unit on WebRTC's own thread, and that teardown balances the setActive:YES
//    the unit made when it started. A call ended from the system call screen gets CallKit's didDeactivate
//    before the app has closed its media, so an immediate read would see that unit's count still open. The
//    check is skipped when a newer audio step came in between (another call holds the session).
//  - The background task's expiry ends the task only, never a call (design §6.2).
//  - Why the task outlives the end (design §8.1, device test P4): the app handles a call's end after the
//    plugin made it — a user's decline or hang-up on the CallKit screen still needs the app's call_end to the
//    peer (a sender certificate fetch, the seal, the socket). A backgrounded app is suspended as soon as nothing
//    keeps it running (iPhone 13, iOS 27: 165 ms after a lock-screen decline), so the task is begun in the end
//    hook itself, before it returns, and ends only on the app's acknowledgement of the end.
//  - Nothing here logs a call id — fixed text and counts only (I-6, R-06).
//

import AVFoundation
import Foundation
import UIKit
import WebRTC
import flutter_native_callkit
import os.log

/// The RTCAudioSession members the hooks use.
protocol CallAudioSession: AnyObject {
    var useManualAudio: Bool { get set }
    var isAudioEnabled: Bool { get set }
    /// Times setActive:YES (or an external activation) succeeded without a
    /// balanced deactivation.
    var activationCount: Int32 { get }
    func audioSessionDidActivate(_ session: AVAudioSession)
    func audioSessionDidDeactivate(_ session: AVAudioSession)
}

extension RTCAudioSession: CallAudioSession {}

/// UIApplication background tasks, behind a protocol for the unit tests.
protocol BackgroundTaskPort {
    func begin(expiration: @escaping () -> Void) -> UIBackgroundTaskIdentifier
    func end(_ task: UIBackgroundTaskIdentifier)
}

struct ApplicationBackgroundTasks: BackgroundTaskPort {
    /// beginBackgroundTask is safe off the main thread; the name is fixed
    /// (no call id in the system's task list or log).
    func begin(expiration: @escaping () -> Void) -> UIBackgroundTaskIdentifier {
        return UIApplication.shared.beginBackgroundTask(withName: "SnowChat call", expirationHandler: expiration)
    }

    func end(_ task: UIBackgroundTaskIdentifier) {
        UIApplication.shared.endBackgroundTask(task)
    }
}

final class CallHostDelegate: NativeCallKitHostDelegate {

    /// Runs [work] after a delay (seconds), on a queue other than the caller's.
    typealias Schedule = (TimeInterval, @escaping () -> Void) -> Void

    /// How long after a deactivate step the activation count is read (see the
    /// header notes: WebRTC's audio unit teardown is asynchronous).
    static let deactivationSettleSeconds: TimeInterval = 2

    private static let log = OSLog(subsystem: "ai.calidalab.snowchat", category: "voip.host")
    /// Where the activation-count check runs (internal: the init's default
    /// argument names it).
    static let checkQueue = DispatchQueue(label: "ai.calidalab.snowchat.voip.host-check")

    private let audio: CallAudioSession
    private let tasks: BackgroundTaskPort
    private let schedule: Schedule
    private let reportUnbalanced: (Int32) -> Void

    private let lock = NSLock()
    /// call id → its background task (at most one per call at a time). Memory
    /// only, never logged.
    private var taskByCall: [String: UIBackgroundTaskIdentifier] = [:]
    /// Bumped by every step that hands the session to a call; a pending count
    /// check whose generation is old is dropped.
    private var audioGeneration: UInt64 = 0

    init(
        audio: CallAudioSession = RTCAudioSession.sharedInstance(),
        tasks: BackgroundTaskPort = ApplicationBackgroundTasks(),
        schedule: @escaping Schedule = { delay, work in
            CallHostDelegate.checkQueue.asyncAfter(deadline: .now() + delay, execute: work)
        },
        reportUnbalanced: @escaping (Int32) -> Void = CallHostDelegate.reportUnbalancedCount
    ) {
        self.audio = audio
        self.tasks = tasks
        self.schedule = schedule
        self.reportUnbalanced = reportUnbalanced
    }

    /// Manual audio (design §6.3): WebRTC starts its audio unit only when the
    /// hooks below set isAudioEnabled. Main thread, in didFinishLaunching,
    /// before NativeCallKit.start and before any engine can make a track.
    func prepareAudio() {
        audio.useManualAudio = true
    }

    // MARK: NativeCallKitHostDelegate — audio (plugin queue)

    func nativeCallKitAudio(_ step: NativeCallKitAudioStep, callId: String) {
        switch step {
        case .activate(let session):
            bumpGeneration()
            audio.audioSessionDidActivate(session)
            audio.isAudioEnabled = true
        case .enableWithoutActivation:
            // CallKit's didActivate did not come within 2 s: WebRTC activates
            // the session itself (the one I-8 exception, design §6.3).
            bumpGeneration()
            audio.isAudioEnabled = true
            os_log("[CallHost] audio enabled without activation", log: CallHostDelegate.log, type: .default)
        case .deactivate(let session):
            audio.audioSessionDidDeactivate(session)
            audio.isAudioEnabled = false
            let generation = currentGeneration()
            schedule(CallHostDelegate.deactivationSettleSeconds) { [weak self] in
                self?.checkActivationCount(generation: generation)
            }
        case .disableWithoutDeactivation:
            audio.isAudioEnabled = false
        }
    }

    // MARK: NativeCallKitHostDelegate — answer, end, end acknowledged (plugin queue)

    /// The call's background task begins at the answer: the time Dart needs to
    /// fetch the invite and answer when iOS woke the app for the call (design
    /// §6.2). A second answer of the same call changes nothing.
    func nativeCallKitDidAnswer(callId: String) {
        beginTaskIfNone(for: callId)
    }

    /// Any end cause. The app has not handled the end yet (its call_end to the
    /// peer): an answered call keeps its task; a call with none — declined
    /// while it rang, an outgoing call cancelled, a task that expired during
    /// the call — gets one now, before this returns.
    func nativeCallKitCallDidEnd(callId: String) {
        beginTaskIfNone(for: callId)
    }

    /// The app acknowledged the end (or the plugin dropped it unacknowledged
    /// 35 s after the end): the task's work is done.
    func nativeCallKitEndAcknowledged(callId: String) {
        endTask(of: callId)
    }

    // MARK: Internals

    /// The task an expiration handler belongs to (guarded by lock): the
    /// handler ends that task only, never a later task of the same call.
    private final class TaskRef {
        var task: UIBackgroundTaskIdentifier = .invalid
    }

    private func beginTaskIfNone(for callId: String) {
        lock.lock()
        defer { lock.unlock() }
        guard taskByCall[callId] == nil else { return }
        let ref = TaskRef()
        // UIKit calls the expiration handler later on main, never from begin.
        // The lock stays held across begin (P4 review 3): it is what lets the handler never see a granted task as
        // .invalid; the feared inversion needs UIKit to wait for main inside begin, which nothing documents or shows.
        let task = tasks.begin { [weak self] in
            self?.expire(ref, of: callId)
        }
        guard task != .invalid else {
            os_log("[CallHost] background task refused", log: CallHostDelegate.log, type: .default)
            return
        }
        ref.task = task
        taskByCall[callId] = task
    }

    private func endTask(of callId: String) {
        lock.lock()
        let task = taskByCall.removeValue(forKey: callId)
        lock.unlock()
        guard let task = task else { return }
        tasks.end(task)
    }

    /// The expiry ends no call (design §6.2): the call goes on as long as iOS
    /// lets the process run (the audio background mode keeps an active call
    /// alive). A task the acknowledgement already ended is not ended twice.
    private func expire(_ ref: TaskRef, of callId: String) {
        lock.lock()
        let task = ref.task
        let current = task != .invalid && taskByCall[callId] == task
        if current { taskByCall[callId] = nil }
        lock.unlock()
        guard current else { return }
        os_log("[CallHost] background task expired", log: CallHostDelegate.log, type: .default)
        tasks.end(task)
    }

    private func bumpGeneration() {
        lock.lock()
        audioGeneration &+= 1
        lock.unlock()
    }

    private func currentGeneration() -> UInt64 {
        lock.lock()
        defer { lock.unlock() }
        return audioGeneration
    }

    private func checkActivationCount(generation: UInt64) {
        guard currentGeneration() == generation else { return }
        let count = audio.activationCount
        if count != 0 {
            reportUnbalanced(count)
        }
    }

    /// Design §6.3: a count left off zero stays for the life of the process and
    /// makes flutter_webrtc call setActive:NO under CallKit on later calls —
    /// loud in debug builds, one fixed diagnostic line (no ids) in release.
    static func reportUnbalancedCount(_ count: Int32) {
        os_log("[CallHost] audio activation count %{public}d after the session went off",
               log: log, type: .error, count)
        assertionFailure("RTCAudioSession activation count \(count) after the session went off (design §6.3)")
    }
}
