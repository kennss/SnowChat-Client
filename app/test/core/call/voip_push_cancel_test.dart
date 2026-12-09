/// @file        voip_push_cancel_test.dart
/// @description VoipPushHandler.cancelTarget (R-07 / F-15): a call_cancel push ends a window only when it names
///              that window's id and the push nonce the window was raised for; malformed values end nothing.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-09
/// @lastUpdated 2026-12-09
///
/// @functions
///  - main(): the cases.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:snowchat/core/call/voip_push_handler.dart';

void main() {
  const callId = '6f1c2b8e-1d2a-4c3b-9e8f-0a1b2c3d4e5f';
  const nonce = '0c9d8e7f-6a5b-4c3d-8e2f-1a0b9c8d7e6f';
  const otherNonce = '1d2e3f40-5a6b-4c7d-8e9f-a0b1c2d3e4f5';
  final ringing = [
    {
      'id': callId,
      'extra': {'pushNonce': nonce},
    },
  ];

  test('the window raised for this nonce ends', () {
    expect(VoipPushHandler.cancelTarget(ringing, {'callId': callId, 'nonce': nonce}), callId);
  });

  test('another nonce for the same call id ends nothing', () {
    expect(VoipPushHandler.cancelTarget(ringing, {'callId': callId, 'nonce': otherNonce}), isNull);
  });

  test('a window raised without a push nonce (main isolate) is not ended by a push', () {
    expect(
        VoipPushHandler.cancelTarget([
          {'id': callId, 'extra': <String, dynamic>{}},
        ], {'callId': callId, 'nonce': nonce}),
        isNull);
  });

  test('malformed or missing values end nothing', () {
    for (final data in <Map<String, dynamic>>[
      {'callId': callId},
      {'nonce': nonce},
      {'callId': 'x', 'nonce': nonce},
      {'callId': callId, 'nonce': 42},
    ]) {
      expect(VoipPushHandler.cancelTarget(ringing, data), isNull, reason: '$data');
    }
    expect(VoipPushHandler.cancelTarget(null, {'callId': callId, 'nonce': nonce}), isNull);
  });
}
