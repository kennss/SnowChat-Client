//
// @file        TranslationBridge.swift
// @description Apple Translation API ↔ Flutter MethodChannel bridge.
//              iOS 18+ on-device translation (Zero-Knowledge kept).
//              Fully separate from Gemma AI — a translation-only channel.
// @author      Kennt Kim
// @company     Calida Lab
// @created     2026-04-18
// @lastUpdated 2026-12-09 (F-21: the translated line logs its length only — never the text). Earlier 2026-12-01 (comments translated to English). Earlier 2026-11-11 (translate/OK log lines carry lengths only — message text and
//              translations are no longer written to the system log)
//
// @functions
//  - TranslationBridge.register(): register the Flutter MethodChannel
//  - translate(): translate text with the Apple Translation API
//  - isAvailable(): check whether the translation API is available
//

import Flutter
import UIKit
import SwiftUI
import Translation

@available(iOS 18.0, *)
class TranslationBridge: NSObject {
    private let methodChannel: FlutterMethodChannel
    private var translationService: AppleTranslationService?
    private var viewAttached = false

    static func register(with messenger: FlutterBinaryMessenger) -> TranslationBridge {
        return TranslationBridge(messenger: messenger)
    }

    private init(messenger: FlutterBinaryMessenger) {
        methodChannel = FlutterMethodChannel(
            name: "com.snowchat/apple_translation",
            binaryMessenger: messenger
        )
        super.init()
        methodChannel.setMethodCallHandler(handle)
        NSLog("[TranslationBridge] MethodChannel registered")
    }

    /// Lazy attach: on the first translation request, find the rootViewController in the key window and attach the SwiftUI view
    private func ensureViewAttached() {
        if viewAttached { return }

        guard let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene,
              let root = scene.windows.first?.rootViewController else {
            NSLog("[TranslationBridge] No root view controller yet")
            return
        }

        let service = AppleTranslationService()
        self.translationService = service

        let hostingView = UIHostingController(
            rootView: HiddenTranslationView(service: service)
        )
        hostingView.view.frame = .zero
        hostingView.view.isHidden = true
        root.view.addSubview(hostingView.view)
        root.addChild(hostingView)
        hostingView.didMove(toParent: root)

        viewAttached = true
        NSLog("[TranslationBridge] Translation view attached to root")
    }

    private func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
        switch call.method {
        case "translate":
            guard let args = call.arguments as? [String: Any],
                  let text = args["text"] as? String,
                  let targetLang = args["targetLang"] as? String else {
                result(FlutterError(code: "INVALID_ARGS", message: "text and targetLang required", details: nil))
                return
            }
            let sourceLang = args["sourceLang"] as? String
            translate(text: text, sourceLang: sourceLang, targetLang: targetLang, result: result)

        case "isAvailable":
            checkAvailability(result: result)

        default:
            result(FlutterMethodNotImplemented)
        }
    }

    private func translate(text: String, sourceLang: String?, targetLang: String,
                           result: @escaping FlutterResult) {
        // Never log message text — lengths and language codes only.
        NSLog("[TranslationBridge] translate: \(text.count) chars \(sourceLang ?? "auto") → \(targetLang)")

        ensureViewAttached()

        guard let service = translationService else {
            NSLog("[TranslationBridge] ERROR: service not ready")
            result(FlutterError(code: "NOT_READY", message: "Translation view not attached", details: nil))
            return
        }

        service.translate(text: text, sourceLang: sourceLang, targetLang: targetLang) { translated, error in
            DispatchQueue.main.async {
                if let translated = translated {
                    NSLog("[TranslationBridge] OK: \(translated.count) chars")
                    result(translated)
                } else {
                    NSLog("[TranslationBridge] FAIL: \(error?.localizedDescription ?? "unknown")")
                    result(FlutterError(
                        code: "TRANSLATE_FAILED",
                        message: error?.localizedDescription ?? "Unknown error",
                        details: nil
                    ))
                }
            }
        }
    }

    private func checkAvailability(result: @escaping FlutterResult) {
        Task {
            let availability = LanguageAvailability()
            let status = await availability.status(
                from: Locale.Language(identifier: "en"),
                to: Locale.Language(identifier: "ko")
            )
            let available = status != .unsupported
            NSLog("[TranslationBridge] isAvailable: \(available) (status=\(status))")
            DispatchQueue.main.async {
                result(available)
            }
        }
    }
}

// MARK: - Apple Translation Service — session cache + reuse

@available(iOS 18.0, *)
class AppleTranslationService: ObservableObject {
    @Published var configuration: TranslationSession.Configuration?

    /// Cached session — obtained in the first .translationTask, reused afterwards
    private var cachedSession: TranslationSession?
    private var sessionLangKey: String = ""

    /// Queue of pending translation requests
    private var pendingRequests: [(text: String, completion: (String?, Error?) -> Void)] = []
    private var isProcessing = false

    func translate(text: String, sourceLang: String?, targetLang: String,
                   completion: @escaping (String?, Error?) -> Void) {
        let langKey = "\(sourceLang ?? "auto")→\(targetLang)"

        // If there is a cached session for the same language pair, use it right away
        if let session = cachedSession, sessionLangKey == langKey {
            NSLog("[TranslationService] Using cached session for \(langKey)")
            translateWithSession(session, text: text, completion: completion)
            return
        }

        // A new session is needed — enqueue and trigger .translationTask
        pendingRequests.append((text: text, completion: completion))
        sessionLangKey = langKey

        // Invalidate the cache, then set the new config
        cachedSession = nil
        self.configuration = nil
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            let source = sourceLang.map { Locale.Language(identifier: $0) }
            let target = Locale.Language(identifier: targetLang)
            self.configuration = .init(source: source, target: target)
            NSLog("[TranslationService] Config set: \(langKey)")
        }
    }

    /// Called from .translationTask — caches the session + handles pending requests
    func handleSession(_ session: TranslationSession) {
        NSLog("[TranslationService] Session received, caching...")
        self.cachedSession = session

        // Handle pending requests
        let pending = pendingRequests
        pendingRequests.removeAll()

        for request in pending {
            translateWithSession(session, text: request.text, completion: request.completion)
        }
    }

    private func translateWithSession(_ session: TranslationSession, text: String,
                                      completion: @escaping (String?, Error?) -> Void) {
        Task {
            do {
                let response = try await session.translate(text)
                NSLog("[TranslationService] Translated: \(response.targetText.count) chars")
                completion(response.targetText, nil)
            } catch {
                NSLog("[TranslationService] Error: \(error)")
                // Invalidate the cache when the session expires
                self.cachedSession = nil
                completion(nil, error)
            }
        }
    }
}

// MARK: - Hidden SwiftUI View (for obtaining a TranslationSession)

@available(iOS 18.0, *)
struct HiddenTranslationView: View {
    @ObservedObject var service: AppleTranslationService

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .translationTask(service.configuration) { session in
                service.handleSession(session)
            }
    }
}
