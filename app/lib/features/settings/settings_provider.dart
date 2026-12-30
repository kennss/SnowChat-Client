/// @file        settings_provider.dart
/// @description Settings state-management Provider — notifications, biometric, read receipts, typing, link previews, disappearing messages, translation language.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-03-29
/// @lastUpdated 2026-12-30 (F-33: callAlwaysRelayForCall(), what a call reads). Earlier 2026-12-15 (supported_languages moved to features/translation). Earlier 2026-12-14 (DR-3: callRequirePinNow — the "Require PIN for calls" answer as known now, true while the
///              stored value is not known; the app lock uses it to keep the in-app incoming screen off the lock).
///              Earlier 2026-12-08 (a notification nobody chose a level for shows the name only — with or without an app passcode, W-18). Earlier 2026-12-01 (SC-44 §3.1: read receipts, typing indicators and link previews are persisted and read with
///              *ForUse() — off while unreadable; the "Push Notifications" switch is gone (D2: the OS setting)).
///              Earlier 2026-12-01 (callRequirePinForCall(): the stored "Require PIN for calls", waited for —
///              a call can cold-start the app before the startup load; unreadable = PIN required,
///              SC-37). Earlier 2026-11-29 (A-16: notificationContent — how much a local notification shows, persisted;
///              never chosen = name only with an app passcode, name and message without;
///              notificationContentForDisplay() is what NotificationService reads, fresh each time).
///              Earlier 2026-11-23 (callShowCallerName — system call screens show the caller's name,
///              default on; callShowCallerNameForCall() is what call code reads: it waits for the
///              stored value and answers false while that value cannot be read).
///              Earlier 2026-11-22 (autoLockSeconds — lock again after the app was in the background that long,
///              default 1 min; biometricLockEnabled is persisted — it was lost on restart).
///              Earlier 2026-04-26 (header + inline English translation; Phase I §25: callRequirePin toggle added)
///
/// @functions
///  - SettingsState: settings-state data class
///  - SettingsNotifier: StateNotifier managing settings state
///  - settingsProvider: StateNotifierProvider exposing settings state
///  - setBiometricLock(): biometric-lock setting
///  - setReadReceipts() / setTypingIndicators() / setLinkPreviews(): the privacy switches (persisted)
///  - readReceiptsForUse() / typingIndicatorsForUse() / linkPreviewsForUse(): the stored value, off while unreadable
///  - setDisappearingMessages(): disappearing-messages TTL setting
///  - setPreferredLanguage(): translation target-language setting (persisted to secure_storage)
///  - setCallAlwaysRelay(): VoIP call IP anonymization — force TURN relay (persisted)
///  - setCallRequirePin(): require PIN on call accept — default false (Signal UX)
///  - callAlwaysRelayForCall(): the stored value for a call — true while it cannot be read
///  - callRequirePinForCall(): the stored value for a call — true while it cannot be read
///  - callRequirePinNow: that value as known now, without waiting (DR-3)
///  - setAutoLockSeconds(): auto-lock delay after the app goes to the background (default 60 s)
///  - setBiometricLock(): biometric unlock (now persisted)
///  - setCallShowCallerName(): caller name on system call screens (persisted, default on)
///  - callShowCallerNameForCall(): the stored value for a call — false while it cannot be read
///  - setNotificationContent(): how much a local notification shows (persisted)
///  - notificationContentForDisplay(): the level a notification is worded at now (storage, fresh)

import 'dart:ui' show PlatformDispatcher;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../core/notifications/notification_content.dart';
import '../../core/storage/secure_storage.dart';
import '../translation/service/supported_languages.dart';

class SettingsState {
  final bool biometricLockEnabled;
  final bool readReceipts;
  final bool typingIndicators;
  final bool linkPreviews;
  final int? disappearingMessagesTtl; // seconds, null = off
  final String preferredLanguage; // auto-translate target language
  final bool callAlwaysRelay; // Phase F: VoIP IP anonymization (force TURN relay)
  /// Phase I (§25): whether to require PIN on call accept.
  /// default false — Signal/WhatsApp-style UX (CallKit Accept → straight to call).
  /// If set true, the accept path is held after CallKit Accept until PIN
  /// unlock + auto-resume right after PIN unlock.
  final bool callRequirePin;

  /// How long the app may stay in the background before it locks again,
  /// in seconds (0 = at once). Cold start always locks.
  final int autoLockSeconds;

  /// Whether the system call screens (iOS CallKit, Android incoming call
  /// notification and screen) show the name this device knows for the other
  /// party. Off: "SnowChat Call" only. The name never comes from the server.
  /// Default on (Signal-like). In-app call screens always show the name.
  final bool callShowCallerName;

  /// A-16: how much a local notification shows. Until the stored value is
  /// read this is the most private level; the settings screen shows it once
  /// loaded.
  final NotificationContent notificationContent;

  const SettingsState({
    this.biometricLockEnabled = false,
    this.readReceipts = true,
    this.typingIndicators = true,
    this.linkPreviews = false,
    this.disappearingMessagesTtl,
    required this.preferredLanguage,
    this.callAlwaysRelay = false,
    this.callRequirePin = false,
    this.autoLockSeconds = kDefaultAutoLockSeconds,
    this.callShowCallerName = true,
    this.notificationContent = NotificationContent.nothing,
  });

  SettingsState copyWith({
    bool? biometricLockEnabled,
    bool? readReceipts,
    bool? typingIndicators,
    bool? linkPreviews,
    int? disappearingMessagesTtl,
    String? preferredLanguage,
    bool? callAlwaysRelay,
    bool? callRequirePin,
    int? autoLockSeconds,
    bool? callShowCallerName,
    NotificationContent? notificationContent,
  }) {
    return SettingsState(
      biometricLockEnabled: biometricLockEnabled ?? this.biometricLockEnabled,
      readReceipts: readReceipts ?? this.readReceipts,
      typingIndicators: typingIndicators ?? this.typingIndicators,
      linkPreviews: linkPreviews ?? this.linkPreviews,
      disappearingMessagesTtl:
          disappearingMessagesTtl ?? this.disappearingMessagesTtl,
      preferredLanguage: preferredLanguage ?? this.preferredLanguage,
      callAlwaysRelay: callAlwaysRelay ?? this.callAlwaysRelay,
      callRequirePin: callRequirePin ?? this.callRequirePin,
      autoLockSeconds: autoLockSeconds ?? this.autoLockSeconds,
      callShowCallerName: callShowCallerName ?? this.callShowCallerName,
      notificationContent: notificationContent ?? this.notificationContent,
    );
  }
}

/// Auto-lock default: one minute in the background (design decision
/// 2026-11-22 — a messenger opened often, still locked when left).
const int kDefaultAutoLockSeconds = 60;

/// Auto-lock choices offered in settings (seconds): at once, 1, 5, 15, 60 min.
const List<int> kAutoLockChoices = [0, 60, 300, 900, 3600];

class SettingsNotifier extends StateNotifier<SettingsState> {
  final SecureStorageService _storage;

  SettingsNotifier(this._storage)
      : super(SettingsState(preferredLanguage: _initialLanguage())) {
    _loadPersistedLanguage();
    _loadCallAlwaysRelay();
    _loadCallRequirePin();
    _loadLock();
    _loadCallShowCallerName();
    _loadNotificationContent();
    _loadPrivacySwitches();
  }

  /// Initial language from device locale. Falls back to English for unsupported locales.
  static String _initialLanguage() {
    final locale = PlatformDispatcher.instance.locale.toLanguageTag();
    return SupportedLanguages.resolveFromLocale(locale);
  }

  /// Load persisted language at app startup — keeps device locale if none saved.
  Future<void> _loadPersistedLanguage() async {
    final stored = await _storage.getPreferredLanguage();
    if (stored == null) return;
    // Ignore if the saved language isn't supported on the current platform (e.g. iOS→Android switch)
    final supported = SupportedLanguages.forPlatform();
    if (!supported.any((l) => l.name == stored)) return;
    if (!mounted) return;
    state = state.copyWith(preferredLanguage: stored);
  }

  /// Face ID / Touch ID / fingerprint first on the lock screen. Persisted
  /// (it used to be forgotten on restart).
  Future<void> setBiometricLock(bool value) async {
    state = state.copyWith(biometricLockEnabled: value);
    await _storage.storeBiometricLock(value);
  }

  /// Auto-lock delay ([kAutoLockChoices]).
  Future<void> setAutoLockSeconds(int seconds) async {
    state = state.copyWith(autoLockSeconds: seconds);
    await _storage.storeAutoLockSeconds(seconds);
  }

  Future<void> _loadLock() async {
    final biometric = await _storage.getBiometricLock();
    final autoLock = await _storage.getAutoLockSeconds();
    if (!mounted) return;
    state = state.copyWith(
      biometricLockEnabled: biometric,
      autoLockSeconds: autoLock,
    );
  }

  // SC-44 §3.1: the three privacy switches are persisted. Code that acts on
  // one reads it with the *ForUse() getters: they wait for the stored value
  // and answer "off" while it cannot be read — the in-memory default must
  // never stand in for a stored choice.

  Future<void> setReadReceipts(bool value) async {
    state = state.copyWith(readReceipts: value);
    await _storage.storeReadReceipts(value);
  }

  Future<void> setTypingIndicators(bool value) async {
    state = state.copyWith(typingIndicators: value);
    await _storage.storeTypingIndicators(value);
  }

  Future<void> setLinkPreviews(bool value) async {
    state = state.copyWith(linkPreviews: value);
    await _storage.storeLinkPreviews(value);
  }

  /// Send read receipts, and show the peer's (D8: off = neither, as Signal).
  Future<bool> readReceiptsForUse() => _readSwitch(_storage.getReadReceipts, (v) => state.copyWith(readReceipts: v));

  /// Send typing indicators, and show the peer's.
  Future<bool> typingIndicatorsForUse() => _readSwitch(_storage.getTypingIndicators, (v) => state.copyWith(typingIndicators: v));

  /// Build link previews when sending.
  Future<bool> linkPreviewsForUse() => _readSwitch(_storage.getLinkPreviews, (v) => state.copyWith(linkPreviews: v));

  Future<bool> _readSwitch(Future<bool> Function() read, SettingsState Function(bool) apply) async {
    try {
      final value = await read();
      if (mounted) state = apply(value);
      return value;
    } catch (_) {
      return false;
    }
  }

  Future<void> _loadPrivacySwitches() async {
    await readReceiptsForUse();
    await typingIndicatorsForUse();
    await linkPreviewsForUse();
  }

  void setDisappearingMessages(int? ttlSeconds) {
    state = state.copyWith(disappearingMessagesTtl: ttlSeconds);
  }

  Future<void> setPreferredLanguage(String lang) async {
    state = state.copyWith(preferredLanguage: lang);
    await _storage.storePreferredLanguage(lang);
  }

  /// Phase F: VoIP "Always Relay" toggle. Stores only own preference —
  /// at call time both sides are OR'd, so either side being true forces
  /// relay (call_service.dart:196). Default false (prefer P2P, low
  /// latency + zero TURN load).
  Future<void> setCallAlwaysRelay(bool enabled) async {
    _callAlwaysRelayKnown = true;
    state = state.copyWith(callAlwaysRelay: enabled);
    await _storage.storeCallAlwaysRelay(enabled);
  }

  /// True once [SettingsState.callAlwaysRelay] holds the stored value (or one
  /// the user set) rather than the default.
  bool _callAlwaysRelayKnown = false;

  /// Whether this call hides this phone's address (F-33). Waits for the stored
  /// value, as [callRequirePinForCall] does; while the store cannot be read
  /// the answer is true: a relayed call works, an address shown stays shown.
  Future<bool> callAlwaysRelayForCall() async {
    if (!_callAlwaysRelayKnown) await _loadCallAlwaysRelay();
    return !_callAlwaysRelayKnown || state.callAlwaysRelay;
  }

  /// Load persisted callAlwaysRelay. Absent = off. A read error leaves the
  /// value unknown (see [callAlwaysRelayForCall]).
  Future<void> _loadCallAlwaysRelay() async {
    final bool stored;
    try {
      stored = await _storage.getCallAlwaysRelay();
    } catch (_) {
      return;
    }
    if (!mounted || _callAlwaysRelayKnown) return;
    _callAlwaysRelayKnown = true;
    if (stored != state.callAlwaysRelay) {
      state = state.copyWith(callAlwaysRelay: stored);
    }
  }

  /// Phase I (§25): require-PIN-on-call-accept toggle. Persisted immediately.
  /// default false — Signal/WhatsApp style (CallKit Accept → straight to call).
  Future<void> setCallRequirePin(bool enabled) async {
    _callRequirePinKnown = true;
    state = state.copyWith(callRequirePin: enabled);
    await _storage.storeCallRequirePin(enabled);
  }

  /// True once [SettingsState.callRequirePin] holds the stored value (or one
  /// the user set) rather than the default.
  bool _callRequirePinKnown = false;

  /// Whether accepting this call needs the passcode first. Waits for the
  /// stored value — a call can cold-start the app before the startup load
  /// finished, and the default (off) must not stand in for a stored "on".
  /// While the store cannot be read the answer is true (SC-37).
  Future<bool> callRequirePinForCall() async {
    if (!_callRequirePinKnown) await _loadCallRequirePin();
    return !_callRequirePinKnown || state.callRequirePin;
  }

  /// DR-3: [callRequirePinForCall] as known now, without waiting — true while
  /// the stored value is not known yet (SC-37). For a widget that decides
  /// what shows over the app lock (watch [SettingsState.callRequirePin] to
  /// rebuild when it is loaded).
  bool get callRequirePinNow => !_callRequirePinKnown || state.callRequirePin;

  /// Load persisted callRequirePin. Absent = off. A read error leaves the
  /// value unknown (see [callRequirePinForCall]).
  Future<void> _loadCallRequirePin() async {
    final bool stored;
    try {
      stored = await _storage.getCallRequirePin();
    } catch (_) {
      return;
    }
    if (!mounted || _callRequirePinKnown) return;
    _callRequirePinKnown = true;
    if (stored != state.callRequirePin) {
      state = state.copyWith(callRequirePin: stored);
    }
  }

  /// True once [SettingsState.callShowCallerName] holds the stored value (or
  /// one the user set) rather than the default.
  bool _callShowCallerNameKnown = false;

  /// "Show caller name on calls" toggle. Persisted immediately.
  Future<void> setCallShowCallerName(bool enabled) async {
    _callShowCallerNameKnown = true;
    state = state.copyWith(callShowCallerName: enabled);
    await _storage.storeCallShowCallerName(enabled);
  }

  /// Whether this call's system UI may show the caller's name. Waits for the
  /// stored value — a call can cold-start the app before the startup load
  /// finished, and the default (on) must not stand in for a stored "off".
  /// While the store cannot be read (device locked since boot) the answer is
  /// false: the system UI stays "SnowChat Call". The next call reads again.
  Future<bool> callShowCallerNameForCall() async {
    if (!_callShowCallerNameKnown) await _loadCallShowCallerName();
    return _callShowCallerNameKnown && state.callShowCallerName;
  }

  /// Load the persisted callShowCallerName. Absent = on. A read error leaves
  /// the value unknown (see [callShowCallerNameForCall]).
  Future<void> _loadCallShowCallerName() async {
    final bool stored;
    try {
      stored = await _storage.getCallShowCallerName();
    } catch (_) {
      return;
    }
    if (!mounted || _callShowCallerNameKnown) return;
    _callShowCallerNameKnown = true;
    if (stored != state.callShowCallerName) {
      state = state.copyWith(callShowCallerName: stored);
    }
  }

  /// A-16: how much a local notification shows. Persisted immediately.
  Future<void> setNotificationContent(NotificationContent level) async {
    state = state.copyWith(notificationContent: level);
    await _storage.storeNotificationContent(level);
  }

  /// The level a notification is worded at now: the stored choice, else the
  /// default (name only). Read from
  /// storage each time — the choice may have changed, and a notification can
  /// be shown before this notifier loaded. Throws when storage cannot be read;
  /// NotificationService then shows nothing that names anyone.
  Future<NotificationContent> notificationContentForDisplay() async =>
      await _storage.getNotificationContent() ?? defaultNotificationContent;

  Future<void> _loadNotificationContent() async {
    final NotificationContent level;
    try {
      level = await notificationContentForDisplay();
    } catch (_) {
      return;
    }
    if (!mounted) return;
    state = state.copyWith(notificationContent: level);
  }
}

final settingsProvider =
    StateNotifierProvider<SettingsNotifier, SettingsState>((ref) {
  return SettingsNotifier(ref.read(secureStorageProvider));
});
