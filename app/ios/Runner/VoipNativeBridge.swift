//
// @file        VoipNativeBridge.swift
// @description MethodChannel `snowchat/voip_native` — the reconnect cue (iOS).
//
//              Dart → Native (incoming MethodCall):
//                "playReconnectCue" : {} — the short double beep while a call reconnects
//                                     (ReconnectCue — the session is left alone)
//
//              Nothing goes native → Dart on this channel any more: CallKit's audio activation, the provider
//              reset and the answer reach Dart as flutter_native_callkit events (AudioActivated,
//              ProviderReset / CallEnded(reset), CallAnswered), queued by the plugin for an engine that attaches
//              late — the replay methods and the PushKit nonce → call id map are gone with the fork.
//
// @author      Kennt Kim
// @company     Calida Lab
// @created     2026-04-30
// @lastUpdated 2026-12-19 (flutter_native_callkit replaces flutter_callkit_incoming — design
//              Documentation/TO-DO/2026-12-18-native-callkit-design.md §8, §8.1: the channel keeps only
//              playReconnectCue; audioSessionActivated / audioSessionDeactivated / systemReset, pushCallIds,
//              replayLastActivationIfRecent and replayLastAcceptIfRecent are deleted on both sides).
//              Earlier 2026-12-17 (playReconnectCue — ReconnectCue plays a short double beep made in memory with
//              AVAudioPlayer while a call reconnects; the audio session's category and activation are CallKit's
//              and stay untouched. Design Documentation/TO-DO/2026-12-17-call-reconnect-design.md §6.5).
//              Earlier 2026-12-01 (SC-48: the native accept fetch is gone — no setBaseUrl / drainPending /
//              ack, no CallAcceptCoordinator messenger). Earlier 2026-05-02 (Phase 8.2 v2.2 — replay
//              invocation forwarding).
//
// @functions
//  - register(messenger): attach inbound handler
//  - handle(call, result): dispatch playReconnectCue
//  - ReconnectCue.play(): the reconnect cue, once
//  - ReconnectCue.makeWav(): the cue as 16-bit mono PCM WAV (two 120 ms beeps, 880 Hz)
//

import AVFoundation
import Foundation
import Flutter
import os.log

@objc final class VoipNativeBridge: NSObject {

    /// The channel of the engine registered last (kept for the process).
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

    private static func handle(call: FlutterMethodCall, result: @escaping FlutterResult) {
        switch call.method {
        case "playReconnectCue":
            // Call reconnect (2026-12-17): CallService asks while a call
            // has lost its path. Main thread (platform channel handler).
            ReconnectCue.play()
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
