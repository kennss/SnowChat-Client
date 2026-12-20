/// @file        voip_push_reupload_test.dart
/// @description Account-switch isolation §3.5 (AS-8): the VoIP token goes up again after every login of the
///              container — the server clears it when a session ends or another account registers it, and start()
///              runs once per container and skips a token it sent. A login uploads the plugin's token, also the same
///              one after a logout; a logout or expiredHard forgets the uploaded token; a refresh uploads nothing;
///              no device id yet → retried; after dispose nothing goes up.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-20
/// @lastUpdated 2026-12-20
///
/// @functions
///  - _Api: an ApiClient that records PUT /devices/voip-token
///  - main(): the cases
library;

import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:snowchat/core/call/voip_push_service.dart';
import 'package:snowchat/core/network/api_client.dart';
import 'package:snowchat/core/network/api_endpoints.dart';
import 'package:snowchat/core/network/token_manager.dart';

import '../crypto/identity_test_support.dart';

class _Api extends Fake implements ApiClient {
  final puts = <Map<String, dynamic>>[];

  @override
  Future<Response<T>> put<T>(String path, {dynamic data}) async {
    expect(path, ApiEndpoints.deviceVoipToken);
    puts.add(Map<String, dynamic>.from(data as Map));
    return Response<T>(requestOptions: RequestOptions(path: path), statusCode: 200);
  }
}

void main() {
  late _Api api;
  late InMemorySecureStorage storage;
  late StreamController<TokenEvent> events;
  late VoipPushService service;
  String? pluginToken;
  final snapshot = TokenSnapshot(access: 'a', refresh: 'r', accessExpAt: DateTime(2100), version: 1);

  setUp(() async {
    api = _Api();
    storage = InMemorySecureStorage();
    await storage.write('device_id', 'device-1');
    events = StreamController<TokenEvent>.broadcast();
    pluginToken = 'voip-token-1';
    service = VoipPushService(
      apiClient: api,
      secureStorage: storage,
      voipTokenUpdates: const Stream.empty(),
      readVoipToken: () async => pluginToken,
      sessionEvents: events.stream,
      isIOS: true,
      reuploadRetryDelay: const Duration(milliseconds: 5),
    );
  });
  tearDown(() async {
    service.dispose();
    await events.close();
  });

  Future<void> settle() => Future<void>.delayed(const Duration(milliseconds: 50));

  test('every login uploads the plugin\'s token — the same one too', () async {
    events.add(TokenEvent.login(snapshot));
    await settle();
    expect(api.puts, [
      {'deviceId': 'device-1', 'voipPushToken': 'voip-token-1'},
    ]);
    events.add(TokenEvent.login(snapshot));
    await settle();
    expect(api.puts, hasLength(2), reason: 'a login uploads even a token sent before');
  });

  test('after a logout or expiredHard the next login uploads the same token again', () async {
    expect(await service.reupload(), isTrue);
    events.add(TokenEvent.logout());
    await settle();
    expect(api.puts, hasLength(1), reason: 'a logout uploads nothing');
    events.add(TokenEvent.login(snapshot));
    await settle();
    expect(api.puts, hasLength(2));
    events.add(TokenEvent.expiredHard(reason: 'test'));
    events.add(TokenEvent.login(snapshot));
    await settle();
    expect(api.puts, hasLength(3));
    expect(api.puts.every((p) => p['voipPushToken'] == 'voip-token-1'), isTrue);
  });

  test('a refresh or a hydrate uploads nothing (start() covers the cold start)', () async {
    events.add(TokenEvent.refreshed(reason: 'test', snapshot: snapshot));
    events.add(TokenEvent.hydrated(snapshot));
    await settle();
    expect(api.puts, isEmpty);
  });

  test('no device id yet: the login\'s upload is retried until it is there', () async {
    await storage.delete('device_id');
    final upload = service.reupload();
    await Future<void>.delayed(const Duration(milliseconds: 12));
    await storage.write('device_id', 'device-2');
    expect(await upload, isTrue);
    expect(api.puts.single['deviceId'], 'device-2');
  });

  test('no token in the plugin: nothing goes up; disposed: nothing goes up', () async {
    pluginToken = null;
    expect(await service.reupload(), isFalse);
    expect(api.puts, isEmpty);
    pluginToken = 'voip-token-1';
    service.dispose();
    events.add(TokenEvent.login(snapshot));
    await settle();
    expect(api.puts, isEmpty);
  });

  test('not iOS: nothing is subscribed or uploaded', () async {
    final android = VoipPushService(
      apiClient: api,
      secureStorage: storage,
      voipTokenUpdates: const Stream.empty(),
      readVoipToken: () async => pluginToken,
      sessionEvents: events.stream,
      isIOS: false,
    );
    addTearDown(android.dispose);
    events.add(TokenEvent.login(snapshot));
    await settle();
    // The iOS service of setUp uploaded once; the Android one did not.
    expect(api.puts, hasLength(1));
    expect(await android.reupload(), isFalse);
  });
}
