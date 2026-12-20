/// @file        call_mute_sync_test.dart
/// @description The call's mute follows its system record on both platforms (designs
///              Documentation/TO-DO/2026-12-18-ios-callkit-mute-sync-design.md and 2026-12-18-native-callkit-design.md
///              §6.4 / §7.5): with a record for the call, the Mute button asks the plugin and the track and isMuted
///              change only with the mute event that comes back — the lock screen's Mute too, and the app can undo it
///              (S-9a). Only the current call's record counts (its id is the call id); a call
///              ringing or over takes no mute; a value older than one applied (record seq) is dropped; the record's
///              state is taken when the call connects. D-20: a refused mute still mutes the track, a refused unmute
///              changes nothing. No record: the track only. Speaker: asked of the record, the button follows its
///              route events.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-18
/// @lastUpdated 2026-12-19 (P4 review F-1: a record's id is the call id — no nonce window counts for the call;
///              flutter_native_callkit: Android through the record too; D-20; record seq; Speaker
///              through the record's route; the fake is FakeCallKitManager). Earlier 2026-12-18 (F5-01: Mute and Speaker
///              on the ended screen do nothing)
///
/// @functions
///  - _Service: CallService fake — status events pushed by the test, records setMuted
///  - _CallKit: CallKitManager fake — the plugin's windows, mute requests (CallKit answers with the event like
///    the plugin does), CallKit's mute per window
///  - main(): the cases
library;

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:snowchat/core/call/call_service.dart';
import 'package:snowchat/core/call/callkit_manager.dart';
import 'package:snowchat/features/call/providers/call_provider.dart';

import 'fake_call_kit.dart';

class _Service extends Fake implements CallService {
  final _events = StreamController<CallServiceEvent>.broadcast();
  CallServiceStatus _status = CallServiceStatus.idle;
  String? _current;
  bool muted = false;

  /// Every setMuted, in order.
  final set = <bool>[];

  @override
  Stream<CallServiceEvent> get events => _events.stream;
  @override
  Stream<CallSasEvent> get sasEvents => const Stream.empty();
  @override
  Stream<bool> get reconnectingEvents => const Stream.empty();
  @override
  Stream<UnboundCallEnd> get unboundEnds => const Stream.empty();
  @override
  CallServiceStatus get status => _status;
  @override
  String? get callId => _current;
  @override
  bool get isMuted => muted;
  @override
  void setMuted(bool value) {
    muted = value;
    set.add(value);
  }

  void emit(CallServiceStatus status, {String? callId}) {
    _status = status;
    _current = callId ?? _current;
    callId = _current;
    _events.add(CallServiceEvent(status: status, callId: callId, remoteSnowchatId: _peer));
  }
}

class _CallKit extends FakeCallKitManager {
  /// (window id, muted) of every requestMute.
  List<(String, bool)> get requests => muteRequests;

  /// The record takes a mute request (and performs it: the event follows).
  set takes(bool v) => muteTakes = v;

  /// The system UI's Mute (the lock screen) of [windowId]: the record's next
  /// change.
  void systemSetsMute(String windowId, bool muted) =>
      pushMute(windowId, muted, seq: (systemMute[windowId]?.seq ?? 0) + 1);
}

const _peer = 'snow0123456789abcdef0123456789abcdef';
const _callId = '6f1c2b8e-1d2a-4c3b-9e8f-0a1b2c3d4e5f';
// A record of another id (not this call's).
const _nonce = '0c9d8e7f-6a5b-4c3d-8e2f-1a0b9c8d7e6f';
const _otherNonce = '1d2e3f40-5a6b-4c7d-8e9f-a0b1c2d3e4f5';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  tearDown(() => debugDefaultTargetPlatformOverride = null);

  /// A notifier on [platform] whose call [_callId] is [status]; [window] is the
  /// call's system window (null: none).
  Future<(CallNotifier, _Service, _CallKit)> call({
    TargetPlatform platform = TargetPlatform.iOS,
    String? window = _callId,
    CallServiceStatus status = CallServiceStatus.active,
  }) async {
    debugDefaultTargetPlatformOverride = platform;
    final service = _Service();
    final callKit = _CallKit();
    if (window != null) {
      callKit.windows.add(SystemCallWindow(windowId: window, callId: _callId, accepted: true));
    }
    final notifier = CallNotifier(callService: service, callKitManager: callKit);
    service.emit(CallServiceStatus.connecting, callId: _callId);
    if (status == CallServiceStatus.active) service.emit(CallServiceStatus.active);
    await pumpEventQueue();
    service.set.clear();
    return (notifier, service, callKit);
  }

  group('a call with a system record (iOS)', () {
    test('Mute asks CallKit; the track and the button change with the event', () async {
      final (notifier, service, callKit) = await call();
      await notifier.toggleMute();
      await pumpEventQueue();
      expect(callKit.requests, [(_callId, true)]);
      expect(service.set, [true]);
      expect(notifier.state.isMuted, isTrue);

      await notifier.toggleMute();
      await pumpEventQueue();
      expect(callKit.requests, [(_callId, true), (_callId, false)]);
      expect(service.set, [true, false]);
      expect(notifier.state.isMuted, isFalse);
    });

    test('S-9a: the lock screen mutes, the app shows it and can undo it', () async {
      final (notifier, service, callKit) = await call();
      callKit.systemSetsMute(_callId, true);
      await pumpEventQueue();
      expect(notifier.state.isMuted, isTrue);
      expect(service.muted, isTrue);

      await notifier.toggleMute();
      await pumpEventQueue();
      expect(callKit.requests, [(_callId, false)]);
      expect(callKit.systemMute[_callId]?.muted, isFalse);
      expect(notifier.state.isMuted, isFalse);
      expect(service.muted, isFalse);
    });

    test('only the record whose id is the call id is the call\'s (P4 review F-1)', () async {
      final (notifier, service, callKit) = await call(window: _nonce);
      await notifier.toggleMute();
      await pumpEventQueue();
      expect(callKit.requests, isEmpty, reason: 'another id is another call');
      expect(service.set, [true], reason: 'no record of the call: the track only');
      expect(notifier.state.isMuted, isTrue);
    });

    test('the mute of another window is ignored', () async {
      final (notifier, service, callKit) = await call();
      callKit.windows.add(const SystemCallWindow(windowId: _otherNonce, callId: null, accepted: false));
      callKit.systemSetsMute(_otherNonce, true);
      await pumpEventQueue();
      expect(notifier.state.isMuted, isFalse);
      expect(service.set, isEmpty);
    });

    test('F5-01: Mute and Speaker on the ended screen do nothing', () async {
      final (notifier, service, callKit) = await call();
      service.emit(CallServiceStatus.ended);
      await pumpEventQueue();
      service.set.clear();
      await notifier.toggleMute();
      await notifier.toggleSpeaker();
      await pumpEventQueue();
      expect(callKit.requests, isEmpty);
      expect(callKit.speakerRequests, isEmpty);
      expect(service.set, isEmpty);
      expect(notifier.state.isMuted, isFalse);
    });

    test('a call over takes no mute', () async {
      final (notifier, service, callKit) = await call();
      service.emit(CallServiceStatus.ended);
      await pumpEventQueue();
      service.set.clear();
      callKit.systemSetsMute(_callId, true);
      await pumpEventQueue();
      expect(service.set, isEmpty);
      expect(notifier.state.isMuted, isFalse);
    });

    test('a mute CallKit holds before the call connects is taken when it does', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      final service = _Service();
      final callKit = _CallKit()
        ..windows.add(const SystemCallWindow(windowId: _callId, callId: _callId, accepted: true))
        // Muted on the lock screen right after the answer: no call yet, the
        // event was not this call's.
        ..systemMute[_callId] = const CallKitMuteEvent(windowId: _callId, muted: true, seq: 1);
      final notifier = CallNotifier(callService: service, callKitManager: callKit);
      service.emit(CallServiceStatus.connecting, callId: _callId);
      await pumpEventQueue();
      expect(notifier.state.isMuted, isTrue);
      expect(service.muted, isTrue);
    });

    test('D-20: the record refuses the mute — the track and the button are muted anyway', () async {
      final (notifier, service, callKit) = await call();
      callKit.takes = false;
      await notifier.toggleMute();
      await pumpEventQueue();
      expect(callKit.requests, [(_callId, true)]);
      expect(service.set, [true]);
      expect(notifier.state.isMuted, isTrue);
    });

    test('D-20: the record refuses the unmute — nothing changes', () async {
      final (notifier, service, callKit) = await call();
      callKit.systemSetsMute(_callId, true);
      await pumpEventQueue();
      service.set.clear();
      callKit.takes = false;
      await notifier.toggleMute();
      await pumpEventQueue();
      expect(callKit.requests, [(_callId, false)]);
      expect(service.set, isEmpty);
      expect(notifier.state.isMuted, isTrue);
    });

    test('F5-07: a value older than one applied (record seq) is dropped', () async {
      final (notifier, service, callKit) = await call();
      callKit.pushMute(_callId, true, seq: 5);
      await pumpEventQueue();
      expect(notifier.state.isMuted, isTrue);
      callKit.pushMute(_callId, false, seq: 4);
      await pumpEventQueue();
      expect(notifier.state.isMuted, isTrue);
      expect(service.set, [true]);
    });
  });

  test('no record for the call (gone): the track only', () async {
    final (notifier, service, callKit) = await call(window: null);
    await notifier.toggleMute();
    await pumpEventQueue();
    expect(callKit.requests, isEmpty);
    expect(service.set, [true]);
    expect(notifier.state.isMuted, isTrue);
  });

  test('Android: the mute goes through the record too, and its events move it', () async {
    final (notifier, service, callKit) = await call(platform: TargetPlatform.android);
    await notifier.toggleMute();
    await pumpEventQueue();
    expect(callKit.requests, [(_callId, true)]);
    expect(service.set, [true]);
    // The system's own mute change (Telecom) comes as the record's event.
    callKit.systemSetsMute(_callId, false);
    await pumpEventQueue();
    expect(service.set, [true, false]);
    expect(notifier.state.isMuted, isFalse);
  });

  group('Speaker — the record\'s route (design §7.5)', () {
    test('Speaker asks the record; the button follows the route event', () async {
      final (notifier, _, callKit) = await call(platform: TargetPlatform.android);
      expect(notifier.state.isSpeakerOn, isFalse);
      await notifier.toggleSpeaker();
      await pumpEventQueue();
      expect(callKit.speakerRequests, [(_callId, true)]);
      expect(notifier.state.isSpeakerOn, isTrue);
      await notifier.toggleSpeaker();
      await pumpEventQueue();
      expect(callKit.speakerRequests, [(_callId, true), (_callId, false)]);
      expect(notifier.state.isSpeakerOn, isFalse);
    });

    test('a route the system changed (Bluetooth, the system UI) moves the button', () async {
      final (notifier, _, callKit) = await call();
      callKit.pushRoute(_callId, true, seq: 3);
      await pumpEventQueue();
      expect(notifier.state.isSpeakerOn, isTrue);
      callKit.pushRoute(_callId, false, seq: 2);
      await pumpEventQueue();
      expect(notifier.state.isSpeakerOn, isTrue, reason: 'an older value');
    });

    test('the route the record holds is taken when the call connects', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      final service = _Service();
      final callKit = _CallKit()
        ..windows.add(const SystemCallWindow(windowId: _callId, callId: _callId, accepted: true))
        ..systemRoutes[_callId] = const CallKitRouteEvent(windowId: _callId, speakerOn: true, seq: 2);
      final notifier = CallNotifier(callService: service, callKitManager: callKit);
      service.emit(CallServiceStatus.connecting, callId: _callId);
      await pumpEventQueue();
      expect(notifier.state.isSpeakerOn, isTrue);
    });

    test('no record: the Speaker asks nothing', () async {
      final (notifier, _, callKit) = await call(window: null);
      await notifier.toggleSpeaker();
      await pumpEventQueue();
      expect(callKit.speakerRequests, isEmpty);
    });
  });
}
