/// @file        system_message_bubble.dart
/// @description System-message bubble widget — renders group-event (member added/removed, name change, etc.) system notices
///              as centered gray text. Phase 10: includes decryption-failed placeholder rendering.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-03-31
/// @lastUpdated 2026-12-22 (the placeholder of a 1:1 message says that it cannot be opened (P-17, design 2026-12-22-audit-fixes-design §3.6)). Earlier 2026-12-11 (QA-17: an acted-on "you" is lower case; QA-8: an acted-on account nobody here knows reads "someone"). Earlier 2026-12-09 (a group line falls back to the names written with it — byName / aboutName, I-8 — before a short snowId). Earlier 2026-12-07 (_PeerRenamedLine: a 1:1 peer's rename — "<from> changed their name to <to>", the
///              name this user gives the peer first when there is one, "Same account — SnowChat ID
///              unchanged" under it; a tap opens the safety number — design
///              2026-12-07-nickname-rename-notice-alias §3).
///              Earlier 2026-11-27 (wallet removed: no transfer_completed bubble, no explorer link).
///              Earlier 2026-11-21 (no safety_number_changed bubble — nothing writes that event since the legacy TOFU policy is gone). Earlier 2026-11-20 (group protocol v2: a line that carries a group event is worded here
///              with the names the user knows the accounts by — _Gv2EventLine; a v2 message
///              whose key has not come says that it may still arrive).
///              Earlier 2026-05-06 (missed-call countdown anchor switched from
///              metadata['insertedAtMs'] to ChatScreen's _screenEnteredAt
///              when provided. Tester report 2026-05-06 — "user enters chat
///              several minutes after a missed call and barely sees the
///              countdown" — fixed by giving them up to the full 5-minute
///              window from when they actually see the bubble. drift
///              row expiry stays insertion-based per call/CLAUDE.md §2.2
///              zero-trace cap. Earlier 2026-04-26: header English
///              translation; 2026-04-20 Wallet V2 Phase G:
///              _TransferCompletedBubble.)
///
/// @functions
///  - SystemMessageBubble: StatelessWidget rendering WhatsApp-style system messages
///  - _buildDecryptionFailedBubble(): decryption-failed placeholder UI (lock icon + guidance copy)
///  - _PeerRenamedLine: a 1:1 peer changed or removed its name
///  - _Gv2EventLine: a change of a group protocol v2 group, worded with local names
///  - _MissedCallBubble: missed call — 5-min countdown + red call_missed icon (StatefulWidget)

import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../../app/providers.dart' show currentSnowIdProvider, nameCertServiceProvider;
import '../../../core/contacts/name_cert_service.dart' show peerRenamedEventType;
import '../../../core/group_v2/gv2_events.dart' show gv2EventText;
import '../../group/providers/group_detail_provider.dart';
import '../../group/providers/gv2_group_provider.dart';
import '../../../shared/constants/colors.dart';
import '../models/message.dart';

/// WhatsApp-style centered system message (no sender bubble).
/// Used for group events like member added/removed, name changes, etc.
/// Also renders decryption failure placeholders (Phase 10 P0-B).
class SystemMessageBubble extends StatelessWidget {
  final Message message;

  /// 2026-05-06: missed-call countdown anchor. Passed down from ChatScreen
  /// so every missed-call bubble in the same chat session shares the same
  /// "entered at" timestamp. Optional for back-compat — null falls back
  /// to the metadata insertedAt anchor (legacy behaviour).
  final DateTime? screenEnteredAt;

  const SystemMessageBubble({
    super.key,
    required this.message,
    this.screenEnteredAt,
  });

  /// Returns the message metadata map, or an empty map if absent.
  Map<String, dynamic> _decodeMetadata() {
    final raw = message.metadata;
    if (raw == null) return const {};
    return raw;
  }

  @override
  Widget build(BuildContext context) {
    // Phase 10 P0-B: decryption failure placeholder
    if (message.status == MessageStatus.decryptionFailed) {
      return _buildDecryptionFailedBubble(context);
    }

    final metadata = _decodeMetadata();
    final eventType = metadata['eventType'] as String?;
    // V1.0.1: missed-call system message — dynamic countdown display.
    // Per call/CLAUDE.md §2.2 restrictive notification policy (forced 5-min TTL).
    // Phase I follow-up (2026-04-21): caller-side busy/offline result messages
    // also render the same bubble — reuses the 5-min TTL countdown.
    if (eventType == 'missed_voice_call' ||
        (eventType != null && eventType.startsWith('outgoing_voice_call_'))) {
      return _MissedCallBubble(
        message: message,
        metadata: metadata,
        screenEnteredAt: screenEnteredAt,
      );
    }
    // Group protocol v2: a change of the group, worded here with the names
    // this user knows the accounts by (the stored text names them by
    // nickname or id).
    if (metadata['gv2Event'] is String) {
      return _Gv2EventLine(message: message, metadata: metadata);
    }
    if (eventType == peerRenamedEventType && metadata['from'] is String) {
      return _PeerRenamedLine(message: message, metadata: metadata);
    }

    return _plainLine(message.plaintext);
  }

  static Widget _plainLine(String text) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 24),
      child: Center(
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          decoration: BoxDecoration(
            color: SnowColors.surface.withValues(alpha: 0.5),
            borderRadius: BorderRadius.circular(8),
          ),
          child: Text(
            text,
            style: const TextStyle(
              color: SnowColors.textTertiary,
              fontSize: 12,
            ),
            textAlign: TextAlign.center,
          ),
        ),
      ),
    );
  }

  /// Renders a decryption failure placeholder with a lock icon and (legacy doc).
  /// Below: missed call bubble with live countdown (Auto-deletes in mm:ss).
  /// informative text. Matches Signal's "Waiting for this message.
  /// This may take a moment." UX pattern.
  Widget _buildDecryptionFailedBubble(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 24),
      child: Center(
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          decoration: BoxDecoration(
            color: SnowColors.surface.withValues(alpha: 0.6),
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
              color: SnowColors.textTertiary.withValues(alpha: 0.2),
              width: 0.5,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.lock_outline_rounded,
                size: 16,
                color: SnowColors.textTertiary.withValues(alpha: 0.7),
              ),
              const SizedBox(width: 8),
              Flexible(
                child: Text(
                  // A v2 group message whose key has not come: only its
                  // sender's device can give the key.
                  _decodeMetadata()['gv2Waiting'] == true
                      ? 'This message cannot be read yet. It appears once '
                          'its sender is back online.'
                      // P-17: nothing brings it back by itself.
                      : "This message can't be opened. Ask the sender to send it again.",
                  style: TextStyle(
                    color: SnowColors.textTertiary.withValues(alpha: 0.9),
                    fontSize: 13,
                    fontStyle: FontStyle.italic,
                  ),
                  textAlign: TextAlign.center,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// V1.0.1: missed-call bubble — forced 5-min TTL countdown (Auto-deletes in mm:ss).
/// 1-second setState driven off the chat-screen-entered anchor (preferred) or
/// `metadata['insertedAtMs']` (legacy fallback). call/CLAUDE.md §2.2.
///
/// 2026-05-06 anchor change: when ChatScreen provides `screenEnteredAt`, the
/// countdown starts from the moment the user opened the chat, not from when
/// the system message was inserted. Earlier behaviour gave the user only
/// the residual portion of the 5-minute window — if they opened the chat 4
/// minutes after the call, they had 1 minute or less to act on the
/// callback hint. Anchoring on the screen-open moment gives them up to the
/// full 5 minutes from the time they actually see the bubble. drift expiry
/// remains insertion-based, so the bubble may unmount earlier than the
/// countdown suggests when the row deletes — that is expected behaviour
/// (zero-trace cap, not a bug).
class _MissedCallBubble extends StatefulWidget {
  final Message message;
  final Map<String, dynamic> metadata;
  final DateTime? screenEnteredAt;

  const _MissedCallBubble({
    required this.message,
    required this.metadata,
    this.screenEnteredAt,
  });

  @override
  State<_MissedCallBubble> createState() => _MissedCallBubbleState();
}

class _MissedCallBubbleState extends State<_MissedCallBubble> {
  static const _ttl = Duration(minutes: 5);
  Timer? _timer;
  late DateTime _anchor;

  @override
  void initState() {
    super.initState();
    if (widget.screenEnteredAt != null) {
      _anchor = widget.screenEnteredAt!;
    } else {
      // Legacy fallback — used if a future caller renders the bubble
      // outside ChatScreen and does not pass screenEnteredAt. Same
      // semantics as before the 2026-05-06 anchor change.
      final ms = widget.metadata['insertedAtMs'];
      _anchor = ms is int
          ? DateTime.fromMillisecondsSinceEpoch(ms)
          : DateTime.now();
    }
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Duration get _remaining {
    final elapsed = DateTime.now().difference(_anchor);
    final remaining = _ttl - elapsed;
    return remaining.isNegative ? Duration.zero : remaining;
  }

  String _formatRemaining(Duration d) {
    final mm = d.inMinutes.toString().padLeft(2, '0');
    final ss = (d.inSeconds % 60).toString().padLeft(2, '0');
    return '$mm:$ss';
  }

  @override
  Widget build(BuildContext context) {
    const accent = SnowColors.error;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 24),
      child: Center(
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          decoration: BoxDecoration(
            color: accent.withValues(alpha: 0.10),
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: accent.withValues(alpha: 0.5)),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.call_missed, size: 16, color: accent),
                  const SizedBox(width: 8),
                  Flexible(
                    child: Text(
                      widget.message.plaintext,
                      style: const TextStyle(
                        color: accent,
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                      ),
                      textAlign: TextAlign.center,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 2),
              Text(
                'Auto-deletes in ${_formatRemaining(_remaining)}',
                style: TextStyle(
                  color: accent.withValues(alpha: 0.7),
                  fontSize: 10,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The line a 1:1 peer's rename wrote in its room (design
/// 2026-12-07-nickname-rename-notice-alias §3). The row holds {from, to}; the
/// name this user gives the peer goes first when there is one. Says that the
/// account is the same (the certificate names the same snowId) — not that the
/// safety number is: a tap opens it, to check.
class _PeerRenamedLine extends ConsumerWidget {
  final Message message;
  final Map<String, dynamic> metadata;

  const _PeerRenamedLine({required this.message, required this.metadata});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final peer = message.conversationId;
    final from = metadata['from'] as String;
    final to = metadata['to'];
    final alias = ref.read(nameCertServiceProvider).cachedAlias(peer);
    final who = alias == null ? from : '$alias ($from)';
    final text = to is String && to.isNotEmpty
        ? '$who changed their name to $to'
        : '$who removed their name';
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 24),
      child: Center(
        child: InkWell(
          borderRadius: BorderRadius.circular(8),
          onTap: () => context.push(
              '/safety/$peer?name=${Uri.encodeQueryComponent(alias ?? (to is String && to.isNotEmpty ? to : from))}'),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            decoration: BoxDecoration(
              color: SnowColors.surface.withValues(alpha: 0.5),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  text,
                  style: const TextStyle(
                    color: SnowColors.textTertiary,
                    fontSize: 12,
                  ),
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 2),
                const Text(
                  'Same account — SnowChat ID unchanged',
                  style: TextStyle(
                    color: SnowColors.textTertiary,
                    fontSize: 11,
                  ),
                  textAlign: TextAlign.center,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// The system line of a change in a group protocol v2 group. The row holds
/// the event itself ({gv2Event, by, about, title}) and the names the device
/// knew then ({byName, aboutName}); the accounts are named here in the order
/// of design §5.7 — "You", a contact's or friend's name, the member's name
/// (joined with, else looked up), the name written with the line, a short
/// form of the id. A name is
/// for reading only: who did what was decided by the group's change log.
class _Gv2EventLine extends ConsumerWidget {
  final Message message;
  final Map<String, dynamic> metadata;

  const _Gv2EventLine({required this.message, required this.metadata});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final me = ref.watch(currentSnowIdProvider);
    final known = ref.watch(gv2KnownNamesProvider);
    final members = ref.watch(groupDetailProvider(message.conversationId)).members;

    // QA-17: the acting account begins the line ("You"); the one acted on
    // sits in the middle ("you"). QA-8: an account acted on that nobody here
    // knows a name for reads "someone", never a short id.
    String name(Object? snowId, Object? written, {bool object = false}) {
      if (snowId is! String || snowId.isEmpty) return object ? 'someone' : 'Someone';
      if (snowId == me) return object ? 'you' : 'You';
      String? nickname;
      for (final m in members) {
        if (m.snowchatId == snowId) nickname = m.displayName;
      }
      // The name written with the line (the sink's, I-8) comes after the
      // names known now: it is what this device knew of a member that has
      // no row any more.
      final fallback = nickname ?? (written is String && written.isNotEmpty ? written : null);
      final knownName = known[snowId];
      if (object && fallback == null && (knownName == null || knownName.isEmpty)) {
        return 'someone';
      }
      return gv2DisplayName(snowId, known: known, nickname: fallback);
    }

    final title = metadata['title'];
    final text = gv2EventText(
      event: metadata['gv2Event'] as String,
      by: name(metadata['by'], metadata['byName']),
      about: name(metadata['about'], metadata['aboutName'], object: true),
      title: title is String ? title : null,
    );
    return SystemMessageBubble._plainLine(text ?? message.plaintext);
  }
}
