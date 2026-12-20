/// @file        voip_push_cancel_test.dart
/// @description VoipPushHandler.cancelTarget (R-07 / F-15): a call_cancel push ends a record only when it names
///              that record's id and the push nonce the record was reported with (extra "pushNonce"); a
///              tombstone is never a target; malformed values end nothing.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-09
/// @lastUpdated 2026-12-19 (flutter_native_callkit: the plugin's list is CallSnapshot records; tombstones and
///              upper-case ids)
///
/// @functions
///  - _record(): a CallSnapshot as the plugin lists it
///  - main(): the cases.
library;

import 'package:flutter_native_callkit/flutter_native_callkit.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:snowchat/core/call/voip_push_handler.dart';

const _callId = '6f1c2b8e-1d2a-4c3b-9e8f-0a1b2c3d4e5f';
const _nonce = '0c9d8e7f-6a5b-4c3d-8e2f-1a0b9c8d7e6f';
const _otherNonce = '1d2e3f40-5a6b-4c7d-8e9f-a0b1c2d3e4f5';

/// A record [id] in [state], reported with [extra].
CallSnapshot _record({
  String id = _callId,
  CallState state = CallState.ringing,
  Map<String, String> extra = const {'pushNonce': _nonce},
}) =>
    CallSnapshot(
      id: id,
      direction: CallDirection.incoming,
      state: state,
      systemUi: true,
      answered: false,
      muted: false,
      audioActive: false,
      route: null,
      seq: 1,
      cause: state == CallState.ended ? EndCause.remoteEnded : null,
      extra: extra,
      pendingAcks: const {},
    );

void main() {
  final ringing = [_record()];

  test('the record reported for this nonce ends', () {
    expect(VoipPushHandler.cancelTarget(ringing, {'callId': _callId, 'nonce': _nonce}), _callId);
  });

  test('upper-case ids in the push match the lowercase record', () {
    expect(
        VoipPushHandler.cancelTarget(
            ringing, {'callId': _callId.toUpperCase(), 'nonce': _nonce.toUpperCase()}),
        _callId);
  });

  test('another nonce for the same call id ends nothing', () {
    expect(VoipPushHandler.cancelTarget(ringing, {'callId': _callId, 'nonce': _otherNonce}), isNull);
  });

  test('a record reported without a push nonce (main isolate) is not ended by a push', () {
    expect(
        VoipPushHandler.cancelTarget([_record(extra: const {})], {'callId': _callId, 'nonce': _nonce}),
        isNull);
  });

  test('a tombstone is never a target', () {
    expect(
        VoipPushHandler.cancelTarget(
            [_record(state: CallState.ended)], {'callId': _callId, 'nonce': _nonce}),
        isNull);
  });

  test('malformed or missing values end nothing', () {
    for (final data in <Map<String, dynamic>>[
      {'callId': _callId},
      {'nonce': _nonce},
      {'callId': 'x', 'nonce': _nonce},
      {'callId': _callId, 'nonce': 42},
    ]) {
      expect(VoipPushHandler.cancelTarget(ringing, data), isNull, reason: '$data');
    }
    expect(VoipPushHandler.cancelTarget(const [], {'callId': _callId, 'nonce': _nonce}), isNull);
  });
}
