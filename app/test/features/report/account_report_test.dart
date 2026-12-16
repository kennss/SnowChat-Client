/// @file        account_report_test.dart
/// @description Reports of accounts (design 2026-12-15-app-review-1028 §4.1): the body sent (wire codes, at most
///              10 messages), a reported message cut at 2,000 code points, the messages a report may include (1:1:
///              the peer's and this user's; group: the reported member's only; text only, not deleted, newest
///              first), and the client — no login header, path /reports, each answer read as what it means.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-15
/// @lastUpdated 2026-12-15
library;

import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:snowchat/core/storage/database.dart';
import 'package:snowchat/features/chat/models/message.dart';
import 'package:snowchat/features/report/account_report.dart';

final String _peer = 'snow${'a' * 32}';
final String _me = 'snow${'b' * 32}';
final String _third = 'snow${'c' * 32}';

Message _msg(String sender, String text, {int at = 1}) => Message(
      id: 'm$at',
      conversationId: _peer,
      senderSnowchatId: sender,
      plaintext: text,
      timestamp: DateTime.fromMillisecondsSinceEpoch(at),
      type: MessageType.text,
    );

void main() {
  test('the body names the account, the codes and the chosen messages — nothing else', () {
    final report = AccountReport(
      snowId: _peer,
      reason: ReportReason.harassment,
      context: ReportContext.group,
      messages: [reportedMessageOf(_msg(_peer, 'go away', at: 5), _peer), reportedMessageOf(_msg(_me, 'stop', at: 6), _peer)],
    );
    expect(report.toJson(), {
      'snowId': _peer,
      'reason': 2,
      'context': 2,
      'messages': [
        {'text': 'go away', 'sentAtMs': 5, 'fromReported': true},
        {'text': 'stop', 'sentAtMs': 6, 'fromReported': false},
      ],
    });
    expect([for (final r in ReportReason.values) r.code], [1, 2, 3, 4, 5, 6, 7]);
    expect(
      () => AccountReport(
        snowId: _peer,
        reason: ReportReason.spam,
        context: ReportContext.direct,
        messages: List.generate(11, (i) => reportedMessageOf(_msg(_peer, 'x', at: i), _peer)),
      ),
      throwsArgumentError,
    );
  });

  test('a reported message is cut at 2,000 code points, never inside a character', () {
    final long = '😀' * (reportTextMax + 5);
    final cut = reportedMessageOf(_msg(_peer, long), _peer).text;
    expect(cut.runes.length, reportTextMax);
    expect(cut, '😀' * reportTextMax);
    expect(reportedMessageOf(_msg(_peer, 'short'), _peer).text, 'short');
  });

  group('the messages a report may include', () {
    late SnowDatabase db;
    setUp(() => db = SnowDatabase(NativeDatabase.memory()));
    tearDown(() => db.close());

    Future<void> add(String id, String conv, String sender, String text,
        {int at = 1, String type = 'text', bool deleted = false}) =>
        db.messageDao.insertMessage(LocalMessagesCompanion.insert(
          id: id,
          conversationId: conv,
          senderSnowchatId: sender,
          dateSent: at,
          dateReceived: at,
          plaintext: text,
          type: Value(type),
          remoteDeleted: Value(deleted),
        ));

    test('1:1: the peer\'s and this user\'s text messages, newest first', () async {
      await add('a', _peer, _peer, 'first', at: 1);
      await add('b', _peer, _me, 'mine', at: 2);
      await add('c', _peer, _peer, 'a file', at: 3, type: 'file');
      await add('d', _peer, _peer, 'gone', at: 4, deleted: true);
      await add('e', _peer, _peer, '   ', at: 5);
      await add('f', _peer, _peer, 'last', at: 6);
      await add('x', 'other', _peer, 'elsewhere', at: 7);
      final found = await reportCandidates(db.messageDao,
          conversationId: _peer, reportedSnowId: _peer, includeMine: true, mySnowId: _me);
      expect(found.map((m) => m.id), ['f', 'b', 'a']);
    });

    test('a group: only the reported member\'s — never another member\'s or this user\'s', () async {
      const group = 'gv2group';
      await add('a', group, _peer, 'theirs', at: 1);
      await add('b', group, _me, 'mine', at: 2);
      await add('c', group, _third, 'someone else', at: 3);
      final found = await reportCandidates(db.messageDao,
          conversationId: group, reportedSnowId: _peer, includeMine: false, mySnowId: _me);
      expect(found.map((m) => m.id), ['a']);
    });

    test('at most the limit', () async {
      for (var i = 0; i < 8; i++) {
        await add('m$i', _peer, _peer, 'n$i', at: i);
      }
      final found = await reportCandidates(db.messageDao,
          conversationId: _peer, reportedSnowId: _peer, includeMine: true, mySnowId: _me, limit: 3);
      expect(found.map((m) => m.id), ['m7', 'm6', 'm5']);
    });
  });

  group('the client', () {
    late HttpServer server;
    final seen = <({String path, String? auth, Object? body})>[];
    var answer = 200;

    setUp(() async {
      seen.clear();
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((req) async {
        final text = await utf8.decodeStream(req);
        seen.add((path: req.uri.path, auth: req.headers.value('authorization'), body: jsonDecode(text)));
        req.response
          ..statusCode = answer
          ..headers.contentType = ContentType.json
          ..write(answer == 200 ? '{"ok":true}' : '{"error":{"code":"x"}}');
        await req.response.close();
      });
    });
    tearDown(() => server.close(force: true));

    AccountReport report() =>
        AccountReport(snowId: _peer, reason: ReportReason.spam, context: ReportContext.direct, messages: const []);

    test('posts the body to /reports with no login', () async {
      final client = AccountReportClient(baseUrl: 'http://127.0.0.1:${server.port}/api/v2');
      await client.send(report());
      client.close();
      expect(seen.single.path, '/api/v2/reports');
      expect(seen.single.auth, isNull);
      expect(seen.single.body, report().toJson());
    });

    test('each refusal is read as what it means', () async {
      final client = AccountReportClient(baseUrl: 'http://127.0.0.1:${server.port}/api/v2');
      for (final (status, failure) in const [
        (429, AccountReportFailure.rateLimited),
        (404, AccountReportFailure.accountGone),
        (400, AccountReportFailure.refused),
        (500, AccountReportFailure.refused),
      ]) {
        answer = status;
        await expectLater(
          client.send(report()),
          throwsA(isA<AccountReportException>().having((e) => e.failure, 'failure', failure)),
          reason: '$status',
        );
      }
      answer = 200;
      client.close();
    });

    test('no server → network', () async {
      final port = server.port;
      await server.close(force: true);
      final client = AccountReportClient(baseUrl: 'http://127.0.0.1:$port/api/v2');
      await expectLater(
        client.send(report()),
        throwsA(isA<AccountReportException>().having((e) => e.failure, 'failure', AccountReportFailure.network)),
      );
      client.close();
    });
  });
}
