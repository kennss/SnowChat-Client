/// @file        socket_manager_reconnect_test.dart
/// @description SocketManager reconnects after a connect error that is not a token problem (the server restarting,
///              a network drop mid-handshake) — library reconnection is off, so before 2026-12-09 the app stayed
///              offline until the next resume or network change. One backoff (5 s doubling to 60 s) for that and for
///              a disconnect, reset by a connection; a token error goes to the refresh path instead — also when
///              socket_io_client 2.x hands the server's handshake refusal to the socket's 'error' event; an explicit
///              disconnect() cancels a pending retry.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-09
/// @lastUpdated 2026-12-15 (a network drop — transport close / error, ping timeout — reconnects at once the first
///              time, a server disconnect after 5 s, a disconnect this app made never; the backoff resets only after a
///              connection held 30 s; connectNow / reconnectNow / waitConnected)
///
/// @functions
///  - main(): the cases above
///  - _Socket / _Manager: record the handlers SocketManager registers, fire events; [connected] is what the
///    library would say, [disconnects] counts the app's disconnects
library;

import 'dart:async';
import 'dart:math' show Random;

import 'package:fake_async/fake_async.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:snowchat/core/network/socket_manager.dart';
import 'package:socket_io_client/socket_io_client.dart' as sio;
// ignore: implementation_imports
import 'package:socket_io_client/src/manager.dart' as sio_manager;

class _Socket extends Fake implements sio.Socket {
  final Map<String, dynamic Function(dynamic)> handlers = {};

  void fire(String event, Object? data) => handlers[event]!(data);

  @override
  String? get id => 'test';

  @override
  bool connected = false;

  int disconnects = 0;

  @override
  Function() on(String event, dynamic Function(dynamic) handler) {
    handlers[event] = handler;
    return () => handlers.remove(event);
  }

  @override
  late sio_manager.Manager io = _Manager(this);

  @override
  sio.Socket disconnect() {
    disconnects++;
    return this;
  }

  @override
  void dispose() {}
}

class _Manager extends Fake implements sio_manager.Manager {
  final _Socket owner;
  _Manager(this.owner);

  @override
  Function() on(String event, dynamic Function(dynamic) handler) => owner.on(event, handler);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockStreamHandler(
    const EventChannel('dev.fluttercommunity.plus/connectivity_status'),
    null,
  );

  const networkError = 'HttpException: Connection closed before full header was received';

  /// A manager whose connect() asks for a token and stops there (the count says how often it tried).
  ({SocketManager manager, _Socket socket, List<String?> asks}) make({
    bool hang = false,
    String? Function()? token,
  }) {
    final asks = <String?>[];
    final manager = SocketManager(
      tokenProvider: token ?? () => 'access',
      ensureFreshToken: ({String? rejectedAccess}) {
        asks.add(rejectedAccess);
        // hang: the token refresh never answers — connect() stays in flight.
        return hang ? Completer<String?>().future : Future<String?>.value();
      },
      random: Random(1),
    );
    final socket = _Socket();
    manager.attachForTest(socket);
    return (manager: manager, socket: socket, asks: asks);
  }

  test('the backoff: 5, 10, 20, 40, then 60 seconds', () {
    expect([for (var i = 0; i < 7; i++) SocketManager.retryDelay(i).inSeconds], [5, 10, 20, 40, 60, 60, 60]);
  });

  test('a network connect error reconnects after 5 s, then backs off', () {
    fakeAsync((async) {
      final m = make();
      m.socket.fire('connect_error', networkError);
      async.elapse(const Duration(seconds: 4));
      expect(m.asks, isEmpty, reason: 'not before 5 s');
      async.elapse(const Duration(seconds: 1));
      expect(m.asks, [null], reason: 'one reconnect attempt');
      m.socket.fire('connect_error', networkError);
      async.elapse(const Duration(seconds: 9));
      expect(m.asks.length, 1, reason: 'the second wait is 10 s');
      async.elapse(const Duration(seconds: 1));
      expect(m.asks.length, 2);
      m.manager.dispose();
    });
  });

  test('a connection that held 30 s resets the backoff; one that drops at once does not', () {
    fakeAsync((async) {
      final m = make();
      m.socket.fire('connect_error', networkError);
      async.elapse(const Duration(seconds: 5));
      expect(m.asks.length, 1);
      m.socket.fire('connect', null);
      m.socket.fire('connect_error', networkError);
      async.elapse(const Duration(seconds: 9));
      expect(m.asks.length, 1, reason: 'a connection that did not hold: still backing off (10 s)');
      async.elapse(const Duration(seconds: 1));
      expect(m.asks.length, 2);
      m.socket.fire('connect', null);
      async.elapse(SocketManager.stableConnection);
      m.socket.fire('connect_error', networkError);
      async.elapse(const Duration(seconds: 5));
      expect(m.asks.length, 3, reason: 'back to 5 s after a connection that held');
      m.manager.dispose();
    });
  });

  test('a network drop reconnects at once the first time (within 500 ms), then backs off from 5 s', () {
    fakeAsync((async) {
      final m = make();
      m.socket.fire('disconnect', 'transport close');
      async.elapse(const Duration(milliseconds: SocketManager.immediateRetryJitterMs));
      expect(m.asks.length, 1, reason: 'at once');
      m.socket.fire('connect', null);
      m.socket.fire('disconnect', 'ping timeout');
      async.elapse(const Duration(seconds: 4));
      expect(m.asks.length, 1, reason: 'the immediate retry is spent until a connection holds');
      async.elapse(const Duration(seconds: 1));
      expect(m.asks.length, 2);
      m.manager.dispose();
    });
  });

  test('after a connection held, a network drop is immediate again', () {
    fakeAsync((async) {
      final m = make();
      m.socket.fire('disconnect', 'transport error');
      async.elapse(const Duration(seconds: 1));
      m.socket.fire('connect', null);
      async.elapse(SocketManager.stableConnection);
      m.socket.fire('disconnect', 'transport close');
      async.elapse(const Duration(milliseconds: SocketManager.immediateRetryJitterMs));
      expect(m.asks.length, 2);
      m.manager.dispose();
    });
  });

  test('a server disconnect waits 5 s; a disconnect this app made is not retried', () {
    fakeAsync((async) {
      final m = make();
      m.socket.fire('disconnect', 'io server disconnect');
      async.elapse(const Duration(seconds: 4));
      expect(m.asks, isEmpty, reason: 'the server ended it: not at once');
      async.elapse(const Duration(seconds: 1));
      expect(m.asks.length, 1);

      final c = make();
      c.socket.fire('disconnect', 'io client disconnect');
      c.socket.fire('disconnect', 'forced close');
      async.elapse(const Duration(seconds: 60));
      expect(c.asks, isEmpty);
      m.manager.dispose();
      c.manager.dispose();
    });
  });

  test('connectNow connects at once and cancels the scheduled retry; a connect in flight is not started again', () {
    fakeAsync((async) {
      final m = make(hang: true);
      m.socket.fire('disconnect', 'io server disconnect');
      m.manager.connectNow('test');
      async.flushMicrotasks();
      expect(m.asks.length, 1, reason: 'at once');
      m.manager.connectNow('test');
      async.elapse(const Duration(seconds: 60));
      expect(m.asks.length, 1, reason: 'one connect in flight; the 5 s retry was cancelled');
      m.manager.dispose();
    });
  });

  test('connectNow does nothing when connected or without a token', () {
    fakeAsync((async) {
      final m = make();
      m.socket.connected = true;
      m.manager.connectNow('test');
      final n = make(token: () => null);
      n.manager.connectNow('test');
      async.elapse(const Duration(seconds: 1));
      expect(m.asks, isEmpty);
      expect(n.asks, isEmpty);
      m.manager.dispose();
      n.manager.dispose();
    });
  });

  group('waitConnected', () {
    test('true at once when connected', () {
      fakeAsync((async) {
        final m = make();
        m.socket.connected = true;
        bool? got;
        m.manager.waitConnected(timeout: const Duration(seconds: 10)).then((v) => got = v);
        async.flushMicrotasks();
        expect(got, isTrue);
        expect(m.asks, isEmpty, reason: 'no connect');
        m.manager.dispose();
      });
    });

    test('starts a connect and answers true when the connection comes', () {
      fakeAsync((async) {
        final m = make();
        bool? got;
        m.manager.waitConnected(timeout: const Duration(seconds: 10)).then((v) => got = v);
        async.elapse(const Duration(seconds: 1));
        expect(m.asks.length, 1, reason: 'connectNow');
        expect(got, isNull);
        m.socket.connected = true;
        m.socket.fire('connect', null);
        async.flushMicrotasks();
        expect(got, isTrue);
        m.manager.dispose();
      });
    });

    test('false when the time runs out, or when cancelled', () {
      fakeAsync((async) {
        final m = make();
        bool? timedOut;
        bool? cancelled;
        final cancel = Completer<void>();
        m.manager.waitConnected(timeout: const Duration(seconds: 10)).then((v) => timedOut = v);
        m.manager
            .waitConnected(timeout: const Duration(seconds: 10), cancel: cancel.future)
            .then((v) => cancelled = v);
        async.elapse(const Duration(seconds: 2));
        cancel.complete();
        async.flushMicrotasks();
        expect(cancelled, isFalse);
        expect(timedOut, isNull);
        async.elapse(const Duration(seconds: 8));
        expect(timedOut, isFalse);
        m.manager.dispose();
      });
    });

    test('false at once when no connection can come (no token)', () {
      fakeAsync((async) {
        final m = make(token: () => null);
        bool? got;
        m.manager.waitConnected(timeout: const Duration(seconds: 10)).then((v) => got = v);
        async.flushMicrotasks();
        expect(got, isFalse);
        m.manager.dispose();
      });
    });
  });

  test('reconnectNow drops a socket that looks connected and connects again', () {
    fakeAsync((async) {
      final m = make();
      m.socket.connected = true;
      m.socket.fire('connect', null);
      expect(m.manager.isReadyToSend, isTrue);
      m.manager.reconnectNow('test');
      async.flushMicrotasks();
      expect(m.socket.disconnects, 1, reason: 'the dead socket is closed');
      expect(m.manager.isReadyToSend, isFalse);
      expect(m.asks.length, 1, reason: 'a new connect');
      m.manager.dispose();
    });
  });

  test('errors while a retry waits do not stack retries', () {
    fakeAsync((async) {
      final m = make();
      m.socket.fire('connect_error', networkError);
      m.socket.fire('disconnect', 'transport close');
      m.socket.fire('connect_error', networkError);
      async.elapse(const Duration(seconds: 30));
      expect(m.asks.length, 1);
      m.manager.dispose();
    });
  });

  test('a token error goes to the refresh path, not the timer', () {
    fakeAsync((async) {
      final m = make();
      m.socket.fire('connect_error', 'jwt expired: INVALID_TOKEN');
      async.flushMicrotasks();
      expect(m.asks.length, 1, reason: 'refreshed at once');
      async.elapse(const Duration(seconds: 60));
      expect(m.asks.length, 1, reason: 'no timed retry on top');
      m.manager.dispose();
    });
  });

  test("a handshake the server refused (socket_io_client 2.x: the socket's 'error') goes to the refresh path", () {
    fakeAsync((async) {
      final m = make();
      m.socket.fire('error', {'message': 'SESSION_REVOKED'});
      async.flushMicrotasks();
      expect(m.asks.length, 1, reason: 'one refresh, at once');
      m.manager.dispose();
    });
  });

  test("an 'error' while connected is not a handshake refusal", () {
    fakeAsync((async) {
      final m = make();
      m.socket.fire('connect', null);
      m.socket.fire('error', {'message': 'SESSION_REVOKED'});
      async.elapse(const Duration(seconds: 60));
      expect(m.asks, isEmpty);
      m.manager.dispose();
    });
  });

  test('disconnect() cancels a pending retry', () {
    fakeAsync((async) {
      final m = make();
      m.socket.fire('connect_error', networkError);
      m.manager.disconnect();
      async.elapse(const Duration(seconds: 60));
      expect(m.asks, isEmpty);
      m.manager.dispose();
    });
  });
}
