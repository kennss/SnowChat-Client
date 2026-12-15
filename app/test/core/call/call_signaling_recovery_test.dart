/// @file        call_signaling_recovery_test.dart
/// @description SC-43 §2.5 in the call signaling: a call signal that cannot be decrypted is
///              recovered through SignalSessionManager.recoverAfterFailedDecrypt — with knownPeer
///              true only for the bound peer of the call in progress (knownCallPeer); a retry
///              receipt goes out only when that recovery actually reset the session; nothing at
///              all for an account this user blocked.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-01
/// @lastUpdated 2026-12-15 (the socket fake is connected: isReadyToSend, waitConnected, reconnectNow). Earlier 2026-12-10 (R-06 A1: a call signal that does not parse — its Double Ratchet message or, once
///              decrypted, its payload — is dropped with no recovery and nothing sent). Earlier 2026-12-10 (an
///              unattributed failure is not recorded — §15.5). Earlier 2026-12-09 (Sealed Sender v3: the call context; a recovery only for a failure attributable to its sender; a consumed envelope is not handled twice). Earlier 2026-12-01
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

  /// Whether a failure is attributed to its sender (Sealed Sender v3 §6.2): the bound record's key matches.
  bool attributed = true;

  /// The certified identity keys the call path asked about.
  final asked = <Uint8List>[];

  @override
  Future<bool> attributeFailure(String snowId, Uint8List certifiedIdentityKey) async {
    asked.add(certifiedIdentityKey);
    return attributed;
  }

  @override
  Future<Uint8List> decrypt(
    String senderId,
    String deviceId,
    Uint8List ciphertext,
    int messageType, {
    required Uint8List certifiedIdentityKey,
    String? envelopeDeviceId, Uint8List? keepOpenedAs,
  }) async {
    final out = plaintext;
    if (out != null) return out;
    throw failWith;
  }

  /// What the decrypt throws (when [plaintext] is null).
  Object failWith = StateError('ratchet out of step');

  /// What the decrypt returns instead of failing, when set.
  Uint8List? plaintext;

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
  /// Connected: a signal goes at once (no wait for a connection).
  @override
  bool get isReadyToSend => true;

  @override
  Future<bool> waitConnected({required Duration timeout, Future<void>? cancel}) async => true;

  int reconnects = 0;

  @override
  void reconnectNow(String why) => reconnects++;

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
          sender: bob.signal.sealingIdentity!,
          drCiphertext: Uint8List.fromList([1, 2, 3, 4]),
          certificate: gv2TestCertificate(serverKey, bob),
          messageContext: sealedTypeCall,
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

  test('a failure not attributable to its sender (no bound record with the '
      "certificate's key): no recovery, nothing goes out", () async {
    sessions.attributed = false;
    sessions.resetRuns = true;
    await signaling.injectEnvelope(fromBob());
    await pumpEventQueue();
    expect(sessions.asked.single, bob.identityKey, reason: "the certificate's key reached the catch");
    expect(sessions.recoveries, isEmpty);
    expect(sessions.sendsTo, isEmpty);
  });

  test('the same envelope again: consumed, not handled twice', () async {
    final envelope = fromBob();
    await signaling.injectEnvelope(envelope);
    await pumpEventQueue();
    signaling.clearProcessedEnvelopes();
    await signaling.injectEnvelope(envelope);
    await pumpEventQueue();
    expect(sessions.recoveries, hasLength(1));
  });

  test('an unattributed failure is not recorded: the same envelope is judged again (design §15.5)', () async {
    sessions.attributed = false;
    final envelope = fromBob();
    await signaling.injectEnvelope(envelope);
    await pumpEventQueue();
    signaling.clearProcessedEnvelopes();
    await signaling.injectEnvelope(envelope);
    await pumpEventQueue();
    expect(sessions.asked, hasLength(2));
    expect(sessions.recoveries, isEmpty);
  });

  group('A1 (R-06): a call signal that does not parse', () {
    test('a malformed Double Ratchet message: no recovery, nothing asked or sent', () async {
      sessions.failWith = const MalformedMessageException('bad hex');
      sessions.resetRuns = true;
      await signaling.injectEnvelope(fromBob());
      await pumpEventQueue();
      expect(sessions.recoveries, isEmpty);
      expect(sessions.asked, isEmpty);
      expect(sessions.sendsTo, isEmpty);
    });

    test('a payload that is not a JSON object, or a field of the wrong type: no recovery, nothing sent', () async {
      sessions.resetRuns = true;
      for (final bad in ['not json', jsonEncode([1]), jsonEncode({'type': 7})]) {
        sessions.plaintext = Uint8List.fromList(utf8.encode(bad));
        await signaling.injectEnvelope(fromBob());
        await pumpEventQueue();
      }
      expect(sessions.recoveries, isEmpty);
      expect(sessions.sendsTo, isEmpty);
    });
  });
}
