/// @file        server_profile.dart
/// @description The server this build talks to and the keys it trusts there — one profile per server (design
///              2026-12-08-enterprise-admin-hidden-communities §6.2, stage 3-1). A profile is a JSON file of
///              dart-defines (app/profiles/<name>.json, built in with --dart-define-from-file); a development build
///              with none is the "dev" profile. The API address, the link host, the group protocol v2 server keys,
///              the Sealed Sender keys and, for an organisation's server, the organisation keys all come from here.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-09
/// @lastUpdated 2026-12-23 (F-15, design 2026-12-23-closing-design §5: a release names each organisation key once and
///              pins no key of a development profile — sharedKeyProblems). Earlier 2026-12-16 (the dev profile's TERMS_VERSION follows the terms text, 2026-12-16). Earlier 2026-12-15 (TERMS_URL, TERMS_VERSION, PRIVACY_URL, SUPPORT_EMAIL — the operator's terms, privacy notice and
///              contact the app shows and asks agreement to; required in a release profile — design
///              2026-12-15-app-review-1028 §4.3-4.4). Earlier 2026-12-11 (pure Dart again — the release gate (tool/require_release_profile.dart) runs with no packages: the id of a profile from before R-02 is derived in OrgKeyPins.ofProfile, not here; compatibility: a profile without ORG_ID derives it from its first ORG_KEYS key, as before R-02, while it
///              revokes nothing. Earlier same day: R-02 — design 2026-12-10-r02-r03-org-key-state-proofs: ORG_ID pins the organisation id, so a
///              build may drop the first key; ORG_REVOKED_KEYS — keys this build never trusts, whatever a statement or
///              a stored state says). Earlier 2026-12-09 (ORG_UNPROVEN_POLICY — warn | block, organisation builds,
///              design 2026-12-08 §6.4). Earlier 2026-12-09
///
/// @functions
///  - ServerProfileKeys: the define names a profile is made of
///  - ServerProfile: a parsed profile (fromDefines), its checks (releaseProblems; sharedKeyProblems against the
///    development profiles)
///  - ServerProfile.dev: the built-in development profile
///  - activeServerProfile: the profile of this build
///
/// Notes:
///  - Pure Dart (no Flutter, no packages): the release gate (tool/require_release_profile.dart) imports it with
///    no package config and checks a profile file before a release is built.
///  - Only the "dev" profile has built-in values: a release profile missing a key does not fall back to dev keys —
///    it has none, and the release gate refuses it.
///  - dev keys are public by construction: the development server derives its group, Sealed Sender and
///    organisation keys from fixed labels (server/src/services/ZkServerKeys.ts, SenderCertificateService.ts,
///    org/orgConfig.ts) and refuses them in production.
///  - SERVER_URL empty = a server on this machine (the simulator's localhost, the emulator's 10.0.2.2, or
///    DEV_SERVER_URL for a physical device) at DEV_SERVER_PORT.
library;

import 'dart:convert';
import 'dart:typed_data';

/// Stage 4 (§6.4): an organisation build's answer to an account its organisation has not confirmed.
enum OrgUnprovenPolicy {
  /// Shown with a warning; an invite from it asks before it is accepted.
  warn,

  /// Nothing of it reaches this user: messages, requests, invites and calls are dropped.
  block,
}

/// The dart-define names of a profile (the keys of app/profiles/<name>.json).
abstract final class ServerProfileKeys {
  static const String name = 'SERVER_PROFILE';
  static const String serverUrl = 'SERVER_URL';
  static const String devServerPort = 'DEV_SERVER_PORT';
  static const String linkHost = 'LINK_HOST';
  static const String gv2ServerPublicParams = 'GV2_SERVER_PUBLIC_PARAMS';
  static const String gv2HeadPublicKey = 'GV2_HEAD_PUBLIC_KEY';
  static const String sealedServerKeys = 'SEALED_SERVER_KEYS';
  static const String orgId = 'ORG_ID';
  static const String orgKeys = 'ORG_KEYS';
  static const String orgReserveKeys = 'ORG_RESERVE_KEYS';
  static const String orgRevokedKeys = 'ORG_REVOKED_KEYS';
  static const String orgRecoveryKey = 'ORG_RECOVERY_KEY';
  static const String orgUnprovenPolicy = 'ORG_UNPROVEN_POLICY';
  static const String releasePageAndroid = 'RELEASE_PAGE_URL_ANDROID';
  static const String releasePageIos = 'RELEASE_PAGE_URL_IOS';
  static const String apkCertSha256 = 'APK_CERT_SHA256';
  static const String termsUrl = 'TERMS_URL';
  static const String termsVersion = 'TERMS_VERSION';
  static const String privacyUrl = 'PRIVACY_URL';
  static const String supportEmail = 'SUPPORT_EMAIL';

  static const List<String> all = [
    name,
    serverUrl,
    devServerPort,
    linkHost,
    gv2ServerPublicParams,
    gv2HeadPublicKey,
    sealedServerKeys,
    orgId,
    orgKeys,
    orgReserveKeys,
    orgRevokedKeys,
    orgRecoveryKey,
    orgUnprovenPolicy,
    releasePageAndroid,
    releasePageIos,
    apkCertSha256,
    termsUrl,
    termsVersion,
    privacyUrl,
    supportEmail,
  ];
}

/// A server profile.
class ServerProfile {
  final String name;

  /// https://<host> of the server (no path, no trailing slash); empty for a server on this machine.
  final String serverUrl;

  /// The port of a server on this machine (serverUrl empty).
  final int devServerPort;

  /// The host of the https links this app shares and opens (…/u/<snowId>, …/join#<link>).
  final String linkHost;

  /// Group protocol v2: the zkgroup server public params and the log head key; null when not pinned.
  final Uint8List? gv2ServerPublicParams;
  final Uint8List? gv2HeadPublicKey;

  /// The Ed25519 keys that may sign sender and name certificates.
  final List<Uint8List> sealedServerKeys;

  /// The organisation (design §6.8, R-02): its id as the profile pins it (ORG_ID) — null on a public server, and in
  /// a profile from before R-02, whose id is derived from its first key where the organisation code reads it
  /// (OrgKeyPins.ofProfile; this file stays pure Dart for the release gate) — active keys, keys pinned in advance
  /// for a planned rotation, keys this build pins as revoked (never trusted, whatever a statement or a stored state
  /// says), and the recovery key that only revokes. Empty / null on a public server.
  final Uint8List? orgId;
  final List<Uint8List> orgKeys;
  final List<Uint8List> orgReserveKeys;
  final List<Uint8List> orgRevokedKeys;
  final Uint8List? orgRecoveryKey;

  /// Stage 4 (design 2026-12-08 §6.4): what an organisation build does with an account its organisation has not
  /// confirmed — warn (the default) or block. MDM may only make it stricter (§6.10).
  final OrgUnprovenPolicy orgUnprovenPolicy;

  /// Where the update screen sends the user, per platform, and the APK signing certificate (SC-49).
  final String releasePageAndroid;
  final String releasePageIos;
  final String apkCertSha256;

  /// The server operator's Terms of Use page and its version (the app asks for agreement to this version, and again
  /// when it changes), the privacy notice page, and the address users reach the operator at (design
  /// 2026-12-15-app-review-1028 §4.3-4.4). Empty in a profile that does not set them; a release needs all four.
  final String termsUrl;
  final String termsVersion;
  final String privacyUrl;
  final String supportEmail;

  const ServerProfile._({
    required this.name,
    required this.serverUrl,
    required this.devServerPort,
    required this.linkHost,
    required this.gv2ServerPublicParams,
    required this.gv2HeadPublicKey,
    required this.sealedServerKeys,
    required this.orgId,
    required this.orgKeys,
    required this.orgReserveKeys,
    required this.orgRevokedKeys,
    required this.orgRecoveryKey,
    required this.orgUnprovenPolicy,
    required this.releasePageAndroid,
    required this.releasePageIos,
    required this.apkCertSha256,
    required this.termsUrl,
    required this.termsVersion,
    required this.privacyUrl,
    required this.supportEmail,
  });

  /// A server on this machine (development).
  bool get isLocal => serverUrl.isEmpty;

  /// An organisation's server: its keys are pinned in this build.
  bool get isOrganisation => orgKeys.isNotEmpty;

  /// The server's host (empty for a server on this machine).
  String get serverHost => isLocal ? '' : Uri.parse(serverUrl).host;

  /// The profile [defines] describe. Throws [FormatException] for a value that does not parse (a key that is
  /// not base64 of the right length, a port that is not a number) — a broken value is never taken as "none".
  factory ServerProfile.fromDefines(Map<String, String> defines) {
    String text(String key) => (defines[key] ?? '').trim();
    Uint8List? bytes(String key, {int? length}) {
      final value = text(key);
      return value.isEmpty ? null : _decode(value, key, length);
    }

    List<Uint8List> keyList(String key) {
      final value = text(key);
      if (value.isEmpty) return const [];
      return [for (final part in value.split(',')) _decode(part.trim(), key, 32)];
    }

    final orgKeys = keyList(ServerProfileKeys.orgKeys);
    final orgReserveKeys = keyList(ServerProfileKeys.orgReserveKeys);
    final orgRevokedKeys = keyList(ServerProfileKeys.orgRevokedKeys);
    final orgRecoveryKey = bytes(ServerProfileKeys.orgRecoveryKey, length: 32);
    final orgId = bytes(ServerProfileKeys.orgId, length: 32);
    // R-02: the organisation id is pinned (ORG_ID). Compatibility (2026-12-11): a profile from before R-02 has none —
    // its id is derived from its first ORG_KEYS key, the rule that build used, while the profile revokes nothing
    // (OrgKeyPins.ofProfile derives it: SHA-256 needs a package, and this file stays pure Dart for the release gate).
    // Dropping or revoking the first key changes the derivation, so a profile with ORG_REVOKED_KEYS must pin ORG_ID.
    if (orgKeys.isNotEmpty && orgId == null && orgRevokedKeys.isNotEmpty) {
      throw const FormatException('server profile: ORG_REVOKED_KEYS needs ORG_ID (the organisation id)');
    }
    String hexOf(Uint8List k) => k.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
    final trusted = {
      for (final k in [...orgKeys, ...orgReserveKeys, ?orgRecoveryKey]) hexOf(k),
    };
    if (orgRevokedKeys.any((k) => trusted.contains(hexOf(k)))) {
      throw const FormatException('server profile: a key in ORG_REVOKED_KEYS is also active, reserve or recovery');
    }

    final portText = text(ServerProfileKeys.devServerPort);
    final port = portText.isEmpty ? 3100 : int.tryParse(portText);
    if (port == null || port <= 0 || port > 65535) {
      throw const FormatException('server profile: DEV_SERVER_PORT is not a port');
    }
    return ServerProfile._(
      name: text(ServerProfileKeys.name),
      serverUrl: text(ServerProfileKeys.serverUrl),
      devServerPort: port,
      linkHost: text(ServerProfileKeys.linkHost),
      gv2ServerPublicParams: bytes(ServerProfileKeys.gv2ServerPublicParams),
      gv2HeadPublicKey: bytes(ServerProfileKeys.gv2HeadPublicKey, length: 32),
      sealedServerKeys: keyList(ServerProfileKeys.sealedServerKeys),
      orgId: orgId,
      orgKeys: orgKeys,
      orgReserveKeys: orgReserveKeys,
      orgRevokedKeys: orgRevokedKeys,
      orgRecoveryKey: orgRecoveryKey,
      orgUnprovenPolicy: switch (text(ServerProfileKeys.orgUnprovenPolicy)) {
        '' || 'warn' => OrgUnprovenPolicy.warn,
        'block' => OrgUnprovenPolicy.block,
        _ => throw const FormatException('server profile: ORG_UNPROVEN_POLICY is warn or block'),
      },
      releasePageAndroid: text(ServerProfileKeys.releasePageAndroid),
      releasePageIos: text(ServerProfileKeys.releasePageIos),
      apkCertSha256: text(ServerProfileKeys.apkCertSha256),
      termsUrl: text(ServerProfileKeys.termsUrl),
      termsVersion: text(ServerProfileKeys.termsVersion),
      privacyUrl: text(ServerProfileKeys.privacyUrl),
      supportEmail: text(ServerProfileKeys.supportEmail),
    );
  }

  static Uint8List _decode(String value, String key, int? length) {
    final Uint8List decoded;
    try {
      decoded = base64Decode(value);
    } on FormatException {
      throw FormatException('server profile: ${key} holds a value that is not base64');
    }
    if (decoded.isEmpty || (length != null && decoded.length != length)) {
      throw FormatException('server profile: ${key} holds a value of the wrong length');
    }
    return decoded;
  }

  /// What keeps this profile from being built as a release for [platform] ("android" or "ios"); empty when
  /// nothing does.
  List<String> releaseProblems(String platform) {
    final problems = <String>[];
    if (name.isEmpty || name == 'dev') problems.add('SERVER_PROFILE must name a release profile (not dev)');
    final url = Uri.tryParse(serverUrl);
    if (url == null ||
        url.scheme != 'https' ||
        url.host.isEmpty ||
        url.path.isNotEmpty ||
        url.hasQuery ||
        url.hasFragment ||
        url.hasPort) {
      problems.add('SERVER_URL must be https://<host> with nothing after the host');
    }
    if (linkHost.isEmpty || linkHost.contains('/') || linkHost.contains(':')) {
      problems.add('LINK_HOST must be a host name');
    }
    if (gv2ServerPublicParams == null || gv2HeadPublicKey == null) {
      problems.add('the group protocol v2 server keys (GV2_SERVER_PUBLIC_PARAMS, GV2_HEAD_PUBLIC_KEY) are not pinned');
    }
    if (sealedServerKeys.isEmpty) problems.add('no Sealed Sender server key is pinned (SEALED_SERVER_KEYS)');
    if (isOrganisation && orgRecoveryKey == null) {
      problems.add('an organisation profile needs its recovery key (ORG_RECOVERY_KEY)');
    }
    final orgTrusted = [...orgKeys, ...orgReserveKeys, ?orgRecoveryKey].map(base64Encode).toList();
    if (orgTrusted.toSet().length != orgTrusted.length) {
      problems.add('the active, reserve and recovery organisation keys must all differ '
          '(ORG_KEYS, ORG_RESERVE_KEYS, ORG_RECOVERY_KEY)');
    }
    if (!isOrganisation &&
        (orgReserveKeys.isNotEmpty || orgRevokedKeys.isNotEmpty || orgRecoveryKey != null || orgId != null)) {
      problems.add('ORG_ID, reserve, revoked or recovery organisation keys without ORG_KEYS');
    }
    if (!_httpsPage(termsUrl)) problems.add('TERMS_URL must be an https page (the Terms of Use)');
    if (termsVersion.isEmpty) problems.add('TERMS_VERSION must name the version of the Terms of Use');
    if (!_httpsPage(privacyUrl)) problems.add('PRIVACY_URL must be an https page (the privacy notice)');
    if (!isEmailAddress(supportEmail)) problems.add('SUPPORT_EMAIL must be an email address');
    switch (platform) {
      case 'android':
        if (!_httpsPage(releasePageAndroid)) problems.add('RELEASE_PAGE_URL_ANDROID must be an https page');
        if (!RegExp(r'^[0-9a-f]{64}$').hasMatch(apkCertSha256)) {
          problems.add('APK_CERT_SHA256 must be the 64 lowercase hex digits of the signing certificate');
        }
      case 'ios':
        if (!_httpsPage(releasePageIos)) problems.add('RELEASE_PAGE_URL_IOS must be an https page');
      default:
        problems.add('the platform must be android or ios');
    }
    return problems;
  }

  /// The keys this build would trust, by the define that pins them.
  Map<String, List<Uint8List>> get _trustedKeys => {
        ServerProfileKeys.gv2ServerPublicParams: [?gv2ServerPublicParams],
        ServerProfileKeys.gv2HeadPublicKey: [?gv2HeadPublicKey],
        ServerProfileKeys.sealedServerKeys: sealedServerKeys,
        ServerProfileKeys.orgKeys: orgKeys,
        ServerProfileKeys.orgReserveKeys: orgReserveKeys,
        ServerProfileKeys.orgRecoveryKey: [?orgRecoveryKey],
      };

  /// F-15: every define that pins a key one of the [development] profiles trusts, in whatever role. Anyone can derive
  /// those private keys from the source; a release holding one trusts everyone. Empty when none does.
  List<String> sharedKeyProblems(Iterable<ServerProfile> development) {
    final public = {
      for (final profile in development)
        for (final keys in profile._trustedKeys.values) ...keys.map(base64Encode),
    };
    return [
      for (final MapEntry(key: define, value: keys) in _trustedKeys.entries)
        if (keys.map(base64Encode).any(public.contains)) '$define holds a key of a development profile (its private key is public)',
    ];
  }

  /// A plain address: a local part of letters, digits and . _ % + -, one @, a host of dot-separated labels.
  static bool isEmailAddress(String value) =>
      RegExp(r'^[A-Za-z0-9._%+-]+@[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+$').hasMatch(value);

  static bool _httpsPage(String value) {
    final uri = Uri.tryParse(value);
    return uri != null && uri.scheme == 'https' && uri.host.isNotEmpty;
  }

  /// The development profile: a server on this machine with the keys it derives from public labels.
  static final ServerProfile dev = ServerProfile.fromDefines(devProfileDefines);
}

/// The defines of the development profile (app/profiles/dev.json holds the same — a test keeps them equal).
const Map<String, String> devProfileDefines = {
  ServerProfileKeys.name: 'dev',
  ServerProfileKeys.serverUrl: '',
  ServerProfileKeys.devServerPort: '3100',
  ServerProfileKeys.linkHost: 'snowchat.calidalab.ai',
  ServerProfileKeys.gv2ServerPublicParams:
      'AHqOHvPo1PQ4CfRFrLHSRXstXHmktMjdzBb+Fx46rm9s2AZapNLIFxakmIll3rCS2TslMASk'
      'lMfCpdt0YKf+/Coe+80O4hXL/WU1DFn6zN4WfHWuJV7EAjpqowFm4PrlS7C/cr5L95iE4JH8'
      'uqo+4ehhVjAeA5Or896X4S8YIpQvxowiM/bFse7njV4PDDVxj+cC6Y5BQOfH1Gl0VqIFsx5o'
      '6J1bcEzD8MRj8Ity1PefwL5C4I1L2dYw/uQ92ry3Q4QzwLq8UfOdq++5F3qgfGgnq8XXs2ar'
      'wiXHk+2/4nQCDICf6JNapV0ctpYWczHQvfMBWJr6CEFJSB2iLXAR4TdajLUc+Tq7/Ff5Xw2r'
      'd1MSUD4GOSVifK0Ifjm4RAP+V65WrFSnZegU1ryDNtKLerbVSAy/+C3bge2PuMfjUm4hYgKW'
      'KtqrRIczcGsg7+j2YrniC2ssrJOFN9+7ygiFB2u2iGYOcdOS4u1MGsXz3+YL3yslMWCkwJtZ'
      'VPkYDtt4YuyPeuIMnK0PrK/fyNSBMfdNcDrzix3LjtiMobpthCg12goDV/qf+As8CpP0C9lw'
      'WFKNhsMtqMSRDvOU0H1kdHlw0riIGebCmNByqT4fUhsAVNTGGQ4SruFpJvebxsXCfwS17lcs'
      'qV5zht04eAk1iz+TCIU2Mk2D6BcPePUwYJ50jrt3oyXr3GKevDn+vrCIsL3fY3GMaoVMJXTe'
      'sSxTMgS+x8K8BvFsyu9bwoCrtTh5WvKCUEyFLBBGHgLwtBz3MaQ5VtHep6sdV79I0+8WNVqD'
      'ZmuSBCQzKmrtHyfVPulHDuBUQaCZRqdalcIRQed0eCNfjblmt/sIXzPL44i70DlGvWLFj2dA'
      'ydK2WtpLQduTKDllny843AGqcfxWK301dg==',
  ServerProfileKeys.gv2HeadPublicKey: 'LNQcGtQNQPc+fxcA9ElutVLm41UWkZZP5+RqAg3n/0E=',
  ServerProfileKeys.sealedServerKeys: 'TdSsrbaIDU7iCrzvcA49YeYXX9wHRJLt7mNMuy3yJHc=',
  ServerProfileKeys.orgId: '',
  ServerProfileKeys.orgKeys: '',
  ServerProfileKeys.orgReserveKeys: '',
  ServerProfileKeys.orgRevokedKeys: '',
  ServerProfileKeys.orgRecoveryKey: '',
  ServerProfileKeys.orgUnprovenPolicy: '',
  ServerProfileKeys.releasePageAndroid: '',
  ServerProfileKeys.releasePageIos: '',
  ServerProfileKeys.apkCertSha256: '',
  ServerProfileKeys.termsUrl: 'https://snowchat.calidalab.ai/terms/',
  ServerProfileKeys.termsVersion: '2026-12-16',
  ServerProfileKeys.privacyUrl: 'https://snowchat.calidalab.ai/privacy/',
  ServerProfileKeys.supportEmail: 'kennt@calidalab.ai',
};

/// The defines this build was made with (a define is read only in a const expression, so one per key).
const Map<String, String> _builtDefines = {
  ServerProfileKeys.name: String.fromEnvironment(ServerProfileKeys.name, defaultValue: 'dev'),
  ServerProfileKeys.serverUrl: String.fromEnvironment(ServerProfileKeys.serverUrl),
  ServerProfileKeys.devServerPort: String.fromEnvironment(ServerProfileKeys.devServerPort),
  ServerProfileKeys.linkHost: String.fromEnvironment(ServerProfileKeys.linkHost),
  ServerProfileKeys.gv2ServerPublicParams: String.fromEnvironment(ServerProfileKeys.gv2ServerPublicParams),
  ServerProfileKeys.gv2HeadPublicKey: String.fromEnvironment(ServerProfileKeys.gv2HeadPublicKey),
  ServerProfileKeys.sealedServerKeys: String.fromEnvironment(ServerProfileKeys.sealedServerKeys),
  ServerProfileKeys.orgId: String.fromEnvironment(ServerProfileKeys.orgId),
  ServerProfileKeys.orgKeys: String.fromEnvironment(ServerProfileKeys.orgKeys),
  ServerProfileKeys.orgReserveKeys: String.fromEnvironment(ServerProfileKeys.orgReserveKeys),
  ServerProfileKeys.orgRevokedKeys: String.fromEnvironment(ServerProfileKeys.orgRevokedKeys),
  ServerProfileKeys.orgRecoveryKey: String.fromEnvironment(ServerProfileKeys.orgRecoveryKey),
  ServerProfileKeys.orgUnprovenPolicy: String.fromEnvironment(ServerProfileKeys.orgUnprovenPolicy),
  ServerProfileKeys.releasePageAndroid: String.fromEnvironment(ServerProfileKeys.releasePageAndroid),
  ServerProfileKeys.releasePageIos: String.fromEnvironment(ServerProfileKeys.releasePageIos),
  ServerProfileKeys.apkCertSha256: String.fromEnvironment(ServerProfileKeys.apkCertSha256),
  ServerProfileKeys.termsUrl: String.fromEnvironment(ServerProfileKeys.termsUrl),
  ServerProfileKeys.termsVersion: String.fromEnvironment(ServerProfileKeys.termsVersion),
  ServerProfileKeys.privacyUrl: String.fromEnvironment(ServerProfileKeys.privacyUrl),
  ServerProfileKeys.supportEmail: String.fromEnvironment(ServerProfileKeys.supportEmail),
};

/// The profile of this build: the dev profile's built-in values fill what a dev build was not given; any other
/// profile is exactly what its file holds.
final ServerProfile activeServerProfile = ServerProfile.fromDefines({
  for (final key in ServerProfileKeys.all)
    key: _builtDefines[ServerProfileKeys.name] == 'dev' && (_builtDefines[key] ?? '').isEmpty
        ? devProfileDefines[key]!
        : _builtDefines[key]!,
});
