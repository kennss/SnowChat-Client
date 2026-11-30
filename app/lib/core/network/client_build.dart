/// @file        client_build.dart
/// @description The minimum-build gate, app side: every authenticated request and the socket
///              handshake carry this build's number; when the server answers that the build is
///              too old (426 CLIENT_UPGRADE_REQUIRED, or the socket error of the same name), the
///              app records it and shows the update screen. Tokens, keys and chats are kept, so
///              the updated app carries on where this one stopped.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-11-30
/// @lastUpdated 2026-11-30
///
/// @functions
///  - clientUpgradeRequired: the minimum build the server asked for (0 = not stated), or null
///  - reportUpgradeRequired(minBuild): record a refusal (first one wins)
///  - upgradeRequiredMinBuild(response): the minimum build from a 426 answer, or null
///  - isSocketUpgradeRequired(error): whether a socket connect error is the build refusal
///  - ClientBuildInterceptor: adds X-SnowChat-Build to requests; records 426 answers
///  - downloadPageUri(): where the update screen sends the user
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
import 'api_endpoints.dart';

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

/// The download section of the website of the server this build talks to.
Uri downloadPageUri() =>
    Uri.parse(ApiEndpoints.getSocketUrl()).replace(path: '/', fragment: 'download');
