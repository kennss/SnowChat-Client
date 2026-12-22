/// @file        call_signaling_ack_test.dart
/// @description W-14 — how CallSignaling reads the server's ack to a call signal: the server
///              answers {accepted: true} for every signal it takes and says nothing about the
///              callee, so a send is accepted or refused (an error code). An older server's
///              {relayed} / {offline} reads as accepted too; no ack in 5 s is ACK_TIMEOUT.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-11-29
/// @lastUpdated 2026-12-22 (audit fixes: the fakes follow the new session API). Earlier 2026-12-15 (a signal waits for the connection before it is sealed — gone when its call goes,
///              NOT_CONNECTED when the wait runs out; one line per recipient; call_answer / rtc_offer / rtc_answer with
///              no ack or dropped after sealing go once more as the same envelope, an ack timeout drops the socket first;
///              call_invite / call_end never twice). Earlier 2026-12-11 (QA-13: a signal names the callee key; RECIPIENT_KEY_CHANGED looks the callee up again and
///              sends once more — accepted then, or the second refusal; a failed lookup keeps the first refusal).
///              Earlier 2026-12-09 (Sealed Sender v3: the sender fakes give the sealing identity and certificateFor). Earlier 2026-11-29
///
/// @functions
///  - _Socket: answers each call signal with the ack the test set; connected or not, a wait it ends
///  - main(): the cases
library;

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:fake_async/fake_async.dart';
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
  Future<OwnAddress> ownAddress() async =>
      (snowId: 'snow11111111111111111111111111111111', deviceId: '11111111-1111-4111-8111-111111111111');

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

  /// The event types encrypted, in order (the ratchet moved for each).
  final encrypted = <String>[];

  @override
  Future<Map<String, dynamic>> encrypt(
    String recipientId,
    String deviceId,
    Uint8List plaintext,
  ) async {
    encrypted.add((jsonDecode(utf8.decode(plaintext)) as Map)['type'] as String);
    return {'ciphertext': Uint8List.fromList([1, 2, 3, 4]), 'messageType': 1};
  }
}

class _Certificates extends Fake implements SenderCertificateManager {
  _Certificates(this.certificate);
  final SenderCertificate certificate;

  @override
  Future<SenderCertificate> getCertificate() async => certificate;

  @override
  Future<SenderCertificate> certificateFor(Uint8List identityPublicKey, OwnAddress own) async => certificate;
}

/// No answer at all to that send (an ack lost on a dead socket).
const Object _noAck = Object();

/// Answers each call signal with [ack] (or with nothing when [answers] is
/// false); [firstAcks] go first, one per send. [ready]: connected; when not, a
/// wait for a connection ends with [gate], its timeout or its cancel.
class _Socket extends Fake implements SocketManager {
  Object? ack;
  bool answers = true;
  final List<String> signalTypes = [];
  final List<Uint8List> keys = [];
  final List<String> envelopes = [];

  /// Answers before [ack] (one each).
  final List<Object?> firstAcks = [];

  bool ready = true;

  /// That many waits pass at once though not [ready] (the drop comes after).
  int passWaits = 0;
  final List<void Function(bool)> _waiters = [];
  int reconnects = 0;

  @override
  bool get isReadyToSend => ready;

  @override
  Future<bool> waitConnected({required Duration timeout, Future<void>? cancel}) {
    if (ready) return Future.value(true);
    if (passWaits > 0) {
      passWaits--;
      return Future.value(true);
    }
    final done = Completer<bool>();
    void finish(bool v) {
      if (!done.isCompleted) done.complete(v);
    }

    _waiters.add(finish);
    Timer(timeout, () => finish(false));
    cancel?.then((_) => finish(false));
    return done.future;
  }

  /// The connection comes back.
  void comeBack() {
    ready = true;
    for (final w in List.of(_waiters)) {
      w(true);
    }
    _waiters.clear();
  }

  @override
  void reconnectNow(String why) => reconnects++;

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
    envelopes.add(envelope);
    if (!answers) return;
    final next = firstAcks.isNotEmpty ? firstAcks.removeAt(0) : ack;
    if (identical(next, _noAck)) return;
    onAck?.call(next);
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

  test('no ack in 5 s is ACK_TIMEOUT — after the socket was made again and the same envelope sent once more', () {
    fakeAsync((async) {
      socket.answers = false;
      SendResult? r;
      send().then((v) => r = v);
      async.elapse(const Duration(seconds: 11));
      expect(r?.errorCode, CallSignaling.ackTimeoutCode);
      expect(socket.envelopes, hasLength(2));
      expect(socket.envelopes[1], socket.envelopes[0], reason: 'the same envelope, not sealed again');
      expect(sessions.encrypted, ['rtc_offer'], reason: 'the ratchet moved once');
      expect(socket.reconnects, 2, reason: 'each ack timeout drops the socket');
    });
  });

  group('2026-12-15: a signal on a dropped socket', () {
    const callId = '33333333-3333-4333-8333-333333333333';

    Future<SendResult> sendWith(
      String eventType, {
      Future<void>? cancel,
      Future<void>? waitUntil,
      Duration connectWait = CallSignaling.defaultConnectWait,
    }) =>
        signaling.sendSealedSignaling(
          recipientSnowchatId: bob.snowId,
          eventType: eventType,
          innerPayload: {'callId': callId},
          cancel: cancel,
          waitUntil: waitUntil,
          connectWait: connectWait,
        );

    test('waits for the connection before sealing; sent once it comes', () {
      fakeAsync((async) {
        socket.ready = false;
        socket.ack = {'accepted': true};
        SendResult? r;
        sendWith('rtc_answer').then((v) => r = v);
        async.elapse(const Duration(seconds: 3));
        expect(sessions.encrypted, isEmpty, reason: 'nothing sealed while it waits');
        expect(socket.envelopes, isEmpty);
        socket.comeBack();
        async.flushMicrotasks();
        expect(r?.isError, isFalse);
        expect(sessions.encrypted, ['rtc_answer']);
        expect(socket.envelopes, hasLength(1));
      });
    });

    test('no connection in time: NOT_CONNECTED, nothing sealed', () {
      fakeAsync((async) {
        socket.ready = false;
        SendResult? r;
        sendWith('rtc_answer', connectWait: const Duration(seconds: 4)).then((v) => r = v);
        async.elapse(const Duration(seconds: 4));
        expect(r?.errorCode, CallSignaling.notConnectedCode);
        expect(r?.isGone, isFalse);
        expect(sessions.encrypted, isEmpty);
      });
    });

    test('the window (waitUntil) ends the wait', () {
      fakeAsync((async) {
        socket.ready = false;
        final window = Completer<void>();
        SendResult? r;
        sendWith('call_answer', waitUntil: window.future).then((v) => r = v);
        async.elapse(const Duration(seconds: 1));
        window.complete();
        async.flushMicrotasks();
        expect(r?.errorCode, CallSignaling.notConnectedCode);
      });
    });

    test('the call goes while it waits: gone, nothing sealed or sent', () {
      fakeAsync((async) {
        socket.ready = false;
        final gone = Completer<void>();
        SendResult? r;
        sendWith('rtc_answer', cancel: gone.future).then((v) => r = v);
        async.elapse(const Duration(seconds: 2));
        gone.complete();
        async.flushMicrotasks();
        expect(r?.isGone, isTrue);
        expect(sessions.encrypted, isEmpty);
        socket.comeBack();
        async.elapse(const Duration(seconds: 10));
        expect(socket.envelopes, isEmpty);
      });
    });

    test('dropped after sealing (NOT_CONNECTED): the same envelope once the connection is back', () {
      fakeAsync((async) {
        socket.firstAcks.add({
          'error': {'code': 'NOT_CONNECTED', 'message': 'Socket not connected'},
        });
        socket.ack = {'accepted': true};
        socket.ready = false;
        // The wait before sealing passes at once; the drop happens on the send.
        socket.passWaits = 1;
        SendResult? r;
        sendWith('rtc_answer').then((v) => r = v);
        async.flushMicrotasks();
        async.elapse(const Duration(seconds: 1));
        socket.comeBack();
        async.flushMicrotasks();
        expect(r?.isError, isFalse);
        expect(socket.envelopes, hasLength(2));
        expect(socket.envelopes[1], socket.envelopes[0]);
        expect(socket.reconnects, 0, reason: 'a known drop needs no forced reconnect');
        expect(sessions.encrypted, ['rtc_answer']);
      });
    });

    test('no ack once, then answered: accepted, sent twice, the socket made again', () {
      fakeAsync((async) {
        socket.firstAcks.add(_noAck);
        socket.ack = {'accepted': true};
        SendResult? r;
        sendWith('call_answer').then((v) => r = v);
        async.elapse(const Duration(seconds: 6));
        expect(r?.isError, isFalse);
        expect(socket.envelopes, hasLength(2));
        expect(socket.reconnects, 1);
      });
    });

    test('call_invite and call_end are never sent twice', () {
      fakeAsync((async) {
        socket.answers = false;
        final results = <SendResult>[];
        sendWith('call_invite').then(results.add);
        sendWith('call_end').then(results.add);
        async.elapse(const Duration(seconds: 20));
        expect(results.map((r) => r.errorCode), [CallSignaling.ackTimeoutCode, CallSignaling.ackTimeoutCode]);
        expect(socket.signalTypes, ['invite', 'end']);
        expect(socket.reconnects, 2, reason: 'the dead socket is still dropped');
      });
    });

    test('a server refusal is not sent again', () {
      fakeAsync((async) {
        socket.ack = {
          'error': {'code': 'RATE_LIMITED', 'message': 'Too many call signals.'},
        };
        SendResult? r;
        sendWith('rtc_answer').then((v) => r = v);
        async.elapse(const Duration(seconds: 1));
        expect(r?.errorCode, 'RATE_LIMITED');
        expect(socket.envelopes, hasLength(1));
        expect(socket.reconnects, 0);
      });
    });

    test('signals to one recipient go in the order asked, through a wait', () {
      fakeAsync((async) {
        socket.ready = false;
        socket.ack = {'accepted': true};
        sendWith('call_answer');
        sendWith('rtc_answer');
        async.elapse(const Duration(seconds: 2));
        expect(sessions.encrypted, isEmpty);
        socket.comeBack();
        async.flushMicrotasks();
        expect(sessions.encrypted, ['call_answer', 'rtc_answer']);
        expect(socket.envelopes, hasLength(2));
      });
    });
  });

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
