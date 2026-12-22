/// @file        gv2_pairwise_window_test.dart
/// @description A pairwise message of a group over this device's real 1:1 sessions, when the device fails or the process dies between the
///              ratchet step and the inbox row that keeps the plaintext (design 2026-12-22-audit-fixes-design §2.5, §3.4): the message
///              is opened again, nothing is said of its sender, and a copy that comes after it was stored is a duplicate.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-22
/// @lastUpdated 2026-12-22
///
/// @functions
///  - main(): the cases above, for the first message of a session and for a later one
///  - _Keychain: secure storage with a key that cannot be read
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart' show PlatformException;
import 'package:flutter_test/flutter_test.dart';
import 'package:pinenacl/ed25519.dart' as ed;
import 'package:snowchat/core/crypto/sealed_sender.dart';
import 'package:snowchat/core/crypto/signal_state_store.dart';
import 'package:snowchat/core/crypto/verified_identity_store.dart';
import 'package:snowchat/core/errors/device_failure.dart';
import 'package:snowchat/core/group_v2/gv2_codec.dart';
import 'package:snowchat/core/group_v2/gv2_inbox.dart';
import 'package:snowchat/core/group_v2/gv2_pairwise.dart';
import 'package:snowchat/core/group_v2/gv2_pairwise_crypto.dart';
import 'package:snowchat/core/group_v2/gv2_pairwise_service.dart';
import 'package:snowchat/core/storage/tables/gv2_tables.dart';

import '../crypto/identity_test_support.dart';
import '../crypto/signal_device.dart';
import '../storage/failing_database.dart';
import 'gv2_session_support.dart' show gv2TestCertificate;

final Uint8List _groupId = Uint8List.fromList(List.generate(32, (i) => i));

class _Keychain extends InMemorySecureStorage {
  /// Reading this key fails as the plugin does.
  String? lockedKey;

  @override
  Future<String?> read(String key) async =>
      key == lockedKey ? throw PlatformException(code: 'keychain', message: '-25308') : await super.read(key);
}

void main() {
  final serverKey = ed.SigningKey(seed: Uint8List.fromList(List.filled(32, 77)));
  final sealed = SealedSenderService(trustedServerKeys: [Uint8List.fromList(serverKey.verifyKey.asTypedList)]);
  late Directory dir;
  late _Keychain storage;
  late SignalDevice me;
  late TestParty peer;
  quiet();

  setUp(() async {
    dir = Directory.systemTemp.createTempSync('gv2_window');
    storage = _Keychain();
    me = await SignalDevice.start(storage, '${dir.path}/s');
    peer = await testPeer(1);
  });
  tearDown(() {
    me.kill();
    dir.deleteSync(recursive: true);
  });

  Future<void> restart({bool initialize = true}) async =>
      me = await SignalDevice.start(storage, '${dir.path}/s', initialize: initialize);

  Gv2SealedPairwiseCrypto crypto() => Gv2SealedPairwiseCrypto(
        sealed: sealed,
        certificate: (_) => throw StateError('not needed'),
        sessions: Gv2SessionManagerSessions(me.manager),
      );

  /// An envelope of the peer's: [first] of its session, or a later message of a session this device started.
  Future<Uint8List> envelope({required bool first, List<int>? plaintext}) async {
    if (first) {
      await peer.startSession(me, await me.bundle());
    } else {
      await me.connect(peer);
      expect(await peer.hear(me, await me.say(peer, 'hello')), 'hello');
    }
    final message = await peer.signal.encryptMessage(
        recipientId: me.snowId,
        deviceId: me.deviceId,
        plaintext: Uint8List.fromList(plaintext ?? utf8.encode('sender key')));
    return sealed.seal(
      recipientIdentityPubKey: me.identityKey,
      sender: peer.signal.sealingIdentity!,
      drCiphertext: message['ciphertext'] as Uint8List,
      certificate: gv2TestCertificate(serverKey, peer),
      messageContext: sealedTypeGroup,
    );
  }

  Future<Object?> opened(Uint8List envelope) => outcome(crypto().open(envelope).then((o) {
        expect((o.senderSnowId, o.senderDeviceId), (peer.snowId, peer.deviceId));
        return utf8.decode(o.plaintext);
      }));

  final deviceFailure = predicate<Object?>((e) => e != null && isDeviceFailure(e), 'a failure of this device');
  final duplicate = isA<Gv2PairwiseOpenException>()
      .having((e) => e.reason, 'reason', Gv2PairwiseOpenFailure.duplicate);

  for (final first in [true, false]) {
    group(first ? 'the first message of a session' : 'a later message', () {
      test('killed before the inbox kept the plaintext: it opens again, until it is forgotten', () async {
        final e = await envelope(first: first);
        expect(await opened(e), 'sender key');
        for (var i = 0; i < 2; i++) {
          await restart(); // the inbox row still holds the sealed envelope
          expect(await opened(e), 'sender key');
        }
        crypto().forgetOpened(e);
        expect(await opened(e), duplicate);
        await pumpEventQueue();
        expect(me.rows(StateKind.opened), isEmpty);
        await restart();
        expect(await opened(e), duplicate);
      });

      test('killed at the commit: nothing moved, it opens after the restart', () async {
        final e = await envelope(first: first), before = me.rows(StateKind.session);
        me.faults.arm(FaultAt.beforeCommit, kill: true);
        opened(e).ignore();
        await me.faults.killed;
        await restart();
        expect(me.rows(StateKind.session), before);
        expect(await opened(e), 'sender key');
      });

      for (final at in [FaultAt.begin, FaultAt.write, FaultAt.beforeCommit, FaultAt.afterCommit]) {
        test('the database fails (${at.name}): no failure of the message; the next try opens it', () async {
          final e = await envelope(first: first);
          me.faults.arm(at);
          expect(await opened(e), deviceFailure);
          expect(me.faults.fired, 1);
          expect(await opened(e), 'sender key');
        });
      }

      test('the Keychain cannot be read: the same', () async {
        final e = await envelope(first: first);
        await restart(); // nothing of the account is in memory
        storage.lockedKey = '${VerifiedIdentityStore.recordPrefix}${peer.snowId}';
        expect(await opened(e), deviceFailure);
        storage.lockedKey = null;
        expect(await opened(e), 'sender key');
      });

      test('this device is not ready yet: it waits', () async {
        final e = await envelope(first: first);
        await restart(initialize: false);
        expect(await opened(e), deviceFailure);
        await me.manager.initialize();
        expect(await opened(e), 'sender key');
      });

      test('the inbox row could not keep the plaintext: the row is handled again', () async {
        final kept = <Uint8List>[];
        final message = Gv2PairwiseMessage(
          groupId: _groupId,
          sender: gv2Unhex(peer.snowId.substring(4)),
          recipient: gv2Unhex(me.snowId.substring(4)),
          body: const Gv2SessionResetBody(),
        );
        final e = await envelope(first: first, plaintext: message.encode());

        /// The row as the inbox gives it to its handler, in a process of its own.
        Future<Object?> handle(Future<void> Function(Uint8List) keep) => outcome(Gv2PairwiseService(
              groups: me.db.gv2Store,
              keys: me.db.gv2SenderKeyStore,
              outbox: me.db.gv2OutboxStore,
              crypto: crypto(),
              serverHeadKey: () => throw StateError('not needed'),
              mySnowId: me.snowId,
              groupsKnown: () => false, // the group is not here yet: an opened message waits for it
            ).handle(Gv2InboxItem(
              serverRowId: '11111111-1111-4111-8111-111111111111',
              kind: Gv2InboxKind.pairwise,
              payload: e,
              unsealed: false,
              groupId: null,
              receivedAtMs: DateTime.now().millisecondsSinceEpoch,
              attempts: 0,
              keepOpened: keep,
            )));

        for (var i = 0; i < 2; i++) {
          expect(await handle((_) => throw diskFull()), deviceFailure);
          if (i == 0) await restart();
        }
        expect(await handle((o) async => kept.add(o)),
            isA<Gv2WaitForSync>().having((w) => w.groupId, 'groupId', gv2Hex(_groupId)));
        expect(kept, hasLength(1));
        // The row has it: a copy of the envelope is one.
        expect(await opened(e), duplicate);
      });
    });
  }
}
