/// @file        deeplink_handler.dart
/// @description Handles SnowChat deeplinks (Phase 1 — custom URL scheme). One
///              first-contact form is routed:
///                - snowchat://join/<link>    → /join?l=<link> (a community request
///                  link — design 2026-12-08 §3.5; also https://…/join#<link>)
///                - snowchat://user/<id>      → /add-friend?id=<id> (friend first
///                  contact — A shares their OWN id via QR/link; B taps/scans and
///                  lands on the add-friend confirm pre-filled with that id).
///              (Community invite links — snowchat://invite/<code> — went with the
///              server's communities on 2026-12-08; a community's request link is
///              snowchat://join/, design 2026-12-08 §3.5, stage 2-4b.)
///              Phase 2 will replace the custom scheme with Universal Link /
///              App Link on https://snowchat.calidalab.ai/u/... (AASA +
///              assetlinks.json hosting + web fallback for not-yet-installed
///              users). Both phases route to the same internal GoRoutes.
///
///              Why a singleton: app_links is process-wide and its launch link
///              can arrive before any ProviderScope exists; the navigation
///              queue holds it until the current scope binds and the app is
///              set up and unlocked (pending_navigation.dart).
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-04-26
/// @lastUpdated 2026-12-09 (the https link host comes from the server profile — stage 3-1). Earlier 2026-12-09 (a link tapped again opens again: no per-process set of links already
///              taken — app_links hands on each delivery of the system once per engine, so the set only
///              dropped the user's second tap; the one real re-delivery, a re-created Android Activity
///              re-reading its last link intent, starts a new engine the set never covered and is
///              stopped in MainActivity.onCreate). Earlier 2026-12-08 (community request links: snowchat://join/<link> and https://snowchat.calidalab.ai/join#<link> open /join after a strict check — joinPathFor; no community invite links: snowchat://invite/ and /invite/ open nothing — communities left the server). Earlier 2026-12-06 (SC-60: an invite link becomes a route only when its code is an invite code —
///              12 hex characters (normalizeInviteCode), encoded into the route; a decoded segment
///              carrying "../" or "?" opened other screens with chosen arguments. A user link needs a
///              canonical snowId (IdentityBindingV1.isValidSnowId)). Earlier 2026-12-01 (SC-37: started once per process from main(), never from a build — it
///              re-read the launch link on every rebuild, so each token refresh opened /add-friend
///              again; links arrive from the app_links stream only (it carries the launch link
///              once); a link already delivered in this process is not taken again; every link
///              goes to the navigation queue (PendingNavigation), which opens it only once the app
///              is set up and unlocked). Earlier 2026-11-10 (B-2: user deeplinks forward the inviter account key ?k=). Earlier 2026-08-05 (route snowchat://user/<id> first-contact deeplinks in
///              addition to community invites; pending model generalised to an
///              internal path)
///
/// @functions
///  - addFriendDeeplinkPath(): /add-friend route incl. optional inviter account key (B-2)
///  - joinPathFor(): the /join route of a community request link (QR, paste, deep link)
///  - DeeplinkHandler.start(): once per process (main.dart) — listens to the app_links stream
///    (the launch link included) and hands each SnowChat link's internal path to the
///    navigation queue (PendingNavigation.submitExternal, push).

library;

import 'dart:async';

import 'package:app_links/app_links.dart';
import 'package:flutter/foundation.dart';

import '../core/config/server_profile.dart';
import '../core/crypto/identity_binding.dart';
import '../core/group_v2/gv2_roster_link.dart' show gv2RosterLinkFromText;
import 'pending_navigation.dart';

/// Internal /add-friend route for a first-contact deeplink. B-2: forwards the
/// inviter's optional account public key ([accountKeyHex], `?k=`), which
/// AddFriendScreen derive-checks and pins on send.
String addFriendDeeplinkPath(String id, String? accountKeyHex) {
  final k = (accountKeyHex != null && accountKeyHex.isNotEmpty)
      ? '&k=${Uri.encodeComponent(accountKeyHex)}'
      : '';
  return '/add-friend?id=${Uri.encodeComponent(id)}$k';
}

/// The /join route for a community request link in [raw]: snowchat://join/<text>,
/// https://<link host>/join#<text> (the link host of the server profile; the value in the fragment, which
/// never reaches a server) or the bare text — each only when the text is
/// exactly one link (gv2RosterLinkFromText). Null otherwise.
String? joinPathFor(String raw) {
  final httpsJoin = 'https://${activeServerProfile.linkHost}/join#';
  final s = raw.trim();
  String? text;
  if (s.startsWith('snowchat://join/')) {
    text = s.substring('snowchat://join/'.length);
  } else if (s.startsWith(httpsJoin)) {
    text = s.substring(httpsJoin.length);
  } else {
    text = s;
  }
  if (gv2RosterLinkFromText(text) == null) return null;
  return '/join?l=$text';
}

class DeeplinkHandler {
  DeeplinkHandler._();
  static final DeeplinkHandler instance = DeeplinkHandler._();

  final AppLinks _appLinks = AppLinks();
  StreamSubscription<Uri>? _sub;

  /// Start listening, once per process. The stream carries the launch link
  /// once on the first listen and every later link; getInitialLink is not
  /// read as well, so the launch link arrives once. Each later delivery is a
  /// link the system handed over again — a user tapping the same link twice
  /// opens it twice. A re-created Android Activity would re-read its last link
  /// intent in a new engine; MainActivity.onCreate drops that link.
  void start() {
    _sub ??= _appLinks.uriLinkStream.listen(
      _handleUri,
      onError: (Object e) =>
          debugPrint('[Deeplink] stream error: ${e.runtimeType}'),
    );
  }

  void _handleUri(Uri uri) {
    final path = _extractInternalPath(uri);
    if (path == null) {
      debugPrint('[Deeplink] not a SnowChat deeplink — ignored');
      return;
    }
    // No link content in the log: it names an account.
    debugPrint('[Deeplink] queued for navigation');
    PendingNavigation.submitExternal(
        PendingNavItem(path: path, mode: PendingNavMode.push));
  }

  /// Maps a SnowChat deeplink URI to its internal GoRouter path, or null if it
  /// is not a recognised form. Accepts, in Phase 1 (custom scheme) and Phase 2
  /// (Universal Link) shapes:
  ///  - snowchat://user/<id>                           → /add-friend?id=<id>
  ///  - https://<link host>/u/<id>                   → /add-friend?id=<id>
  @visibleForTesting
  String? internalPathFor(Uri uri) => _extractInternalPath(uri);

  ///
  /// SC-60: the token is a decoded path segment ("..%2F" is "../", "%3F" is
  /// "?"), so it never goes into a route as it is: a user id must be a
  /// canonical snowId — anything else is no SnowChat link.
  String? _extractInternalPath(Uri uri) {
    // A community request link (design 2026-12-08 §3.5).
    if ((uri.scheme == 'snowchat' && uri.host == 'join') ||
        (uri.scheme == 'https' &&
            uri.host == activeServerProfile.linkHost &&
            uri.path == '/join')) {
      return joinPathFor(uri.toString());
    }
    final id = _extractSegment(uri, snowchatHost: 'user', httpsSeg: 'u');
    if (id != null) {
      if (!IdentityBindingV1.isValidSnowId(id)) return null;
      // B-2: forward the inviter's account key (`?k=`) when present.
      return addFriendDeeplinkPath(id, uri.queryParameters['k']);
    }
    return null;
  }

  /// Pulls the trailing token for one deeplink family. [snowchatHost] is the
  /// host in the custom scheme (snowchat://<host>/<token>); [httpsSeg] is the
  /// first path segment in the Universal Link (https://.../<httpsSeg>/<token>).
  String? _extractSegment(
    Uri uri, {
    required String snowchatHost,
    required String httpsSeg,
  }) {
    if (uri.scheme == 'snowchat' && uri.host == snowchatHost) {
      // iOS sometimes yields pathSegments=[token], sometimes path='/token'.
      if (uri.pathSegments.isNotEmpty) return uri.pathSegments.last;
      final cleaned = uri.path.replaceFirst(RegExp(r'^/'), '');
      return cleaned.isEmpty ? null : cleaned;
    }
    if (uri.scheme == 'https' &&
        uri.host == activeServerProfile.linkHost &&
        uri.pathSegments.length >= 2 &&
        uri.pathSegments.first == httpsSeg) {
      return uri.pathSegments[1];
    }
    return null;
  }

  /// Feed a link as if app_links delivered it (widget tests).
  @visibleForTesting
  void handleForTest(Uri uri) => _handleUri(uri);
}
