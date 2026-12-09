/// @file        server_profile_test.dart
/// @description Server profiles (stage 3-1): the committed profile files parse, dev.json is the built-in dev
///              profile, prod.json and orgdev.json say what they are, a release profile is checked strictly (a
///              missing key is a problem, never a fallback), and a value that does not parse is refused.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-09
/// @lastUpdated 2026-12-09 (ORG_UNPROVEN_POLICY). Earlier 2026-12-09
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:snowchat/core/config/server_profile.dart';
import 'package:snowchat/core/crypto/sealed_trusted_keys.dart';
import 'package:snowchat/core/group_v2/gv2_trusted_keys.dart';

Map<String, String> _file(String name) =>
    (jsonDecode(File('profiles/$name.json').readAsStringSync()) as Map).cast<String, String>();

void main() {
  test('every committed profile names every key and only known keys', () {
    for (final name in ['dev', 'prod', 'orgdev']) {
      expect(_file(name).keys.toSet(), ServerProfileKeys.all.toSet(), reason: name);
    }
  });

  test('dev.json is the built-in dev profile, and a test build runs on it', () {
    expect(_file('dev'), devProfileDefines);
    expect(activeServerProfile.name, 'dev');
    expect(activeServerProfile.isLocal, isTrue);
    expect(activeServerProfile.devServerPort, 3100);
    expect(gv2TrustedServerKeys, isNotNull);
    expect(sealedTrustedServerKeys, isNotNull);
    expect(activeServerProfile.isOrganisation, isFalse);
  });

  test('prod.json can be released on both platforms, with keys other than dev', () {
    final prod = ServerProfile.fromDefines(_file('prod'));
    expect(prod.releaseProblems('android'), isEmpty);
    expect(prod.releaseProblems('ios'), isEmpty);
    expect(prod.serverHost, 'snowchat.calidalab.ai');
    expect(prod.isOrganisation, isFalse);
    expect(prod.gv2HeadPublicKey, isNot(ServerProfile.dev.gv2HeadPublicKey));
    expect(prod.sealedServerKeys.single, isNot(ServerProfile.dev.sealedServerKeys.single));
  });

  test('orgdev.json is the development organisation server: local, its own port, organisation keys', () {
    final org = ServerProfile.fromDefines(_file('orgdev'));
    expect(org.isLocal, isTrue);
    expect(org.devServerPort, 3110);
    expect(org.isOrganisation, isTrue);
    expect(org.orgKeys, hasLength(1));
    expect(org.orgReserveKeys, hasLength(1));
    expect(org.orgRecoveryKey, hasLength(32));
    expect(org.orgUnprovenPolicy, OrgUnprovenPolicy.warn);
  });

  test('ORG_UNPROVEN_POLICY: warn by default, block, anything else refused', () {
    final base = _file('orgdev');
    expect(ServerProfile.fromDefines({...base, ServerProfileKeys.orgUnprovenPolicy: ''}).orgUnprovenPolicy, OrgUnprovenPolicy.warn);
    expect(ServerProfile.fromDefines({...base, ServerProfileKeys.orgUnprovenPolicy: 'block'}).orgUnprovenPolicy, OrgUnprovenPolicy.block);
    expect(() => ServerProfile.fromDefines({...base, ServerProfileKeys.orgUnprovenPolicy: 'off'}), throwsFormatException);
  });

  test('a release profile missing a key has a problem for it — nothing falls back to dev', () {
    final prod = _file('prod');
    for (final (key, words) in const [
      (ServerProfileKeys.serverUrl, 'SERVER_URL'),
      (ServerProfileKeys.gv2HeadPublicKey, 'group protocol v2'),
      (ServerProfileKeys.sealedServerKeys, 'Sealed Sender'),
      (ServerProfileKeys.releasePageAndroid, 'RELEASE_PAGE_URL_ANDROID'),
      (ServerProfileKeys.apkCertSha256, 'APK_CERT_SHA256'),
    ]) {
      final problems = ServerProfile.fromDefines({...prod, key: ''}).releaseProblems('android');
      expect(problems.any((p) => p.contains(words)), isTrue, reason: key);
    }
    expect(
      ServerProfile.fromDefines({...prod, ServerProfileKeys.serverUrl: 'https://example.com/api'})
          .releaseProblems('ios'),
      isNotEmpty,
    );
    expect(ServerProfile.fromDefines(_file('dev')).releaseProblems('ios'), isNotEmpty);
  });

  test('organisation keys need their recovery key; reserve keys need active keys', () {
    final prod = _file('prod');
    final org = _file('orgdev');
    final noRecovery = ServerProfile.fromDefines({
      ...prod,
      ServerProfileKeys.orgKeys: org[ServerProfileKeys.orgKeys]!,
    });
    expect(noRecovery.releaseProblems('ios').any((p) => p.contains('ORG_RECOVERY_KEY')), isTrue);
    final reserveOnly = ServerProfile.fromDefines({
      ...prod,
      ServerProfileKeys.orgReserveKeys: org[ServerProfileKeys.orgReserveKeys]!,
    });
    expect(reserveOnly.releaseProblems('ios'), isNotEmpty);
  });

  test('a value that does not parse is refused, not taken as none', () {
    expect(
      () => ServerProfile.fromDefines({ServerProfileKeys.gv2HeadPublicKey: 'not base64!'}),
      throwsFormatException,
    );
    expect(
      () => ServerProfile.fromDefines({ServerProfileKeys.orgKeys: base64Encode(List.filled(31, 1))}),
      throwsFormatException,
    );
    expect(
      () => ServerProfile.fromDefines({ServerProfileKeys.devServerPort: 'x'}),
      throwsFormatException,
    );
  });
}
