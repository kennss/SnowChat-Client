/// @file        call_signaling_recovery_test.dart
/// @description SC-43 §2.5 in the call signaling: a call signal that cannot be decrypted is
///              recovered through SignalSessionManager.recoverAfterFailedDecrypt — with knownPeer
///              true only for the bound peer of the call in progress (knownCallPeer); a retry
///              receipt goes out only when that recovery actually reset the session; nothing at
///              all for an account this user blocked.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-01
/// @lastUpdated 2026-12-01
///
/// @functions
///  - _Sessions: the Signal layer of "me" — decrypt always fails; records recoveries and sends
///  - main(): the cases
library;

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:pinenacl/ed25519.dart' as ed;
import 'package:snowchat/core/call/call_signaling.dart';
import 'package:snowchat/core/crypto/sealed_sender.dart';
import 'package:snowchat/core/crypto/sender_certificate_manager.dart';
import 'package:snowchat/core/crypto/signal_protocol_service.dart';
import 'package:snowchat/core/crypto/signal_session_manager.dart';
import 'package:snowchat/core/network/socket_manager.dart';

import '../crypto/identity_test_support.dart';
import '../group_v2/gv2_session_support.dart' show gv2TestCertificate;

class _Sessions extends Fake implements SignalSessionManager {
  _Sessions(this.me);
  final TestParty me;

  /// (snowId, knownPeer) of every recoverAfterFailedDecrypt.
  final recoveries = <(String, bool)>[];

  /// What recoverAfterFailedDecrypt answers (a reset ran or not).
  bool resetRuns = false;

  /// Recipients of every send started (ensureSession is its first step).
  final sendsTo = <String>[];

  @override
  SignalProtocolService get signal => me.signal;

  @override
  Future<Uint8List> decrypt(
    String senderId,
    String deviceId,
    Uint8List ciphertext,
    int messageType, {
    required Uint8List certifiedIdentityKey,
    String? envelopeDeviceId,
  }) async =>
      throw StateError('ratchet out of step');

  @override
  Future<bool> recoverAfterFailedDecrypt(String snowId, {bool knownPeer = false}) async {
    recoveries.add((snowId, knownPeer));
    return resetRuns;
  }

  @override
  Future<void> ensureSession(String snowId) {
    sendsTo.add(snowId);
    // The rest of the send is not part of these cases.
    return Completer<void>().future;
  }
}

class _Socket extends Fake implements SocketManager {
  @override
  Stream<Map<String, dynamic>> get onSealedCallSignaling => const Stream.empty();
}

class _Certificates extends Fake implements SenderCertificateManager {}

void main() {
  late TestParty me;
  late TestParty bob;
  late ed.SigningKey serverKey;
  late SealedSenderService sealed;
  late _Sessions sessions;
  late CallSignaling signaling;
  final blocked = <String>{};

  setUp(() async {
    me = await TestParty.create(
      seedByte: 1,
      deviceId: '11111111-1111-4111-8111-111111111111',
    );
    bob = await TestParty.create(
      seedByte: 2,
      deviceId: '22222222-2222-4222-8222-222222222222',
    );
    serverKey = ed.SigningKey.generate();
    sealed = SealedSenderService(
      trustedServerKeys: [Uint8List.fromList(serverKey.verifyKey.asTypedList)],
    );
    sessions = _Sessions(me);
    blocked.clear();
    signaling = CallSignaling(
      sessionManager: sessions,
      sealedSenderService: sealed,
      senderCertificateManager: _Certificates(),
      socketManager: _Socket(),
      mySnowchatIdResolver: () => me.snowId,
      isBlocked: (id) async => blocked.contains(id),
    );
  });
  tearDown(() => signaling.dispose());

  String fromBob() => base64Encode(
        sealed.seal(
          recipientIdentityPubKey: me.signal.identityPublicKey!,
          drCiphertext: Uint8List.fromList([1, 2, 3, 4]),
          certificate: gv2TestCertificate(serverKey, bob),
          messageContext: sealedType1to1,
        ),
      );

  test('no reset ran (unknown account, cooldown or budget): no retry receipt', () async {
    sessions.resetRuns = false;
    await signaling.injectEnvelope(fromBob());
    await pumpEventQueue();
    expect(sessions.recoveries, [(bob.snowId, false)]);
    expect(sessions.sendsTo, isEmpty, reason: 'nothing goes out');
  });

  test('a reset ran: one retry receipt to the sender', () async {
    sessions.resetRuns = true;
    await signaling.injectEnvelope(fromBob());
    await pumpEventQueue();
    expect(sessions.sendsTo, [bob.snowId]);
  });

  test("the bound peer of the call in progress counts as known", () async {
    signaling.knownCallPeer = (id) => id == bob.snowId;
    await signaling.injectEnvelope(fromBob());
    await pumpEventQueue();
    expect(sessions.recoveries, [(bob.snowId, true)]);
  });

  test('a blocked account: no recovery at all', () async {
    blocked.add(bob.snowId);
    sessions.resetRuns = true;
    await signaling.injectEnvelope(fromBob());
    await pumpEventQueue();
    expect(sessions.recoveries, isEmpty);
    expect(sessions.sendsTo, isEmpty);
  });
}
