/// @file        account_report.dart
/// @description A report of an account to the operator of this build's server (design
///              2026-12-15-app-review-1028 §4.1): the report itself (which account, why, from a 1:1 chat or a group
///              — never which group — and the text messages the reporter chose), the client that sends it with no
///              login (POST /api/v2/reports — the server does not learn who reports), and the messages a report may
///              offer to include.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-15
/// @lastUpdated 2026-12-15
///
/// @functions
///  - ReportReason / ReportContext: the wire codes and their labels
///  - ReportedMessage / AccountReport: what is sent (toJson)
///  - reportedMessageOf(): a chat message as a reported one (text cut at reportTextMax characters)
///  - AccountReportClient.send(): POST the report → or AccountReportException
///  - accountReportClientProvider: the client of this build's server
///  - reportCandidates(): the text messages a report of an account may include, newest first
///
/// Notes:
///  - The chosen messages leave the device in plain text: the reporter's own disclosure of what they received,
///    shown to them before it is sent (report_account_screen.dart). Nothing else of the chat does.
///  - Limits match the server (services/UserReportService.ts): 10 messages, 2,000 characters each.
library;

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/network/api_endpoints.dart';
import '../../core/storage/daos/message_dao.dart';
import '../chat/models/message.dart';
import '../chat/providers/message_repository.dart';

/// At most this many messages go with a report.
const int reportMessagesMax = 10;

/// A reported message is cut at this many characters (Unicode code points, as the server counts them).
const int reportTextMax = 2000;

/// Why an account is reported (wire codes of POST /reports).
enum ReportReason {
  spam(1, 'Spam'),
  harassment(2, 'Harassment or bullying'),
  sexual(3, 'Sexual content'),
  violence(4, 'Violence or threats'),
  scam(5, 'Scam or impersonation'),
  illegal(6, 'Illegal content'),
  other(7, 'Something else');

  final int code;
  final String label;
  const ReportReason(this.code, this.label);
}

/// Where the reported account was met: a 1:1 chat or a group (which group is never sent).
enum ReportContext {
  direct(1),
  group(2);

  final int code;
  const ReportContext(this.code);
}

class ReportedMessage {
  final String text;
  final int sentAtMs;

  /// Sent by the reported account (false: the reporter's own message, for context).
  final bool fromReported;

  const ReportedMessage({required this.text, required this.sentAtMs, required this.fromReported});

  Map<String, Object> toJson() => {'text': text, 'sentAtMs': sentAtMs, 'fromReported': fromReported};
}

/// [message] as a reported message; [reportedSnowId] tells whose it is.
ReportedMessage reportedMessageOf(Message message, String reportedSnowId) {
  final runes = message.plaintext.runes;
  final text = runes.length <= reportTextMax
      ? message.plaintext
      : String.fromCharCodes(runes.take(reportTextMax));
  return ReportedMessage(
    text: text,
    sentAtMs: message.timestamp.millisecondsSinceEpoch,
    fromReported: message.senderSnowchatId == reportedSnowId,
  );
}

class AccountReport {
  final String snowId;
  final ReportReason reason;
  final ReportContext context;
  final List<ReportedMessage> messages;

  AccountReport({
    required this.snowId,
    required this.reason,
    required this.context,
    required this.messages,
  }) {
    if (messages.length > reportMessagesMax) {
      throw ArgumentError.value(messages.length, 'messages', 'at most $reportMessagesMax');
    }
  }

  Map<String, Object> toJson() => {
        'snowId': snowId,
        'reason': reason.code,
        'context': context.code,
        'messages': [for (final m in messages) m.toJson()],
      };
}

enum AccountReportFailure {
  /// The server could not be reached.
  network,

  /// Too many reports from this network address in the last hour.
  rateLimited,

  /// The server knows no such account (deleted).
  accountGone,

  /// Any other refusal.
  refused,
}

class AccountReportException implements Exception {
  final AccountReportFailure failure;
  const AccountReportException(this.failure);

  @override
  String toString() => 'AccountReportException(${failure.name})';
}

/// Sends reports with no login: the request carries no token, so the server cannot tell who reports.
class AccountReportClient {
  final Dio _dio;

  AccountReportClient({String? baseUrl})
      : _dio = Dio(BaseOptions(
          baseUrl: baseUrl ?? ApiEndpoints.getBaseUrl(),
          connectTimeout: const Duration(seconds: 15),
          receiveTimeout: const Duration(seconds: 30),
          headers: const {'Content-Type': 'application/json', 'Accept': 'application/json'},
          // Statuses are handled here; an error status is not an exception.
          validateStatus: (_) => true,
        ));

  Future<void> send(AccountReport report) async {
    final Response<Object?> response;
    try {
      response = await _dio.post<Object?>('/reports', data: report.toJson());
    } on DioException {
      throw const AccountReportException(AccountReportFailure.network);
    }
    switch (response.statusCode) {
      case 200:
        return;
      case 429:
        throw const AccountReportException(AccountReportFailure.rateLimited);
      case 404:
        throw const AccountReportException(AccountReportFailure.accountGone);
      default:
        throw const AccountReportException(AccountReportFailure.refused);
    }
  }

  void close() => _dio.close(force: true);
}

final accountReportClientProvider = Provider<AccountReportClient>((ref) {
  final client = AccountReportClient();
  ref.onDispose(client.close);
  return client;
});

/// The text messages of [conversationId] a report of [reportedSnowId] may include, newest first, at most [limit]:
/// the reported account's, and with [includeMine] this user's own ([mySnowId]) — in a 1:1 chat, for context. In a
/// group only the reported member's: another member's words are not this user's to disclose.
Future<List<Message>> reportCandidates(
  MessageDao dao, {
  required String conversationId,
  required String reportedSnowId,
  required bool includeMine,
  required String? mySnowId,
  int limit = 50,
}) async {
  final rows = await dao.getMessagesForConversation(conversationId);
  final picked = <Message>[];
  for (final row in rows.reversed) {
    final m = MessageRepository.convertToMessage(row);
    if (m.type != MessageType.text || m.isDeleted || m.plaintext.trim().isEmpty) continue;
    final theirs = m.senderSnowchatId == reportedSnowId;
    final mine = includeMine && mySnowId != null && m.senderSnowchatId == mySnowId;
    if (!theirs && !mine) continue;
    picked.add(m);
    if (picked.length >= limit) break;
  }
  return picked;
}
