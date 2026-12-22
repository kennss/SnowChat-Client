/// @file        encrypted_message_handler_blocked_test.dart
/// @description The sealed decrypt. X1: what an account this user blocked sent (its sender
///              known only once unsealed) is decrypted (the 1:1 session stays in step) and then
///              refused with BlockedSenderException, unwrapped (not a SealedDecryptException
///              that the queue would retry). The inner types (contract §12.4): a type this build
///              does not know is marked `_isUnknownType` (consumed, never shown — no empty
///              bubble); contact_added / contact_removed are contact notices with their name
///              certificate; a message carries its sender's name certificate as peerNameCert; the
///              transfer notices of the removed wallet (transfer_*) are unknown types like any other.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-11-21
/// @lastUpdated 2026-12-22 (P-11: a payload names its recipient; P-19: a device failure reaches the queue as it is). Earlier 2026-12-10 (R-06: a blocked or refused sender's kept plaintext is forgotten (F-11); a payload that
///              does not parse is refused, forgotten, and carries its sender (F-11); a malformed Double Ratchet
///              message is SealedMalformedException, never an attributed failure (A1); a copy carries its sender
///              (F-08); sealedSenderOf unseals only). Earlier 2026-12-10 (the kept plaintext of a copy is processed — §15.3). Earlier 2026-12-09 (Sealed Sender v3 failures: not unsealed, attributed or not, a copy, a blocked account). Earlier 2026-12-09 (Sealed Sender v3: seal takes the sending identity; unseal the receiving one and the context; certificates for an identity key). Earlier 2026-11-29 (A-14: decrypt takes the sealed certificate's identity key — certifiedIdentityKey). Earlier 2026-11-27 (an older build's wallet transfer notices are unknown types). Earlier
///              2026-11-22 (a contact notice also says whether it is an answer). Earlier 2026-11-22
///              (no non-sealed 1:1 — Part 3 E; the inner-type rules of §12.4). Earlier
///              2026-11-22 (SealedSenderService takes trustedServerKeys). Earlier 2026-11-21
///
/// @functions
///  - main(): the test cases.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:pinenacl/ed25519.dart' as ed;
import 'package:snowchat/core/blocking/block_list.dart';
import 'package:snowchat/core/crypto/double_ratchet.dart' show DuplicateMessageException;
import 'package:snowchat/core/crypto/encrypted_message_handler.dart';
import 'package:snowchat/core/crypto/sealed_sender.dart';
import 'package:snowchat/core/crypto/sender_certificate_manager.dart' show OwnAddress;
import 'package:snowchat/core/crypto/signal_protocol_service.dart';
import 'package:snowchat/core/crypto/signal_session_manager.dart';
import 'package:snowchat/core/crypto/signal_state_store.dart' show SignalStoreUnavailable;
import 'package:snowchat/core/network/socket_manager.dart';

import '../group_v2/gv2_session_support.dart' show gv2TestCertificate;
import 'identity_test_support.dart';

/// The Signal layer of "me": the real identity keys; every decrypt gives
/// [payload] (a text message unless a test sets another), and is counted.
class _Sessions extends Fake implements SignalSessionManager {
  final TestParty me;
  int decrypts = 0;
  Map<String, dynamic> payload = {'text': 'hello', 'type': 'text'};
  _Sessions(this.me);

  @override
  Future<OwnAddress> ownAddress() async => (snowId: me.snowId, deviceId: me.deviceId);

  @override
  SignalProtocolService get signal => me.signal;

  @override
  String peekDeviceIdForIncoming(String senderId, String? envelopeDeviceId) =>
      envelopeDeviceId ?? 'device';

  /// Thrown by the next decrypt when set (after the count).
  Object? failWith;

  /// The plaintext bytes of the next decrypts when set (instead of [payload]).
  List<int>? rawPlaintext;

  /// What openedFor answers (design §15.3): the kept plaintext, if any.
  Uint8List? kept;

  @override
  Uint8List? openedFor(Uint8List ekHash) => kept;

  /// The kept plaintexts dropped (forgetOpened), as the hex of their keys.
  final forgotten = <String>[];

  @override
  void forgetOpened(Uint8List ekHash) => forgotten.add(ekHash.map((b) => b.toRadixString(16).padLeft(2, '0')).join());

  /// What attributeFailure answers; the keys it was asked about.
  bool attributed = true;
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
    decrypts++;
    final failure = failWith;
    if (failure != null) throw failure;
    final raw = rawPlaintext;
    if (raw != null) return Uint8List.fromList(raw);
    return Uint8List.fromList(utf8.encode(jsonEncode(payload)));
  }
}

class _Socket extends Fake implements SocketManager {}

void main() {
  late TestParty me;
  late TestParty bob;
  late ed.SigningKey serverKey;
  late SealedSenderService sealed;
  late _Sessions sessions;
  final blocked = <String>{};
  late EncryptedMessageHandler handler;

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
    handler = EncryptedMessageHandler(
      sessionManager: sessions,
      socketManager: _Socket(),
      sealedSenderService: sealed,
      isBlocked: (id) async => blocked.contains(id),
    );
  });

  Map<String, dynamic> sealedFromBob(String id) => {
    'id': id,
    'sealedContent': base64Encode(
      sealed.seal(
        recipientIdentityPubKey: me.signal.identityPublicKey!,
        sender: bob.signal.sealingIdentity!,
        drCiphertext: Uint8List.fromList([1, 2, 3, 4]),
        certificate: gv2TestCertificate(serverKey, bob),
        messageContext: sealedType1to1,
      ),
    ),
  };

  test('a sealed envelope from an account that is not blocked is read',
      () async {
    final message = await handler.decryptSealedMessage(sealedFromBob('m1'));
    expect(message.senderSnowchatId, bob.snowId);
    expect(message.plaintext, 'hello');
  });

  test('P-11: a payload for another account is refused; one for this account, or none named (builds up to 1031), '
      'is read', () async {
    sessions.payload = {'text': 'hello', 'type': 'text', 'to': bob.snowId};
    await expectLater(handler.decryptSealedMessage(sealedFromBob('t1')), throwsA(isA<SealedPayloadRefusedException>()));
    sessions.payload = {'text': 'hello', 'type': 'text', 'to': me.snowId};
    expect((await handler.decryptSealedMessage(sealedFromBob('t2'))).plaintext, 'hello');
  });

  test('a failure of this device, or one nobody knows, reaches the queue as it is', () async {
    for (final e in <Object>[const SignalStoreUnavailable('disk'), StateError('surprise')]) {
      sessions.failWith = e;
      await expectLater(handler.decryptSealedMessage(sealedFromBob('d1')), throwsA(same(e)));
    }
    expect(sessions.asked, isEmpty, reason: 'nothing is asked in the name of the sender');
    sessions.failWith = const SignalProtocolException('x', code: noSessionOpensCode);
    await expectLater(handler.decryptSealedMessage(sealedFromBob('d2')), throwsA(isA<SealedDecryptException>()));
  });

  test('a sealed envelope from a blocked account: decrypted, then refused '
      'unwrapped', () async {
    blocked.add(bob.snowId);
    await expectLater(
      handler.decryptSealedMessage(sealedFromBob('m2')),
      throwsA(isA<BlockedSenderException>()),
    );
    expect(sessions.decrypts, 1, reason: 'the session stays in step');
  });

  test('an inner type this build does not know: consumed, never a bubble',
      () async {
    sessions.payload = {'type': 'poll_v9', 'text': 'x', 'question': '?'};
    final message = await handler.decryptSealedMessage(sealedFromBob('u1'));
    expect(message.metadata, {'_isUnknownType': true});
    expect(message.plaintext, isEmpty);
    expect(message.peerClientId, isNull);
  });

  test("the removed wallet's transfer notices (an older build sends them) are "
      'unknown types: consumed, never a bubble', () async {
    var n = 0;
    for (final type in const [
      'transfer_request',
      'transfer_response',
      'transfer_completed',
      'transfer_failed',
    ]) {
      sessions.payload = {
        'type': type,
        'requestId': '1f4e2c0a-1234-4abc-89ab-0123456789ab',
        'amount': '1000',
        'text': 'x',
      };
      final message =
          await handler.decryptSealedMessage(sealedFromBob('t${n++}'));
      expect(message.metadata, {'_isUnknownType': true}, reason: type);
      expect(message.plaintext, isEmpty, reason: type);
    }
  });

  test('a payload without a type is a text message (the rule is for a type '
      'present and unknown)', () async {
    sessions.payload = {'text': 'plain'};
    final message = await handler.decryptSealedMessage(sealedFromBob('u2'));
    expect(message.metadata, isNull);
    expect(message.plaintext, 'plain');
  });

  test('contact_added and contact_removed are contact notices', () async {
    sessions.payload = {'type': 'contact_added', 'v': 1, 'nameCert': 'Q0VSVA=='};
    final added = await handler.decryptSealedMessage(sealedFromBob('c1'));
    expect(added.metadata, {'_isContactNotice': true, 'notice': 'contact_added', 'answer': false});
    expect(added.peerNameCert, 'Q0VSVA==');

    sessions.payload = {'type': 'contact_removed', 'v': 1};
    final removed = await handler.decryptSealedMessage(sealedFromBob('c2'));
    expect(removed.metadata,
        {'_isContactNotice': true, 'notice': 'contact_removed', 'answer': false});
    expect(removed.peerNameCert, isNull);
  });

  test("a message carries its sender's name certificate", () async {
    sessions.payload = {
      'type': 'text',
      'text': 'hi',
      'cid': 'msg_1',
      'nameCert': 'Q0VSVA==',
    };
    final message = await handler.decryptSealedMessage(sealedFromBob('n1'));
    expect(message.plaintext, 'hi');
    expect(message.peerNameCert, 'Q0VSVA==');
    expect(message.peerClientId, 'msg_1');
  });

  test('a contact notice from a blocked account is refused like anything else',
      () async {
    blocked.add(bob.snowId);
    sessions.payload = {'type': 'contact_added', 'v': 1};
    await expectLater(
      handler.decryptSealedMessage(sealedFromBob('c3')),
      throwsA(isA<BlockedSenderException>()),
    );
  });

  group('Sealed Sender v3 failures (design §6.2, §7.2)', () {
    test('an envelope that does not unseal: SealedUnopenedException, nothing decrypted', () async {
      final event = sealedFromBob('f1');
      final bytes = base64Decode(event['sealedContent'] as String)..[100] ^= 0x01;
      event['sealedContent'] = base64Encode(bytes);
      await expectLater(handler.decryptSealedMessage(event), throwsA(isA<SealedUnopenedException>()));
      expect(sessions.decrypts, 0);
    });

    test("an attributable failure carries the sender; the certificate's key was asked about", () async {
      sessions.failWith = const SignalProtocolException('ratchet out of step');
      await expectLater(
        handler.decryptSealedMessage(sealedFromBob('f2')),
        throwsA(isA<SealedDecryptException>().having((e) => e.senderSnowchatId, 'sender', bob.snowId)),
      );
      expect(sessions.asked.single, bob.identityKey);
    });

    test('a failure that may not be attributed carries no sender', () async {
      sessions.failWith = const SignalProtocolException('ratchet out of step');
      sessions.attributed = false;
      await expectLater(
        handler.decryptSealedMessage(sealedFromBob('f3')),
        throwsA(isA<SealedDecryptException>().having((e) => e.senderSnowchatId, 'sender', isNull)),
      );
    });

    test('a copy of an opened message is SealedDuplicateException — either kind', () async {
      for (final copy in <Object>[
        const DuplicateMessageException(),
        const DuplicatePreKeyMessageException(alreadySeen: true),
      ]) {
        sessions.failWith = copy;
        await expectLater(
          handler.decryptSealedMessage(sealedFromBob('d${copy.hashCode}')),
          throwsA(isA<SealedDuplicateException>()),
        );
      }
      expect(sessions.asked, isEmpty, reason: 'a copy is nobody\'s failure');
    });

    test('a prekey message its state cannot open stays a failure (the placeholder case)', () async {
      sessions.failWith = const DuplicatePreKeyMessageException(alreadySeen: false);
      await expectLater(
        handler.decryptSealedMessage(sealedFromBob('d3')),
        throwsA(isA<SealedDecryptException>()
            .having((e) => e.cause, 'cause', isA<DuplicatePreKeyMessageException>())),
      );
    });

    test("a blocked account's failure: BlockedSenderException, no trace", () async {
      blocked.add(bob.snowId);
      sessions.failWith = const SignalProtocolException('ratchet out of step');
      await expectLater(
        handler.decryptSealedMessage(sealedFromBob('f4')),
        throwsA(isA<BlockedSenderException>()),
      );
      expect(sessions.asked, isEmpty);
    });
  });

  group('the kept plaintext (design §15.3)', () {
    test('a copy whose plaintext was kept (stored result missing) is processed from it', () async {
      sessions.failWith = const DuplicateMessageException();
      sessions.kept = Uint8List.fromList(utf8.encode(jsonEncode({'type': 'text', 'text': 'from the journal'})));
      final m = await handler.decryptSealedMessage(sealedFromBob('k1'));
      expect(m.plaintext, 'from the journal');
      expect(m.senderSnowchatId, bob.snowId);
    });

    test('a copy of a prekey message seen before, kept: processed too', () async {
      sessions.failWith = const DuplicatePreKeyMessageException(alreadySeen: true);
      sessions.kept = Uint8List.fromList(utf8.encode(jsonEncode({'type': 'text', 'text': 'kept first'})));
      expect((await handler.decryptSealedMessage(sealedFromBob('k2'))).plaintext, 'kept first');
    });

    test('a copy with nothing kept is a duplicate', () async {
      sessions.failWith = const DuplicateMessageException();
      sessions.kept = null;
      await expectLater(handler.decryptSealedMessage(sealedFromBob('k3')), throwsA(isA<SealedDuplicateException>()));
    });
  });

  group('R-06', () {
    test("F-11: a blocked sender's message is decrypted, then its kept plaintext is forgotten", () async {
      blocked.add(bob.snowId);
      await expectLater(handler.decryptSealedMessage(sealedFromBob('r1')), throwsA(isA<BlockedSenderException>()));
      expect(sessions.forgotten, hasLength(1));
    });

    test('F-11: a sender the organisation has not confirmed: refused, forgotten', () async {
      final h = EncryptedMessageHandler(
        sessionManager: sessions,
        socketManager: _Socket(),
        sealedSenderService: sealed,
        isBlocked: (id) async => false,
        refuseUnconfirmed: (id) async => true,
      );
      await expectLater(h.decryptSealedMessage(sealedFromBob('r2')), throwsA(isA<BlockedSenderException>()));
      expect(sessions.forgotten, hasLength(1));
    });

    test('F-11: a payload that does not parse is refused in its sender\'s name, forgotten, never retried', () async {
      for (final (i, bad) in <String>[
        'not json',
        jsonEncode([1, 2]),
        jsonEncode({'type': 'text', 'text': 5}),
        jsonEncode({'type': 'text', 'text': 'x', 'ttl': 'soon'}),
      ].indexed) {
        sessions.forgotten.clear();
        sessions.rawPlaintext = utf8.encode(bad);
        await expectLater(
          handler.decryptSealedMessage(sealedFromBob('p$i')),
          throwsA(isA<SealedPayloadRefusedException>().having((e) => e.senderSnowchatId, 'sender', bob.snowId)),
          reason: bad,
        );
        expect(sessions.forgotten, hasLength(1), reason: bad);
        sessions.rawPlaintext = null;
      }
    });

    test('A1: a Double Ratchet message that does not parse is SealedMalformedException — nothing in anyone\'s name',
        () async {
      sessions.failWith = const MalformedMessageException('bad hex');
      await expectLater(handler.decryptSealedMessage(sealedFromBob('x1')), throwsA(isA<SealedMalformedException>()));
      expect(sessions.asked, isEmpty, reason: 'not even asked whether it may be attributed');
    });

    test('A1: a malformed prekey header (resolveSealedMessageType) is SealedMalformedException too', () async {
      final event = {
        'id': 'x2',
        'sealedContent': base64Encode(
          sealed.seal(
            recipientIdentityPubKey: me.signal.identityPublicKey!,
            sender: bob.signal.sealingIdentity!,
            drCiphertext: Uint8List.fromList(utf8.encode(jsonEncode({'identityKey': '-1', 'ephemeralKey': '00'}))),
            certificate: gv2TestCertificate(serverKey, bob),
            messageContext: sealedType1to1,
          ),
        ),
      };
      await expectLater(handler.decryptSealedMessage(event), throwsA(isA<SealedMalformedException>()));
      expect(sessions.decrypts, 0);
    });

    test('F-08: a copy carries its certified sender (the queue records it before the ACK)', () async {
      sessions.failWith = const DuplicateMessageException();
      await expectLater(
        handler.decryptSealedMessage(sealedFromBob('c9')),
        throwsA(isA<SealedDuplicateException>().having((e) => e.senderSnowchatId, 'sender', bob.snowId)),
      );
    });

    test('F-08: sealedSenderOf unseals only — the certified sender, nothing decrypted; null when it does not unseal',
        () {
      expect(handler.sealedSenderOf(sealedFromBob('s1')), bob.snowId);
      expect(sessions.decrypts, 0);
      final event = sealedFromBob('s2');
      final bytes = base64Decode(event['sealedContent'] as String)..[100] ^= 0x01;
      event['sealedContent'] = base64Encode(bytes);
      expect(handler.sealedSenderOf(event), isNull);
      expect(handler.sealedSenderOf({'id': 's3'}), isNull);
    });
  });
}
