/// @file        call_caller_name_test.dart
/// @description "Show caller name on calls": every system call UI is raised anonymous; once the
///              invite is decrypted, CallNotifier names each window of the call with the name this
///              device knows (CallKitManager.updateCallerName) — only when the setting is on. Covers
///              the Android main-isolate window (call id), the iOS PushKit window (nonce) shown
///              before and after the invite, the short-snowId fallback, the setting off, and a
///              setting that cannot be read.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-11-23
/// @lastUpdated 2026-12-15 (the signaling fake takes the wait arguments of a send (cancel, waitUntil, connectWait)). Earlier 2026-12-09 (the "⚠ Unconfirmed" mark — §6.4). Earlier 2026-12-06 (owner decision A: on iOS the safety number joins the system call UI line once known —
///              "4781 · Alice", "SnowChat Call · 4781" with the name off, nothing new for the same number,
///              Android unchanged). Earlier 2026-12-01 (SC-36: a PushKit window is named only once the plugin's window list
///              says it is this call's — the fake lists its windows with their call ids).
///              Earlier 2026-11-29 (W-14: the fake signaling answers SendResult.accepted). Earlier 2026-11-23
///
/// @functions
///  - _Signaling: CallSignaling fake; no events of its own
///  - _CallKit: CallKitManager fake recording raised windows and caller-name updates
///  - main(): the cases

import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:snowchat/core/call/call_service.dart';
import 'package:snowchat/core/call/call_signaling.dart';
import 'package:snowchat/core/call/callkit_manager.dart';
import 'package:snowchat/core/call/turn_credential_manager.dart';
import 'package:snowchat/features/call/providers/call_provider.dart';

class _Signaling extends Fake implements CallSignaling {
  final _events = StreamController<CallSignalingEvent>.broadcast();

  @override
  Stream<CallSignalingEvent> get onSignalingEvent => _events.stream;

  @override
  Future<SendResult> sendSealedSignaling({
    required String recipientSnowchatId,
    required String eventType,
    required Map<String, dynamic> innerPayload,
    Future<void>? cancel,
    Future<void>? waitUntil,
    Duration connectWait = CallSignaling.defaultConnectWait,
  }) async =>
      const SendResult.accepted();
}

class _Turn extends Fake implements TurnCredentialManager {}

class _CallKit extends Fake implements CallKitManager {
  final _events = StreamController<CallKitEvent>.broadcast();
  final _shown = StreamController<String>.broadcast();

  /// Ids passed to showIncoming (always anonymous — the API takes no name).
  final raised = <String>[];

  /// (window id, name) of every updateCallerName.
  final named = <(String, String)>[];

  String? shownId;
  DateTime? shownAt;

  /// The windows the plugin holds (CallKitManager.systemCallWindows).
  final windows = <SystemCallWindow>[];

  /// The plugin raised a CallKit window with [id] (PushKit report) for the
  /// call [callId].
  void show(String id, {String callId = _callId}) {
    shownId = id;
    shownAt = DateTime.now();
    windows.add(SystemCallWindow(windowId: id, callId: callId, accepted: false));
    _shown.add(id);
  }

  @override
  Future<List<SystemCallWindow>> systemCallWindows() async => List.of(windows);

  @override
  Stream<CallKitEvent> get events => _events.stream;
  @override
  Stream<void> get audioSessionActivated => const Stream.empty();
  @override
  Stream<String> get incomingShown => _shown.stream;
  @override
  DateTime? get lastShownIncomingAt => shownAt;
  @override
  String? get lastShownIncomingId => shownId;
  @override
  Future<void> replayPendingFromBackground() async {}
  @override
  void clearLastShownIncomingId() {
    shownId = null;
    shownAt = null;
  }

  @override
  Future<void> endCall(String callId) async {}
  @override
  Future<void> showIncoming({required String callId}) async =>
      raised.add(callId);
  @override
  Future<void> updateCallerName({
    required String callId,
    required String callerName,
  }) async =>
      named.add((callId, callerName));
}

const _caller = 'snow0123456789abcdef0123456789abcdef';
const _callId = '6f1c2b8e-1d2a-4c3b-9e8f-0a1b2c3d4e5f';
const _nonce = '0c9d8e7f-6a5b-4c3d-8e2f-1a0b9c8d7e6f';
const _otherNonce = '1d2e3f40-5a6b-4c7d-8e9f-a0b1c2d3e4f5';
const _otherCallId = '2e3f4051-6b7c-4d8e-9fa0-b1c2d3e4f506';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  });
  tearDown(() => debugDefaultTargetPlatformOverride = null);

  /// A call from [_caller] rings on a notifier whose setting reads [showName]
  /// (null: no reader). [knownName] is what this device knows for the caller.
  (CallNotifier, _CallKit) ring(
    FakeAsync async, {
    required TargetPlatform platform,
    Future<bool> Function()? showName,
    String? knownName = 'Alice',
    bool pushWindowFirst = false,
    Future<bool> Function(String snowId)? orgUnconfirmed,
  }) {
    debugDefaultTargetPlatformOverride = platform;
    final callKit = _CallKit();
    final service = CallService(signaling: _Signaling(), turnManager: _Turn());
    final notifier = CallNotifier(
      callService: service,
      callKitManager: callKit,
      showCallerNameOnSystemUi: showName,
      orgUnconfirmed: orgUnconfirmed,
    );
    if (pushWindowFirst) callKit.show(_nonce);
    service.handleIncomingInvite(
      callId: _callId,
      callerSnowchatId: _caller,
      remoteWantsRelay: false,
      // What the signaling dispatcher passes: CallService.peerName — the
      // name this device knows (contact, then name certificate).
      callerDisplayName: knownName,
    );
    async.flushMicrotasks();
    expect(notifier.state.status, CallStatus.incoming);
    return (notifier, callKit);
  }

  group('Android main isolate', () {
    test('setting on: raised anonymous, then named with the device name', () {
      fakeAsync((async) {
        final (_, callKit) = ring(async,
            platform: TargetPlatform.android, showName: () async => true);
        expect(callKit.raised, [_callId]);
        expect(callKit.named, [(_callId, 'Alice')]);
      });
    });

    test('setting off: raised anonymous and never named', () {
      fakeAsync((async) {
        final (notifier, callKit) = ring(async,
            platform: TargetPlatform.android, showName: () async => false);
        expect(callKit.raised, [_callId]);
        expect(callKit.named, isEmpty);
        // The in-app screens still know the name.
        expect(notifier.state.remoteDisplayName, 'Alice');
      });
    });

    test('no name known: the short snowId the in-app screen shows', () {
      fakeAsync((async) {
        final (_, callKit) = ring(async,
            platform: TargetPlatform.android,
            showName: () async => true,
            knownName: null);
        expect(callKit.named, [(_callId, _caller.substring(0, 12))]);
      });
    });

    test('a setting that cannot be read counts as off', () {
      fakeAsync((async) {
        final (_, callKit) = ring(async,
            platform: TargetPlatform.android,
            showName: () async => throw StateError('keychain locked'));
        expect(callKit.raised, [_callId]);
        expect(callKit.named, isEmpty);
      });
    });

    test('no reader (idle placeholder notifier): never named', () {
      fakeAsync((async) {
        final (_, callKit) = ring(async, platform: TargetPlatform.android);
        expect(callKit.named, isEmpty);
      });
    });
  });

  group('iOS PushKit window', () {
    test('window up before the invite: renamed, Dart raises nothing', () {
      fakeAsync((async) {
        final (_, callKit) = ring(async,
            platform: TargetPlatform.iOS,
            showName: () async => true,
            pushWindowFirst: true);
        expect(callKit.raised, isEmpty);
        expect(callKit.named, [(_nonce, 'Alice')]);
      });
    });

    test('window up after the invite: renamed when it shows', () {
      fakeAsync((async) {
        final (_, callKit) = ring(async,
            platform: TargetPlatform.iOS, showName: () async => true);
        expect(callKit.named, isEmpty, reason: 'no window yet');
        callKit.show(_nonce);
        async.flushMicrotasks();
        expect(callKit.named, [(_nonce, 'Alice')]);
      });
    });

    test('setting off: the window stays anonymous', () {
      fakeAsync((async) {
        final (_, callKit) = ring(async,
            platform: TargetPlatform.iOS,
            showName: () async => false,
            pushWindowFirst: true);
        callKit.show(_nonce);
        async.flushMicrotasks();
        expect(callKit.named, isEmpty);
      });
    });

    test("another call's window is never named for this call", () {
      fakeAsync((async) {
        final (_, callKit) = ring(async,
            platform: TargetPlatform.iOS, showName: () async => true);
        callKit.show(_otherNonce, callId: _otherCallId);
        async.flushMicrotasks();
        expect(callKit.named, isEmpty);
      });
    });

    test('a window is named once per call', () {
      fakeAsync((async) {
        final (_, callKit) = ring(async,
            platform: TargetPlatform.iOS,
            showName: () async => true,
            pushWindowFirst: true);
        callKit.show(_nonce); // the same window reported again
        async.flushMicrotasks();
        expect(callKit.named, [(_nonce, 'Alice')]);
      });
    });
  });

  group('safety number on the system call UI (owner decision A, 2026-12-06)', () {
    /// A ringing call like [ring], with the CallService to emit the safety number.
    (CallNotifier, _CallKit, CallService) ringWithService(
      FakeAsync async, {
      required TargetPlatform platform,
      required bool showName,
    }) {
      debugDefaultTargetPlatformOverride = platform;
      final callKit = _CallKit();
      final service = CallService(signaling: _Signaling(), turnManager: _Turn());
      final notifier = CallNotifier(
        callService: service,
        callKitManager: callKit,
        showCallerNameOnSystemUi: () async => showName,
      );
      callKit.show(_nonce);
      service.handleIncomingInvite(
        callId: _callId,
        callerSnowchatId: _caller,
        remoteWantsRelay: false,
        callerDisplayName: 'Alice',
      );
      async.flushMicrotasks();
      return (notifier, callKit, service);
    }

    test('iOS, name on: the PushKit window becomes "4781 · Alice"', () {
      fakeAsync((async) {
        final (notifier, callKit, service) =
            ringWithService(async, platform: TargetPlatform.iOS, showName: true);
        expect(callKit.named, [(_nonce, 'Alice')]);
        service.emitSasForTest('4781');
        async.flushMicrotasks();
        expect(notifier.state.sas, '4781');
        expect(callKit.named, contains((_nonce, '4781 · Alice')));
        expect(callKit.named.where((n) => n.$1 == _nonce), hasLength(2),
            reason: 'one name, one label with the number');
      });
    });

    test('iOS, name off: "SnowChat Call · 4781" — the number does not wait for the name setting', () {
      fakeAsync((async) {
        final (_, callKit, service) =
            ringWithService(async, platform: TargetPlatform.iOS, showName: false);
        expect(callKit.named, isEmpty, reason: 'no name before the number');
        service.emitSasForTest('4781');
        async.flushMicrotasks();
        expect(callKit.named, contains((_nonce, 'SnowChat Call · 4781')));
        expect(callKit.named.every((n) => !n.$2.contains('Alice')), isTrue);
      });
    });

    test('the same number twice sends nothing new', () {
      fakeAsync((async) {
        final (_, callKit, service) =
            ringWithService(async, platform: TargetPlatform.iOS, showName: true);
        service.emitSasForTest('4781');
        async.flushMicrotasks();
        final sent = callKit.named.length;
        service.emitSasForTest('4781');
        async.flushMicrotasks();
        expect(callKit.named, hasLength(sent));
      });
    });

    test('Android: the number stays on the app screen, the system UI keeps the name', () {
      fakeAsync((async) {
        final (notifier, callKit, service) =
            ringWithService(async, platform: TargetPlatform.android, showName: true);
        final before = List.of(callKit.named);
        service.emitSasForTest('4781');
        async.flushMicrotasks();
        expect(notifier.state.sas, '4781');
        expect(callKit.named, before);
      });
    });
  });

  test('systemCallLabel: an unconfirmed caller (§6.4) carries the mark, with or without a name or a number', () {
    expect(CallNotifier.systemCallLabel(name: 'Alice', unconfirmed: true), '⚠ Unconfirmed · Alice');
    expect(CallNotifier.systemCallLabel(name: 'Alice', sas: '0042', unconfirmed: true), '0042 · ⚠ Unconfirmed · Alice');
    expect(CallNotifier.systemCallLabel(unconfirmed: true), 'SnowChat Call · ⚠ Unconfirmed');
    expect(CallNotifier.systemCallLabel(sas: '0042', unconfirmed: true), 'SnowChat Call · 0042 · ⚠ Unconfirmed');
  });

  test('a ringing call from an unconfirmed caller: the system line says so from the ring on', () {
    fakeAsync((async) {
      final (_, callKit) = ring(async,
          platform: TargetPlatform.android,
          showName: () async => true,
          pushWindowFirst: true,
          orgUnconfirmed: (snowId) async => snowId == _caller);
      async.flushMicrotasks();
      expect(callKit.named.map((n) => n.$2), contains('⚠ Unconfirmed · Alice'));
    });
  });

  test('a ringing call from an unconfirmed caller, name setting off: the mark without a name', () {
    fakeAsync((async) {
      final (_, callKit) = ring(async,
          platform: TargetPlatform.android,
          showName: () async => false,
          pushWindowFirst: true,
          orgUnconfirmed: (_) async => true);
      async.flushMicrotasks();
      expect(callKit.named.map((n) => n.$2), contains('SnowChat Call · ⚠ Unconfirmed'));
    });
  });

  test('systemCallLabel', () {
    expect(CallNotifier.systemCallLabel(name: 'Alice'), 'Alice');
    expect(CallNotifier.systemCallLabel(), 'SnowChat Call');
    expect(CallNotifier.systemCallLabel(name: 'Alice', sas: '0042'), '0042 · Alice');
    expect(CallNotifier.systemCallLabel(sas: '0042'), 'SnowChat Call · 0042');
    expect(CallNotifier.systemCallLabel(name: '', sas: '0042'), 'SnowChat Call · 0042');
  });

  test('deviceCallerName: name first, else the 12-character snowId', () {
    expect(CallNotifier.deviceCallerName('Bob', _caller), 'Bob');
    expect(CallNotifier.deviceCallerName('', _caller), _caller.substring(0, 12));
    expect(CallNotifier.deviceCallerName(null, null), isNull);
  });

  test('the anonymous name is the §2.6.1 literal', () {
    expect(kAnonymousCallName, 'SnowChat Call');
  });
}
