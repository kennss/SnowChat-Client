/// @file        require_release_profile.dart
/// @description Release gate (stage 3-1): exits 1 unless a server profile file can be built as a release for a
///              platform — a release profile (not dev) with an https server, a link host, the group protocol v2
///              server keys, a Sealed Sender key, the organisation recovery key when the profile pins organisation
///              keys, and the platform's update page (Android: and the APK certificate). Run by
///              scripts/build_release.sh and scripts/build_release_ios.sh before they build. Pure Dart (no Flutter,
///              no packages) — run with the empty package config next to it, so that no dependency's build hook runs:
///                dart --packages=tool/no_packages.json \
///                  tool/require_release_profile.dart profiles/prod.json android
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-09
/// @lastUpdated 2026-12-09 (replaces require_server_keys.dart: the keys and the rest of a release come from the
///              server profile)
///
/// @functions
///  - main(args): check args[0] (a profile file) for args[1] (android | ios), exit 1 on any problem
library;

import 'dart:convert';
import 'dart:io';

// A relative import of a pure Dart file: run with no package config, so no dependency build hook runs.
import '../lib/core/config/server_profile.dart';

void main(List<String> args) {
  if (args.length != 2) {
    stderr.writeln('usage: require_release_profile.dart <profile.json> <android|ios>');
    exit(2);
  }
  final file = File(args[0]);
  final ServerProfile profile;
  try {
    final raw = jsonDecode(file.readAsStringSync());
    if (raw is! Map) throw const FormatException('not a JSON object');
    final defines = <String, String>{};
    for (final entry in raw.entries) {
      if (entry.key is! String || entry.value is! String) {
        throw const FormatException('every value must be a string (a dart-define)');
      }
      if (!ServerProfileKeys.all.contains(entry.key)) {
        throw FormatException('unknown key ${entry.key}');
      }
      defines[entry.key as String] = entry.value as String;
    }
    profile = ServerProfile.fromDefines(defines);
  } on Object catch (e) {
    stderr.writeln('[require_release_profile] ${args[0]}: $e');
    exit(1);
  }
  final problems = profile.releaseProblems(args[1]);
  if (problems.isNotEmpty) {
    for (final p in problems) {
      stderr.writeln('[require_release_profile] ${profile.name}: $p');
    }
    exit(1);
  }
  stdout.writeln('[require_release_profile] ${profile.name} can be released for ${args[1]}'
      '${profile.isOrganisation ? ' (organisation keys pinned)' : ''}');
}
