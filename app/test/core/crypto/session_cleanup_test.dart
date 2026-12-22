/// @file        session_cleanup_test.dart
/// @description Sessions put aside, and what still opens afterwards (design 2026-12-22-audit-fixes-design §4: P-03, P-04, P-14, P-15):
///              a deleted chat, a recovery on this device only and a reset, over restarts and past the hour of an archive; gaps and
///              dropped keys, and what the queue makes of them.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-22
/// @lastUpdated 2026-12-22
///
/// @functions
///  - main(): the cases above
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:snowchat/core/crypto/double_ratchet.dart';
import 'package:snowchat/core/crypto/encrypted_message_handler.dart' show SealedDecryptException;
import 'package:snowchat/core/crypto/signal_protocol_service.dart';
import 'package:snowchat/core/crypto/verified_identity_store.dart';
import 'package:snowchat/core/messaging/message_queue.dart';
import 'package:snowchat/core/time/trusted_time.dart';

import 'identity_test_support.dart';
import 'signal_device.dart';

void main() {
  final start = DateTime.utc(2026, 12, 22, 12);
  late Directory dir;
  late InMemorySecureStorage storage;
  late KeyServer server;
  late SignalDevice me;
  late TestParty peer;
  quiet();

  setUp(() async {
    setTestTime(start);
    dir = Directory.systemTemp.createTempSync('session_cleanup');
    storage = InMemorySecureStorage();
    peer = await testPeer(1);
    server = KeyServer()..parties[peer.snowId] = peer;
    me = await SignalDevice.start(storage, '${dir.path}/s', server: server);
  });
  tearDown(() {
    me.kill();
    TrustedTime.reset();
    dir.deleteSync(recursive: true);
  });

  Future<void> restart() async => me = await SignalDevice.start(storage, '${dir.path}/s', server: server);
  Future<Object?> hear(Uint8List c) => outcome(me.hear(peer, c));
  Future<Object?> next(String text) async => hear(await peer.say(me, text));
  bool resets(Object? error) =>
      MessageQueue.resetsAfterFailedDecrypt(SealedDecryptException(peer.snowId, peer.deviceId, error!));

  /// The peer writes first; [answered]: this device answers, so the peer sends no more prekey messages.
  Future<void> peerStarts({bool answered = false}) async {
    await peer.startSession(me, await me.bundle());
    expect(await next('one'), 'one');
    if (!answered) return;
    expect(await peer.hear(me, await me.say(peer, 'answer')), 'answer');
    expect(await next('two'), 'two');
  }

  Future<void> vouch() => me.signal.identityStore.vouch(peer.snowId, VouchSource.message);

  group('a chat that was not answered', () {
    for (final how in ['deleted', 'recovered on this device only']) {
      for (final restarts in [0, 1, 2]) {
        test('$how, two hours and $restarts restart(s) later: the next messages open', () async {
          await peerStarts();
          await restart(); // it reaches the stored sessions before anything else used them (P-03)
          how == 'deleted'
              ? await me.manager.deleteSessionForPeer(peer.snowId)
              : await me.manager.recoverAfterFailedDecrypt(peer.snowId);
          expect(await me.signal.hasSession(peer.snowId, peer.deviceId), isFalse);
          expect((me.activeWith(peer), me.archivedWith(peer)), (0, 1));

          setTestTime(start.add(const Duration(hours: 2)));
          await me.signal.sweep();
          expect((me.archivedWith(peer), me.statesOf(peer)), (0, 1));
          for (var i = 0; i < restarts; i++) {
            await restart();
            await me.connect(await testPeer(2 + i)); // something else is written
          }
          expect(await next('two'), 'two');
          expect(await next('three'), 'three');
          await restart();
          expect(await next('four'), 'four');
        });
      }
    }

    test('deleted again and again: no message is lost', () async {
      await peerStarts();
      for (var i = 0; i < 8; i++) {
        await me.manager.deleteSessionForPeer(peer.snowId);
        setTestTime(start.add(Duration(hours: 2 * (i + 1))));
        if (i.isOdd) await restart();
        expect(await next('m$i'), 'm$i');
      }
    });
  });

  group('a chat that was answered', () {
    test('deleted: what is on its way opens for an hour; later this user\'s message heals it', () async {
      await peerStarts(answered: true);
      final late = await peer.say(me, 'late');
      await me.manager.deleteSessionForPeer(peer.snowId);
      setTestTime(start.add(const Duration(minutes: 59)));
      await restart();
      expect(await next('within the hour'), 'within the hour');

      setTestTime(start.add(const Duration(hours: 2)));
      await restart();
      await me.signal.sweep();
      final gone = await hear(late);
      expect(gone, isA<SignalProtocolException>().having((e) => e.code, 'code', noSessionOpensCode));
      expect(resets(gone), isTrue);
      await me.manager.ensureSession(peer.snowId);
      expect(await peer.hear(me, await me.say(peer, 'again')), 'again');
      expect(await next('and on'), 'and on');
    });

    for (final act in ['reset', 'delete', 'recovery']) {
      test('in the first run after a restart a $act reaches the stored session', () async {
        await peerStarts(answered: true);
        await vouch();
        await restart();
        final before = await peer.say(me, 'on its way');
        switch (act) {
          case 'reset':
            expect(await me.manager.archiveAndResetSession(peer.snowId), isTrue);
          case 'recovery':
            expect(await me.manager.recoverAfterFailedDecrypt(peer.snowId), isTrue);
          case _:
            await me.manager.deleteSessionForPeer(peer.snowId);
            expect(await me.signal.hasSession(peer.snowId, peer.deviceId), isFalse);
            await me.manager.ensureSession(peer.snowId);
        }
        final first = await me.say(peer, 'a new session');
        expect(peer.signal.resolveSealedMessageType(first, me.identityKey), 2);
        expect(await hear(before), 'on its way');
        expect(await peer.hear(me, first), 'a new session');
        expect(await next('back'), 'back');
      });
    }

    test('message 600 of a chain opens after this device\'s reset, though it is a gap for the new session', () async {
      await peerStarts(answered: true);
      for (var i = 0; i < 600; i++) {
        expect(await next('m$i'), 'm$i');
      }
      final onItsWay = await peer.say(me, 'on its way');
      expect(await me.manager.archiveAndResetSession(peer.snowId), isTrue);
      expect(await me.signal.hasSession(peer.snowId, peer.deviceId), isTrue);
      expect(await hear(onItsWay), 'on its way');
    });
  });

  group('more than 500 messages that never come', () {
    for (final vouched in [true, false]) {
      test('a gap, the recovery of an account ${vouched ? '' : 'not '}vouched for, and the talk goes on', () async {
        await peerStarts(answered: true);
        if (vouched) await vouch();
        for (var i = 0; i < 501; i++) {
          await peer.say(me, 'lost');
        }
        final gap = await next('after the gap');
        expect(gap, isA<MessageGapException>());
        expect(resets(gap), isTrue);
        expect(await me.manager.recoverAfterFailedDecrypt(peer.snowId), vouched);
        expect(await me.signal.hasSession(peer.snowId, peer.deviceId), vouched);
        expect(await next('no new session there yet'), isA<MessageGapException>());
        if (!vouched) await me.manager.ensureSession(peer.snowId); // the user writes
        expect(await peer.hear(me, await me.say(peer, 'reply')), 'reply');
        expect(await next('after'), 'after');
      });
    }

    test('exactly 500 are no gap, and they still open', () async {
      await peerStarts(answered: true);
      final late = [for (var i = 0; i < 500; i++) await peer.say(me, 'late $i')];
      expect(await next('now'), 'now');
      expect(await hear(late.first), 'late 0');
      expect(await hear(late.last), 'late 499');
    });

    test('the first 501 of a new session: a gap, not a message that does not open', () async {
      await peer.startSession(me, await me.bundle());
      for (var i = 0; i < 501; i++) {
        await peer.say(me, 'lost');
      }
      final gap = await next('the first to come');
      expect(gap, isA<MessageGapException>());
      expect(resets(gap), isTrue);
    });
  });

  test('a message whose key the limit dropped is lost each time it comes; the session is not reset for it', () async {
    await peerStarts(answered: true);
    final held = [for (var i = 0; i < 700; i++) await peer.say(me, 'm$i')];
    expect(await hear(held[400]), 'm400');
    expect(await hear(held[699]), 'm699');
    for (var i = 0; i < 3; i++) {
      final lost = await hear(held[0]);
      expect(lost, isA<MessageKeyEvictedException>());
      expect(resets(lost), isFalse);
      if (i == 1) await restart();
    }
    expect(await hear(held[650]), 'm650');
    expect(await hear(held[699]), isA<DuplicateMessageException>());
  });
}
