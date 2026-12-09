/// @file        deeplink_paths_test.dart
/// @description SC-60: a SnowChat link becomes an internal route only when its token is what it
///              claims to be — a canonical snowId (/add-friend) — so a decoded "../" or "?" in a link
///              can no longer open other screens with chosen arguments (e.g. a safety-number screen
///              under a chosen name). Community invite links (snowchat://invite/) open nothing since
///              the server's communities went (2026-12-08).
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-06
/// @lastUpdated 2026-12-08 (community request links open /join only as exactly one link — joinPathFor; community invite links open nothing — the invite code and its route are gone)
///
/// @functions
///  - main(): DeeplinkHandler.internalPathFor, joinPathFor, the link text form
///  - _link(): a well-formed request link
library;

import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:snowchat/app/deeplink_handler.dart';
import 'package:snowchat/core/group_v2/gv2_keys.dart';
import 'package:snowchat/core/group_v2/gv2_roster_link.dart';

/// A well-formed community request link (its content does not matter here).
Uint8List _link() => gv2CreateRosterLink(
      header: Gv2RosterLinkHeader(
        linkId: Uint8List(12)..[0] = 7,
        expiresAtMs: 1800000000000,
        mode: Gv2LinkMode.automatic,
        adminAccountIds: [Uint8List(16)..[0] = 1],
      ),
      groupId: Uint8List(32),
      linkKey: Uint8List(32),
      linkEpoch: 5,
      signer: Gv2SigningKey.fromSeed(Uint8List(32)..[0] = 9),
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final handler = DeeplinkHandler.instance;
  String? pathOf(String link) => handler.internalPathFor(Uri.parse(link));

  const snowId = 'snow0123456789abcdef0123456789abcdef';

  group('SC-60: deeplinks', () {
    test('a community invite link of the server communities opens nothing', () {
      for (final link in [
        'snowchat://invite/b8b18145f3f4',
        'https://snowchat.calidalab.ai/invite/B8B18145F3F4',
        'snowchat://invite/..%2Fsafety%2F$snowId%3Fname%3DAlice',
        'snowchat://invite/',
      ]) {
        expect(pathOf(link), isNull, reason: link);
      }
    });

    test('a community request link opens /join, as snowchat://join/, as the '
        'https fragment form or as its bare text', () {
      final text = gv2RosterLinkText(_link());
      expect(pathOf('snowchat://join/$text'), '/join?l=$text');
      expect(pathOf('https://snowchat.calidalab.ai/join#$text'), '/join?l=$text');
      expect(joinPathFor(text), '/join?l=$text');
      expect(joinPathFor('  snowchat://join/$text '), '/join?l=$text');
    });

    test('anything that is not exactly one link opens nothing', () {
      final text = gv2RosterLinkText(_link());
      for (final bad in [
        'snowchat://join/',
        'snowchat://join/$text=',
        'snowchat://join/${text}A',
        'snowchat://join/${text.substring(1)}',
        'snowchat://join/..%2Fsettings',
        'snowchat://join/${text.replaceFirst(RegExp('.'), '+')}',
      ]) {
        expect(pathOf(bad), isNull, reason: bad);
        expect(joinPathFor(bad), isNull, reason: bad);
      }
      expect(joinPathFor('https://example.com/join#$text'), isNull);
    });

    test('a link round-trips as text, one spelling only', () {
      final link = _link();
      final text = gv2RosterLinkText(link);
      expect(text.contains('='), isFalse);
      expect(gv2RosterLinkFromText(text), link);
      expect(gv2RosterLinkUri(link), 'snowchat://join/$text');
      expect(gv2RosterLinkFromText('$text=='), isNull);
    });

    test('a user link needs a canonical snowId; the key rides encoded', () {
      expect(pathOf('snowchat://user/$snowId'), '/add-friend?id=$snowId');
      final withKey = pathOf('snowchat://user/$snowId?k=ab%26id%3Dx');
      expect(withKey, '/add-friend?id=$snowId&k=ab%26id%3Dx');
      expect(Uri.parse(withKey!).queryParameters['id'], snowId);
      for (final link in [
        'snowchat://user/..%2Fsettings%2Fdevices',
        'snowchat://user/SNOW0123456789ABCDEF0123456789ABCDEF',
        'snowchat://user/snow0123',
        'https://snowchat.calidalab.ai/u/notasnowid',
      ]) {
        expect(pathOf(link), isNull, reason: link);
      }
    });

    test('other links are not SnowChat links', () {
      expect(pathOf('snowchat://safety/$snowId'), isNull);
      expect(pathOf('https://example.com/u/$snowId'), isNull);
    });
  });
}
