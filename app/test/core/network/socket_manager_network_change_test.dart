/// @file        socket_manager_network_change_test.dart
/// @description SocketManager after an OS network change while its socket looks connected (design
///              Documentation/TO-DO/2026-12-17-call-reconnect-design.md §6.1): an address the device had when the
///              socket connected is gone (Wi-Fi → mobile, one Wi-Fi to another) → the socket is dropped and a new
///              one made at once; no address gone → an empty gv2_ack probe, answered → nothing, no answer within
///              networkChangeProbeTimeout → reconnect. Offline changes do nothing; with no connection it connects.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-17
/// @lastUpdated 2026-12-17
///
/// @functions
///  - _Socket / _Manager: record the handlers SocketManager registers, fire events, answer (or not) the probe;
///    [disconnects] counts the sockets the app dropped
///  - main(): the cases above
library;

import 'dart:async';
import 'dart:math' show Random;

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:snowchat/core/network/socket_manager.dart';
import 'package:socket_io_client/socket_io_client.dart' as sio;
// ignore: implementation_imports
import 'package:socket_io_client/src/manager.dart' as sio_manager;

class _Socket extends Fake implements sio.Socket {
  final Map<String, dynamic Function(dynamic)> handlers = {};
  final probes = <Object?>[];
  bool answerProbe = true;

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
  void emitWithAck(String event, dynamic data,
      {Function? ack, bool binary = false, bool withAck = true}) {
    probes.add(data);
    if (answerProbe && event == 'gv2_ack') {
      Timer(const Duration(milliseconds: 50), () => ack?.call({'acked': 0}));
    }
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

  late StreamController<List<ConnectivityResult>> network;
  late Set<String> addresses;
  late int connects;

  ({SocketManager manager, _Socket socket}) connected(FakeAsync async) {
    network = StreamController<List<ConnectivityResult>>.broadcast(sync: true);
    addresses = {'192.0.2.10', '198.51.100.20'};
    connects = 0;
    final manager = SocketManager(
      tokenProvider: () => 'access',
      ensureFreshToken: ({String? rejectedAccess}) {
        connects++;
        return Future<String?>.value();
      },
      random: Random(1),
      connectivityChanges: network.stream,
      localAddresses: () async => Set.of(addresses),
    );
    final socket = _Socket()..connected = true;
    manager.attachForTest(socket);
    socket.fire('connect', null);
    async.flushMicrotasks();
    return (manager: manager, socket: socket);
  }

  test('an address of the connection is gone (Wi-Fi to another Wi-Fi, same kind): reconnect at once', () {
    fakeAsync((async) {
      final m = connected(async);
      addresses = {'192.0.2.77', '198.51.100.20'};
      network.add([ConnectivityResult.wifi]);
      async.flushMicrotasks();
      expect(m.socket.disconnects, 1);
      expect(m.socket.probes, isEmpty, reason: 'no need to ask');
      m.manager.dispose();
    });
  });

  test('Wi-Fi to mobile: the Wi-Fi address is gone — reconnect at once', () {
    fakeAsync((async) {
      final m = connected(async);
      addresses = {'198.51.100.20'};
      network.add([ConnectivityResult.mobile]);
      async.flushMicrotasks();
      expect(m.socket.disconnects, 1);
      m.manager.dispose();
    });
  });

  test('no address gone and the probe is answered: the socket stays', () {
    fakeAsync((async) {
      final m = connected(async);
      addresses = {'192.0.2.10', '198.51.100.20', '203.0.113.5'};
      network.add([ConnectivityResult.wifi, ConnectivityResult.mobile]);
      async.elapse(SocketManager.networkChangeProbeTimeout + const Duration(seconds: 1));
      expect(m.socket.probes, [
        {'ids': <String>[]}
      ]);
      expect(m.socket.disconnects, 0);
      m.manager.dispose();
    });
  });

  test('no address gone but no answer (a new Wi-Fi that gave the same address): reconnect after the probe time', () {
    fakeAsync((async) {
      final m = connected(async);
      m.socket.answerProbe = false;
      network.add([ConnectivityResult.wifi]);
      async.elapse(SocketManager.networkChangeProbeTimeout - const Duration(milliseconds: 100));
      expect(m.socket.disconnects, 0);
      async.elapse(const Duration(milliseconds: 200));
      expect(m.socket.disconnects, 1);
      m.manager.dispose();
    });
  });

  test('changes during a check run it once more, not once each', () {
    fakeAsync((async) {
      final m = connected(async);
      network
        ..add([ConnectivityResult.wifi])
        ..add([ConnectivityResult.wifi])
        ..add([ConnectivityResult.wifi]);
      async.elapse(const Duration(seconds: 5));
      expect(m.socket.probes, hasLength(2));
      expect(m.socket.disconnects, 0);
      m.manager.dispose();
    });
  });

  test('offline: nothing; online with no connection: connect', () {
    fakeAsync((async) {
      final m = connected(async);
      network.add([ConnectivityResult.none]);
      async.elapse(const Duration(seconds: 5));
      expect(m.socket.probes, isEmpty);
      expect(m.socket.disconnects, 0);

      m.socket.connected = false;
      m.socket.fire('disconnect', 'io client disconnect');
      async.flushMicrotasks();
      final before = connects;
      network.add([ConnectivityResult.mobile]);
      async.flushMicrotasks();
      expect(connects, before + 1, reason: 'connect() asked for a token');
      m.manager.dispose();
    });
  });
}
