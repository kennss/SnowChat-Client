/// @file        client_build.dart
/// @description The minimum-build gate, app side: every authenticated request and the socket
///              handshake carry this build's number; when the server answers that the build is
///              too old (426 CLIENT_UPGRADE_REQUIRED, or the socket error of the same name), the
///              app records it and shows the update screen. Tokens, keys and chats are kept, so
///              the updated app carries on where this one stopped.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-11-30
/// @lastUpdated 2026-12-09 (the release page and the APK certificate come from the server profile — per platform,
///              stage 3-1). Earlier 2026-12-01 (SC-49 §3.6: the download page comes from the release build (RELEASE_PAGE_URL), not the
///              server address; APK_CERT_SHA256 for Android; a release build without them does not start).
///              Earlier 2026-11-30
///
/// @functions
///  - clientUpgradeRequired: the minimum build the server asked for (0 = not stated), or null
///  - reportUpgradeRequired(minBuild): record a refusal (first one wins)
///  - upgradeRequiredMinBuild(response): the minimum build from a 426 answer, or null
///  - isSocketUpgradeRequired(error): whether a socket connect error is the build refusal
///  - ClientBuildInterceptor: adds X-SnowChat-Build to requests; records 426 answers
///  - downloadPageUri(): the release page set at build time (RELEASE_PAGE_URL), or null
///  - assertReleaseDownloadInfo(): a release build without it (or, Android, the cert fingerprint) does not start
///
/// Notes:
///  - Server side: server/src/utils/clientBuild.ts (MIN_CLIENT_BUILD). Design:
///    Documentation/TO-DO/2026-11-30-min-client-build-gate-design.md
///  - Only the authenticated clients use the interceptor (ApiClient and the refresh Dio). The
///    login-free group protocol v2 client (gv2_transport.dart) never sends the build: those
///    requests hide their sender, and a build number would split their anonymity set.
library;

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';

import '../../utils/version.dart';
import '../config/server_profile.dart';

const String kClientBuildHeader = 'X-SnowChat-Build';
const String kUpgradeRequiredCode = 'CLIENT_UPGRADE_REQUIRED';

/// Non-null once the server refused this build: the minimum build it named,
/// or 0 when the refusal did not say (the socket error carries no number).
/// Never cleared while the process runs — only a newer build fixes it.
final ValueNotifier<int?> clientUpgradeRequired = ValueNotifier<int?>(null);

void reportUpgradeRequired(int minBuild) {
  if (clientUpgradeRequired.value != null) return;
  debugPrint('[ClientBuild] server requires build $minBuild or later');
  clientUpgradeRequired.value = minBuild;
}

@visibleForTesting
void resetUpgradeRequiredForTest() => clientUpgradeRequired.value = null;

/// The minimum build from a 426 CLIENT_UPGRADE_REQUIRED answer; null for any
/// other response.
int? upgradeRequiredMinBuild(Response<dynamic>? response) {
  if (response == null || response.statusCode != 426) return null;
  final data = response.data;
  if (data is! Map) return null;
  final error = data['error'];
  if (error is! Map || error['code'] != kUpgradeRequiredCode) return null;
  final min = error['minBuild'];
  if (min is int && min > 0) return min;
  return int.tryParse('$min') ?? 0;
}

bool isSocketUpgradeRequired(Object? error) =>
    (error?.toString() ?? '').contains(kUpgradeRequiredCode);

/// Adds this build's number to every request and records a 426 refusal.
class ClientBuildInterceptor extends Interceptor {
  ClientBuildInterceptor({Future<int?> Function()? buildNumber})
      : _buildNumber = buildNumber ?? getAppBuildNumber;

  final Future<int?> Function() _buildNumber;

  @override
  Future<void> onRequest(
    RequestOptions options,
    RequestInterceptorHandler handler,
  ) async {
    final build = await _buildNumber();
    if (build != null) options.headers[kClientBuildHeader] = '$build';
    handler.next(options);
  }

  @override
  void onError(DioException err, ErrorInterceptorHandler handler) {
    final min = upgradeRequiredMinBuild(err.response);
    if (min != null) reportUpgradeRequired(min);
    handler.next(err);
  }
}

/// SC-49 (design 2026-11-30-audit-1130-fixes §3.6): where the update screen
/// sends the user — from the server profile (RELEASE_PAGE_URL_ANDROID /
/// RELEASE_PAGE_URL_IOS, stage 3-1), never derived from the server address (a
/// server could point the update at a page of its choosing). Android: the
/// releases page; iOS: the TestFlight / App Store page.
final String kReleasePageUrl = defaultTargetPlatform == TargetPlatform.iOS
    ? activeServerProfile.releasePageIos
    : activeServerProfile.releasePageAndroid;

/// SC-49: the SHA-256 of the APK signing certificate (the profile's
/// APK_CERT_SHA256), shown on Android's update screen — only an update signed
/// with the same key installs over this one.
final String kApkCertSha256 = activeServerProfile.apkCertSha256;

/// The release page, or null when this build has none (development builds).
Uri? downloadPageUri() {
  if (kReleasePageUrl.isEmpty) return null;
  final uri = Uri.tryParse(kReleasePageUrl);
  return uri != null && uri.scheme == 'https' && uri.host.isNotEmpty ? uri : null;
}

/// SC-49: a release build without its release page (or, on Android, its
/// certificate fingerprint) must not start — it would show a dead-end update
/// screen one day. The release scripts refuse to build without them; this
/// catches an iOS archive made from Xcode after a config-only run without them.
void assertReleaseDownloadInfo({required bool isAndroid}) {
  if (!kReleaseMode) return;
  if (downloadPageUri() == null) {
    throw StateError('Release build without RELEASE_PAGE_URL (https) — refusing to start');
  }
  if (isAndroid && !RegExp(r'^[0-9A-Fa-f:]{64,95}$').hasMatch(kApkCertSha256)) {
    throw StateError('Android release build without APK_CERT_SHA256 — refusing to start');
  }
}
