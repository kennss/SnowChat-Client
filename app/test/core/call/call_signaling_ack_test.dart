/// @file        call_signaling_ack_test.dart
/// @description W-14 — how CallSignaling reads the server's ack to a call signal: the server
///              answers {accepted: true} for every signal it takes and says nothing about the
///              callee, so a send is accepted or refused (an error code). An older server's
///              {relayed} / {offline} reads as accepted too; no ack in 5 s is ACK_TIMEOUT.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-11-29
/// @lastUpdated 2026-12-11 (QA-13: a signal names the callee key; RECIPIENT_KEY_CHANGED looks the callee up again and
///              sends once more — accepted then, or the second refusal; a failed lookup keeps the first refusal).
///              Earlier 2026-12-09 (Sealed Sender v3: the sender fakes give the sealing identity and certificateFor). Earlier 2026-11-29
///
/// @functions
///  - _Socket: answers each call signal with the ack the test set
///  - main(): the cases
library;

import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:pinenacl/ed25519.dart' as ed;
import 'package:snowchat/core/call/call_signaling.dart';
import 'package:snowchat/core/crypto/sealed_sender.dart';
import 'package:snowchat/core/crypto/sender_certificate.dart';
import 'package:snowchat/core/crypto/sender_certificate_manager.dart';
import 'package:snowchat/core/crypto/signal_protocol_service.dart';
import 'package:snowchat/core/crypto/signal_session_manager.dart';
import 'package:snowchat/core/network/socket_manager.dart';

import '../crypto/identity_test_support.dart';
import '../group_v2/gv2_session_support.dart' show gv2TestCertificate;

class _Signal extends Fake implements SignalProtocolService {
  _Signal(this.remote, this.sealingIdentity);
  final Uint8List remote;

  @override
  final SealingIdentity sealingIdentity;

  @override
  Uint8List? getRemoteIdentityKey(String recipientId) => remote;
}

class _Sessions extends Fake implements SignalSessionManager {
  _Sessions(this.signal);

  @override
  final SignalProtocolService signal;

  final refreshed = <String>[];
  bool lookupFails = false;

  @override
  Future<void> ensureFreshSession(String snowId) async {
    refreshed.add(snowId);
    if (lookupFails) throw SignalProtocolException('directory unavailable');
  }

  @override
  Future<void> ensureSession(String recipientSnowchatId) async {}

  @override
  Future<String> getDeviceIdForRecipient(String recipientSnowchatId) async =>
      '22222222-2222-4222-8222-222222222222';

  @override
  Future<Map<String, dynamic>> encrypt(
    String recipientId,
    String deviceId,
    Uint8List plaintext,
  ) async =>
      {'ciphertext': Uint8List.fromList([1, 2, 3, 4]), 'messageType': 1};
}

class _Certificates extends Fake implements SenderCertificateManager {
  _Certificates(this.certificate);
  final SenderCertificate certificate;

  @override
  Future<SenderCertificate> getCertificate() async => certificate;

  @override
  Future<SenderCertificate> certificateFor(Uint8List identityPublicKey) async => certificate;
}

/// Answers each call signal with [ack] (or with nothing when [ack] is null).
class _Socket extends Fake implements SocketManager {
  Object? ack;
  bool answers = true;
  final List<String> signalTypes = [];
  final List<Uint8List> keys = [];

  /// Answers before [ack] (one each).
  final List<Object?> firstAcks = [];

  @override
  Stream<Map<String, dynamic>> get onSealedCallSignaling => const Stream.empty();

  @override
  void sendSealedCallSignaling({
    required String recipientSnowchatId,
    required String envelope,
    required Uint8List recipientIdentityKey,
    String signalType = 'other',
    String? callId,
    void Function(dynamic)? onAck,
  }) {
    signalTypes.add(signalType);
    keys.add(recipientIdentityKey);
    if (answers) onAck?.call(firstAcks.isNotEmpty ? firstAcks.removeAt(0) : ack);
  }
}

void main() {
  late TestParty me;
  late TestParty bob;
  late _Socket socket;
  late _Sessions sessions;
  late CallSignaling signaling;

  setUp(() async {
    me = await TestParty.create(
      seedByte: 1,
      deviceId: '11111111-1111-4111-8111-111111111111',
    );
    bob = await TestParty.create(
      seedByte: 2,
      deviceId: '22222222-2222-4222-8222-222222222222',
    );
    final serverKey = ed.SigningKey.generate();
    socket = _Socket();
    signaling = CallSignaling(
      sessionManager: sessions = _Sessions(_Signal(bob.signal.identityPublicKey!, me.signal.sealingIdentity!)),
      sealedSenderService: SealedSenderService(
        trustedServerKeys: [Uint8List.fromList(serverKey.verifyKey.asTypedList)],
      ),
      senderCertificateManager: _Certificates(gv2TestCertificate(serverKey, me)),
      socketManager: socket,
      mySnowchatIdResolver: () => me.snowId,
      isBlocked: (_) async => false,
    );
  });
  tearDown(() => signaling.dispose());

  Future<SendResult> send([String eventType = 'rtc_offer']) =>
      signaling.sendSealedSignaling(
        recipientSnowchatId: bob.snowId,
        eventType: eventType,
        innerPayload: {'callId': '33333333-3333-4333-8333-333333333333'},
      );

  test('{accepted: true} is accepted', () async {
    socket.ack = {'accepted': true};
    final r = await send('call_invite');
    expect(r.isError, isFalse);
    expect(r.errorCode, isNull);
    expect(socket.signalTypes, ['invite']);
  });

  test("an older server's relayed and offline both read as accepted — "
      'nothing tells the app whether the callee is online', () async {
    for (final ack in [
      {'relayed': true, 'pushed': false, 'signalType': 'other'},
      {'offline': true, 'pushed': true, 'signalType': 'other'},
      'ok',
    ]) {
      socket.ack = ack;
      final r = await send();
      expect(r.isError, isFalse, reason: '$ack');
    }
  });

  test('an error ack is an error with its code', () async {
    socket.ack = {
      'error': {'code': 'RATE_LIMITED', 'message': 'Too many call signals.'},
    };
    final r = await send();
    expect(r.isError, isTrue);
    expect(r.errorCode, 'RATE_LIMITED');
    expect(r.errorMessage, 'Too many call signals.');
  });

  test('no ack in 5 s is ACK_TIMEOUT', () async {
    socket.answers = false;
    final r = await send();
    expect(r.errorCode, 'ACK_TIMEOUT');
  }, timeout: const Timeout(Duration(seconds: 15)));

  group('QA-13: the callee key', () {
    const keyChanged = {
      'error': {'code': 'RECIPIENT_KEY_CHANGED', 'message': 'The recipient has new keys'},
    };

    test('a signal names the key it was sealed to', () async {
      socket.ack = {'accepted': true};
      await send('call_invite');
      expect(socket.keys.single, bob.signal.identityPublicKey);
      expect(sessions.refreshed, isEmpty);
    });

    test('refused for new keys: looked up again and sent once more', () async {
      socket.firstAcks.add(keyChanged);
      socket.ack = {'accepted': true};
      final r = await send('call_invite');
      expect(r.isError, isFalse);
      expect(sessions.refreshed, [bob.snowId]);
      expect(socket.signalTypes, ['invite', 'invite']);
    });

    test('refused twice: the second refusal, no third send', () async {
      socket.ack = keyChanged;
      final r = await send();
      expect(r.errorCode, 'RECIPIENT_KEY_CHANGED');
      expect(socket.signalTypes, hasLength(2));
    });

    test('the lookup fails: the first refusal, nothing sent again', () async {
      sessions.lookupFails = true;
      socket.ack = keyChanged;
      final r = await send();
      expect(r.errorCode, 'RECIPIENT_KEY_CHANGED');
      expect(socket.signalTypes, hasLength(1));
    });
  });
}
