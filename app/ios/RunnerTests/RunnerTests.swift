//
// @file        RunnerTests.swift
// @description Unit tests of the Runner's call code around flutter_native_callkit (design
//              Documentation/TO-DO/2026-12-18-native-callkit-design.md §6.1–§6.3, §8.1): which VoIP push may ring
//              (VoipPushDelegate) and the host hooks (CallHostDelegate) — audio steps forwarded to the audio
//              session, the activation-count check after the session went off, one background task per call
//              from its answer or its end until the app acknowledged the end. RTCAudioSession and UIApplication
//              are replaced by fakes.
// @author      Kennt Kim
// @company     Calida Lab
// @created     2026-12-19
// @lastUpdated 2026-12-19 (device test P4, background end: the task covers the end until the acknowledgement)
//
// @functions
//  - VoipPushDecisionTests: lower-casing, the pushNonce extra, malformed payloads, BFU
//  - CallHostDelegateTests: audio forwarding, the settled count check, background tasks (answer or end →
//    acknowledgement or expiry)
//  - FakeAudioSession / FakeBackgroundTasks: the fakes (no ids are logged by them either)
//

import AVFoundation
import UIKit
import XCTest
import flutter_native_callkit
@testable import Runner

final class VoipPushDecisionTests: XCTestCase {

    private let callId = "0F8FAD5B-D9CB-469F-A165-70867728950E"
    private let nonce = "7C9E6679-7425-40DE-944B-E07FC1F90AE7"

    private func decide(_ payload: [AnyHashable: Any], bfu: Bool = false) -> NativeCallKitPushDecision {
        return VoipPushDelegate.decision(for: payload, beforeFirstUnlock: { bfu })
    }

    func testCallIdAndNonceAreLowercasedAndTheNonceGoesInExtra() {
        let d = decide(["type": "incoming_call", "callId": callId, "nonce": nonce, "expiresAt": "1"])
        guard case let .report(id, extra) = d else {
            return XCTFail("expected report")
        }
        XCTAssertEqual(id, callId.lowercased())
        XCTAssertEqual(extra, [VoipPushDelegate.pushNonceKey: nonce.lowercased()])
        XCTAssertEqual(VoipPushDelegate.pushNonceKey, "pushNonce")
    }

    func testAPushWithoutCallIdIsReportAndFail() {
        guard case .reportAndFail = decide(["nonce": nonce]) else { return XCTFail("expected reportAndFail") }
    }

    func testMalformedIdsAreReportAndFail() {
        let bad: [Any] = ["", "not-a-uuid", String(callId.dropLast()), callId + "0",
                          callId.replacingOccurrences(of: "-", with: "_"), 42]
        for value in bad {
            guard case .reportAndFail = decide(["callId": value, "nonce": nonce]) else {
                return XCTFail("callId \(value) must not ring")
            }
            guard case .reportAndFail = decide(["callId": callId, "nonce": value]) else {
                return XCTFail("nonce \(value) must not ring")
            }
        }
        guard case .reportAndFail = decide(["callId": callId]) else { return XCTFail("missing nonce must not ring") }
    }

    func testBeforeFirstUnlockIsReportAndFail() {
        guard case .reportAndFail = decide(["callId": callId, "nonce": nonce], bfu: true) else {
            return XCTFail("expected reportAndFail before the first unlock")
        }
    }

    func testAMalformedPushDoesNotTouchTheKeychain() {
        var asked = false
        _ = VoipPushDelegate.decision(for: ["nonce": nonce], beforeFirstUnlock: { asked = true; return false })
        XCTAssertFalse(asked)
    }
}

final class FakeAudioSession: CallAudioSession {
    var steps: [String] = []
    var useManualAudio = false
    var isAudioEnabled = false {
        didSet { steps.append("enabled=\(isAudioEnabled)") }
    }
    var activationCount: Int32 = 0

    func audioSessionDidActivate(_ session: AVAudioSession) {
        steps.append("didActivate")
        activationCount += 1
    }

    func audioSessionDidDeactivate(_ session: AVAudioSession) {
        steps.append("didDeactivate")
        activationCount -= 1
    }
}

final class FakeBackgroundTasks: BackgroundTaskPort {
    var next = 1
    var begun: [UIBackgroundTaskIdentifier] = []
    var ended: [UIBackgroundTaskIdentifier] = []
    var expirations: [() -> Void] = []
    var refuse = false

    func begin(expiration: @escaping () -> Void) -> UIBackgroundTaskIdentifier {
        if refuse { return .invalid }
        let t = UIBackgroundTaskIdentifier(rawValue: next)
        next += 1
        begun.append(t)
        expirations.append(expiration)
        return t
    }

    func end(_ task: UIBackgroundTaskIdentifier) {
        ended.append(task)
    }
}

final class CallHostDelegateTests: XCTestCase {

    private let a = "0f8fad5b-d9cb-469f-a165-70867728950e"
    private let b = "7c9e6679-7425-40de-944b-e07fc1f90ae7"

    private var audio: FakeAudioSession!
    private var tasks: FakeBackgroundTasks!
    private var scheduled: [(TimeInterval, () -> Void)] = []
    private var reported: [Int32] = []
    private var host: CallHostDelegate!

    override func setUp() {
        super.setUp()
        audio = FakeAudioSession()
        tasks = FakeBackgroundTasks()
        scheduled = []
        reported = []
        host = CallHostDelegate(
            audio: audio,
            tasks: tasks,
            schedule: { [unowned self] delay, work in self.scheduled.append((delay, work)) },
            reportUnbalanced: { [unowned self] count in self.reported.append(count) }
        )
    }

    private var session: AVAudioSession { AVAudioSession.sharedInstance() }

    func testPrepareAudioTurnsManualAudioOn() {
        host.prepareAudio()
        XCTAssertTrue(audio.useManualAudio)
    }

    func testActivateThenDeactivateForwardInOrder() {
        host.nativeCallKitAudio(.activate(session), callId: a)
        host.nativeCallKitAudio(.deactivate(session), callId: a)
        XCTAssertEqual(audio.steps, ["didActivate", "enabled=true", "didDeactivate", "enabled=false"])
    }

    func testEnableAndDisableWithoutActivationTouchOnlyTheSwitch() {
        host.nativeCallKitAudio(.enableWithoutActivation, callId: a)
        host.nativeCallKitAudio(.disableWithoutDeactivation, callId: a)
        XCTAssertEqual(audio.steps, ["enabled=true", "enabled=false"])
        XCTAssertTrue(scheduled.isEmpty)
    }

    func testABalancedCountIsNotReported() {
        host.nativeCallKitAudio(.activate(session), callId: a)
        host.nativeCallKitAudio(.deactivate(session), callId: a)
        XCTAssertEqual(scheduled.count, 1)
        XCTAssertEqual(scheduled[0].0, CallHostDelegate.deactivationSettleSeconds)
        scheduled[0].1()
        XCTAssertEqual(reported, [])
    }

    func testTheCountIsReadAfterSettlingNotAtOnce() {
        // WebRTC's own unit activation still open when CallKit's didDeactivate
        // comes (a call ended from the system screen); it closes on WebRTC's
        // thread before the check runs.
        audio.activationCount = 1
        host.nativeCallKitAudio(.activate(session), callId: a)
        host.nativeCallKitAudio(.deactivate(session), callId: a)
        XCTAssertEqual(audio.activationCount, 1)
        audio.activationCount = 0
        scheduled[0].1()
        XCTAssertEqual(reported, [])
    }

    func testAnUnbalancedCountIsReported() {
        host.nativeCallKitAudio(.activate(session), callId: a)
        host.nativeCallKitAudio(.deactivate(session), callId: a)
        audio.activationCount = -1
        scheduled[0].1()
        XCTAssertEqual(reported, [-1])
    }

    func testTheCheckIsDroppedWhenAnotherCallTookTheSession() {
        host.nativeCallKitAudio(.activate(session), callId: a)
        host.nativeCallKitAudio(.deactivate(session), callId: a)
        host.nativeCallKitAudio(.activate(session), callId: b)
        scheduled[0].1()
        XCTAssertEqual(reported, [])
    }

    /// Device test P4 (iPhone 13, iOS 27): a decline on the lock screen of a
    /// backgrounded app — the app was suspended 165 ms after the end, before
    /// its call_end left. The end itself begins the task; only the app's
    /// acknowledgement of the end ends it.
    func testADeclineWithoutAnswerKeepsATaskUntilTheAcknowledgement() {
        host.nativeCallKitCallDidEnd(callId: a)
        XCTAssertEqual(tasks.begun.count, 1, "begun in the end hook, before it returned")
        XCTAssertTrue(tasks.ended.isEmpty)
        host.nativeCallKitEndAcknowledged(callId: a)
        XCTAssertEqual(tasks.ended, tasks.begun)
    }

    func testAnAnsweredCallKeepsItsTaskPastTheEndUntilTheAcknowledgement() {
        host.nativeCallKitDidAnswer(callId: a)
        host.nativeCallKitDidAnswer(callId: a)
        XCTAssertEqual(tasks.begun.count, 1)
        host.nativeCallKitCallDidEnd(callId: a)
        XCTAssertEqual(tasks.begun.count, 1, "one task per call: the answer's task covers the end")
        XCTAssertTrue(tasks.ended.isEmpty, "the end alone does not end it")
        host.nativeCallKitEndAcknowledged(callId: a)
        XCTAssertEqual(tasks.ended, tasks.begun)
        host.nativeCallKitEndAcknowledged(callId: a)
        XCTAssertEqual(tasks.ended.count, 1)
    }

    func testAnAcknowledgementWithoutAnEndOrOfAnUnknownIdIsHarmless() {
        host.nativeCallKitEndAcknowledged(callId: b)
        XCTAssertTrue(tasks.begun.isEmpty)
        XCTAssertTrue(tasks.ended.isEmpty)
        host.nativeCallKitDidAnswer(callId: a)
        host.nativeCallKitEndAcknowledged(callId: b)
        XCTAssertTrue(tasks.ended.isEmpty, "another call's acknowledgement leaves this task")
    }

    func testOneTaskPerCallAndEachCallItsOwn() {
        host.nativeCallKitDidAnswer(callId: a)
        host.nativeCallKitCallDidEnd(callId: a)
        host.nativeCallKitCallDidEnd(callId: b)
        XCTAssertEqual(tasks.begun.count, 2)
        host.nativeCallKitEndAcknowledged(callId: b)
        XCTAssertEqual(tasks.ended, [tasks.begun[1]])
        host.nativeCallKitEndAcknowledged(callId: a)
        XCTAssertEqual(tasks.ended, [tasks.begun[1], tasks.begun[0]])
    }

    func testExpiryEndsTheTaskOnlyOnceAndTheEndBeginsAnother() {
        host.nativeCallKitDidAnswer(callId: a)
        tasks.expirations[0]()
        XCTAssertEqual(tasks.ended, tasks.begun)
        tasks.expirations[0]()
        XCTAssertEqual(tasks.ended.count, 1)
        // The task expired during the call: the end still needs the app's
        // handling — a new task, ended by the acknowledgement.
        host.nativeCallKitCallDidEnd(callId: a)
        XCTAssertEqual(tasks.begun.count, 2)
        host.nativeCallKitEndAcknowledged(callId: a)
        XCTAssertEqual(tasks.ended, tasks.begun)
    }

    func testALateExpiryOfAnEndedTaskEndsNothingElse() {
        host.nativeCallKitCallDidEnd(callId: a)
        host.nativeCallKitEndAcknowledged(callId: a)
        XCTAssertEqual(tasks.ended.count, 1)
        // The first task's handler fires after the acknowledgement ended it:
        // nothing is ended twice.
        tasks.expirations[0]()
        XCTAssertEqual(tasks.ended.count, 1)
        // An expiry of a call's old task never ends its newer one.
        host.nativeCallKitDidAnswer(callId: b)
        tasks.expirations[1]()
        host.nativeCallKitCallDidEnd(callId: b)
        XCTAssertEqual(tasks.begun.count, 3)
        tasks.expirations[1]()
        XCTAssertEqual(tasks.ended, [tasks.begun[0], tasks.begun[1]], "the end's task is still held")
        host.nativeCallKitEndAcknowledged(callId: b)
        XCTAssertEqual(tasks.ended.last, tasks.begun[2])
    }

    func testARefusedTaskIsNotKept() {
        tasks.refuse = true
        host.nativeCallKitDidAnswer(callId: a)
        host.nativeCallKitCallDidEnd(callId: a)
        host.nativeCallKitEndAcknowledged(callId: a)
        XCTAssertTrue(tasks.ended.isEmpty)
    }
}
