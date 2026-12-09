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
/// @lastUpdated 2026-12-09
///
/// @functions
///  - main(): the cases above
///  - _Socket / _Manager: record the handlers SocketManager registers, fire events
library;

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
  Function() on(String event, dynamic Function(dynamic) handler) {
    handlers[event] = handler;
    return () => handlers.remove(event);
  }

  @override
  late sio_manager.Manager io = _Manager(this);

  @override
  sio.Socket disconnect() => this;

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
  ({SocketManager manager, _Socket socket, List<String?> asks}) make() {
    final asks = <String?>[];
    final manager = SocketManager(
      tokenProvider: () => 'access',
      ensureFreshToken: ({String? rejectedAccess}) async {
        asks.add(rejectedAccess);
        return null;
      },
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

  test('a connection resets the backoff', () {
    fakeAsync((async) {
      final m = make();
      m.socket.fire('connect_error', networkError);
      async.elapse(const Duration(seconds: 5));
      m.socket.fire('connect', null);
      m.socket.fire('connect_error', networkError);
      async.elapse(const Duration(seconds: 5));
      expect(m.asks.length, 2, reason: 'back to 5 s after a connection');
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
