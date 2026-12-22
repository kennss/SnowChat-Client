/// @file        gv2_pairwise_malformed_test.dart
/// @description A1 of R-06 on the group pairwise path: a Double Ratchet message that does not parse
///              (MalformedMessageException from the session layer) is dropped as not opened — never a session failure
///              in the sender's name, which would start a session recovery — even when a failure would be
///              attributable to the sender; a failure that is not malformed still is the sender's.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-10
/// @lastUpdated 2026-12-22 (audit fixes: the fakes follow the changed interfaces). Earlier 2026-12-10 (created for R-06)
///
/// @functions
///  - _Sessions: the 1:1 sessions of "me" — real identity keys, a decrypt that throws what the test sets
///  - main(): the cases above
library;

import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:pinenacl/ed25519.dart' as ed;
import 'package:snowchat/core/crypto/sealed_sender.dart';
import 'package:snowchat/core/crypto/signal_protocol_service.dart';
import 'package:snowchat/core/group_v2/gv2_pairwise_crypto.dart';

import '../crypto/identity_test_support.dart';
import 'gv2_session_support.dart' show gv2TestCertificate;

class _Sessions extends Fake implements Gv2SignalSessions {
  _Sessions(this.me);
  final TestParty me;

  Object failWith = const MalformedMessageException('bad hex');
  int attributionsAsked = 0;

  @override
  SealingIdentity? get sealingIdentity => me.signal.sealingIdentity;

  @override
  int messageTypeOf(Uint8List ciphertext, Uint8List certifiedIdentityKey) => 1;

  @override
  Future<bool> attributeFailure(String peer, Uint8List certifiedIdentityKey) async {
    attributionsAsked++;
    return true;
  }

  @override
  Future<Uint8List> decrypt(
    String peer,
    String deviceId,
    Uint8List ciphertext,
    int messageType,
    Uint8List certifiedIdentityKey, {
    Uint8List? keepOpenedAs,
  }) async =>
      throw failWith;
}

void main() {
  late TestParty me;
  late TestParty bob;
  late ed.SigningKey serverKey;
  late SealedSenderService sealed;
  late _Sessions sessions;
  late Gv2SealedPairwiseCrypto crypto;

  setUp(() async {
    me = await TestParty.create(seedByte: 1, deviceId: '11111111-1111-4111-8111-111111111111');
    bob = await TestParty.create(seedByte: 2, deviceId: '22222222-2222-4222-8222-222222222222');
    serverKey = ed.SigningKey.generate();
    sealed = SealedSenderService(trustedServerKeys: [Uint8List.fromList(serverKey.verifyKey.asTypedList)]);
    sessions = _Sessions(me);
    crypto = Gv2SealedPairwiseCrypto(
      sealed: sealed,
      certificate: (_) async => gv2TestCertificate(serverKey, me),
      sessions: sessions,
    );
  });

  Uint8List fromBob() => sealed.seal(
        recipientIdentityPubKey: me.signal.identityPublicKey!,
        sender: bob.signal.sealingIdentity!,
        drCiphertext: Uint8List.fromList([1, 2, 3, 4]),
        certificate: gv2TestCertificate(serverKey, bob),
        messageContext: sealedTypeGroup,
      );

  test('a malformed message is not opened — not a session failure in the sender\'s name', () async {
    await expectLater(
      crypto.open(fromBob()),
      throwsA(isA<Gv2PairwiseOpenException>()
          .having((e) => e.reason, 'reason', Gv2PairwiseOpenFailure.unsealed)
          .having((e) => e.sender, 'sender', isNull)),
    );
    expect(sessions.attributionsAsked, 0);
  });

  test('another failure, attributable: the sender\'s session failure (unchanged)', () async {
    sessions.failWith = const SignalProtocolException('ratchet out of step');
    await expectLater(
      crypto.open(fromBob()),
      throwsA(isA<Gv2PairwiseOpenException>()
          .having((e) => e.reason, 'reason', Gv2PairwiseOpenFailure.session)
          .having((e) => e.sender, 'sender', bob.snowId)),
    );
  });
}
