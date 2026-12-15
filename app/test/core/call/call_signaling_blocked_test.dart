/// @file        call_signaling_blocked_test.dart
/// @description X1 in the call signaling: a call signal from an account this user blocked is
///              decrypted (the 1:1 session stays in step) and goes no further — no event (nothing
///              rings), nothing for an accept / decline to answer (parseEnvelope gives null) —
///              while one from an account that is not blocked is dispatched as before. R-03 (F-27): under the
///              organisation block policy an unconfirmed caller's invite is not dispatched — only a local
///              "refused" event with its call id (the app closes its system window) — and parseEnvelope gives
///              null (a decline sends nothing); the invite's proof is taken first on both paths.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-11-21
/// @lastUpdated 2026-12-15 (the socket fake is connected: isReadyToSend, waitConnected, reconnectNow). Earlier 2026-12-11 (R-03, F-27: the organisation block policy on the decline path and the refused-invite
///              event). Earlier 2026-12-09 (Sealed Sender v3: seal takes the sending identity; unseal the receiving one and the context; certificates for an identity key). Earlier 2026-11-29 (A-14: decrypt takes the sealed certificate's identity key — certifiedIdentityKey). Earlier 2026-11-22 (SealedSenderService takes trustedServerKeys). Earlier 2026-11-21
///
/// @functions
///  - main(): the test cases.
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

/// The Signal layer of "me": real identity keys; every decrypt gives a
/// call_invite, and is counted.
class _Sessions extends Fake implements SignalSessionManager {
  final TestParty me;
  int decrypts = 0;

  /// The invite's data (a proof may be added).
  Map<String, dynamic> data = {'callId': '33333333-3333-4333-8333-333333333333'};
  _Sessions(this.me);

  @override
  SignalProtocolService get signal => me.signal;

  @override
  Future<Uint8List> decrypt(
    String senderId,
    String deviceId,
    Uint8List ciphertext,
    int messageType, {
    required Uint8List certifiedIdentityKey,
    String? envelopeDeviceId, Uint8List? keepOpenedAs,
  }) async {
    decrypts++;
    return Uint8List.fromList(utf8.encode(jsonEncode({
      'type': 'call_invite',
      'data': data,
      'timestamp': '2026-11-21T00:00:00Z',
    })));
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

  final StreamController<Map<String, dynamic>> incoming =
      StreamController<Map<String, dynamic>>.broadcast();

  @override
  Stream<Map<String, dynamic>> get onSealedCallSignaling => incoming.stream;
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
  final events = <CallSignalingEvent>[];
  // R-03: null — no organisation policy; else the accounts the organisation refuses (block policy).
  Set<String>? orgRefused;
  final proofsTaken = <(String, String)>[];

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
    events.clear();
    orgRefused = null;
    proofsTaken.clear();
    signaling = CallSignaling(
      sessionManager: sessions,
      sealedSenderService: sealed,
      senderCertificateManager: _Certificates(),
      socketManager: _Socket(),
      mySnowchatIdResolver: () => me.snowId,
      isBlocked: (id) async => blocked.contains(id),
      onPeerOrgProof: (peer, proof) async => proofsTaken.add((peer, proof)),
      refuseUnconfirmed: (peer) async => orgRefused?.contains(peer) ?? false,
    );
    signaling.onSignalingEvent.listen(events.add);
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

  test('a call from an account that is not blocked is dispatched', () async {
    await signaling.injectEnvelope(fromBob());
    await pumpEventQueue();
    expect(events.single.type, 'call_invite');
    expect(events.single.senderSnowchatId, bob.snowId);
    expect((await signaling.parseEnvelope(fromBob()))?.type, 'call_invite');
  });

  test('F-27: an unconfirmed caller under block — only the local refused event; the decline path gets null',
      () async {
    orgRefused = {bob.snowId};
    sessions.data = {'callId': '33333333-3333-4333-8333-333333333333', 'orgProof': 'AQID'};
    await signaling.injectEnvelope(fromBob());
    await pumpEventQueue();
    expect(events, hasLength(1));
    expect(events.single.orgRefused, isTrue, reason: 'the app closes the window of that call, silently');
    expect(events.single.data['callId'], '33333333-3333-4333-8333-333333333333');
    expect(await signaling.parseEnvelope(fromBob()), isNull, reason: 'a decline sends nothing to it');
    expect(proofsTaken, [(bob.snowId, 'AQID'), (bob.snowId, 'AQID')], reason: 'its proof was taken first, both paths');
  });

  test('F-27: a confirmed caller is dispatched as before; a payload cannot mark itself refused', () async {
    orgRefused = {};
    sessions.data = {'callId': '33333333-3333-4333-8333-333333333333', 'orgRefused': true};
    await signaling.injectEnvelope(fromBob());
    await pumpEventQueue();
    expect(events.single.orgRefused, isFalse);
    expect((await signaling.parseEnvelope(fromBob()))?.type, 'call_invite');
  });

  test('a call from a blocked account: decrypted, nothing dispatched, '
      'nothing to answer', () async {
    blocked.add(bob.snowId);
    await signaling.injectEnvelope(fromBob());
    await pumpEventQueue();
    expect(events, isEmpty, reason: 'nothing rings');
    expect(sessions.decrypts, 1, reason: 'the session stays in step');
    expect(await signaling.parseEnvelope(fromBob()), isNull,
        reason: 'a decline sends nothing to it');
  });
}
