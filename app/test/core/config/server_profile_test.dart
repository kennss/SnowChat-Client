/// @file        server_profile_test.dart
/// @description Server profiles (stage 3-1): the committed profile files parse, dev.json is the built-in dev
///              profile, prod.json and orgdev.json say what they are, a release profile is checked strictly (a
///              missing key is a problem, never a fallback), and a value that does not parse is refused.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-09
/// @lastUpdated 2026-12-23 (F-15: a release pins no key of a development profile and names each organisation key once —
///              through the gate itself too). Earlier 2026-12-15 (TERMS_URL, TERMS_VERSION, PRIVACY_URL and SUPPORT_EMAIL are release keys: each missing one
///              is a problem; a contact that is not an address is one). Earlier 2026-12-11 (a profile from before R-02 carries no id of its own — OrgKeyPins.ofProfile derives it; the release gate runs with no packages; compatibility: without ORG_ID the id is derived from the first key while nothing is revoked. Earlier
///              same day: R-02: ORG_ID pins the organisation id — an organisation profile without it does not parse, and
///              it never follows the first key; ORG_REVOKED_KEYS — never active, reserve or recovery; a public profile
///              with either is a release problem). Earlier 2026-12-09 (ORG_UNPROVEN_POLICY). Earlier 2026-12-09
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:snowchat/core/config/server_profile.dart';
import 'package:snowchat/core/crypto/sealed_trusted_keys.dart';
import 'package:snowchat/core/group_v2/gv2_trusted_keys.dart';
import 'package:snowchat/core/org/org_formats.dart' show orgIdOf;
import 'package:snowchat/core/org/org_key_state.dart' show OrgKeyPins;

Map<String, String> _file(String name) =>
    (jsonDecode(File('profiles/$name.json').readAsStringSync()) as Map).cast<String, String>();

String _key(int fill) => base64Encode(List.filled(32, fill));

/// A customer's release profile: prod.json's pages with an organisation of its own.
Map<String, String> _customer() => {
      ..._file('prod'),
      ServerProfileKeys.name: 'acme',
      ServerProfileKeys.orgId: _key(1),
      ServerProfileKeys.orgKeys: _key(2),
      ServerProfileKeys.orgReserveKeys: '${_key(3)},${_key(4)}',
      ServerProfileKeys.orgRecoveryKey: _key(5),
    };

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
    // The development organisation's id is the hash of its first key — pinned in the file, as every profile does.
    expect(org.orgId, orgIdOf(org.orgKeys.first));
    expect(org.orgRevokedKeys, isEmpty);
  });

  test('R-02: ORG_ID is pinned; a profile from before R-02 derives it from its first key while it revokes nothing', () {
    final org = _file('orgdev');
    // Compatibility (2026-12-11): no ORG_ID — the id is the one that build used, from the first ORG_KEYS key.
    // The profile reads no id it was not given (it stays pure Dart for the release gate); the organisation code
    // derives it — OrgKeyPins.ofProfile.
    final legacy = ServerProfile.fromDefines({...org, ServerProfileKeys.orgId: ''});
    expect(legacy.orgId, isNull);
    expect(OrgKeyPins.ofProfile(legacy)!.orgId, orgIdOf(legacy.orgKeys.first));
    expect(OrgKeyPins.ofProfile(legacy)!.orgId, OrgKeyPins.ofProfile(ServerProfile.fromDefines(org))!.orgId);
    // …but a profile that revokes keys must pin ORG_ID.
    expect(
        () => ServerProfile.fromDefines({
              ...org,
              ServerProfileKeys.orgId: '',
              ServerProfileKeys.orgKeys: org[ServerProfileKeys.orgReserveKeys]!,
              ServerProfileKeys.orgReserveKeys: '',
              ServerProfileKeys.orgRevokedKeys: org[ServerProfileKeys.orgKeys]!,
            }),
        throwsFormatException);
    expect(() => ServerProfile.fromDefines({...org, ServerProfileKeys.orgId: base64Encode(List.filled(31, 1))}), throwsFormatException);
    // The next build drops the first key and pins it revoked: the organisation stays the same.
    final first = org[ServerProfileKeys.orgKeys]!;
    final next = ServerProfile.fromDefines({
      ...org,
      ServerProfileKeys.orgKeys: org[ServerProfileKeys.orgReserveKeys]!,
      ServerProfileKeys.orgReserveKeys: '',
      ServerProfileKeys.orgRevokedKeys: first,
    });
    expect(next.orgId, ServerProfile.fromDefines(org).orgId);
    expect(next.orgRevokedKeys.single, base64Decode(first));
  });

  test('R-02: a revoked key that is also active, reserve or recovery is refused', () {
    final org = _file('orgdev');
    for (final key in [ServerProfileKeys.orgKeys, ServerProfileKeys.orgReserveKeys, ServerProfileKeys.orgRecoveryKey]) {
      expect(() => ServerProfile.fromDefines({...org, ServerProfileKeys.orgRevokedKeys: org[key]!}), throwsFormatException,
          reason: key);
    }
  });

  test('R-02: a public profile with ORG_ID or ORG_REVOKED_KEYS has a release problem', () {
    final prod = _file('prod');
    final org = _file('orgdev');
    expect(ServerProfile.fromDefines({...prod, ServerProfileKeys.orgId: org[ServerProfileKeys.orgId]!}).releaseProblems('ios'), isNotEmpty);
    expect(ServerProfile.fromDefines({...prod, ServerProfileKeys.orgRevokedKeys: org[ServerProfileKeys.orgKeys]!}).releaseProblems('ios'),
        isNotEmpty);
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
      (ServerProfileKeys.termsUrl, 'TERMS_URL'),
      (ServerProfileKeys.termsVersion, 'TERMS_VERSION'),
      (ServerProfileKeys.privacyUrl, 'PRIVACY_URL'),
      (ServerProfileKeys.supportEmail, 'SUPPORT_EMAIL'),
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
    for (final bad in ['kennt', 'kennt@calidalab', 'a b@c.d', 'http://x@y.z/']) {
      expect(
        ServerProfile.fromDefines({...prod, ServerProfileKeys.supportEmail: bad})
            .releaseProblems('ios')
            .any((p) => p.contains('SUPPORT_EMAIL')),
        isTrue,
        reason: bad,
      );
    }
    expect(
      ServerProfile.fromDefines({...prod, ServerProfileKeys.termsUrl: 'http://snowchat.calidalab.ai/terms/'})
          .releaseProblems('ios')
          .any((p) => p.contains('TERMS_URL')),
      isTrue,
    );
  });

  test('organisation keys need their recovery key; reserve keys need active keys', () {
    final prod = _file('prod');
    final org = _file('orgdev');
    final noRecovery = ServerProfile.fromDefines({
      ...prod,
      ServerProfileKeys.orgId: org[ServerProfileKeys.orgId]!,
      ServerProfileKeys.orgKeys: org[ServerProfileKeys.orgKeys]!,
    });
    expect(noRecovery.releaseProblems('ios').any((p) => p.contains('ORG_RECOVERY_KEY')), isTrue);
    final reserveOnly = ServerProfile.fromDefines({
      ...prod,
      ServerProfileKeys.orgReserveKeys: org[ServerProfileKeys.orgReserveKeys]!,
    });
    expect(reserveOnly.releaseProblems('ios'), isNotEmpty);
  });

  test('F-15: the active, reserve and recovery organisation keys all differ', () {
    bool complains(Map<String, String> profile) =>
        ServerProfile.fromDefines(profile).releaseProblems('ios').any((p) => p.contains('must all differ'));
    final customer = _customer();
    expect(ServerProfile.fromDefines(customer).releaseProblems('ios'), isEmpty);
    for (final (define, value) in [
      (ServerProfileKeys.orgReserveKeys, customer[ServerProfileKeys.orgKeys]!),
      (ServerProfileKeys.orgRecoveryKey, customer[ServerProfileKeys.orgKeys]!),
      (ServerProfileKeys.orgRecoveryKey, _key(4)),
      (ServerProfileKeys.orgReserveKeys, '${_key(3)},${_key(3)}'),
    ]) {
      expect(complains({...customer, define: value}), isTrue, reason: define);
    }
  });

  test('F-15: a release pins no key of a development profile, in any role', () {
    final development = [for (final name in ['dev', 'orgdev']) ServerProfile.fromDefines(_file(name))];
    List<String> problems(Map<String, String> profile) => ServerProfile.fromDefines(profile).sharedKeyProblems(development);
    expect(problems(_file('prod')), isEmpty);
    expect(problems(_customer()), isEmpty);
    final org = _file('orgdev');
    for (final define in [
      ServerProfileKeys.gv2ServerPublicParams,
      ServerProfileKeys.gv2HeadPublicKey,
      ServerProfileKeys.sealedServerKeys,
      ServerProfileKeys.orgKeys,
      ServerProfileKeys.orgReserveKeys,
      ServerProfileKeys.orgRecoveryKey,
    ]) {
      expect(problems({..._customer(), define: org[define]!}).single, startsWith(define));
    }
    // One of several, and a development key in another role than its own.
    expect(problems({..._customer(), ServerProfileKeys.sealedServerKeys: '${_key(9)},${org[ServerProfileKeys.sealedServerKeys]}'}), hasLength(1));
    expect(problems({..._customer(), ServerProfileKeys.orgReserveKeys: org[ServerProfileKeys.orgKeys]!}), hasLength(1));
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

  test('the release gate runs with no packages (tool/require_release_profile.dart): the profile code stays pure Dart', () async {
    // 2026-12-11: an import of a file that uses a package (SHA-256 for the organisation id) broke both release
    // scripts — the gate did not compile with the empty package config it runs with.
    for (final platform in ['android', 'ios']) {
      final run = await Process.run('dart', [
        '--packages=tool/no_packages.json',
        'tool/require_release_profile.dart',
        'profiles/prod.json',
        platform,
      ]);
      expect(run.stderr, isNot(contains('Error:')), reason: '$platform: the gate compiles');
      expect(run.exitCode, 0, reason: '$platform: ${run.stdout}${run.stderr}');
    }
    // F-15: the gate itself compares with the development profiles.
    final dir = Directory.systemTemp.createTempSync('snowchat-profile-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final file = File('${dir.path}/acme.json')
      ..writeAsStringSync(jsonEncode({..._customer(), ServerProfileKeys.orgReserveKeys: _file('orgdev')[ServerProfileKeys.orgReserveKeys]!}));
    final refused = await Process.run('dart', [
      '--packages=tool/no_packages.json',
      'tool/require_release_profile.dart',
      file.path,
      'ios',
    ]);
    expect(refused.exitCode, 1);
    expect(refused.stderr, contains('ORG_RESERVE_KEYS holds a key of a development profile'));
  }, timeout: const Timeout(Duration(minutes: 2)));
}
