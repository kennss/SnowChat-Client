/// @file        deeplink_paths_test.dart
/// @description SC-60: a SnowChat link becomes an internal route only when its token is what it
///              claims to be — an invite code (12 hex characters, encoded into /invite/<code>) or a
///              canonical snowId (/add-friend) — so a decoded "../" or "?" in a link can no longer
///              open other screens with chosen arguments (e.g. a safety-number screen under a chosen
///              name). The join-with-code screen uses the same check.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-06
/// @lastUpdated 2026-12-06
///
/// @functions
///  - main(): normalizeInviteCode / invitePath, DeeplinkHandler.internalPathFor
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:snowchat/app/deeplink_handler.dart';
import 'package:snowchat/features/channels/invite_code.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final handler = DeeplinkHandler.instance;
  String? pathOf(String link) => handler.internalPathFor(Uri.parse(link));

  const snowId = 'snow0123456789abcdef0123456789abcdef';

  group('invite codes', () {
    test('12 hex characters, trimmed and lower-cased', () {
      expect(normalizeInviteCode('b8b18145f3f4'), 'b8b18145f3f4');
      expect(normalizeInviteCode('  B8B18145F3F4 '), 'b8b18145f3f4');
      expect(invitePath('b8b18145f3f4'), '/invite/b8b18145f3f4');
    });

    test('anything else is not a code', () {
      for (final bad in [
        '',
        'b8b18145f3f',
        'b8b18145f3f45',
        'g8b18145f3f4',
        '../settings',
        'b8b18145f3f4?x=1',
        'b8b18145f3f4/..',
      ]) {
        expect(normalizeInviteCode(bad), isNull, reason: bad);
      }
      expect(() => invitePath('../safety'), throwsArgumentError);
    });
  });

  group('SC-60: deeplinks', () {
    test('an invite link opens the invite preview of its code', () {
      expect(pathOf('snowchat://invite/b8b18145f3f4'), '/invite/b8b18145f3f4');
      expect(pathOf('https://snowchat.calidalab.ai/invite/B8B18145F3F4'),
          '/invite/b8b18145f3f4');
    });

    test('a decoded "../" or "?" in an invite link opens nothing', () {
      for (final link in [
        'snowchat://invite/..%2Fsafety%2F$snowId%3Fname%3DAlice',
        'snowchat://invite/..%2Fsettings%2Fdevices',
        'snowchat://invite/b8b18145f3f4%3Fname%3DAlice',
        'snowchat://invite/b8b18145f3f4%2F..%2F..%2Fai-onboarding',
        'https://snowchat.calidalab.ai/invite/..%2Fchat%2Fx',
        'snowchat://invite/',
      ]) {
        expect(pathOf(link), isNull, reason: link);
      }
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
      expect(pathOf('https://example.com/invite/b8b18145f3f4'), isNull);
    });
  });
}
