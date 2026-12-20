/// @file        token_manager_proactive_test.dart
/// @description The proactive refresh timer fires inside ensureFresh's fresh window (5 min before expiry), so it
///              really refreshes: for the production 1 h token it fires 4 min before expiry (min(0.2 × ttl, 5 min -
///              1 min)), refreshes, stores and re-arms for the next token; a short token keeps 0.2 × ttl. Before
///              2026-12-20 it fired 12 min before a 1 h token's expiry, ensureFresh handed back the cached snapshot
///              and the timer was never re-armed. The clock is injected (fake_async moves timers, not DateTime.now()).
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-20
/// @lastUpdated 2026-12-20
///
/// @functions
///  - _FakeClock: a UTC clock that moves with fake_async's elapsed time
///  - main(): the cases
library;

import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:snowchat/core/network/token_manager.dart';

import '../crypto/identity_test_support.dart';

/// A UTC clock that follows fake_async's elapsed time from a fixed start.
class _FakeClock {
  _FakeClock(this.async);
  final FakeAsync async;
  final DateTime start = DateTime.utc(2026, 12, 20, 12);
  DateTime now() => start.add(async.elapsed);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(TokenManager.registerMainIsolateOwner);

  TokenSnapshot session(_FakeClock clock, String access, Duration ttl, int version) => TokenSnapshot(
        access: access,
        refresh: 'r-$access',
        accessExpAt: clock.now().add(ttl),
        version: version,
      );

  /// Logs in with a token of [ttl], then returns the elapsed times at which
  /// refreshes ran during [window].
  List<Duration> refreshTimes(Duration ttl, Duration window) {
    final times = <Duration>[];
    fakeAsync((async) {
      final clock = _FakeClock(async);
      final tm = TokenManager(
        storage: InMemorySecureStorage(),
        now: clock.now,
        refreshFn: (r, _) async {
          times.add(async.elapsed);
          return session(clock, 'a${times.length + 1}', ttl, times.length + 1);
        },
      );
      unawaited(tm.setFromLogin(session(clock, 'a1', ttl, 1)));
      async.flushMicrotasks();
      async.elapse(window);
      tm.dispose();
    });
    return times;
  }

  test('1 h token (production default): refreshed 4 min before expiry, then again for each new token', () {
    final times = refreshTimes(const Duration(hours: 1), const Duration(hours: 2));
    expect(times, [const Duration(minutes: 56), const Duration(minutes: 112)]);
  });

  test('a token never expires unrefreshed while the app runs: 24 h token refreshed at 23 h 56 min', () {
    final times = refreshTimes(const Duration(hours: 24), const Duration(hours: 24));
    expect(times, [const Duration(hours: 23, minutes: 56)]);
  });

  test('short token keeps 0.2 × ttl: 10 min token refreshed 2 min before expiry', () {
    final times = refreshTimes(const Duration(minutes: 10), const Duration(minutes: 17));
    expect(times, [const Duration(minutes: 8), const Duration(minutes: 16)]);
  });

  test('the refresh the timer runs is one ensureFresh refresh — stored and emitted as refreshed', () {
    fakeAsync((async) {
      final clock = _FakeClock(async);
      final store = InMemorySecureStorage();
      final tm = TokenManager(
        storage: store,
        now: clock.now,
        refreshFn: (r, _) async => session(clock, 'a2', const Duration(hours: 1), 2),
      );
      final events = <TokenEventType>[];
      tm.events.listen((e) => events.add(e.type));
      unawaited(tm.setFromLogin(session(clock, 'a1', const Duration(hours: 1), 1)));
      async.flushMicrotasks();
      async.elapse(const Duration(minutes: 55, seconds: 59));
      expect(events, [TokenEventType.login], reason: 'nothing before the window');
      async.elapse(const Duration(seconds: 2));
      expect(events, [TokenEventType.login, TokenEventType.refreshed]);
      expect(tm.snapshot?.access, 'a2');
      expect(async.pendingTimers, hasLength(1), reason: 're-armed for the new token');
      tm.dispose();
    });
  });
}
