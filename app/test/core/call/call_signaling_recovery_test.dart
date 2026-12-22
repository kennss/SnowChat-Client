/// @file        call_signaling_recovery_test.dart
/// @description SC-43 §2.5 in the call signaling: a call signal that cannot be decrypted is
///              recovered through SignalSessionManager.recoverAfterFailedDecrypt — with knownPeer
///              true only for the bound peer of the call in progress (knownCallPeer); a retry
///              receipt goes out only when that recovery actually reset the session; nothing at
///              all for an account this user blocked.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-01
/// @lastUpdated 2026-12-22 (P-19, P-11: device failures are retried; a signal for another account is dropped). Earlier 2026-12-19 (review round 7, dynamic R7-2 — merged from call_signaling_review7_test.dart: a signal goes
///              only for the account it was started for (CallSignaling actingAccount) — a call_end waiting for the
///              connection is not sealed or emitted when another account (or none) acts once it connects, and still
///              goes when the same account's session was rebuilt; the send fakes of call_signaling_ack_test.dart as
///              _SendSocket / _SendSessions / _SendCertificates / _SendSignal). Review round 6, static R6-2: a disposed signaling — the organisation-refused invite read
///              while it is disposed, a decrypt failure that lands after the dispose — adds nothing to its closed
///              stream and recovers nothing; _Sessions.decryptGate holds a decrypt). Earlier 2026-12-15 (the socket fake is connected: isReadyToSend, waitConnected, reconnectNow). Earlier 2026-12-10 (R-06 A1: a call signal that does not parse — its Double Ratchet message or, once
///              decrypted, its payload — is dropped with no recovery and nothing sent). Earlier 2026-12-10 (an
///              unattributed failure is not recorded — §15.5). Earlier 2026-12-09 (Sealed Sender v3: the call context; a recovery only for a failure attributable to its sender; a consumed envelope is not handled twice). Earlier 2026-12-01
///
/// @functions
///  - _Sessions: the Signal layer of "me" — decrypt always fails; records recoveries and sends
///  - _SendSignal / _SendSessions / _SendCertificates / _SendSocket: the send path's fakes (review 7)
///  - main(): the cases
library;

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:fake_async/fake_async.dart';
import 'package:flutter/services.dart' show PlatformException;
import 'package:flutter_test/flutter_test.dart';
import 'package:snowchat/core/crypto/signal_state_store.dart' show SignalNotReady, SignalStoreUnavailable;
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
    final gate = decryptGate;
    if (gate != null) await gate.future;
    decrypts++;
    if (failures.isNotEmpty) throw failures.removeAt(0);
    final out = plaintext;
    if (out != null) return out;
    throw failWith;
  }

  int decrypts = 0;

  /// What the decrypt throws (when [plaintext] is null).
  Object failWith = StateError('ratchet out of step');

  /// What the decrypt returns instead of failing, when set.
  Uint8List? plaintext;

  /// Holds every decrypt until completed, when set (review round 6).
  Completer<void>? decryptGate;

  /// Thrown by the next decrypts, in order, before anything else.
  final failures = <Object>[];

  @override
  Future<OwnAddress> ownAddress() async => (snowId: me.snowId, deviceId: me.deviceId);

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

// --- Review round 7 (dynamic R7-2): the send fakes of call_signaling_ack_test.dart ---

class _SendSignal extends Fake implements SignalProtocolService {
  _SendSignal(this.remote, this.sealingIdentity);
  final Uint8List remote;

  @override
  final SealingIdentity sealingIdentity;

  @override
  Uint8List? getRemoteIdentityKey(String recipientId) => remote;
}

class _SendSessions extends Fake implements SignalSessionManager {
  _SendSessions(this.signal);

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

class _SendCertificates extends Fake implements SenderCertificateManager {
  _SendCertificates(this.certificate);
  final SenderCertificate certificate;

  @override
  Future<SenderCertificate> getCertificate() async => certificate;

  @override
  Future<SenderCertificate> certificateFor(Uint8List identityPublicKey, OwnAddress own) async => certificate;
}

/// No answer at all to that send (an ack lost on a dead socket).
const Object _noSendAck = Object();

/// Answers each call signal with [ack] (or with nothing when [answers] is
/// false); [firstAcks] go first, one per send. [ready]: connected; when not, a
/// wait for a connection ends with [gate], its timeout or its cancel.
class _SendSocket extends Fake implements SocketManager {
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
    if (identical(next, _noSendAck)) return;
    onAck?.call(next);
  }
}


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

  group('this device fails (design 2026-12-22-audit-fixes-design §3.5)', () {
    Uint8List invite({String? to}) => Uint8List.fromList(
        utf8.encode(jsonEncode({'type': 'call_invite', 'data': {'callId': 'c1'}, 'timestamp': '', 'to': ?to})));

    test('the signal is tried again and read: no recovery, no record in between', () async {
      sessions
        ..failures.addAll([const SignalNotReady(), PlatformException(code: 'keychain')])
        ..plaintext = invite(to: me.snowId)
        ..resetRuns = true;
      final read = <CallSignalingEvent>[];
      signaling.onSignalingEvent.listen(read.add);
      await signaling.injectEnvelope(fromBob());
      expect(read.single.type, 'call_invite');
      expect(sessions.recoveries, isEmpty);
      expect(sessions.asked, isEmpty);
      expect(sessions.sendsTo, isEmpty);
    });

    test('a failure after it was opened: the plaintext is kept, the ratchet is not asked again', () async {
      sessions.plaintext = invite();
      var failing = 1;
      final other = CallSignaling(
        sessionManager: sessions,
        sealedSenderService: sealed,
        senderCertificateManager: _Certificates(),
        socketManager: _Socket(),
        isBlocked: (_) async => failing-- > 0 ? throw const SignalStoreUnavailable('disk') : false,
      );
      addTearDown(other.dispose);
      final read = <CallSignalingEvent>[];
      other.onSignalingEvent.listen(read.add);
      await other.injectEnvelope(fromBob());
      expect(read, hasLength(1));
      expect(sessions.decrypts, 1);
    });

    test('a signal from the 1:1 queue throws it: the queue keeps the row', () async {
      sessions
        ..failures.add(const SignalNotReady())
        ..plaintext = invite();
      final envelope = fromBob();
      final now = DateTime.now();
      await expectLater(signaling.injectEnvelope(envelope, queuedAt: now), throwsA(isA<SignalNotReady>()));
      final read = <CallSignalingEvent>[];
      signaling.onSignalingEvent.listen(read.add);
      await signaling.injectEnvelope(envelope, queuedAt: now);
      expect(read, hasLength(1), reason: 'the second attempt is not taken for a copy');
    });

    test('P-11: a signal for another account is dropped, with no recovery', () async {
      sessions
        ..plaintext = invite(to: bob.snowId)
        ..resetRuns = true;
      final read = <CallSignalingEvent>[];
      signaling.onSignalingEvent.listen(read.add);
      await signaling.injectEnvelope(fromBob());
      expect(read, isEmpty);
      expect(await signaling.parseEnvelope(fromBob()), isNull);
      expect(sessions.recoveries, isEmpty);
    });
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

  group('review 6 (static R6-2): a disposed signaling dispatches nothing and recovers nothing', () {
    Uint8List inviteJson() => Uint8List.fromList(utf8.encode(jsonEncode({
          'type': 'call_invite',
          'data': {'callId': '6f1c2b8e-1d2a-4c3b-9e8f-0a1b2c3d4e5f'},
          'timestamp': '',
        })));

    test('an invite the organisation refused, read while the signaling is disposed: no add to the closed stream, '
        'no recovery, nothing sent', () async {
      final asking = Completer<bool>();
      var askedOrg = 0;
      final refusing = CallSignaling(
        sessionManager: sessions,
        sealedSenderService: sealed,
        senderCertificateManager: _Certificates(),
        socketManager: _Socket(),
        mySnowchatIdResolver: () => me.snowId,
        isBlocked: (_) async => false,
        refuseUnconfirmed: (_) {
          askedOrg++;
          return asking.future;
        },
      );
      final events = <CallSignalingEvent>[];
      refusing.onSignalingEvent.listen(events.add);
      sessions.plaintext = inviteJson();
      sessions.resetRuns = true;
      final read = refusing.injectEnvelope(fromBob());
      await pumpEventQueue();
      expect(askedOrg, 1, reason: 'precondition: the read waits for the organisation check');
      await refusing.dispose();
      asking.complete(true);
      await read;
      await pumpEventQueue();
      expect(events, isEmpty);
      expect(sessions.asked, isEmpty, reason: 'no failure was attributed — the closed stream is not a decrypt failure');
      expect(sessions.recoveries, isEmpty, reason: 'no session archive or reset');
      expect(sessions.sendsTo, isEmpty, reason: 'no retry receipt');
    });

    test('a decrypt failure that lands after the dispose: no recovery, nothing sent', () async {
      sessions.decryptGate = Completer<void>();
      sessions.resetRuns = true;
      final read = signaling.injectEnvelope(fromBob());
      await pumpEventQueue();
      await signaling.dispose();
      sessions.decryptGate!.complete();
      await read;
      await pumpEventQueue();
      expect(sessions.recoveries, isEmpty);
      expect(sessions.asked, isEmpty);
      expect(sessions.sendsTo, isEmpty);
    });

    test('control: the same failure on a live signaling is recovered', () async {
      sessions.decryptGate = Completer<void>();
      sessions.resetRuns = true;
      final read = signaling.injectEnvelope(fromBob());
      await pumpEventQueue();
      sessions.decryptGate!.complete();
      await read;
      await pumpEventQueue();
      expect(sessions.recoveries, [(bob.snowId, false)]);
      expect(sessions.sendsTo, [bob.snowId]);
    });
  });

  group('review 7 (dynamic R7-2): a signal goes only for the account it was started for', () {
    late TestParty me7;
    late TestParty bob7;
    late _SendSocket socket7;
    late _SendSessions sessions7;
    late CallSignaling signaling7;
    String? acting;

    setUp(() async {
      me7 = await TestParty.create(seedByte: 1, deviceId: '11111111-1111-4111-8111-111111111111');
      bob7 = await TestParty.create(seedByte: 2, deviceId: '22222222-2222-4222-8222-222222222222');
      final serverKey = ed.SigningKey.generate();
      socket7 = _SendSocket();
      acting = 'A';
      signaling7 = CallSignaling(
        sessionManager: sessions7 = _SendSessions(_SendSignal(bob7.signal.identityPublicKey!, me7.signal.sealingIdentity!)),
        sealedSenderService: SealedSenderService(
          trustedServerKeys: [Uint8List.fromList(serverKey.verifyKey.asTypedList)],
        ),
        senderCertificateManager: _SendCertificates(gv2TestCertificate(serverKey, me7)),
        socketManager: socket7,
        mySnowchatIdResolver: () => me7.snowId,
        isBlocked: (_) async => false,
        // The account acting now, as providers.dart's actingCallAccount reads it.
        actingAccount: () => acting,
      );
    });

    /// A call_end that waits for the connection; [whileWaiting] runs during
    /// the wait, then the socket connects.
    SendResult? endAfterWait(FakeAsync async, void Function() whileWaiting) {
      socket7.ready = false;
      socket7.ack = {'accepted': true};
      SendResult? r;
      signaling7.sendSealedSignaling(
        recipientSnowchatId: bob7.snowId,
        eventType: 'call_end',
        innerPayload: {'callId': '33333333-3333-4333-8333-333333333333', 'reason': 'declined'},
      ).then((v) => r = v);
      async.elapse(const Duration(seconds: 2));
      whileWaiting();
      async.elapse(const Duration(seconds: 3));
      socket7.comeBack();
      async.flushMicrotasks();
      return r;
    }

    test('A\'s session ends and B logs in during the wait: nothing sealed, nothing emitted on B\'s connection', () {
      fakeAsync((async) {
        final r = endAfterWait(async, () {
          // A's session ends (the sign-in state flips): its signaling is
          // disposed — the SocketManager outlives it — and B logs in.
          unawaited(signaling7.dispose());
          acting = 'B';
        });
        expect(sessions7.encrypted, isEmpty, reason: 'A\'s ratchet does not move');
        expect(socket7.envelopes, isEmpty,
            reason: 'A\'s call_end must not go out on the socket B\'s login connected (links A and B on the server)');
        expect(r?.isGone, isTrue);
      });
    });

    test('signed out during the wait: nothing sealed or sent', () {
      fakeAsync((async) {
        final r = endAfterWait(async, () => acting = null);
        expect(sessions7.encrypted, isEmpty);
        expect(socket7.envelopes, isEmpty);
        expect(r?.isGone, isTrue);
      });
    });

    test("control: the same account's session is rebuilt during the wait — the call_end still goes, once", () {
      fakeAsync((async) {
        final r = endAfterWait(async, () => unawaited(signaling7.dispose()));
        expect(sessions7.encrypted, ['call_end']);
        expect(socket7.envelopes, hasLength(1));
        expect(r?.isGone, isFalse);
      });
    });

    test('a send started with no account acting goes nowhere', () {
      fakeAsync((async) {
        acting = null;
        SendResult? r;
        signaling7.sendSealedSignaling(
          recipientSnowchatId: bob7.snowId,
          eventType: 'call_end',
          innerPayload: {'callId': '33333333-3333-4333-8333-333333333333', 'reason': 'declined'},
        ).then((v) => r = v);
        async.flushMicrotasks();
        expect(sessions7.encrypted, isEmpty);
        expect(socket7.envelopes, isEmpty);
        expect(r?.isGone, isTrue);
      });
    });
  });
}
