/// @file        chat_route_test.dart
/// @description chatRoutePath (R-02 / F-05): only a snowId or a v2 group id becomes a chat path; a dot segment,
///              a separator, a query or any other value is refused.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-09
/// @lastUpdated 2026-12-30 (F-28: the closed list of notification routes). Earlier 2026-12-09
///
/// @functions
///  - _Nav: the navigation queue, keeping what it is asked to open
///  - main(): the cases.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:snowchat/app/chat_route.dart';
import 'package:snowchat/app/pending_navigation.dart';
import 'package:snowchat/app/push_tap_routing.dart';
import 'package:snowchat/core/notifications/notification_service.dart';

/// Keeps the paths it is asked to open.
class _Nav extends Fake implements PendingNavigation {
  final opened = <String>[];
  @override
  void submit(PendingNavItem item) => opened.add(item.path);
}

void main() {
  const snowId = 'snow0123456789abcdef0123456789abcdef';
  final groupId = 'ab' * 32;

  test('a snowId and a group id become chat paths', () {
    expect(chatRoutePath(snowId), '/chat/$snowId');
    expect(chatRoutePath(groupId), '/chat/$groupId');
  });

  test('anything else is refused', () {
    for (final bad in <String?>[
      null,
      '',
      '../safety/$snowId?name=Alice',
      '$snowId/../../settings',
      '%2e%2e%2fsettings',
      '$snowId?name=Alice',
      'SNOW0123456789ABCDEF0123456789ABCDEF',
      groupId.toUpperCase(),
      '${groupId}0',
      'snow0123',
    ]) {
      expect(chatRoutePath(bad), isNull, reason: '$bad');
    }
  });

  test('F-28: every route the app posts in a notification opens', () {
    String route(String payload) => payload.substring('route:'.length);
    expect(notificationRoutePath(route(NotificationService.friendsPayload)), '/friends');
    expect(notificationRoutePath(route(NotificationService.chatListPayload)), '/chat');
    expect(notificationRoutePath(route(NotificationService.communityPayload(groupId))), '/contacts?expand=$groupId');
  });

  test('F-28: no other screen of the app opens from a payload', () {
    for (final bad in [
      '',
      '/',
      '/settings',
      '/recovery-phrase',
      '/chat/$snowId',
      '/safety/$snowId?name=Alice',
      '/friends/../settings',
      '/friends?x=1',
      '/contacts',
      '/contacts?expand=',
      '/contacts?expand=$groupId&next=/settings',
      '/contacts?expand=../../settings',
      '//friends',
      'https://example.com/friends',
    ]) {
      expect(notificationRoutePath(bad), isNull, reason: bad);
    }
  });

  test('F-28: a tapped notification goes where the list says, or nowhere', () {
    final nav = _Nav();
    final container = ProviderContainer(overrides: [pendingNavigationProvider.overrideWithValue(nav)]);
    addTearDown(container.dispose);
    final routing = container.read(Provider(PushTapRouting.new));
    routing.openRoute('/recovery-phrase');
    routing.openRoute('/settings');
    expect(nav.opened, isEmpty);
    routing.openRoute('/friends');
    expect(nav.opened, ['/friends']);
  });
}
