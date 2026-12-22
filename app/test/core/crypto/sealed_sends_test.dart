/// @file        sealed_sends_test.dart
/// @description The sealed sends of EncryptedMessageHandler. SC-05: the session_reset notice
///              is a sealed control (sealed_control); the peer reads it as metadata
///              `_isSessionReset`. Contract §12.2 / SC-25: every sealed send — a message, a
///              control, a group invite, a raw payload — hands the socket the envelope only
///              (since A-15 no wire clientMessageId at all; the local message id travels only
///              inside, as `cid`). sendSealedPayload refreshes the peer's identity
///              first and sends a contact notice as a normal row or a control. A message's name
///              certificate sits at the top level of the inner JSON. With Sealed Sender not
///              active nothing is sent at all. Review fixes: every inner plaintext is
///              padded with spaces to a multiple of 512 bytes; an answer notice surfaces as such;
///              a peer's metadata loses keys of this device's own (`_…`); a peer's inner type
///              `system` is not shown; a prekey message from a peer is reported
///              (onNewInboundSession).
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-11-22
/// @lastUpdated 2026-12-22 (P-11: every sealed send names its recipient inside the encryption). Earlier 2026-12-11 (QA-13: every sealed send names the recipient key it was sealed to; a
///              RECIPIENT_KEY_CHANGED looks the peer up again and sends once more — a message, a payload, a
///              control — the second refusal goes to the caller, a group invite is false and not resent).
///              Earlier 2026-12-09 (Sealed Sender v3: the sender fakes give the sealing identity and certificateFor). Earlier 2026-12-08 (a community join request travels as a silent control and surfaces as _isRosterJoinRequest; the fake session manager has ensureFreshSession). Earlier 2026-12-01 (SC-39: a message's link preview is read back without `pad` and only when it passes the
///              receiver's rules — otherwise the body stays and only the preview goes; a peer's own metadata key of
///              that name never survives). Earlier 2026-12-01 (privacy switches on — SC-44 §3.1 gates receipts). Earlier 2026-11-29 (A-15: no wire clientMessageId — the socket gets the envelope only, so the
///              wire-id cases are gone; the delivery receipt is a silent control read back as
///              `_isDeliveryReceipt`). Earlier 2026-11-29 (A-14: decrypt takes the sealed certificate's identity key — certifiedIdentityKey). Earlier 2026-11-22 (review fixes: the caller's wire id, padding, the answer, peer metadata,
///              `system`, onNewInboundSession). Earlier 2026-11-22 (from sealed_reset_retry_test.dart: no retry answer — the server relays no
///              retry requests; the wire id and sendSealedPayload cases)
///
/// @functions
///  - main(): the cases above
///  - _SenderSessions / _SenderSignal: the sender's Signal layer — encrypt passes the payload
///    through and records it
///  - _Socket: records what the handler hands to sealed_message
///  - _ReceiverSessions: the recipient's Signal layer — decrypt gives back what was encrypted
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:pinenacl/ed25519.dart' as ed;
import 'package:snowchat/core/crypto/encrypted_message_handler.dart';
import 'package:snowchat/core/crypto/sealed_sender.dart';
import 'package:snowchat/core/crypto/sender_certificate.dart';
import 'package:snowchat/core/crypto/sender_certificate_manager.dart';
import 'package:snowchat/core/crypto/signal_protocol_service.dart';
import 'package:snowchat/core/crypto/signal_session_manager.dart';
import 'package:snowchat/core/group_v2/gv2_keys.dart';
import 'package:snowchat/core/group_v2/gv2_roster_link.dart';
import 'package:snowchat/core/link_preview/link_preview.dart';
import 'package:snowchat/core/network/socket_manager.dart';
import 'package:snowchat/core/privacy/privacy_switches.dart';

import '../group_v2/gv2_session_support.dart' show gv2TestCertificate;
import 'identity_test_support.dart';

/// The server's certificate names another identity key, even after the refetch.
class _MismatchCertificates extends Fake implements SenderCertificateManager {
  @override
  Future<SenderCertificate> certificateFor(Uint8List identityPublicKey, OwnAddress own) async =>
      throw const SealingIdentityMismatch();
}

class _SenderSignal extends Fake implements SignalProtocolService {
  final Uint8List? peerIdentity;
  _SenderSignal(this.peerIdentity, [this.sealingIdentity]);

  @override
  final SealingIdentity? sealingIdentity;

  @override
  Uint8List? getRemoteIdentityKey(String recipientId) => peerIdentity;
}

class _SenderSessions extends Fake implements SignalSessionManager {
  final _SenderSignal _signal;
  final encrypted = <Uint8List>[];
  final refreshed = <String>[];
  _SenderSessions(this._signal);

  @override
  Future<OwnAddress> ownAddress() async =>
      (snowId: 'snow11111111111111111111111111111111', deviceId: '11111111-1111-4111-8111-111111111111');

  @override
  Future<void> ensureFreshSession(String snowId) async => refreshed.add(snowId);

  @override
  SignalProtocolService get signal => _signal;

  @override
  Future<void> ensureSession(String recipientSnowchatId) async {}

  @override
  Future<String> getDeviceIdForRecipient(String recipientSnowchatId) async =>
      'device';

  @override
  Future<Map<String, dynamic>> encrypt(
    String recipientId,
    String deviceId,
    Uint8List plaintext,
  ) async {
    encrypted.add(plaintext);
    return {'ciphertext': plaintext, 'messageType': 2};
  }
}

class _Sealed {
  _Sealed(this.recipientId, this.sealedContent, this.control, this.recipientKey);
  final String recipientId;
  final String sealedContent;
  final bool control;
  final Uint8List recipientKey;
}

const _keyChanged = {
  'error': {'code': 'RECIPIENT_KEY_CHANGED', 'message': 'The recipient has new keys'},
};

class _Socket extends Fake implements SocketManager {
  final sent = <_Sealed>[];
  bool connected = true;

  /// The server's next answers (then: stored).
  final answers = <Map<String, dynamic>>[];

  @override
  bool get isConnected => connected;

  @override
  bool get isReadyToSend => connected;

  @override
  void sendSealedMessage({
    required String recipientId,
    required String sealedContent,
    required Uint8List recipientIdentityKey,
    int? expiresIn,
    bool control = false,
    Function(dynamic)? onAck,
  }) {
    sent.add(_Sealed(recipientId, sealedContent, control, recipientIdentityKey));
    onAck?.call(answers.isNotEmpty ? answers.removeAt(0) : {'messageId': 'srv-${sent.length}'});
  }
}

class _Certificates extends Fake implements SenderCertificateManager {
  final SenderCertificate certificate;
  _Certificates(this.certificate);

  @override
  Future<SenderCertificate> getCertificate() async => certificate;

  @override
  Future<SenderCertificate> certificateFor(Uint8List identityPublicKey, OwnAddress own) async => certificate;
}

/// The recipient's Signal layer: real identity keys; decrypt gives back the
/// "ciphertext" (the sender's encrypt passed the payload through).
class _ReceiverSessions extends Fake implements SignalSessionManager {
  final TestParty me;
  _ReceiverSessions(this.me);

  @override
  Future<OwnAddress> ownAddress() async => (snowId: me.snowId, deviceId: me.deviceId);

  @override
  SignalProtocolService get signal => me.signal;

  @override
  String peekDeviceIdForIncoming(String senderId, String? envelopeDeviceId) =>
      envelopeDeviceId ?? 'device';

  @override
  Future<Uint8List> decrypt(
    String senderId,
    String deviceId,
    Uint8List ciphertext,
    int messageType, {
    required Uint8List certifiedIdentityKey,
    String? envelopeDeviceId, Uint8List? keepOpenedAs,
  }) async => ciphertext;
}

void main() {
  setUpAll(() => PrivacySwitches.storage = () => PrivacySwitchesOn());
  late TestParty alice; // sender
  late TestParty bob; // recipient
  late ed.SigningKey serverKey;
  late SealedSenderService sealed;
  late _SenderSessions aliceSessions;
  late _Socket socket;
  late EncryptedMessageHandler aliceHandler;
  late EncryptedMessageHandler bobHandler;

  setUp(() async {
    alice = await TestParty.create(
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
    aliceSessions = _SenderSessions(_SenderSignal(bob.signal.identityPublicKey, alice.signal.sealingIdentity));
    socket = _Socket();
    aliceHandler = EncryptedMessageHandler(
      sessionManager: aliceSessions,
      socketManager: socket,
      sealedSenderService: sealed,
      senderCertificateManager: _Certificates(gv2TestCertificate(serverKey, alice)),
      isBlocked: (_) async => false,
    );
    bobHandler = EncryptedMessageHandler(
      sessionManager: _ReceiverSessions(bob),
      socketManager: _Socket(),
      sealedSenderService: SealedSenderService(
        trustedServerKeys: [Uint8List.fromList(serverKey.verifyKey.asTypedList)],
      ),
      isBlocked: (_) async => false,
    );
  });

  test('the session reset notice is a sealed control, read as _isSessionReset',
      () async {
    expect(await aliceHandler.sendSealedSessionReset(bob.snowId), isTrue);
    final out = socket.sent.single;
    expect(out.recipientId, bob.snowId);
    expect(out.control, isTrue);
    final inner = jsonDecode(utf8.decode(aliceSessions.encrypted.single));
    expect(inner['type'], 'session_reset');

    final read = await bobHandler.decryptSealedMessage({
      'id': 'row1',
      'sealedContent': out.sealedContent,
    });
    expect(read.senderSnowchatId, alice.snowId);
    expect(read.metadata?['_isSessionReset'], isTrue);
    expect(read.plaintext, isEmpty);
  });

  test('every sealed send hands the socket only the envelope — the local '
      'message id travels inside the E2EE payload alone', () async {
    await aliceHandler.sendSealedSessionReset(bob.snowId);
    await aliceHandler.sendSealedReadReceipt(
        recipientId: bob.snowId, readIds: ['r1']);
    await aliceHandler.sendSealedDeliveryReceipt(
        recipientId: bob.snowId, deliveredIds: ['v1']);
    await aliceHandler.sendSealedUnsend(
        recipientId: bob.snowId, deleteIds: ['d1']);
    await aliceHandler.sendSealedDeleteChat(recipientId: bob.snowId);
    await aliceHandler.sendSealedMessage(
      conversationId: bob.snowId,
      recipientId: bob.snowId,
      text: 'hi',
      clientMessageId: 'msg_1700000000000_voice',
    );
    await aliceHandler.sendSealedPayload(
      recipientId: bob.snowId,
      payload: {'type': 'contact_removed', 'v': 1},
      control: true,
    );
    expect(
      await aliceHandler.sendSealedGroupInvite(
          recipientId: bob.snowId, invite: Uint8List.fromList([1, 2, 3])),
      isTrue,
    );
    expect(socket.sent, hasLength(8));
    expect(socket.sent.every((out) => out.recipientId == bob.snowId), isTrue);
    // P-11: each names its recipient, inside the encryption.
    for (final bytes in aliceSessions.encrypted) {
      expect(jsonDecode(utf8.decode(bytes))['to'], bob.snowId);
    }
    // The local id travels inside the E2EE payload only.
    final message = jsonDecode(utf8.decode(aliceSessions.encrypted[5]));
    expect(message['cid'], 'msg_1700000000000_voice');
  });

  test('a delivery receipt is a silent control the peer reads as one (A-15)',
      () async {
    expect(
      await aliceHandler.sendSealedDeliveryReceipt(
          recipientId: bob.snowId, deliveredIds: ['m1', 'm2']),
      isTrue,
    );
    expect(
      await aliceHandler.sendSealedDeliveryReceipt(
          recipientId: bob.snowId, deliveredIds: const []),
      isFalse,
      reason: 'nothing to say: nothing sent',
    );
    final out = socket.sent.single;
    expect(out.control, isTrue, reason: 'never pushed');
    final read = await bobHandler.decryptSealedMessage({
      'id': 'row13',
      'sealedContent': out.sealedContent,
    });
    expect(read.metadata, {
      '_isDeliveryReceipt': true,
      'deliveredIds': ['m1', 'm2'],
    });
    expect(read.plaintext, isEmpty);
    expect(read.senderSnowchatId, alice.snowId);
  });

  test('sendSealedPayload: the peer identity is refreshed first; a control '
      'or a pushed row; the inner JSON is the payload itself', () async {
    await aliceHandler.sendSealedPayload(
      recipientId: bob.snowId,
      payload: {'type': 'contact_added', 'v': 1, 'nameCert': 'Q0VSVA=='},
      control: false,
    );
    expect(aliceSessions.refreshed, [bob.snowId]);
    final out = socket.sent.single;
    expect(out.control, isFalse, reason: 'contact_added is pushed like a message');
    final read = await bobHandler.decryptSealedMessage({
      'id': 'row3',
      'sealedContent': out.sealedContent,
    });
    expect(read.metadata, {'_isContactNotice': true, 'notice': 'contact_added', 'answer': false});
    expect(read.peerNameCert, 'Q0VSVA==');
  });

  test('a community join request travels as a silent control and surfaces '
      'as one, with its link and name certificate — never a message', () async {
    final link = gv2CreateRosterLink(
      header: Gv2RosterLinkHeader(
        linkId: Uint8List(12)..[0] = 4,
        expiresAtMs: 1800000000000,
        mode: Gv2LinkMode.automatic,
        adminAccountIds: [Uint8List(16)..[0] = 1],
      ),
      groupId: Uint8List(32),
      linkKey: Uint8List(32),
      linkEpoch: 2,
      signer: Gv2SigningKey.fromSeed(Uint8List(32)..[0] = 5),
    );
    await aliceHandler.sendSealedPayload(
      recipientId: bob.snowId,
      payload: {...gv2JoinRequestInner(link), 'nameCert': 'Q0VSVA=='},
      control: true,
    );
    final out = socket.sent.single;
    expect(out.control, isTrue);
    final read = await bobHandler.decryptSealedMessage({
      'id': 'row9',
      'sealedContent': out.sealedContent,
    });
    expect(read.metadata, {'_isRosterJoinRequest': true, 'link': gv2RosterLinkText(link)});
    expect(read.peerNameCert, 'Q0VSVA==');
    expect(read.plaintext, isEmpty);
  });

  test('sendSealedPayload with the socket down: nothing encrypted, an error',
      () async {
    socket.connected = false;
    await expectLater(
      aliceHandler.sendSealedPayload(
        recipientId: bob.snowId,
        payload: {'type': 'contact_removed', 'v': 1},
        control: true,
      ),
      throwsStateError,
    );
    expect(aliceSessions.encrypted, isEmpty);
    expect(socket.sent, isEmpty);
  });

  test("a message's name certificate is at the top level of the inner JSON",
      () async {
    await aliceHandler.sendSealedMessage(
      conversationId: bob.snowId,
      recipientId: bob.snowId,
      text: 'hello',
      clientMessageId: 'msg_2',
      nameCert: 'Q0VSVA==',
    );
    final inner = jsonDecode(utf8.decode(aliceSessions.encrypted.single));
    expect(inner['nameCert'], 'Q0VSVA==');
    final read = await bobHandler.decryptSealedMessage({
      'id': 'row4',
      'sealedContent': socket.sent.single.sealedContent,
    });
    expect(read.plaintext, 'hello');
    expect(read.peerNameCert, 'Q0VSVA==');
  });

  test('Sealed Sender not active: nothing is sent, and nothing else either',
      () async {
    final inactive = EncryptedMessageHandler(
      sessionManager: aliceSessions,
      socketManager: socket,
      isBlocked: (_) async => false,
    );
    expect(await inactive.sendSealedSessionReset(bob.snowId), isFalse);
    await expectLater(
      inactive.sendSealedPayload(
        recipientId: bob.snowId,
        payload: {'type': 'contact_removed', 'v': 1},
        control: true,
      ),
      throwsStateError,
    );
    expect(socket.sent, isEmpty);
    expect(aliceSessions.encrypted, isEmpty, reason: 'no ratchet step spent');
  });

  test('socket down or no cached peer identity: not sent, no ratchet step',
      () async {
    socket.connected = false;
    expect(await aliceHandler.sendSealedSessionReset(bob.snowId), isFalse);
    socket.connected = true;
    final noIdentity = EncryptedMessageHandler(
      sessionManager: _SenderSessions(_SenderSignal(null, alice.signal.sealingIdentity))
        ..encrypted.clear(),
      socketManager: socket,
      sealedSenderService: sealed,
      senderCertificateManager: _Certificates(gv2TestCertificate(serverKey, alice)),
      isBlocked: (_) async => false,
    );
    expect(await noIdentity.sendSealedSessionReset(bob.snowId), isFalse);
    expect(socket.sent, isEmpty);
    expect(aliceSessions.encrypted, isEmpty);
  });

  test('Sealed Sender v3 §5: a certificate for another identity key fails the send before it encrypts — '
      'the ratchet does not move, nothing is sent', () async {
    final mismatched = EncryptedMessageHandler(
      sessionManager: aliceSessions,
      socketManager: socket,
      sealedSenderService: sealed,
      senderCertificateManager: _MismatchCertificates(),
      isBlocked: (_) async => false,
    );
    try {
      await mismatched.sendSealedSessionReset(bob.snowId);
    } on SealingIdentityMismatch {
      // Either form of failure is fine; what matters is below.
    }
    expect(aliceSessions.encrypted, isEmpty);
    expect(socket.sent, isEmpty);
  });

  test('every inner plaintext is padded with spaces to a multiple of 512 '
      'bytes and still reads the same', () async {
    await aliceHandler.sendSealedSessionReset(bob.snowId);
    await aliceHandler.sendSealedPayload(
      recipientId: bob.snowId,
      payload: {'type': 'contact_added', 'v': 1, 'nameCert': 'Q0VSVA=='},
      control: false,
    );
    await aliceHandler.sendSealedMessage(
      conversationId: bob.snowId,
      recipientId: bob.snowId,
      text: 'x' * 600,
      clientMessageId: 'msg_4',
    );
    final sizes = [for (final p in aliceSessions.encrypted) p.length];
    expect(sizes, [512, 512, 1024]);
    for (final p in aliceSessions.encrypted) {
      final json = utf8.encode(utf8.decode(p).trimRight());
      expect(p.sublist(json.length).every((b) => b == 0x20), isTrue);
    }
    final read = await bobHandler.decryptSealedMessage({
      'id': 'row9',
      'sealedContent': socket.sent.last.sealedContent,
    });
    expect(read.plaintext, 'x' * 600);
  });

  test('an answer notice surfaces as one', () async {
    await aliceHandler.sendSealedPayload(
      recipientId: bob.snowId,
      payload: {'type': 'contact_added', 'v': 1, 'answer': true},
      control: false,
    );
    final read = await bobHandler.decryptSealedMessage({
      'id': 'row10',
      'sealedContent': socket.sent.single.sealedContent,
    });
    expect(read.metadata?['_isContactNotice'], isTrue);
    expect(read.metadata?['answer'], isTrue);
  });

  test("a peer's metadata never carries this device's own flags, and a peer's "
      'type system is not shown', () async {
    await aliceHandler.sendSealedMessage(
      conversationId: bob.snowId,
      recipientId: bob.snowId,
      text: 'hi',
      clientMessageId: 'msg_5',
      metadata: {'_isReadReceipt': true, 'readIds': ['m1'], 'fileName': 'a.txt'},
    );
    final read = await bobHandler.decryptSealedMessage({
      'id': 'row11',
      'sealedContent': socket.sent.single.sealedContent,
    });
    expect(read.metadata, {'readIds': ['m1'], 'fileName': 'a.txt'});

    await aliceHandler.sendSealedPayload(
      recipientId: bob.snowId,
      payload: {'type': 'system', 'text': 'Your account was suspended'},
      control: false,
    );
    final system = await bobHandler.decryptSealedMessage({
      'id': 'row12',
      'sealedContent': socket.sent.last.sealedContent,
    });
    expect(system.metadata?['_isUnknownType'], isTrue);
    expect(system.plaintext, isEmpty);
  });

  group('SC-39 link previews', () {
    const url = 'https://example.com/a';
    const body = 'look $url';
    var row = 0;

    Future<Map<String, dynamic>?> readBack(Map<String, dynamic> inner) async {
      await aliceHandler.sendSealedPayload(recipientId: bob.snowId, payload: inner, control: false);
      final read = await bobHandler.decryptSealedMessage({
        'id': 'lp${row++}',
        'sealedContent': socket.sent.last.sealedContent,
      });
      expect(read.plaintext, inner['text'], reason: 'the body is always shown');
      return read.metadata;
    }

    test('a preview sent with a message is read back without pad', () async {
      await aliceHandler.sendSealedMessage(
        conversationId: bob.snowId,
        recipientId: bob.snowId,
        text: body,
        clientMessageId: 'msg_lp',
        linkPreview: LinkPreview(url: url, title: 'A page'),
      );
      final inner = jsonDecode(utf8.decode(aliceSessions.encrypted.single)) as Map<String, dynamic>;
      final wire = inner[linkPreviewWireKey] as Map<String, dynamic>;
      expect(utf8.encode(jsonEncode(wire)).length, linkPreviewWireBytes);
      final read = await bobHandler.decryptSealedMessage({
        'id': 'lp-ok',
        'sealedContent': socket.sent.single.sealedContent,
      });
      expect(read.plaintext, body);
      expect(read.metadata, {
        linkPreviewMetadataKey: {'url': url, 'title': 'A page'},
      });
    });

    test('url not in the body, http url, a field over its limit, an image that is not a JPEG: '
        'only the preview goes', () async {
      Map<String, dynamic> message(Map<String, dynamic> preview, {String text = body}) =>
          {'type': 'text', 'text': text, 'cid': 'c', linkPreviewWireKey: {...preview, 'pad': 'AAAA'}};
      final png = base64Encode([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]);
      for (final inner in [
        message({'url': 'https://other.example/', 'title': 'T'}),
        message({'url': 'http://example.com/a', 'title': 'T'}, text: 'look http://example.com/a'),
        message({'url': url, 'title': 'x' * (linkPreviewTitleMax + 1)}),
        message({'url': url, 'title': 'T', 'image': png}),
      ]) {
        expect((await readBack(inner))?[linkPreviewMetadataKey], isNull);
      }
      // An imageless preview within the rules is kept.
      expect((await readBack(message({'url': url, 'description': 'd'})))?[linkPreviewMetadataKey],
          {'url': url, 'description': 'd'});
    });

    test("a peer's own metadata key of that name is dropped", () async {
      final metadata = await readBack({
        'type': 'text',
        'text': 'no link',
        'cid': 'c',
        'metadata': {
          'fileName': 'a.txt',
          linkPreviewMetadataKey: {'url': 'http://evil.example/', 'title': 'Bank'},
        },
      });
      expect(metadata, {'fileName': 'a.txt'});
    });
  });

  group('QA-13: the recipient key', () {
    test('every sealed send names the key it was sealed to', () async {
      await aliceHandler.sendSealedReadReceipt(recipientId: bob.snowId, readIds: ['r1']);
      await aliceHandler.sendSealedMessage(
          conversationId: bob.snowId, recipientId: bob.snowId, text: 'hi', clientMessageId: 'm1');
      await aliceHandler.sendSealedPayload(
          recipientId: bob.snowId, payload: {'type': 'contact_removed', 'v': 1}, control: true);
      await aliceHandler.sendSealedGroupInvite(
          recipientId: bob.snowId, invite: Uint8List.fromList([1]));
      expect(socket.sent, hasLength(4));
      for (final out in socket.sent) {
        expect(out.recipientKey, bob.signal.identityPublicKey);
      }
    });

    test('a message refused for new keys: looked up again, sent once more', () async {
      socket.answers.add(_keyChanged);
      final acks = <dynamic>[];
      await aliceHandler.sendSealedMessage(
        conversationId: bob.snowId,
        recipientId: bob.snowId,
        text: 'hi',
        clientMessageId: 'm1',
        onAck: acks.add,
      );
      await pumpEventQueue();
      expect(aliceSessions.refreshed, [bob.snowId]);
      expect(socket.sent, hasLength(2), reason: 'encrypted and sealed again');
      expect(aliceSessions.encrypted, hasLength(2));
      expect(acks, hasLength(1));
      expect(acks.single['messageId'], 'srv-2', reason: 'the caller sees the second send only');
    });

    test('refused twice: the caller gets the refusal, no third send', () async {
      socket.answers.addAll([_keyChanged, _keyChanged]);
      final acks = <dynamic>[];
      await aliceHandler.sendSealedMessage(
        conversationId: bob.snowId,
        recipientId: bob.snowId,
        text: 'hi',
        clientMessageId: 'm1',
        onAck: acks.add,
      );
      await pumpEventQueue();
      expect(socket.sent, hasLength(2));
      expect(acks.single['error']['code'], 'RECIPIENT_KEY_CHANGED');
    });

    test('a sealed payload and a control are sent once more too', () async {
      socket.answers.add(_keyChanged);
      final acks = <dynamic>[];
      await aliceHandler.sendSealedPayload(
          recipientId: bob.snowId,
          payload: {'type': 'contact_removed', 'v': 1},
          control: true,
          onAck: acks.add);
      await pumpEventQueue();
      expect(socket.sent, hasLength(2));
      expect(acks.single['messageId'], 'srv-2');

      socket.answers.add(_keyChanged);
      await aliceHandler.sendSealedReadReceipt(recipientId: bob.snowId, readIds: ['r1']);
      await pumpEventQueue();
      expect(socket.sent, hasLength(4));
      expect(socket.sent.last.control, isTrue);
    });

    test('a group invite refused for new keys is false and not resent', () async {
      socket.answers.add(_keyChanged);
      expect(
        await aliceHandler.sendSealedGroupInvite(
            recipientId: bob.snowId, invite: Uint8List.fromList([1])),
        isFalse,
      );
      await pumpEventQueue();
      expect(socket.sent, hasLength(1), reason: 'its outbox sends it again after a lookup');
    });
  });
}
