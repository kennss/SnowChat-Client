/// @file        version.dart
/// @description The app's build number (pubspec `+N`) for the server and for display. Release
///              scripts pass it as `--dart-define=APP_BUILD=N`; without it (a development
///              `flutter run`) the platform build number is used as is.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-05-02
/// @lastUpdated 2026-11-30 (the build number comes from APP_BUILD; the split-per-abi prefix stripping
///              (`n >= 1000 ? n % 1000 : n`) is gone — since build 1000 it cut the build itself,
///              so 1008 was reported and shown as 8; header translated to English). Earlier
///              2026-05-03 (appDisplayVersionProvider for the settings screen)
///
/// @functions
///  - resolveAppBuild(definedBuild, rawBuildNumber): the build number from the define or the platform value
///  - getAppBuildNumber(): this build's number (e.g. 1009), cached; null when unknown
///  - getAppVersionForServer(): the build number as a string for request bodies; null = omit the field
///  - appDisplayVersionProvider: "1.0.0+1009" for the settings screen
///
/// Notes:
///  - Android release APKs are split per ABI and their versionCode carries an ABI prefix
///    (arm64 = 2 × 1000 + build: 1008 → 3008), which cannot be undone once the build itself
///    passes 1000. The release scripts (scripts/build_release.sh, scripts/build_release_ios.sh)
///    therefore pass the pubspec build number as APP_BUILD. A development run is not split, so its
///    platform build number is already the pubspec one.
library;

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:package_info_plus/package_info_plus.dart';

/// The pubspec build number baked in by the release scripts; 0 when absent.
const int _kDefinedBuild = int.fromEnvironment('APP_BUILD');

/// [definedBuild] wins when positive; otherwise [rawBuildNumber] (the
/// platform's build number) when it is a positive integer; else null.
@visibleForTesting
int? resolveAppBuild({required int definedBuild, required String rawBuildNumber}) {
  if (definedBuild > 0) return definedBuild;
  final raw = int.tryParse(rawBuildNumber.trim());
  return (raw != null && raw > 0) ? raw : null;
}

Future<int?>? _buildFuture;

/// This build's number, read once per process.
Future<int?> getAppBuildNumber() => _buildFuture ??= _loadBuildNumber();

Future<int?> _loadBuildNumber() async {
  if (_kDefinedBuild > 0) return _kDefinedBuild;
  try {
    final info = await PackageInfo.fromPlatform();
    return resolveAppBuild(definedBuild: 0, rawBuildNumber: info.buildNumber);
  } catch (e) {
    debugPrint('[version] build number unavailable: ${e.runtimeType}');
    return null;
  }
}

/// The build number for request bodies (login, push token): "1009".
Future<String?> getAppVersionForServer() async {
  final bn = await getAppBuildNumber();
  return bn?.toString();
}

/// "1.0.0+1009" for the settings screen; "unknown" when it cannot be read.
final appDisplayVersionProvider = FutureProvider<String>((ref) async {
  try {
    final info = await PackageInfo.fromPlatform();
    final build = await getAppBuildNumber();
    return '${info.version}+${build ?? info.buildNumber}';
  } catch (e) {
    debugPrint('[version] display version unavailable: ${e.runtimeType}');
    return 'unknown';
  }
});
