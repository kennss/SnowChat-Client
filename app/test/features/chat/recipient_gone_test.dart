/// @file        recipient_gone_test.dart
/// @description QA-25: a send refused with USER_NOT_FOUND is checked at once with the identity directory — an
///              account it does not know either is marked unavailable without two more refusals; a directory that
///              cannot answer leaves only the count; an account it knows stays as it was. A failed message to such an
///              account says so under the bubble and offers no retry.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-11
/// @lastUpdated 2026-12-11
///
/// @functions
///  - _Store: the friend list's two counts
///  - main(): the cases
library;

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:snowchat/core/contacts/account_presence.dart';
import 'package:snowchat/core/contacts/contact_store.dart';
import 'package:snowchat/core/contacts/recipient_refusal.dart';
import 'package:snowchat/features/chat/models/message.dart';
import 'package:snowchat/features/chat/widgets/message_bubble.dart';

const _peer = 'snow0123456789abcdef0123456789abcdef';

class _Store extends Fake implements ContactStore {
  final List<String> calls = [];

  @override
  Future<void> noteRecipientNotFound(String snowId) async => calls.add('refused');

  @override
  Future<void> noteRecipientReached(String snowId) async => calls.add('reached');

  @override
  Future<void> noteAccountNotFound(String snowId) async => calls.add('gone');
}

DioException _status(int? code) {
  final options = RequestOptions(path: '/keys/identity/fetch');
  return DioException(
    requestOptions: options,
    response: code == null
        ? null
        : Response(
            requestOptions: options,
            statusCode: code,
            data: {
              'error': {'code': code == 404 ? 'USER_NOT_FOUND' : 'X', 'message': 'x'},
            },
          ),
    type: code == null ? DioExceptionType.connectionError : DioExceptionType.badResponse,
  );
}

Message _failed() => Message(
      id: 'm1',
      conversationId: _peer,
      senderSnowchatId: 'snowffffffffffffffffffffffffffffffff',
      plaintext: 'hello',
      timestamp: DateTime(2026, 12, 11, 9),
      type: MessageType.text,
      status: MessageStatus.failed,
    );

void main() {
  late _Store store;
  late Object? Function() answer;
  late int asked;
  late AccountPresenceCheck presence;

  setUp(() {
    store = _Store();
    asked = 0;
    answer = () => const {'devices': []};
    presence = AccountPresenceCheck(
      lookup: (_) async {
        asked++;
        return answer();
      },
      onNotFound: store.noteAccountNotFound,
    );
  });

  Future<void> note(bool notFound) =>
      noteRecipientAnswer(store: store, presence: presence, peer: _peer, notFound: notFound);

  test('a refusal the directory confirms: marked unavailable at once', () async {
    answer = () => throw _status(404);
    await note(true);
    expect(store.calls, ['refused', 'gone']);
  });

  test('a refusal the directory cannot answer: only counted', () async {
    answer = () => throw _status(null);
    await note(true);
    expect(store.calls, ['refused']);
  });

  test('a refusal of an account the directory knows: only counted', () async {
    await note(true);
    expect(store.calls, ['refused']);
  });

  test('the directory is asked anew after a refusal — a kept "exists" is not used', () async {
    await presence.check(_peer);
    expect(asked, 1);
    answer = () => throw _status(404);
    await note(true);
    expect(asked, 2);
    expect(store.calls, ['refused', 'gone']);
  });

  test('a send the server took: the count is cleared, the directory is not asked', () async {
    await note(false);
    expect(store.calls, ['reached']);
    expect(asked, 0);
  });

  testWidgets('a failed message to an account that no longer exists says so, with no retry', (tester) async {
    var retried = 0;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: MessageBubble(
          message: _failed(),
          isMine: true,
          recipientGone: true,
          onRetry: () => retried++,
        ),
      ),
    ));
    expect(find.text('Not delivered — this account no longer exists'), findsOneWidget);
    expect(find.text('Not sent — tap to retry'), findsNothing);
    await tester.tap(find.text('Not delivered — this account no longer exists'));
    expect(retried, 0);
  });

  testWidgets('a failed message to an account that exists still offers the retry', (tester) async {
    var retried = 0;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: MessageBubble(message: _failed(), isMine: true, onRetry: () => retried++),
      ),
    ));
    await tester.tap(find.text('Not sent — tap to retry'));
    expect(retried, 1);
  });
}
