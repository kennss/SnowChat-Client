//
// @file        VoipNativeBridge.swift
// @description MethodChannel `snowchat/voip_native` — the bridge between Dart
//              and the native VoIP pieces (iOS).
//
//              Native → Dart (invokeMethod):
//                "audioSessionActivated"   : { sampleRate } — CallKit didActivate (backup path)
//                "audioSessionDeactivated" : {}             — telemetry only
//                "systemReset"             : {}             — CallKit providerDidReset
//
//              Dart → Native (incoming MethodCall):
//                "pushCallIds"                  : {} → { nonce: callId } — the call id each
//                                                 PushKit window's push carried (SC-36),
//                                                 "" when it carried none
//                "replayLastActivationIfRecent" : {} — plugin replay of didActivate
//                "replayLastAcceptIfRecent"     : {} — plugin replay of the CXAnswerCallAction
//                "playReconnectCue"             : {} — the short double beep while a call reconnects
//                                                 (ReconnectCue — the session is left alone)
//
// @author      Kennt Kim
// @company     Calida Lab
// @created     2026-04-30
// @lastUpdated 2026-12-17 (playReconnectCue — ReconnectCue plays a short double beep made in memory with
//              AVAudioPlayer while a call reconnects; the audio session's category and activation are CallKit's
//              and stay untouched. Design Documentation/TO-DO/2026-12-17-call-reconnect-design.md §6.5).
//              Earlier 2026-12-01 (SC-48: the native accept fetch is gone — no setBaseUrl / drainPending /
//              ack, no CallAcceptCoordinator messenger; SC-36: pushCallIds returns
//              VoipPushBridge's in-memory nonce → call id map). Earlier 2026-05-02 (Phase 8.2 v2.2 —
//              replay invocation forwarding: Dart MethodChannel → handle() →
//              SwiftFlutterCallkitIncomingPlugin.replayLastActivationIfRecent /
//              .replayLastAcceptIfRecent. Path A (EventChannel direct subscribe in CallService) was
//              removed because EventChannel.receiveBroadcastStream() is single-subscriber at the
//              native onListen layer — having two subscribers causes the second to overwrite the
//              first sink, killing CallKitManager's event reception. Plugin events now reach Dart
//              only through the plugin's own EventChannel listener (CallKitManager).)
//
// @functions
//  - register(messenger): attach inbound handler
//  - handle(call, result): dispatch pushCallIds | replayLastActivationIfRecent | replayLastAcceptIfRecent
//  - notifyAudioSessionActivated(sampleRate): native → Dart audio activate event
//  - notifyAudioSessionDeactivated(): native → Dart audio deactivate event
//  - notifySystemReset(): native → Dart CallKit providerDidReset cleanup signal
//  - ReconnectCue.play(): the reconnect cue, once
//  - ReconnectCue.makeWav(): the cue as 16-bit mono PCM WAV (two 120 ms beeps, 880 Hz)
//

import AVFoundation
import Foundation
import Flutter
import flutter_callkit_incoming
import os.log

@objc final class VoipNativeBridge: NSObject {

    private static var channel: FlutterMethodChannel?

    @objc public static func register(with messenger: FlutterBinaryMessenger) {
        let ch = FlutterMethodChannel(
            name: "snowchat/voip_native",
            binaryMessenger: messenger
        )
        ch.setMethodCallHandler { call, result in
            VoipNativeBridge.handle(call: call, result: result)
        }
        channel = ch
    }

    // MARK: – Phase 8.2 v2.1 — Audio session CallKit delegation (path B)
    //
    // Path A (primary): SwiftFlutterCallkitIncomingPlugin.sendEvent → Dart EventChannel
    //   `flutter_callkit_incoming_events`
    // Path B (backup):  AppDelegate.didActivateAudioSession → these methods →
    //   Dart MethodChannel `snowchat/voip_native`
    // Dart's CallService completes its _audioSessionActivatedCompleter on whichever
    // path fires first (idempotent guard via `if (!isCompleted)`).
    //
    // FlutterMethodChannel.invokeMethod must be called on the main thread per Apple
    // docs. CallKit fires didActivate on its internal queue → DispatchQueue.main.async.

    @objc public static func notifyAudioSessionActivated(sampleRate: Double) {
        DispatchQueue.main.async {
            channel?.invokeMethod(
                "audioSessionActivated",
                arguments: ["sampleRate": sampleRate]
            )
        }
    }

    @objc public static func notifyAudioSessionDeactivated() {
        DispatchQueue.main.async {
            channel?.invokeMethod("audioSessionDeactivated", arguments: nil)
        }
    }

    @objc public static func notifySystemReset() {
        DispatchQueue.main.async {
            channel?.invokeMethod("systemReset", arguments: nil)
        }
    }

    private static func handle(call: FlutterMethodCall, result: @escaping FlutterResult) {
        switch call.method {
        case "pushCallIds":
            // SC-36: which call each PushKit window belongs to. Platform
            // channel handlers run on the main thread, like every writer of
            // the map.
            result(VoipPushBridge.pushCallIds())
        case "replayLastActivationIfRecent":
            // Phase 8.2 v2.2 — forward to plugin. CallService used to invoke the
            // plugin's MethodChannel directly via path A's EventChannel subscribe;
            // now path A is gone and Dart routes everything through this bridge.
            SwiftFlutterCallkitIncomingPlugin.sharedInstance?.replayLastActivationIfRecent()
            result(nil)
        case "playReconnectCue":
            // Call reconnect (2026-12-17): CallService asks while a call
            // has lost its path. Main thread (platform channel handler).
            ReconnectCue.play()
            result(nil)
        case "replayLastAcceptIfRecent":
            // Phase 8.2 v2.2 — forward to plugin. Plugin replays the cached
            // ACTION_CALL_ACCEPT via sendEvent → EventChannel → CallKitManager
            // → CallNotifier._onCallKitEvent (the same path the original sendEvent
            // would have taken if the sink hadn't been nil).
            SwiftFlutterCallkitIncomingPlugin.sharedInstance?.replayLastAcceptIfRecent()
            result(nil)
        default:
            result(FlutterMethodNotImplemented)
        }
    }
}

/// The reconnect cue (design 2026-12-17 §6.5): two short beeps, made once in
/// memory. Played with AVAudioPlayer inside whatever session is active — the
/// call's, which CallKit activated with playAndRecord / voiceChat — so the
/// category, options and activation are never touched here (audioplayers
/// would set its own category and deactivate the session when it stops).
/// Main thread only (the platform channel handler).
enum ReconnectCue {
    /// The player of the last cue, kept until the next one (a player that is
    /// released stops at once).
    private static var player: AVAudioPlayer?
    private static let wav: Foundation.Data = makeWav()
    private static let log = OSLog(subsystem: "com.snowchat.voip", category: "ReconnectCue")

    static func play() {
        do {
            let p = try AVAudioPlayer(data: wav)
            p.volume = 0.6
            p.prepareToPlay()
            p.play()
            player = p
        } catch {
            os_log("reconnect cue failed: %{public}@", log: log, type: .error,
                   String(describing: type(of: error)))
        }
    }

    /// 16 kHz, 16-bit mono PCM: a 120 ms 880 Hz beep, 100 ms of silence, the
    /// beep again — each beep with a 10 ms fade in and out (no click).
    static func makeWav() -> Foundation.Data {
        let rate = 16_000
        let beep = rate * 120 / 1000
        let gap = rate * 100 / 1000
        let fade = rate * 10 / 1000
        var samples = [Int16]()
        samples.reserveCapacity(beep * 2 + gap)
        func appendBeep() {
            for i in 0..<beep {
                var amp = 0.35
                if i < fade { amp *= Double(i) / Double(fade) }
                if i >= beep - fade { amp *= Double(beep - i) / Double(fade) }
                let v = sin(2.0 * Double.pi * 880.0 * Double(i) / Double(rate)) * amp
                samples.append(Int16(v * Double(Int16.max)))
            }
        }
        appendBeep()
        samples.append(contentsOf: repeatElement(0, count: gap))
        appendBeep()

        let dataBytes = samples.count * 2
        var d = Foundation.Data()
        func u32(_ v: UInt32) { var x = v.littleEndian; d.append(Foundation.Data(bytes: &x, count: 4)) }
        func u16(_ v: UInt16) { var x = v.littleEndian; d.append(Foundation.Data(bytes: &x, count: 2)) }
        d.append(contentsOf: Array("RIFF".utf8)); u32(UInt32(36 + dataBytes))
        d.append(contentsOf: Array("WAVE".utf8))
        d.append(contentsOf: Array("fmt ".utf8)); u32(16); u16(1); u16(1)
        u32(UInt32(rate)); u32(UInt32(rate * 2)); u16(2); u16(16)
        d.append(contentsOf: Array("data".utf8)); u32(UInt32(dataBytes))
        for s in samples { u16(UInt16(bitPattern: s)) }
        return d
    }
}
