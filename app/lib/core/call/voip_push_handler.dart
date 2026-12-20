/// @file        voip_push_handler.dart
/// @description FCM Voice Push (Android) background isolate entry point.
///              Receives the data-only payload { type:'incoming_call', nonce, callId, expiresAt }
///              and reports the incoming call to the call plugin (flutter_native_callkit) on
///              Android. Exposed as a static class interface so the FirebaseMessaging background
///              isolate can invoke it directly even when the app is killed.
///
///              Zero-Trace policy (§2.6.1):
///                - The system call is reported anonymous: no label, no handle (Signal pattern,
///                  decided in §25.3). The plugin shows "SnowChat Call" for a call with no label.
///                - Actual caller info is verified by the main isolate after user Accept via
///                  `/api/v2/calls/pending/:id` fetch + decrypt.
///                - This handler receives/stores/logs no metadata other than the ids it reports.
///
///              iOS path: PushKit, reported natively by the plugin (design 2026-12-18 §6.1). This
///              Dart-side handler skips iOS — a second report from here would race the native one.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-04-21
/// @lastUpdated 2026-12-19 (flutter_native_callkit replaces the flutter_callkit_incoming fork — design
///              Documentation/TO-DO/2026-12-18-native-callkit-design.md §8: the push's call id is required — a push
///              without one is ignored (the nonce fallback is gone: the record id is the call id on both
///              platforms), ids are lower case, the push nonce rides in the record's extra ("pushNonce"); the
///              plugin's refusals (busy, alreadyEnded — the normal ones — or any other) are caught and logged by their
///              code only — the background handler never throws; handleCancel reads the plugin's records (live ones
///              only — a tombstone is never a cancel target) and ends the call as remoteEnded). Earlier 2026-12-17 (the
///              plugin's calling notification is off). Earlier 2026-12-09 (R-07 / F-15: the window keeps its push nonce
///              in the plugin's extra; handleCancel ends a window only when the cancel push names that window's id AND
///              its nonce). Earlier 2026-11-30 (the nonce is a UUID only — the 43-char base64url form is gone on both
///              sides). Earlier 2026-05-05 (Z-fix: the call id is the record id, §2.6.2). Earlier 2026-05-03 (v210:
///              explicit iOS guard.)
///
/// @functions
///  - VoipPushHandler.handleIncomingCall(data): FCM data payload → the plugin's incoming call (Android only)
///  - VoipPushHandler.handleCancel(data): a call_cancel push → end the record it names, if its nonce matches
///  - VoipPushHandler.cancelTarget(records, data): the record id a cancel push may end, or null (pure; tests)
library;

import 'package:flutter/foundation.dart';
import 'package:flutter_native_callkit/flutter_native_callkit.dart';

/// The nonce and the call id are UUIDs (36 chars with hyphens), as the server
/// makes them (`randomUUID()` in callHandler.ts) and checks them
/// (`routes/calls.ts`). The 43-char base64url form of the generator before
/// 2026-04-29 is no longer accepted on either side (2026-11-30). Matched on
/// the lower-cased value (the plugin's ids are lower case).
final _noncePattern = RegExp(
  r'^[a-f0-9]{8}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{12}$',
);

/// The key of the push nonce in a record's extra (Android).
const _pushNonceKey = 'pushNonce';

class VoipPushHandler {
  /// The push's UUID field [key], lower case, or null when missing or not a
  /// UUID.
  static String? _uuid(Map<String, dynamic> data, String key) {
    final v = data[key];
    if (v is! String) return null;
    final id = v.toLowerCase();
    return _noncePattern.hasMatch(id) ? id : null;
  }

  /// Called from the FCM background isolate when a `type == 'call_cancel'`
  /// message arrives (Android). Ends the ringing call the push names only
  /// when its record was reported by this device's incoming-call push for the
  /// same nonce (F-15): the server sends a cancel for the caller's own pending
  /// call, and the app does not take a callId alone as proof of that. Never
  /// throws.
  static Future<void> handleCancel(Map<String, dynamic> data) async {
    if (defaultTargetPlatform != TargetPlatform.android) return;
    try {
      final target = cancelTarget(await NativeCallKit.calls(), data);
      if (target == null) return;
      await NativeCallKit.endCall(target, EndCause.remoteEnded);
    } on CallKitException catch (e) {
      // alreadyEnded / unknownCall: the call went meanwhile — nothing to do.
      debugPrint('[VoipPush] cancel not applied (${e.code.name})');
    } catch (e) {
      debugPrint('[VoipPush] cancel failed (${e.runtimeType})');
    }
  }

  /// The id of the record [data] (a call_cancel push) may end among
  /// [records] (the plugin's list): a live one (never a tombstone) whose id is
  /// the push's callId and whose extra holds the push's nonce. Null
  /// otherwise.
  static String? cancelTarget(List<CallSnapshot> records, Map<String, dynamic> data) {
    final callId = _uuid(data, 'callId');
    final nonce = _uuid(data, 'nonce');
    if (callId == null || nonce == null) return null;
    for (final r in records) {
      if (r.isEnded) continue;
      if (r.id == callId && r.extra[_pushNonceKey] == nonce) return callId;
    }
    return null;
  }

  /// Called from the FCM background isolate when a `type == 'incoming_call'`
  /// message arrives.
  ///
  /// Allowed input: `{ nonce: <UUID>, callId: <UUID>, expiresAt?: <unix ms str> }`.
  /// Other fields are ignored. A push without a valid call id or nonce is
  /// ignored (the record id is the call id — design §8; a nonce-only push
  /// came from a server before 2026-05-05).
  ///
  /// The record id is the call id: the main isolate's socket path reports the
  /// same id and the plugin keeps one record for both (Z-fix, §2.6.2). When the
  /// user accepts, the same id flows through `CallKitManager.events` and
  /// `CallNotifier` takes the pending path (the invite fetched by that id).
  ///
  /// Platform: Android only. iOS PushKit is reported natively by the plugin.
  /// Never throws: a refusal is logged by its code only.
  static Future<void> handleIncomingCall(Map<String, dynamic> data) async {
    // v210 (2026-05-03): explicit iOS guard — on iOS only the plugin's native
    // PushKit handler reports (a Dart report would race it, and PushKit must
    // be fulfilled in the push's own callback).
    if (defaultTargetPlatform != TargetPlatform.android) return;
    final nonce = _uuid(data, 'nonce');
    final callId = _uuid(data, 'callId');
    if (nonce == null || callId == null) return;
    try {
      // Anonymous: no label (§2.6.1). F-15: the push nonce this record was
      // reported for — a cancel push must name it as well as the id.
      await NativeCallKit.reportIncoming(callId, extra: {_pushNonceKey: nonce});
    } on CallKitException catch (e) {
      switch (e.code) {
        case CallKitErrorCode.busy:
        case CallKitErrorCode.alreadyEnded:
          // Normal: another call is up (the app answers busy once it reads
          // the invite), or the call ended before its push came.
          break;
        default:
          debugPrint('[VoipPush] incoming call not reported (${e.code.name})');
      }
    } catch (e) {
      debugPrint('[VoipPush] incoming call report failed (${e.runtimeType})');
    }
  }
}
