/// @file        message_bubble.dart
/// @description Message bubble widget — renders text/voice/image/file messages in outgoing/incoming style, includes reply-quote, deletion state, link preview
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-03-29
/// @lastUpdated 2026-12-30 (F-02: a group message that missed members says so). Earlier 2026-12-11 (QA-25: recipientGone — a failed message to an account that no longer exists says so, with no retry). Earlier 2026-12-01 (SC-39 §2.1: the link preview is the one that came inside the message (its row's
///              metadata, checked again with LinkPreview.fromMetadata) — the bubble no longer takes a
///              LinkPreviewService or fetches anything for a URL in the text). Earlier 2026-11-21 (onRetry: a failed message of this user shows "Not sent — tap to retry"
///              under the bubble — the 1:1 outbox sends it again). Earlier 2026-08-03 (F7: wrap the text bubble Container in Flexible so a
///              fixed 280px bubble + the time/status column + 4px spacing no
///              longer overflows a narrow (320dp) row by ~22px; the loose fit
///              keeps the bubble hugging its content up to bubbleMaxWidth on
///              wide screens. Only the text bubble carries the timestamp OUTSIDE
///              the bubble in the Row — file/voice keep it inside and image is
///              already screen-relative, so they don't hit this.) Earlier
///              2026-05-08 (Phase 2 reply-quote display name — bubble now
///              accepts an optional replyToSenderDisplayName so the quote
///              header reads "Benjamin" / "pajooman003" instead of the
///              cryptic shortened snow ID. Resolution happens in
///              chat_screen.dart against the current messages list, which
///              already carries senderDisplayName for every loaded
///              message. Earlier 2026-04-26: header + inline English
///              translation; 2026-04-12 Phase 10 P0-B added
///              decryptionFailed state icon.)
///
/// @functions
///  - MessageBubble: StatelessWidget rendering chat-message bubbles (delegates voice -> VoiceMessageBubble, image -> ImageMessageBubble, file -> FileMessageBubble)

import 'package:flutter/material.dart';
import '../../../core/link_preview/link_preview.dart';
import '../../../shared/constants/colors.dart';
import '../../../shared/constants/sizes.dart';
import '../models/message.dart';
import 'file_message_bubble.dart';
import 'image_message_bubble.dart';
import 'link_preview_widget.dart';
import 'voice_message_bubble.dart';

/// Sender role for incoming bubble color differentiation.
enum SenderRole { none, admin, owner }

class MessageBubble extends StatelessWidget {
  final Message message;
  final bool isMine;
  final SenderRole senderRole;
  final VoidCallback? onLongPress;
  final VoidCallback? onTapReply;

  /// Auto-translation result (memory only — passed in from outside).
  final String? translatedText;

  /// Whether translation is currently loading.
  final bool isTranslating;

  /// Display name to show inside the reply-quote box (resolved by the
  /// caller against the current messages list / contacts directory).
  /// Null falls back to a shortened snow ID — that path stays as the
  /// last-ditch fallback when the original sender is no longer reachable
  /// through any locally loaded data.
  final String? replyToSenderDisplayName;

  /// A failed message of this user: send it again (the 1:1 outbox). Shown
  /// as "Not sent — tap to retry" under the bubble; null: no retry offered.
  final VoidCallback? onRetry;

  /// QA-25: the 1:1 peer no longer exists (the server refused the send and
  /// the identity directory does not know the account): a failed message of
  /// this user says so under the bubble, with no retry.
  final bool recipientGone;

  const MessageBubble({
    super.key,
    required this.message,
    required this.isMine,
    this.senderRole = SenderRole.none,
    this.onLongPress,
    this.onTapReply,
    this.translatedText,
    this.isTranslating = false,
    this.replyToSenderDisplayName,
    this.onRetry,
    this.recipientGone = false,
  });

  /// Whether this file message contains an image based on mimeType or fileName extension.
  bool get _isImageFile {
    final mimeType = message.metadata?['mimeType'] as String? ?? '';
    if (mimeType.startsWith('image/')) return true;
    // Fallback: check fileName extension (when server metadata lacks mimeType)
    final fileName = message.metadata?['fileName'] as String? ?? message.plaintext;
    final ext = fileName.split('.').last.toLowerCase();
    return const {'jpg', 'jpeg', 'png', 'gif', 'webp', 'heic', 'heif', 'bmp', 'svg'}
        .contains(ext);
  }

  @override
  Widget build(BuildContext context) {
    final bubble = _buildBubble(context);
    final retry = onRetry;
    if (isMine && message.status == MessageStatus.failed && recipientGone) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.end,
        mainAxisSize: MainAxisSize.min,
        children: [
          bubble,
          const Padding(
            padding: EdgeInsets.symmetric(horizontal: 12, vertical: 4),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.person_off_outlined, size: 14, color: SnowColors.error),
                SizedBox(width: 4),
                Flexible(
                  child: Text(
                    'Not delivered — this account no longer exists',
                    style: TextStyle(color: SnowColors.error, fontSize: 12),
                  ),
                ),
              ],
            ),
          ),
        ],
      );
    }
    if (isMine && message.status == MessageStatus.partlySent) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.end,
        mainAxisSize: MainAxisSize.min,
        children: [
          bubble,
          const Padding(
            padding: EdgeInsets.symmetric(horizontal: 12, vertical: 4),
            child: Text(
              'Not delivered to everyone',
              style: TextStyle(color: SnowColors.textTertiary, fontSize: 12),
            ),
          ),
        ],
      );
    }
    if (!isMine || message.status != MessageStatus.failed || retry == null) {
      return bubble;
    }
    // A failed message of this user, of any kind: the retry sits under it
    // (the voice / file bubbles take taps for themselves).
    return Column(
      crossAxisAlignment: CrossAxisAlignment.end,
      mainAxisSize: MainAxisSize.min,
      children: [
        bubble,
        Semantics(
          button: true,
          label: 'Not sent. Tap to retry',
          child: InkWell(
            onTap: retry,
            borderRadius: BorderRadius.circular(8),
            child: const Padding(
              padding: EdgeInsets.symmetric(horizontal: 12, vertical: 4),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.refresh_rounded, size: 14, color: SnowColors.error),
                  SizedBox(width: 4),
                  Text(
                    'Not sent — tap to retry',
                    style: TextStyle(color: SnowColors.error, fontSize: 12),
                  ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildBubble(BuildContext context) {
    // Delegate to VoiceMessageBubble for voice messages
    if (message.type == MessageType.voice) {
      return GestureDetector(
        onLongPress: onLongPress,
        child: VoiceMessageBubble(message: message, isMine: isMine),
      );
    }

    // Delegate to ImageMessageBubble for image file messages
    if (message.type == MessageType.file && _isImageFile) {
      return GestureDetector(
        onLongPress: onLongPress,
        child: ImageMessageBubble(message: message, isMine: isMine),
      );
    }

    // Delegate to FileMessageBubble for non-image file messages
    if (message.type == MessageType.file) {
      return GestureDetector(
        onLongPress: onLongPress,
        child: FileMessageBubble(message: message, isMine: isMine),
      );
    }

    // The link preview that came inside the message (SC-39): nothing is
    // fetched for a URL in the text.
    final linkPreview = message.isDeleted
        ? null
        : LinkPreview.fromMetadata(message.metadata, message.plaintext);

    // Time + status widget (displayed outside bubble, LINE/KakaoTalk style)
    final timeStatus = Padding(
      padding: const EdgeInsets.only(bottom: 2),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.end,
        crossAxisAlignment:
            isMine ? CrossAxisAlignment.end : CrossAxisAlignment.start,
        children: [
          if (isMine) _buildStatusIcon(),
          const SizedBox(height: 2),
          Text(
            _formatTime(message.timestamp),
            style: const TextStyle(
              color: SnowColors.textSecondary,
              fontSize: 10,
            ),
          ),
        ],
      ),
    );

    return GestureDetector(
      onLongPress: onLongPress,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 2),
        child: Row(
          mainAxisAlignment:
              isMine ? MainAxisAlignment.end : MainAxisAlignment.start,
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            // Sent: time+status LEFT of bubble
            if (isMine) ...[
              timeStatus,
              const SizedBox(width: 4),
            ],
            // Bubble — Flexible so the Row can shrink it below bubbleMaxWidth
            // when the time/status column and spacing would otherwise push the
            // total past the row width (a fixed 280 bubble + timestamp + 4px
            // overflowed a 320dp row by ~22px). On a wide screen the loose fit
            // still lets the bubble hug its content up to bubbleMaxWidth.
            Flexible(
              child: Container(
                constraints: const BoxConstraints(
                  maxWidth: SnowSizes.bubbleMaxWidth,
                ),
              padding: const EdgeInsets.symmetric(
                horizontal: SnowSizes.bubblePaddingH,
                vertical: SnowSizes.bubblePaddingV,
              ),
              decoration: BoxDecoration(
                color: isMine
                    ? SnowColors.bubbleOut
                    : senderRole == SenderRole.owner
                        ? const Color(0xFF1E3A5F) // deep blue
                        : senderRole == SenderRole.admin
                            ? const Color(0xFF1A3A2A) // deep green
                            : SnowColors.bubbleIn,
                borderRadius: BorderRadius.only(
                  topLeft: const Radius.circular(SnowSizes.bubbleRadius),
                  topRight: const Radius.circular(SnowSizes.bubbleRadius),
                  bottomLeft: Radius.circular(isMine ? SnowSizes.bubbleRadius : 4),
                  bottomRight:
                      Radius.circular(isMine ? 4 : SnowSizes.bubbleRadius),
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // Reply/quote preview
                  if (message.replyToPreview != null)
                    _buildReplyQuote(context),

                  // Message text (deleted or normal)
                  if (message.isDeleted)
                    Text(
                      'This message was deleted',
                      style: TextStyle(
                        color: isMine
                            ? SnowColors.bubbleOutText.withValues(alpha: 0.6)
                            : SnowColors.textTertiary,
                        fontSize: 14,
                        fontStyle: FontStyle.italic,
                      ),
                    )
                  else
                    Text(
                      message.plaintext,
                      style: TextStyle(
                        color: isMine
                            ? SnowColors.bubbleOutText
                            : SnowColors.bubbleInText,
                        fontSize: 15,
                        height: 1.3,
                      ),
                    ),

                  // Auto-translation result (incoming messages only, memory only)
                  if (!isMine && !message.isDeleted && translatedText != null && translatedText!.isNotEmpty) ...[
                    const Divider(height: 12, thickness: 0.5, color: SnowColors.divider),
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Icon(Icons.translate, size: 12, color: Color(0xFF00D2FF)),
                        const SizedBox(width: 4),
                        Expanded(
                          child: Text(
                            translatedText!,
                            style: const TextStyle(
                              color: Color(0xFF00D2FF),
                              fontSize: 13,
                              height: 1.3,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ] else if (!isMine && !message.isDeleted && isTranslating) ...[
                    const Divider(height: 12, thickness: 0.5, color: SnowColors.divider),
                    const Row(
                      children: [
                        Icon(Icons.translate, size: 12, color: SnowColors.textTertiary),
                        SizedBox(width: 4),
                        Text('...', style: TextStyle(color: SnowColors.textTertiary, fontSize: 13)),
                      ],
                    ),
                  ],

                  // Link preview (only for non-deleted messages that carry one)
                  if (linkPreview != null) LinkPreviewCard(preview: linkPreview),
                ],
              ),
            ),
            ),
            // Received: time RIGHT of bubble
            if (!isMine) ...[
              const SizedBox(width: 4),
              timeStatus,
            ],
          ],
        ),
      ),
    );
  }

  /// Build the quoted/reply preview above the message text.
  Widget _buildReplyQuote(BuildContext context) {
    return GestureDetector(
      onTap: onTapReply,
      child: Container(
        margin: const EdgeInsets.only(bottom: 6),
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        decoration: BoxDecoration(
          color: isMine
              ? SnowColors.bubbleOutText.withValues(alpha: 0.08)
              : SnowColors.surfaceLight,
          borderRadius: BorderRadius.circular(8),
          border: const Border(
            left: BorderSide(color: SnowColors.primary, width: 3),
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Sender name of the quoted message — prefer the resolved
            // display name from the caller; fall back to a shortened
            // snow ID only when no resolution was possible.
            if (message.replyToSenderId != null)
              Text(
                replyToSenderDisplayName ??
                    _shortId(message.replyToSenderId!),
                style: const TextStyle(
                  color: SnowColors.primary,
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                ),
              ),
            Text(
              message.replyToPreview!,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: isMine
                    ? SnowColors.bubbleOutText.withValues(alpha: 0.7)
                    : SnowColors.textSecondary,
                fontSize: 12,
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// Shorten a SnowChat ID for display in reply quote.
  String _shortId(String snowId) {
    if (snowId.length > 10) {
      return '${snowId.substring(0, 10)}...';
    }
    return snowId;
  }

  Widget _buildStatusIcon() {
    // Outside bubble on dark background — gray for pending, blue for read
    const statusColor = SnowColors.textTertiary;
    switch (message.status) {
      case MessageStatus.sending:
        return const Icon(Icons.schedule_rounded, size: 14, color: statusColor);
      case MessageStatus.sent:
        return const Icon(Icons.check_rounded, size: 14, color: statusColor);
      case MessageStatus.partlySent:
        return const Icon(Icons.error_outline_rounded, size: 14, color: statusColor);
      case MessageStatus.delivered:
        return const Icon(Icons.done_all_rounded, size: 14, color: statusColor);
      case MessageStatus.read:
        return const Icon(Icons.done_all_rounded,
            size: 14, color: Color(0xFF53BDEB)); // WhatsApp blue — visible on dark bg
      case MessageStatus.failed:
        return const Icon(Icons.error_outline_rounded,
            size: 14, color: SnowColors.error);
      case MessageStatus.decryptionFailed:
        return const Icon(Icons.lock_outline_rounded,
            size: 14, color: SnowColors.textTertiary);
    }
  }

  String _formatTime(DateTime time) {
    final h = time.hour.toString().padLeft(2, '0');
    final m = time.minute.toString().padLeft(2, '0');
    return '$h:$m';
  }
}
