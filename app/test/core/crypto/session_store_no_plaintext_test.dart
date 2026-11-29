/// @file        session_store_no_plaintext_test.dart
/// @description SC-23: the Signal session store (identity keys included) is
///              only ever read encrypted — a plaintext store is refused whether
///              or not a key is set, a store sealed under another key is
///              refused, and the store's own encrypted file loads.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-11-29
/// @lastUpdated 2026-11-29
///
/// @functions
///  - main(): the cases above
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:snowchat/core/crypto/signal_protocol_service.dart';
import 'package:snowchat/core/crypto/verified_identity_store.dart';

import 'identity_test_support.dart';

Uint8List _key(int b) => Uint8List.fromList(List.filled(32, b));

void main() {
  late Directory dir;
  late String path;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('session_store_test');
    path = p.join(dir.path, 'signal_session_store.bin');
  });

  tearDown(() {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  Future<SignalProtocolService> fresh() async =>
      SignalProtocolService(
          identityStore: VerifiedIdentityStore(InMemorySecureStorage()));

  test('the encrypted store loads back', () async {
    final a = await fresh();
    await a.generateIdentityKeyPair();
    a.setStoreEncryptionKey(_key(1));
    expect(await a.saveSessionStore(path), isTrue);
    expect(File(path).readAsStringSync(encoding: latin1).contains('identityPrivateKey'),
        isFalse);

    final b = await fresh();
    b.setStoreEncryptionKey(_key(1));
    await b.loadSessionStore(path);
    expect(b.identityPublicKey, a.identityPublicKey);
  });

  test('a plaintext store is never read — with a key or without', () async {
    final a = await fresh();
    await a.generateIdentityKeyPair();
    // What an attacker with write access to the app's files could plant.
    File(path).writeAsStringSync(jsonEncode({
      'identityPublicKey': '11' * 32,
      'identityPrivateKey': '22' * 32,
    }));

    final withKey = await fresh();
    withKey.setStoreEncryptionKey(_key(1));
    await withKey.loadSessionStore(path);
    expect(withKey.hasIdentityKey, isFalse);

    final withoutKey = await fresh();
    await withoutKey.loadSessionStore(path);
    expect(withoutKey.hasIdentityKey, isFalse);
  });

  test('a store sealed under another key is refused', () async {
    final a = await fresh();
    await a.generateIdentityKeyPair();
    a.setStoreEncryptionKey(_key(1));
    expect(await a.saveSessionStore(path), isTrue);

    final b = await fresh();
    b.setStoreEncryptionKey(_key(2));
    await b.loadSessionStore(path);
    expect(b.hasIdentityKey, isFalse);
  });
}
