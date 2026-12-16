/// @file        report_account_screen.dart
/// @description Report an account (design 2026-12-15-app-review-1028 §4.1): pick a reason, pick up to 10 text
///              messages to include, read what leaves the device, choose whether to block too, send. Opened from
///              the 1:1 chat menu, a message's long-press menu, the "Not in your friends" bar, a friend's More sheet
///              and a group member's sheet.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-15
/// @lastUpdated 2026-12-15
///
/// @functions
///  - openReportAccount(): push the screen → a ReportOutcome when a report was sent, null otherwise
///  - ReportOutcome: what happened (whether the account was blocked too)
///  - ReportAccountScreen: the screen
///
/// Notes:
///  - The report carries no login (AccountReportClient). The chosen messages are sent in plain text — the screen
///    says so above the Send button, with the server's host.
///  - "Also block" is checked by default and blocks through ContactNotifier.blockContact, as the friend list does;
///    the caller does what else a block means where it was opened (the chat screen removes the chat).
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart' show blockedAccountsProvider, currentSnowIdProvider, messageDaoProvider;
import '../../core/blocking/block_list.dart' show BlockLimitReached;
import '../../core/config/server_profile.dart';
import '../../shared/constants/colors.dart';
import '../../shared/constants/sizes.dart';
import '../chat/models/message.dart';
import '../contacts/contact_provider.dart';
import 'account_report.dart';

/// A report was sent; [blocked]: the account was blocked as well.
class ReportOutcome {
  final bool blocked;
  const ReportOutcome({required this.blocked});
}

/// Report [snowId] (shown as [name]), met in [reportContext]. With [conversationId] the screen offers that chat's
/// text messages ([preselectedMessageId] checked at the start). Shows "Report sent" when it was.
Future<ReportOutcome?> openReportAccount(
  BuildContext context, {
  required String snowId,
  required String name,
  required ReportContext reportContext,
  String? conversationId,
  String? preselectedMessageId,
}) async {
  final outcome = await Navigator.of(context).push<ReportOutcome>(MaterialPageRoute(
    fullscreenDialog: true,
    builder: (_) => ReportAccountScreen(
      snowId: snowId,
      name: name,
      reportContext: reportContext,
      conversationId: conversationId,
      preselectedMessageId: preselectedMessageId,
    ),
  ));
  if (outcome != null && context.mounted) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(outcome.blocked ? 'Report sent. $name is blocked.' : 'Report sent. Thank you.'),
      behavior: SnackBarBehavior.floating,
    ));
  }
  return outcome;
}

class ReportAccountScreen extends ConsumerStatefulWidget {
  final String snowId;
  final String name;
  final ReportContext reportContext;
  final String? conversationId;
  final String? preselectedMessageId;

  const ReportAccountScreen({
    super.key,
    required this.snowId,
    required this.name,
    required this.reportContext,
    this.conversationId,
    this.preselectedMessageId,
  });

  @override
  ConsumerState<ReportAccountScreen> createState() => _ReportAccountScreenState();
}

class _ReportAccountScreenState extends ConsumerState<ReportAccountScreen> {
  ReportReason? _reason;
  List<Message>? _candidates;
  final Set<String> _chosen = {};
  late bool _alsoBlock;
  late final bool _alreadyBlocked;
  bool _sending = false;

  @override
  void initState() {
    super.initState();
    _alreadyBlocked = ref.read(blockedAccountsProvider).valueOrNull?.contains(widget.snowId) ?? false;
    _alsoBlock = !_alreadyBlocked;
    _loadCandidates();
  }

  Future<void> _loadCandidates() async {
    final conversationId = widget.conversationId;
    if (conversationId == null) {
      setState(() => _candidates = const []);
      return;
    }
    List<Message> found;
    try {
      found = await reportCandidates(
        ref.read(messageDaoProvider),
        conversationId: conversationId,
        reportedSnowId: widget.snowId,
        includeMine: widget.reportContext == ReportContext.direct,
        mySnowId: ref.read(currentSnowIdProvider),
      );
    } catch (_) {
      found = const [];
    }
    if (!mounted) return;
    setState(() {
      _candidates = found;
      final pre = widget.preselectedMessageId;
      if (pre != null && found.any((m) => m.id == pre)) _chosen.add(pre);
    });
  }

  String get _host {
    final host = activeServerProfile.serverHost;
    return host.isEmpty ? 'this server' : host;
  }

  Future<void> _send() async {
    final reason = _reason;
    if (reason == null || _sending) return;
    setState(() => _sending = true);
    final candidates = _candidates ?? const <Message>[];
    // Oldest first, as they were written.
    final chosen = candidates.where((m) => _chosen.contains(m.id)).toList().reversed;
    final report = AccountReport(
      snowId: widget.snowId,
      reason: reason,
      context: widget.reportContext,
      messages: [for (final m in chosen) reportedMessageOf(m, widget.snowId)],
    );
    try {
      await ref.read(accountReportClientProvider).send(report);
    } on AccountReportException catch (e) {
      if (!mounted) return;
      setState(() => _sending = false);
      _say(switch (e.failure) {
        AccountReportFailure.network => 'Could not send the report. Check your connection and try again.',
        AccountReportFailure.rateLimited => 'Too many reports from this network. Try again in an hour.',
        AccountReportFailure.accountGone => 'This account no longer exists.',
        AccountReportFailure.refused => 'The server did not take the report.',
      });
      return;
    }
    var blocked = false;
    if (_alsoBlock && !_alreadyBlocked) {
      try {
        await ref.read(contactProvider.notifier).blockContact(widget.snowId);
        blocked = true;
      } on BlockLimitReached {
        if (mounted) _say(blockLimitText);
      } catch (_) {
        if (mounted) _say('The report was sent, but blocking did not work. Try again from the menu.');
      }
    }
    if (mounted) Navigator.of(context).pop(ReportOutcome(blocked: blocked));
  }

  void _say(String text) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text), behavior: SnackBarBehavior.floating));
  }

  @override
  Widget build(BuildContext context) {
    const heading = TextStyle(color: SnowColors.textPrimary, fontSize: 15, fontWeight: FontWeight.w600);
    const small = TextStyle(color: SnowColors.textSecondary, fontSize: 13);
    final candidates = _candidates;
    return Scaffold(
      backgroundColor: SnowColors.background,
      appBar: AppBar(
        backgroundColor: SnowColors.background,
        title: Text('Report ${widget.name}', overflow: TextOverflow.ellipsis),
      ),
      body: SafeArea(
        child: Column(
          children: [
            Expanded(
              child: ListView(
                padding: const EdgeInsets.symmetric(vertical: SnowSizes.md),
                children: [
                  const Padding(
                    padding: EdgeInsets.symmetric(horizontal: SnowSizes.lg),
                    child: Text('Why are you reporting this account?', style: heading),
                  ),
                  const SizedBox(height: 4),
                  RadioGroup<ReportReason>(
                    groupValue: _reason,
                    onChanged: (r) => setState(() => _reason = r),
                    child: Column(
                      children: [
                        for (final r in ReportReason.values)
                          RadioListTile<ReportReason>(
                            key: ValueKey('reason:${r.name}'),
                            value: r,
                            dense: true,
                            activeColor: SnowColors.primary,
                            title: Text(r.label, style: const TextStyle(color: SnowColors.textPrimary)),
                          ),
                      ],
                    ),
                  ),
                  const Divider(color: SnowColors.divider, height: 24),
                  if (widget.conversationId != null) ...[
                    const Padding(
                      padding: EdgeInsets.symmetric(horizontal: SnowSizes.lg),
                      child: Text('Messages to include', style: heading),
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(SnowSizes.lg, 4, SnowSizes.lg, 4),
                      child: Text(
                        'Choose up to $reportMessagesMax text messages. They help the operator understand what '
                        'happened.',
                        style: small,
                      ),
                    ),
                    if (candidates == null)
                      const Padding(
                        padding: EdgeInsets.all(SnowSizes.md),
                        child: Center(child: CircularProgressIndicator()),
                      )
                    else if (candidates.isEmpty)
                      const Padding(
                        padding: EdgeInsets.symmetric(horizontal: SnowSizes.lg, vertical: 8),
                        child: Text('There are no text messages to include.', style: small),
                      )
                    else
                      for (final m in candidates) _messageTile(m),
                    const Divider(color: SnowColors.divider, height: 24),
                  ],
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: SnowSizes.lg),
                    child: Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: SnowColors.surfaceVariant,
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Text(
                        'The report goes to the operator of $_host. It names this account and the reason'
                        '${widget.conversationId != null ? ', and the messages you choose are sent as plain text so the operator can read them' : ''}. '
                        'Your own account is not named. Everything else stays end-to-end encrypted.',
                        style: small,
                      ),
                    ),
                  ),
                  if (!_alreadyBlocked)
                    CheckboxListTile(
                      key: const ValueKey('report:alsoBlock'),
                      value: _alsoBlock,
                      onChanged: _sending ? null : (v) => setState(() => _alsoBlock = v ?? false),
                      activeColor: SnowColors.primary,
                      controlAffinity: ListTileControlAffinity.leading,
                      title: Text('Also block ${widget.name}', style: const TextStyle(color: SnowColors.textPrimary)),
                      subtitle: const Text('They can no longer message or call you. They are not told.', style: small),
                    ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.all(SnowSizes.lg),
              child: SizedBox(
                width: double.infinity,
                child: ElevatedButton(
                  key: const ValueKey('report:send'),
                  onPressed: _reason == null || _sending ? null : _send,
                  style: ElevatedButton.styleFrom(backgroundColor: SnowColors.error),
                  child: _sending
                      ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                      : const Text('Send report'),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  static const _months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];

  /// "Dec 15, 09:05".
  static String _when(DateTime t) =>
      '${_months[t.month - 1]} ${t.day}, ${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';

  Widget _messageTile(Message m) {
    final chosen = _chosen.contains(m.id);
    final full = _chosen.length >= reportMessagesMax;
    final theirs = m.senderSnowchatId == widget.snowId;
    final when = _when(m.timestamp.toLocal());
    return CheckboxListTile(
      key: ValueKey('report:msg:${m.id}'),
      value: chosen,
      onChanged: _sending || (!chosen && full)
          ? null
          : (v) => setState(() => v == true ? _chosen.add(m.id) : _chosen.remove(m.id)),
      activeColor: SnowColors.primary,
      controlAffinity: ListTileControlAffinity.leading,
      dense: true,
      title: Text(m.plaintext, maxLines: 3, overflow: TextOverflow.ellipsis, style: const TextStyle(color: SnowColors.textPrimary)),
      subtitle: Text('${theirs ? widget.name : 'You'} · $when', style: const TextStyle(color: SnowColors.textTertiary, fontSize: 12)),
    );
  }
}
