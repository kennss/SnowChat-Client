/// @file        gv2_retention_test.dart
/// @description F-21: the offline group retention offers what the server accepts (1 day, 1 week — not "1 month",
///              which the server refuses) and reads an answer above the server's ceiling as the ceiling.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-11
/// @lastUpdated 2026-12-11
///
/// @functions
///  - _Api: the server's retention route
///  - main(): the cases
library;

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:snowchat/app/providers.dart';
import 'package:snowchat/core/network/api_client.dart';
import 'package:snowchat/features/settings/providers/gv2_retention_provider.dart';

class _Api extends Fake implements ApiClient {
  Object? stored = 7;
  final List<Object?> written = [];

  Response<T> _answer<T>(String path, Object? data) =>
      Response<T>(requestOptions: RequestOptions(path: path), statusCode: 200, data: data as T);

  @override
  Future<Response<T>> get<T>(String path, {Map<String, dynamic>? queryParameters}) async =>
      _answer<T>(path, {'days': stored});

  @override
  Future<Response<T>> put<T>(String path, {dynamic data}) async {
    written.add(data);
    stored = (data as Map)['days'];
    return _answer<T>(path, {'days': stored});
  }
}

void main() {
  late _Api api;
  late ProviderContainer container;

  setUp(() {
    api = _Api();
    container = ProviderContainer(overrides: [apiClientProvider.overrideWithValue(api)]);
  });
  tearDown(() => container.dispose());

  test('the choices are what the server accepts: 1 day and 1 week', () {
    expect(gv2RetentionChoices, [1, 7]);
    expect(gv2RetentionChoices.map(gv2RetentionLabel), ['1 day', '1 week']);
  });

  test('an answer above the ceiling (an older server kept 30) reads as the ceiling, not an error', () async {
    api.stored = 30;
    expect(await container.read(gv2RetentionProvider.future), gv2RetentionCeilingDays);
  });

  test('a period the server does not keep is refused before anything is sent', () async {
    await container.read(gv2RetentionProvider.future);
    await expectLater(
      container.read(gv2RetentionProvider.notifier).choose(30),
      throwsArgumentError,
    );
    expect(api.written, isEmpty);
    await container.read(gv2RetentionProvider.notifier).choose(1);
    expect(api.written, [
      {'days': 1},
    ]);
    expect(container.read(gv2RetentionProvider).value, 1);
  });

  test('an answer that is not a period is an error', () async {
    api.stored = 3;
    await expectLater(container.read(gv2RetentionProvider.future), throwsFormatException);
  });
}
