/// @file        encrypted_message_handler_org_test.dart
/// @description Stage 4 (design 2026-12-08 §6.4) in the sealed decrypt: a payload's organisation proof (`orgProof`)
///              goes to onPeerOrgProof with the authenticated sender, before anything else of the message; under
///              ORG_UNPROVEN_POLICY block (refuseUnconfirmed) a sender still unconfirmed after that is refused like a
///              blocked account (BlockedSenderException, the session kept in step) — so a first message that carries
///              the proof gets through, one that does not is dropped.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-09
/// @lastUpdated 2026-12-22 (a proof this device could not store). Earlier 2026-12-10 (R-06 F-11: a refused sender's kept plaintext is forgotten — the fake counts it and the
///              block case checks it). Earlier 2026-12-09 (Sealed Sender v3: seal takes the sending identity; unseal the receiving one and the context; certificates for an identity key). Earlier 2026-12-09
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:pinenacl/ed25519.dart' as ed;
import 'package:snowchat/core/blocking/block_list.dart';
import 'package:snowchat/core/crypto/encrypted_message_handler.dart';
import 'package:snowchat/core/crypto/sealed_sender.dart';
import 'package:snowchat/core/crypto/signal_protocol_service.dart';
import 'package:snowchat/core/crypto/signal_session_manager.dart';
import 'package:snowchat/core/crypto/signal_state_store.dart' show SignalStoreUnavailable;
import 'package:snowchat/core/errors/device_failure.dart' show isDeviceFailure;
import 'package:snowchat/core/network/socket_manager.dart';

import '../group_v2/gv2_session_support.dart' show gv2TestCertificate;
import 'identity_test_support.dart';

class _Sessions extends Fake implements SignalSessionManager {
  final TestParty me;
  int decrypts = 0;
  Map<String, dynamic> payload = {'text': 'hello', 'type': 'text'};
  _Sessions(this.me);

  @override
  SignalProtocolService get signal => me.signal;

  @override
  String peekDeviceIdForIncoming(String senderId, String? envelopeDeviceId) => envelopeDeviceId ?? 'device';

  @override
  Future<Uint8List> decrypt(String senderId, String deviceId, Uint8List ciphertext, int messageType,
      {required Uint8List certifiedIdentityKey, String? envelopeDeviceId, Uint8List? keepOpenedAs}) async {
    decrypts++;
    return Uint8List.fromList(utf8.encode(jsonEncode(payload)));
  }

  /// Kept plaintexts dropped (forgetOpened).
  int forgotten = 0;

  @override
  void forgetOpened(Uint8List ekHash) => forgotten++;
}

class _Socket extends Fake implements SocketManager {}

void main() {
  late TestParty me;
  late TestParty bob;
  late ed.SigningKey serverKey;
  late SealedSenderService sealed;
  late _Sessions sessions;
  late List<(String, String)> received;
  late bool blockPolicy;
  var storeFails = false;
  late EncryptedMessageHandler handler;

  setUp(() async {
    me = await TestParty.create(seedByte: 1, deviceId: '11111111-1111-4111-8111-111111111111');
    bob = await TestParty.create(seedByte: 2, deviceId: '22222222-2222-4222-8222-222222222222');
    serverKey = ed.SigningKey.generate();
    sealed = SealedSenderService(trustedServerKeys: [Uint8List.fromList(serverKey.verifyKey.asTypedList)]);
    sessions = _Sessions(me);
    received = [];
    blockPolicy = false;
    storeFails = false;
    handler = EncryptedMessageHandler(
      sessionManager: sessions,
      socketManager: _Socket(),
      sealedSenderService: sealed,
      isBlocked: (_) async => false,
      onPeerOrgProof: (peer, proof) async {
        if (storeFails) throw const SignalStoreUnavailable('disk full');
        received.add((peer, proof));
      },
      // Stands in for OrgProofService.refuses: confirmed once a proof came.
      refuseUnconfirmed: (peer) async => blockPolicy && !received.any((r) => r.$1 == peer),
    );
  });

  Map<String, dynamic> fromBob(String id) => {
        'id': id,
        'sealedContent': base64Encode(sealed.seal(
          recipientIdentityPubKey: me.signal.identityPublicKey!,
          sender: bob.signal.sealingIdentity!,
          drCiphertext: Uint8List.fromList([1, 2, 3, 4]),
          certificate: gv2TestCertificate(serverKey, bob),
          messageContext: sealedType1to1,
        )),
      };

  test("a payload's organisation proof goes to the app with its authenticated sender", () async {
    sessions.payload = {'type': 'text', 'text': 'hi', 'orgProof': 'UFJPT0Y='};
    final m = await handler.decryptSealedMessage(fromBob('p1'));
    expect(m.plaintext, 'hi');
    expect(received, [(bob.snowId, 'UFJPT0Y=')]);
  });

  test('warn (no refusal): a message without a proof is read', () async {
    final m = await handler.decryptSealedMessage(fromBob('p2'));
    expect(m.plaintext, 'hello');
    expect(received, isEmpty);
  });

  test('block: without a proof — refused like a blocked account, the session kept in step', () async {
    blockPolicy = true;
    await expectLater(handler.decryptSealedMessage(fromBob('p3')), throwsA(isA<BlockedSenderException>()));
    expect(sessions.decrypts, 1);
    expect(sessions.forgotten, 1, reason: 'the refused plaintext is not kept (F-11)');
  });

  test('block: a first message that carries the proof gets through, and so do the next ones', () async {
    blockPolicy = true;
    sessions.payload = {'type': 'text', 'text': 'first', 'orgProof': 'UFJPT0Y='};
    expect((await handler.decryptSealedMessage(fromBob('p4'))).plaintext, 'first');
    sessions.payload = {'type': 'text', 'text': 'second'};
    expect((await handler.decryptSealedMessage(fromBob('p5'))).plaintext, 'second');
  });

  test('block: a proof this device could not store refuses nobody — the message is tried again', () async {
    blockPolicy = true;
    storeFails = true;
    sessions.payload = {'type': 'text', 'text': 'first', 'orgProof': 'UFJPT0Y='};
    await expectLater(handler.decryptSealedMessage(fromBob('p8')), throwsA(predicate(isDeviceFailure)));
    expect(sessions.forgotten, 0, reason: 'the opened plaintext stays for the next attempt');
    storeFails = false;
    expect((await handler.decryptSealedMessage(fromBob('p8'))).plaintext, 'first');
  });

  test('block: a group invite or a contact notice of an unconfirmed account is refused too', () async {
    blockPolicy = true;
    sessions.payload = {'type': 'contact_added', 'v': 1};
    await expectLater(handler.decryptSealedMessage(fromBob('p6')), throwsA(isA<BlockedSenderException>()));
    sessions.payload = {'type': 'group_invite_v2', 'invite': 'AAAA'};
    await expectLater(handler.decryptSealedMessage(fromBob('p7')), throwsA(isA<BlockedSenderException>()));
  });
}
