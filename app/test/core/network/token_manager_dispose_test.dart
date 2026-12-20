/// @file        token_manager_dispose_test.dart
/// @description Device test P4, review round 10 (dynamic): the round-9 TokenManager changes — dispose() terminal for
///              every local effect (R9-1), deviceReplacedRefused (R9-D1). A single-container lifetime behaves as
///              before (login, refresh, proactive timer, logout, the reset's close() + clear(), locked-storage reads);
///              a disposed manager stores, wipes, arms, emits and sends nothing; deviceReplacedRefused is set only by a
///              refusal this manager acts on and is cleared by the next login.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-19
/// @lastUpdated 2026-12-19
///
/// @functions
///  - _Store: in-memory secure storage that records writes / deletes and can hold or fail reads
///  - _session(): a snapshot good for [minutes]
///  - main(): the cases
library;

import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:snowchat/core/network/token_manager.dart';

import '../crypto/identity_test_support.dart';

const _key = 'auth_tokens_v2';

/// Records every write and delete; a read can be held ([holdReads]) or fail.
class _Store extends InMemorySecureStorage {
  final List<String> ops = [];
  Completer<void>? holdReads;
  @override
  Future<String?> read(String key) async {
    final hold = holdReads;
    if (hold != null) await hold.future;
    return super.read(key);
  }

  @override
  Future<void> write(String key, String value) async {
    ops.add('write:$key');
    return super.write(key, value);
  }

  @override
  Future<void> delete(String key) async {
    ops.add('delete:$key');
    return super.delete(key);
  }
}

TokenSnapshot _session(String access, {int minutes = 60, int version = 1}) => TokenSnapshot(
      access: access,
      refresh: 'r-$access',
      accessExpAt: DateTime.now().toUtc().add(Duration(minutes: minutes)),
      version: version,
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(TokenManager.registerMainIsolateOwner);

  group('single container: as before', () {
    test('login stores + arms the proactive timer; it refreshes, stores, emits and re-arms; logout wipes', () {
      fakeAsync((async) {
        final store = _Store();
        var n = 0;
        final tm = TokenManager(
            storage: store,
            refreshFn: (r, _) async {
              n++;
              return _session('a${n + 1}', version: n + 1);
            });
        final events = <TokenEventType>[];
        tm.events.listen((e) => events.add(e.type));
        // A short token: the timer fires at 0.8 x ttl and ensureFresh refreshes
        // only within 5 min of expiry (the real clock — fakeAsync does not move it).
        unawaited(tm.setFromLogin(_session('a1', minutes: 4)));
        async.flushMicrotasks();
        expect(store.data[_key], contains('a1'));
        expect(async.pendingTimers, hasLength(1), reason: 'proactive timer armed');
        async.elapse(const Duration(minutes: 4));
        expect(n, 1, reason: 'the proactive refresh ran at 0.8 x ttl');
        expect(store.data[_key], contains('a2'));
        expect(async.pendingTimers, hasLength(1), reason: 're-armed');
        unawaited(tm.clear());
        async.flushMicrotasks();
        expect(store.data.containsKey(_key), isFalse);
        expect(async.pendingTimers, isEmpty);
        expect(events, [TokenEventType.login, TokenEventType.refreshed, TokenEventType.logout]);
        expect(tm.isClosed, isFalse);
        tm.dispose();
      });
    });

    test('Reset App: close() then clear() still wipes the store and emits logout', () async {
      final store = _Store();
      final tm = TokenManager(storage: store, refreshFn: (r, _) async => throw StateError('no'));
      final events = <TokenEventType>[];
      tm.events.listen((e) => events.add(e.type));
      await tm.setFromLogin(_session('a1'));
      store.data['auth_token'] = 'legacy';
      tm.close();
      await tm.clear();
      await Future<void>.delayed(Duration.zero);
      expect(store.data.containsKey(_key), isFalse);
      expect(store.data.containsKey('auth_token'), isFalse);
      expect(events.last, TokenEventType.logout);
    });

    test('BFU: a locked store throws from hydrate (start-up waits), the next run hydrates', () async {
      final store = _Store();
      store.data[_key] = '{"access":"a1","refresh":"r1","accessExpAt":${DateTime.now().add(const Duration(hours: 1)).millisecondsSinceEpoch},"version":3}';
      store.failReadsFor.add(_key);
      final tm = TokenManager(storage: store, refreshFn: (r, _) async => throw StateError('no'));
      await expectLater(tm.hydrateFromStorage(), throwsA(isA<StateError>()));
      expect(tm.snapshot, isNull);
      store.failReadsFor.clear();
      await tm.hydrateFromStorage();
      expect(tm.snapshot?.access, 'a1');
      expect(tm.snapshot?.version, 3);
      tm.dispose();
    });

    test('deviceReplacedRefused: set by a DEVICE_REPLACED refusal (store wiped, event), cleared by the next login',
        () async {
      final store = _Store();
      var replaced = true;
      final tm = TokenManager(
          storage: store,
          refreshFn: (r, _) async {
            if (replaced) throw const RefreshDeviceReplaced();
            return _session('b2');
          });
      final events = <TokenEventType>[];
      tm.events.listen((e) => events.add(e.type));
      await tm.setFromLogin(_session('a1', minutes: -1));
      await expectLater(tm.ensureFresh(reason: 'pre-flight'), throwsA(isA<RefreshDeviceReplaced>()));
      await Future<void>.delayed(Duration.zero);
      expect(tm.deviceReplacedRefused, isTrue);
      expect(tm.hardExpired, isFalse);
      expect(store.data.containsKey(_key), isFalse);
      expect(events, contains(TokenEventType.deviceReplaced));
      // "Sign in here again" (DeviceReplacedGate): a legit login is stored and clears the fact.
      replaced = false;
      await tm.setFromLogin(_session('a3'));
      expect(tm.deviceReplacedRefused, isFalse);
      expect(store.data[_key], contains('a3'));
      tm.dispose();
    });
  });

  group('disposed (container gone): no local effect, no request', () {
    for (final kind in ['transient', 'hard', 'replaced']) {
      test('a refresh in its $kind retry loop when the manager is disposed stops: no further request, no wipe, '
          'no flag', () {
        fakeAsync((async) {
          final store = _Store();
          var calls = 0;
          final tm = TokenManager(
              storage: store,
              refreshFn: (r, _) async {
                calls++;
                if (kind == 'transient') throw RefreshTransientFailure(StateError('offline'));
                if (kind == 'hard') throw RefreshHardReject(StateError('401'), statusCode: 401);
                // replaced: the first attempt is still out when dispose comes.
                await Future<void>.delayed(const Duration(seconds: 5));
                throw const RefreshDeviceReplaced();
              });
          unawaited(tm.setFromLogin(_session('a1', minutes: -1)));
          async.flushMicrotasks();
          Object? outcome;
          tm.ensureFresh(reason: 'x').then((_) {}, onError: (Object e) {
            outcome = e;
          });
          async.elapse(const Duration(milliseconds: 500));
          expect(calls, 1);
          // The next container signs another account in on the same store.
          store.data[_key] = 'B-session';
          store.ops.clear();
          tm.dispose();
          async.elapse(const Duration(minutes: 5));
          expect(calls, 1, reason: 'no further request after dispose');
          expect(outcome, isA<TokenManagerClosed>());
          expect(store.data[_key], 'B-session', reason: 'B\'s session untouched');
          expect(store.ops, isEmpty);
          expect(tm.hardExpired, isFalse);
          expect(tm.deviceReplacedRefused, isFalse);
          expect(async.pendingTimers, isEmpty);
        });
      });
    }

    test('dispose then a login: refused, nothing stored, no server request; close then a login: R-08 logout once',
        () async {
      final store = _Store();
      final ended = <String>[];
      TokenManager make() => TokenManager(
          storage: store,
          refreshFn: (r, _) async => throw StateError('no'),
          endRefusedSession: (s) async => ended.add(s.access));
      final d = make()..dispose();
      await expectLater(d.setFromLogin(_session('late-d')), throwsA(isA<TokenManagerClosed>()));
      expect(ended, isEmpty, reason: 'dispose sends nothing');
      final c = make()..close();
      await expectLater(c.setFromLogin(_session('late-c')), throwsA(isA<TokenManagerClosed>()));
      await Future<void>.delayed(Duration.zero);
      expect(ended, ['late-c']);
      // The app's recovery when its container went during the login: close() on the disposed one first.
      final dc = make()..dispose();
      dc.close();
      await expectLater(dc.setFromLogin(_session('late-dc')), throwsA(isA<TokenManagerClosed>()));
      await Future<void>.delayed(Duration.zero);
      expect(ended, ['late-c', 'late-dc']);
      expect(store.ops, isEmpty);
    });

    test('dispose during the hydrate read: nothing loaded, no timer, no event', () {
      fakeAsync((async) {
        final store = _Store();
        store.data[_key] = '{"access":"a1","refresh":"r1","accessExpAt":${DateTime.now().add(const Duration(hours: 1)).millisecondsSinceEpoch},"version":1}';
        store.holdReads = Completer<void>();
        final tm = TokenManager(storage: store, refreshFn: (r, _) async => throw StateError('no'));
        unawaited(tm.hydrateFromStorage());
        async.flushMicrotasks();
        tm.dispose();
        store.holdReads!.complete();
        async.flushMicrotasks();
        expect(tm.snapshot, isNull);
        expect(async.pendingTimers, isEmpty);
      });
    });

    test('dispose during a login\'s store write: no timer armed after it, no event on the closed stream', () {
      fakeAsync((async) {
        final store = _Store();
        final tm = TokenManager(storage: store, refreshFn: (r, _) async => throw StateError('no'));
        final errors = <Object>[];
        runZonedGuarded(() {
          unawaited(tm.setFromLogin(_session('a1')));
          tm.dispose();
        }, (e, _) => errors.add(e));
        async.flushMicrotasks();
        expect(errors, isEmpty, reason: 'no add on a closed stream');
        expect(async.pendingTimers, isEmpty);
      });
    });
  });
}
