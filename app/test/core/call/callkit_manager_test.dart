/// @file        callkit_manager_test.dart
/// @description CallKitManager on flutter_native_callkit (design 2026-12-18-native-callkit-design.md §8 / §8.1),
///              through a fake transport: every report is anonymous (no label with reportIncoming), ids go
///              lowercase and a non-UUID asks nothing, labels are cut to the plugin's limit at a character
///              boundary, the plugin's events map to the app's (CallEnded by cause; endedByApp / remoteEnded /
///              answeredElsewhere acknowledged at once and not passed on), mute and route events carry the record
///              seq, an empty VoIP token is not passed on, systemCallWindows lists only live records with a system
///              UI, unacknowledgedEnds reads the tombstones, endedBeforeAttach knows the ends that were there when
///              it started, showIncoming answers with the record it reads after the report (noSystemUi for a record
///              CallKit never showed, on both platforms; busy / alreadyEnded / failed — P4 review M-1, M-2), an end
///              event carries the record's answered flag and cause (F-2), a dropped-events replay emits each end
///              once, and Android-only / iOS-only calls ask nothing on the other platform.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-11-23
/// @lastUpdated 2026-12-19 (P4 review: showIncoming results read from the record, end events with answered / cause;
///              rewritten for flutter_native_callkit — the fork's method channel is gone)
///
/// @functions
///  - _Transport: a NativeCallKitTransport that records every call, answers from a table and pushes wire events
///  - _record(): a record as the plugin's calls() returns it (wire map)
///  - main(): the cases
library;

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_native_callkit/flutter_native_callkit.dart' hide CallState;
import 'package:flutter_native_callkit/flutter_native_callkit.dart' as nck show CallState;
import 'package:flutter_test/flutter_test.dart';
import 'package:snowchat/core/call/callkit_manager.dart';

const _callId = '6f1c2b8e-1d2a-4c3b-9e8f-0a1b2c3d4e5f';
const _otherId = '0c9d8e7f-6a5b-4c3d-8e2f-1a0b9c8d7e6f';

class _Transport implements NativeCallKitTransport {
  final wire = StreamController<Object?>.broadcast();

  /// (method, arguments) of every invoke, in order.
  final calls = <(String, Map<String, Object?>?)>[];

  /// What calls() returns (wire maps).
  List<Map<String, Object?>> records = [];

  /// Methods that throw, by error code.
  final refuse = <String, CallKitErrorCode>{};

  Object? voipToken;
  bool fullScreen = true;

  @override
  Stream<Object?> get wireEvents => wire.stream;

  @override
  Future<Object?> invoke(String method, [Map<String, Object?>? arguments]) async {
    calls.add((method, arguments));
    final code = refuse[method];
    if (code != null) throw CallKitException(code);
    return switch (method) {
      'calls' => records,
      'voipToken' => voipToken,
      'canUseFullScreenIntent' => fullScreen,
      _ => null,
    };
  }

  List<Map<String, Object?>?> argsOf(String method) =>
      [for (final c in calls) if (c.$1 == method) c.$2];
}

Map<String, Object?> _record({
  String id = _callId,
  String direction = 'incoming',
  nck.CallState state = nck.CallState.ringing,
  bool systemUi = true,
  bool answered = false,
  bool muted = false,
  String? route,
  int seq = 1,
  EndCause? cause,
  List<String> pendingAcks = const [],
}) =>
    {
      'id': id,
      'direction': direction,
      'state': state.name,
      'systemUi': systemUi,
      'answered': answered,
      'muted': muted,
      'audioActive': false,
      'route': route,
      'seq': seq,
      'cause': cause?.name,
      'extra': <String, String>{},
      'pendingAcks': pendingAcks,
    };

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _Transport transport;
  late CallKitManager manager;

  setUp(() {
    transport = _Transport();
    NativeCallKit.transport = transport;
    manager = CallKitManager();
  });

  tearDown(() async {
    debugDefaultTargetPlatformOverride = null;
    await manager.dispose();
    await transport.wire.close();
  });

  Future<void> push(Map<String, Object?> event) async {
    transport.wire.add(event);
    await pumpEventQueue();
  }

  group('reports', () {
    test('showIncoming: anonymous (no label), lowercase id', () async {
      transport.records = [_record()];
      expect(await manager.showIncoming(callId: _callId.toUpperCase()), SystemIncomingResult.shown);
      final args = transport.argsOf('reportIncoming').single!;
      expect(args['id'], _callId);
      expect(args.containsKey('label'), isFalse);
    });

    test('a non-UUID id asks the plugin nothing', () async {
      expect(await manager.showIncoming(callId: 'not-a-call'), SystemIncomingResult.failed);
      expect(await manager.startOutgoing(callId: 'x', calleeName: 'Alice'), isFalse);
      await manager.endCall('x');
      await manager.updateCallerName(callId: 'x', callerName: 'Alice');
      expect(transport.calls.where((c) => c.$1 != 'calls'), isEmpty);
    });

    test('a report CallKit refused keeps a record with no system UI: noSystemUi (V3), both platforms alike', () async {
      for (final platform in [TargetPlatform.iOS, TargetPlatform.android]) {
        debugDefaultTargetPlatformOverride = platform;
        transport.refuse['reportIncoming'] = CallKitErrorCode.platformRefused;
        transport.records = [_record(systemUi: false)];
        expect(await manager.showIncoming(callId: _callId), SystemIncomingResult.noSystemUi, reason: '$platform');
      }
    });

    test('M-2: a success for a re-report of a record CallKit never showed is noSystemUi, not shown', () async {
      // The push reported first and CallKit refused it; the plugin kept the
      // record, so the app's report of the same id succeeds on it.
      transport.records = [_record(systemUi: false)];
      expect(await manager.showIncoming(callId: _callId), SystemIncomingResult.noSystemUi);
    });

    test('M-1: each refusal maps to its result', () async {
      transport.refuse['reportIncoming'] = CallKitErrorCode.busy;
      expect(await manager.showIncoming(callId: _callId), SystemIncomingResult.busy);
      transport.refuse['reportIncoming'] = CallKitErrorCode.alreadyEnded;
      expect(await manager.showIncoming(callId: _callId), SystemIncomingResult.alreadyEnded);
      transport.refuse['reportIncoming'] = CallKitErrorCode.failed;
      expect(await manager.showIncoming(callId: _callId), SystemIncomingResult.failed);
      // Refused with no record kept (Android Telecom): failed.
      transport.refuse['reportIncoming'] = CallKitErrorCode.platformRefused;
      transport.records = [];
      expect(await manager.showIncoming(callId: _callId), SystemIncomingResult.failed);
      // Refused and ended at once (filtered, an id CallKit knew): alreadyEnded.
      transport.records = [_record(state: nck.CallState.ended, cause: EndCause.unanswered, systemUi: false)];
      expect(await manager.showIncoming(callId: _callId), SystemIncomingResult.alreadyEnded);
    });

    test('a success whose record ended meanwhile is alreadyEnded; unreadable records count as shown', () async {
      transport.records = [_record(state: nck.CallState.ended, cause: EndCause.remoteEnded)];
      expect(await manager.showIncoming(callId: _callId), SystemIncomingResult.alreadyEnded);
      transport.records = [];
      expect(await manager.showIncoming(callId: _callId), SystemIncomingResult.alreadyEnded);
      transport.refuse['calls'] = CallKitErrorCode.failed;
      expect(await manager.showIncoming(callId: _callId), SystemIncomingResult.shown);
    });

    test('startOutgoing: the given label; refused → false', () async {
      expect(await manager.startOutgoing(callId: _callId, calleeName: 'Alice'), isTrue);
      expect(transport.argsOf('startOutgoing').single!['label'], 'Alice');
      expect(await manager.startOutgoing(callId: _otherId, calleeName: ''), isTrue);
      expect(transport.argsOf('startOutgoing').last!['label'], isNull);
      transport.refuse['startOutgoing'] = CallKitErrorCode.busy;
      expect(await manager.startOutgoing(callId: _callId, calleeName: 'Alice'), isFalse);
    });

    test('updateCallerName: id and label; nothing for an empty name; refusal swallowed', () async {
      await manager.updateCallerName(callId: _callId, callerName: 'Alice');
      expect(transport.argsOf('updateLabel').single, {'id': _callId, 'label': 'Alice'});
      await manager.updateCallerName(callId: _callId, callerName: '');
      expect(transport.argsOf('updateLabel'), hasLength(1));
      transport.refuse['updateLabel'] = CallKitErrorCode.unknownCall;
      await manager.updateCallerName(callId: _callId, callerName: 'Bob');
    });

    test('systemLabel: cut to the plugin limit at a character boundary', () {
      expect(CallKitManager.systemLabel('Alice'), 'Alice');
      final long = 'a' * (maxLabelLength - 1) + '😀';
      final cut = CallKitManager.systemLabel(long);
      expect(cut.length, lessThanOrEqualTo(maxLabelLength));
      expect(cut, 'a' * (maxLabelLength - 1), reason: 'the emoji is not split');
      expect(CallKitManager.systemLabel('b' * (maxLabelLength + 10)).length, maxLabelLength);
    });

    test('endCall: the cause by name', () async {
      await manager.endCall(_callId);
      await manager.endCall(_callId, cause: CallEndCause.remoteEnded);
      await manager.endCall(_callId, cause: CallEndCause.declinedByUser);
      await manager.endCall(_callId, cause: CallEndCause.unanswered);
      await manager.endCall(_callId, cause: CallEndCause.failed);
      expect(transport.argsOf('endCall').map((a) => a!['cause']),
          ['endedByApp', 'remoteEnded', 'declinedByUser', 'unanswered', 'failed']);
    });

    test('reportConnecting is iOS only; reportConnected both', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      await manager.reportConnecting(_callId);
      await manager.reportConnected(_callId);
      expect(transport.argsOf('reportConnecting'), isEmpty);
      expect(transport.argsOf('reportConnected'), hasLength(1));
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      await manager.reportConnecting(_callId);
      expect(transport.argsOf('reportConnecting'), hasLength(1));
    });

    test('tones: ringback / busy by name; stopTone', () async {
      await manager.playTone(_callId, CallKitTone.ringback);
      await manager.playTone(_callId, CallKitTone.busy);
      await manager.stopTone(_callId);
      expect(transport.argsOf('playTone').map((a) => a!['tone']), ['ringback', 'busy']);
      expect(transport.argsOf('stopTone'), hasLength(1));
    });

    test('acknowledge: answered / ended by kind', () async {
      await manager.acknowledgeAnswered(_callId);
      await manager.acknowledgeEnded(_callId);
      expect(transport.argsOf('acknowledge').map((a) => a!['kind']), ['answered', 'ended']);
    });
  });

  group('events', () {
    test('CallShown → incomingShown and lastShownIncomingId', () async {
      final shown = <String>[];
      manager.incomingShown.listen(shown.add);
      await push({'kind': 'shown', 'id': _callId, 'seq': 1});
      expect(shown, [_callId]);
      expect(manager.lastShownIncomingId, _callId);
      await push({'kind': 'ended', 'id': _callId, 'seq': 2, 'cause': 'declinedByUser'});
      expect(manager.lastShownIncomingId, isNull);
    });

    test('CallAnswered → accept', () async {
      final events = <CallKitEvent>[];
      manager.events.listen(events.add);
      await push({'kind': 'answered', 'id': _callId, 'seq': 2});
      expect(events.single.action, CallKitAction.accept);
      expect(events.single.callId, _callId);
    });

    test('CallEnded by cause; ends the app made are acknowledged, not passed on', () async {
      final events = <CallKitEvent>[];
      manager.events.listen(events.add);
      const passed = {
        'declinedByUser': CallKitAction.decline,
        'endedByUser': CallKitAction.ended,
        'failed': CallKitAction.ended,
        'unanswered': CallKitAction.timeout,
        'reset': CallKitAction.reset,
      };
      var seq = 1;
      for (final cause in passed.keys) {
        await push({'kind': 'ended', 'id': _callId, 'seq': seq++, 'cause': cause});
      }
      expect(events.map((e) => e.action), passed.values);
      expect(events.map((e) => e.cause), [
        CallKitEndCause.declinedByUser,
        CallKitEndCause.endedByUser,
        CallKitEndCause.failed,
        CallKitEndCause.unanswered,
        CallKitEndCause.reset,
      ]);
      expect(events.every((e) => !e.answered), isTrue);
      events.clear();
      // F-2: the record's answered flag goes with its end.
      await push({'kind': 'ended', 'id': _callId, 'seq': seq++, 'cause': 'reset', 'answered': true});
      expect(events.single.answered, isTrue);
      expect(events.single.cause, CallKitEndCause.reset);
      events.clear();
      for (final cause in ['endedByApp', 'remoteEnded', 'answeredElsewhere']) {
        await push({'kind': 'ended', 'id': _otherId, 'seq': seq++, 'cause': cause});
      }
      expect(events, isEmpty);
      expect(transport.argsOf('acknowledge'),
          List.filled(3, {'id': _otherId, 'kind': 'ended'}));
    });

    test('mute and route events carry the record seq', () async {
      final mutes = <CallKitMuteEvent>[];
      final routes = <CallKitRouteEvent>[];
      manager.muteEvents.listen(mutes.add);
      manager.routeEvents.listen(routes.add);
      await push({'kind': 'muteChanged', 'id': _callId, 'seq': 4, 'muted': true});
      await push({'kind': 'routeChanged', 'id': _callId, 'seq': 5, 'route': 'speaker'});
      await push({'kind': 'routeChanged', 'id': _callId, 'seq': 6, 'route': 'bluetooth'});
      expect(mutes.single.windowId, _callId);
      expect(mutes.single.muted, isTrue);
      expect(mutes.single.seq, 4);
      expect(routes.map((r) => (r.speakerOn, r.seq)), [(true, 5), (false, 6)]);
    });

    test('AudioActivated → audioSessionActivated with the call id', () async {
      final ids = <String>[];
      manager.audioSessionActivated.listen(ids.add);
      await push({'kind': 'audioActivated', 'id': _callId, 'seq': 3});
      expect(ids, [_callId]);
    });

    test('an empty or withdrawn VoIP token is not passed on', () async {
      final tokens = <String>[];
      manager.voipTokenUpdates.listen(tokens.add);
      await push({'kind': 'voipToken', 'token': ''});
      await push({'kind': 'voipToken', 'token': null});
      await push({'kind': 'voipToken', 'token': 'abc123'});
      expect(tokens, ['abc123']);
    });

    test('EventsDropped: the unacknowledged ends and answers are emitted once each', () async {
      final events = <CallKitEvent>[];
      manager.events.listen(events.add);
      await push({'kind': 'ended', 'id': _otherId, 'seq': 3, 'cause': 'declinedByUser'});
      transport.records = [
        _record(answered: true, state: nck.CallState.active, pendingAcks: ['answered']),
        _record(id: _otherId, state: nck.CallState.ended, cause: EndCause.declinedByUser, pendingAcks: ['ended']),
      ];
      await push({'kind': 'eventsDropped', 'count': 2});
      expect(events.map((e) => (e.action, e.callId)),
          [(CallKitAction.decline, _otherId), (CallKitAction.accept, _callId)]);
    });

    test('a malformed wire event is dropped', () async {
      final events = <CallKitEvent>[];
      manager.events.listen(events.add);
      await push({'kind': 'ended', 'id': _callId, 'seq': 1});
      await push({'kind': 'answered', 'id': _callId});
      expect(events, isEmpty);
    });
  });

  group('records', () {
    test('systemCallWindows: live records with a system UI only', () async {
      transport.records = [
        _record(),
        _record(id: _otherId, state: nck.CallState.ended, cause: EndCause.unanswered),
        _record(id: 'aaaaaaaa-1d2a-4c3b-9e8f-0a1b2c3d4e5f', systemUi: false),
        _record(id: 'bbbbbbbb-1d2a-4c3b-9e8f-0a1b2c3d4e5f', direction: 'outgoing', state: nck.CallState.dialing),
      ];
      final windows = await manager.systemCallWindows();
      expect(windows.map((w) => (w.windowId, w.callId, w.incoming, w.ringing, w.accepted)), [
        (_callId, _callId, true, true, false),
        ('bbbbbbbb-1d2a-4c3b-9e8f-0a1b2c3d4e5f', 'bbbbbbbb-1d2a-4c3b-9e8f-0a1b2c3d4e5f', false, false, false),
      ]);
    });

    test('unacknowledgedEnds: the user ends as events; an end the app made is acknowledged', () async {
      transport.records = [
        _record(state: nck.CallState.ended, cause: EndCause.declinedByUser, answered: true, pendingAcks: ['ended']),
        _record(id: _otherId, state: nck.CallState.ended, cause: EndCause.endedByApp, pendingAcks: ['ended']),
        _record(id: 'aaaaaaaa-1d2a-4c3b-9e8f-0a1b2c3d4e5f', state: nck.CallState.ended, cause: EndCause.unanswered),
      ];
      final ends = await manager.unacknowledgedEnds();
      expect(ends.map((e) => (e.action, e.callId, e.answered, e.cause)),
          [(CallKitAction.decline, _callId, true, CallKitEndCause.declinedByUser)]);
      expect(transport.argsOf('acknowledge'), [
        {'id': _otherId, 'kind': 'ended'},
      ]);
    });

    test('endedBeforeAttach: the ends recorded when the manager started', () async {
      await manager.dispose();
      transport.records = [
        _record(state: nck.CallState.ended, cause: EndCause.declinedByUser, pendingAcks: ['ended']),
      ];
      manager = CallKitManager();
      transport.records = [];
      expect(await manager.endedBeforeAttach(_callId.toUpperCase()), isTrue);
      expect(await manager.endedBeforeAttach(_otherId), isFalse);
    });

    test('systemMuted / systemRoute: the live record with its seq', () async {
      transport.records = [_record(muted: true, route: 'speaker', seq: 7)];
      final mute = await manager.systemMuted(_callId);
      expect((mute?.muted, mute?.seq), (true, 7));
      final route = await manager.systemRoute(_callId);
      expect((route?.speakerOn, route?.seq), (true, 7));
      expect(await manager.systemMuted(_otherId), isNull);
      transport.records = [_record(state: nck.CallState.ended, cause: EndCause.endedByApp)];
      expect(await manager.systemMuted(_callId), isNull);
    });

    test('requestMute / setSpeaker: true when asked, false when refused', () async {
      expect(await manager.requestMute(windowId: _callId, muted: true), isTrue);
      expect(transport.argsOf('setMuted').single, {'id': _callId, 'muted': true});
      transport.refuse['setMuted'] = CallKitErrorCode.unknownCall;
      expect(await manager.requestMute(windowId: _callId, muted: false), isFalse);
      expect(await manager.setSpeaker(windowId: _callId, on: true), isTrue);
      expect(transport.argsOf('setSpeaker').single, {'id': _callId, 'on': true});
    });
  });

  group('platform-only calls', () {
    test('Android: showIncomingScreen and the full-screen setting', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      transport.fullScreen = false;
      expect(await manager.showIncomingScreen(_callId), isTrue);
      expect(await manager.canUseFullScreenIntent(), isFalse);
      await manager.openFullScreenIntentSettings();
      expect(transport.argsOf('openFullScreenIntentSettings'), hasLength(1));
      expect(await manager.voipToken(), isNull);
      expect(transport.argsOf('voipToken'), isEmpty);
    });

    test('iOS: no incoming-screen or full-screen call; the VoIP token', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      expect(await manager.showIncomingScreen(_callId), isFalse);
      expect(await manager.canUseFullScreenIntent(), isTrue);
      await manager.openFullScreenIntentSettings();
      expect(transport.argsOf('showIncomingScreen'), isEmpty);
      expect(transport.argsOf('canUseFullScreenIntent'), isEmpty);
      transport.voipToken = '';
      expect(await manager.voipToken(), isNull);
      transport.voipToken = 'abc123';
      expect(await manager.voipToken(), 'abc123');
    });
  });
}
