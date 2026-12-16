/// @file        chat_screen.dart
/// @description Chat screen (1:1 + group) — message list, message input/send, typing indicator, expiring messages, read receipts, online status, reply/quote, message deletion, link preview, group AppBar mode (tap -> group info screen), system-message display
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-03-29
/// @lastUpdated 2026-12-15 (Report — the 1:1 menu, a message's long-press menu (another account's message, 1:1 or
///              group) and the "Not in your friends" bar open the report screen; a report that blocked in a 1:1
///              chat removes the chat as Block does — design 2026-12-15-app-review-1028 §4.1). Earlier 2026-12-15 (in-app AI removed — no summary button or menu item; the translation button alone moves into the menu on a narrow screen; translation imports from features/translation). Earlier 2026-12-14 (DR-7: adding a friend from the menu or from a group's members asks first for an account the
///              organisation has not confirmed — confirmOrgUnconfirmed). Earlier 2026-12-11 (QA-7: closing a 1:1 opened from the friend list with nothing written takes its empty row away; QA-12: Cancel on the first-call policy dialog calls nobody; QA-9: a reply to one of this user's own messages names "You"; QA-25: a failed message to a peer that no longer exists (ContactEntry.isUnavailable) says so — MessageBubble.recipientGone — and offers no retry). Earlier 2026-12-09 (a call that cannot start says so in words — callStartFailureText; a failure after the call
///              went out shows on the call screen). Earlier 2026-12-09 (OrgStatusBar under the friend bar of a 1:1 chat — organisation builds, §6.4). Earlier 2026-12-09 (a narrow screen — under 360 dp — puts Summarize and Translation in the menu: with four header buttons a 320 dp phone left the title 28 dp, no name and the trust shield cut; found by the two-device test). Earlier 2026-12-09 (a group a member started over — Gv2Standing.moved — says so above and takes nothing below, design 2026-12-08 §6.6). Earlier 2026-12-08 (MessageAction.copy copies through SecureClipboard, marked sensitive, and says when it failed — W-18). Earlier 2026-12-07 (1:1 header: the trust shield — green / grey / red — after the name, a tap opens the
///              safety number; the red banner shows while a refused key's warning is unread, verified
///              or not — design 2026-12-07-peer-trust-shield). Earlier 2026-12-07 (1:1: "Edit name" in the menu — the name this user gives the peer — and a mark after
///              the header name when its safety number was verified; design
///              2026-12-07-nickname-rename-notice-alias §4, §5). Earlier 2026-12-01 (comments translated to English; SC-39 §2.1: no fetch for a URL in a received message — the bubble draws the preview
///              that came with it; the input previews the first https link of the message being written
///              (LinkPreviewDraft, only while the Link Previews switch is on) and a sent message takes that
///              preview only if it is ready at that moment). Earlier 2026-12-01 (SC-37: the screen registers its route with MarkReadHelper — the chat
///              counts as seen only while its route is uncovered (popups above it do not cover it;
///              /call or the image viewer does); it is marked read on entry only when seen, and
///              again when the route covering it is popped (RouteAware.didPopNext on the root
///              navigator's ViewingRouteObserver)). Earlier 2026-11-27 (wallet removed: no Send Asset in the + menu, no TransferRequestScreen,
///              no AppConfig). Earlier 2026-11-23 (no account, conversation or community id in a log line — logRef). Earlier 2026-11-22 (Block at the 5,000-account cap says so and keeps the chat). Earlier 2026-11-22 (friend graph off the server — design §5.7: a 1:1 chat shows where the
///              peer stands in the friend list on this device (ContactStatusBanner: not in your
///              friends — Add / Block; request sent; wants to be your friend — Accept / Decline;
///              account unavailable; blocked — Unblock); the 1:1 header name follows the name order
///              (resolvePeerName — the list, the chat's name, a certificate, the short snowId), also
///              for the call; "Add Friend" in the + menu says when the peer is already a friend or
///              asked already, and the group picker leaves out accounts already in the list or
///              blocked; no presence line (online / last seen); a call takes no own-name in its
///              invite). Earlier 2026-11-21 (a failed 1:1 message offers "tap to retry" — MessageBubble.onRetry →
///              ChatNotifier.retryFailedMessage). Earlier 2026-11-21 (header subtitle shows "typing..." without a name — it showed the
///              peer's snow-id). Earlier 2026-11-21 (X1: blocking goes through BlockList; P5.6: the input follows what the group takes — Gv2GroupView.canWrite — so an account invited again after a removal writes nothing until it accepts; one leave dialog with the info screen; a leave or end runs once and takes the chat from the list also when the screen closed meanwhile; a v2 group is never shown as "no longer a member" — with its "Remove chat" — while this device cannot read its groups or the read failed: it says groups are not running yet and locks the input; Leave only when it can be made). Earlier 2026-11-21 (the identity banner is the rejection one only (no severity flag)). Earlier 2026-11-21 (the chat closes when the list reports the peer deleted it — the sealed control, not a socket event). Earlier 2026-11-20 (v1 groups removed: a group chat is a v2 group (its id), no community rooms — no room title, no channel owner / kick listeners; a peer's 1:1 deletion closes the chat with its own wording; group members for friend requests come from this device only). Earlier same day (a v2 group shows when the server's keys are not the ones this app trusts. Leaving the chat no longer touches a disposed Chats list — a reset or restart took it down with the app. Group protocol v2: a v2 group's chat shows where the group stands —
///              waiting for confirmation, changes held back, update needed, frozen, no longer
///              a member — locks the input where nothing can be written, offers "Remove chat"
///              for a group this account is not in, and says why a leave / end / clear could
///              not be made; its members come from this device).
///              Earlier 2026-11-11 (screen-level subscription keeps translationCacheProvider alive
///              while the room is open — an empty room previously lost the first
///              incoming translation). Earlier 2026-11-10 (B-2: identity purge uses VerifiedIdentityStore.remove — record dropped, bound latch kept; replaces the old IdentityPinStore.unpin that targeted the wrong key slot). Earlier 2026-11-08 (ENABLE_WALLET=false hardening: the + menu's Send Asset is offered only when AppConfig.enableWallet — it pushes TransferRequestScreen directly, so the router guard never covered it). Earlier 2026-08-05 (channel room default title fallback "Channel"→"Community"). Earlier 2026-08-03 (group message sender label resolves the name via roster/contacts/friends instead of a raw snow-id (resolveSenderName); the group/channel HEADER falls back to roster member names ("Dave, Carol") when the real name is unavailable (GMK not delivered / channel not loaded) instead of showing a bare "Group"; removed the local _truncateSnowId (folded into shared truncateSnowId)). Earlier 2026-07-15 (sealed read receipt: MarkReadHelper wired with e2eeHandler + directPeerResolver (direct → peer snowId, group → null) so reads travel E2EE). Earlier 2026-04-26 (header + inline English translation; previous: 2026-04-20 Wallet V2 Phase F: + menu -> Send Asset option (1:1 only) -> TransferRequestScreen)
///
/// @functions
///  - ChatScreen: chat-screen ConsumerStatefulWidget
///  - _ttlDisplayLabel(): convert TTL value to an AppBar display label
///  - _showContextMenu(): message context menu (reply, copy, delete)
///  - _scrollToMessage(): scroll to the original message on reply-quote tap
///  - _confirmDeleteChat(): "Delete chat" confirmation dialog (local-only deletion)
///  - _confirmBlockContact(): "Block contact" confirmation dialog (server block + local deletion)
///  - _report(): open the report screen for an account met here; a 1:1 report that blocked removes the chat
///  - _removeChatAfterBlock(): the local chat cleanup after a block (Block, Report + block)
///  - ContactStatusBanner (contact_status_banner.dart): the 1:1 peer's place in the friend list

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../../app/providers.dart';
import '../../../app/viewing_route_observer.dart';
import '../../../core/contacts/contact_store.dart' show ContactLabel;
import '../../../core/diagnostics/log_ref.dart';
import '../../../core/group_v2/gv2_codec.dart';
import '../../../core/privacy/privacy_switches.dart';
import '../../../core/privacy/secure_clipboard.dart';
import '../../../shared/constants/colors.dart';
import '../../../shared/constants/sizes.dart';
import '../../../shared/widgets/snow_avatar.dart';
import '../../call/providers/call_provider.dart' show callStartFailureText;
import '../../call/screens/voip_policy_dialog.dart';
import '../../contacts/contact_provider.dart';
import '../../contacts/widgets/peer_name_sheet.dart';
import '../../report/account_report.dart' show ReportContext;
import '../../report/report_account_screen.dart';
import '../../security/peer_trust.dart';
import '../../../shared/widgets/snowflake_background.dart';
import '../providers/chat_provider.dart';
import '../providers/conversation_list_provider.dart';
import '../providers/link_preview_draft.dart';
import '../providers/mark_read_helper.dart';
import '../utils/sender_name_resolver.dart';
import '../widgets/contact_status_banner.dart';
import '../../org/org_confirm.dart';
import '../../org/org_status.dart';
import '../widgets/disappearing_timer_selector.dart';
import '../widgets/identity_change_banner.dart';
import '../widgets/message_bubble.dart';
import '../widgets/message_context_menu.dart';
import '../widgets/message_input.dart';
import '../widgets/message_timer_badge.dart';
import '../widgets/reply_preview_bar.dart';
import '../widgets/typing_indicator.dart';
import '../widgets/attachment_picker_sheet.dart';
import '../widgets/system_message_bubble.dart';
import '../models/message.dart';
import '../models/conversation.dart';
import '../../translation/providers/translation_provider.dart';
import '../../translation/service/supported_languages.dart';
import '../../group/providers/group_detail_provider.dart';
import '../../group/providers/gv2_group_provider.dart';
import '../../group/widgets/gv2_leave_dialog.dart';
import '../../settings/settings_provider.dart';

class ChatScreen extends ConsumerStatefulWidget {
  final String conversationId;

  const ChatScreen({super.key, required this.conversationId});

  @override
  ConsumerState<ChatScreen> createState() => _ChatScreenState();
}

class _ChatScreenState extends ConsumerState<ChatScreen> with RouteAware {
  final _scrollController = ScrollController();
  late final MarkReadHelper _markReadHelper;

  /// This screen's route on the root navigator (SC-37: "viewing" needs it
  /// uncovered).
  ModalRoute<dynamic>? _route;
  StreamSubscription<String>? _chatDeletedSub;

  /// P0-2: in-memory dismissal of the IdentityChangeBanner. Reset every
  /// time the user navigates back into the chat screen (StatefulWidget
  /// dispose).
  bool _identityBannerDismissed = false;

  /// 2026-05-06: anchor for missed-call bubble countdowns. The original
  /// implementation counted from the message's insertedAt timestamp, so a
  /// user entering the chat several minutes after a missed call would see
  /// little or no countdown — defeating the "callback hint" intent of
  /// call/CLAUDE.md §2.2. By anchoring on the moment the chat is opened
  /// the user is guaranteed up to the full 5-minute window from when
  /// they actually see the bubble. drift expiry remains insertion-based
  /// (zero-trace cap), so this anchor is a display floor only — when the
  /// drift row deletes earlier than the entered+5min would imply, the
  /// bubble unmounts naturally with the message disappearance.
  late final DateTime _screenEnteredAt;

  /// The conversation list (QA-7: read in initState for dispose()).
  late final ConversationListNotifier _conversations;

  String get _myId => ref.read(currentSnowIdProvider) ?? '';

  /// The link preview of the message being written (SC-39): built on this
  /// device, only while the Link Previews switch is on.
  late final LinkPreviewDraft _linkDraft;

  @override
  void initState() {
    super.initState();
    _screenEnteredAt = DateTime.now();
    // QA-7: read now — ref is not to be used in dispose().
    _conversations = ref.read(conversationListProvider.notifier);
    _linkDraft = LinkPreviewDraft(
      build: ref.read(linkPreviewServiceProvider).build,
      enabled: PrivacySwitches.linkPreviews,
    );

    // Phase 2: MarkReadHelper — drift DB SSoT for unread tracking
    _markReadHelper = MarkReadHelper(
      conversationId: widget.conversationId,
      messageDao: ref.read(messageDaoProvider),
      e2eeHandler: ref.read(encryptedMessageHandlerProvider),
      // Direct chat → peer snowId; group → null (read receipts are 1:1 only).
      directPeerResolver: () {
        final conv = ref
            .read(conversationListProvider)
            .where((c) => c.id == widget.conversationId)
            .firstOrNull;
        if (conv == null || conv.type != ConversationType.direct) return null;
        return conv.otherParticipant(_myId);
      },
      expiringManager: ref.read(expiringMessageManagerProvider),
      myId: ref.read(currentSnowIdProvider) ?? '',
      onMarkedRead: (_) {
        // Reset in-memory unread count when drift marks messages as read
        if (mounted) {
          ref
              .read(conversationListProvider.notifier)
              .markAsRead(widget.conversationId);
        }
      },
    );
    _markReadHelper.activate();

    WidgetsBinding.instance.addPostFrameCallback((_) {
      ref.read(pushServiceProvider).setActiveConversation(widget.conversationId);
      // Mark all messages as read on chat entry — only when the chat is
      // actually seen (SC-37: not under the lock, not covered, resumed).
      _markReadHelper.markIfViewing();
      // Phase 5.6: Refresh messages from server every time user enters the chat.
      // ChatNotifier persists across navigation (Riverpod), so _loadMessages
      // only runs at first entry. Without this, missed messages (sent while
      // user was in another app or chat) are never fetched.
      ref.read(chatProvider(widget.conversationId).notifier).refresh();
      // Group protocol v2: look up the members' display names (at most once
      // a day per member; nothing happens for any other chat).
      if (gv2IsGroupId(widget.conversationId)) {
        ref
            .read(gv2RuntimeProvider)
            ?.groups
            .refreshNames(widget.conversationId);
      }
    });

    // Close the chat when the peer deleted this 1:1 (the list removes the
    // room; see ConversationListNotifier.applyPeerChatDeletion). The event
    // names the deleter's snowId, which is this room's id.
    _chatDeletedSub = ref
        .read(conversationListProvider.notifier)
        .onPeerDeletedChat
        .listen((peer) {
      if (peer != widget.conversationId) return;
      if (mounted) {
        context.pop();
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('This chat was deleted')),
        );
      }
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final route = ModalRoute.of(context);
    if (route != null && !identical(route, _route)) {
      if (_route != null) viewingRouteObserver.unsubscribe(this);
      _route = route;
      viewingRouteObserver.subscribe(this, route);
      _markReadHelper
          .attachRoute(() => viewingRouteObserver.isUncovered(route));
    }
  }

  /// The route that covered this chat (/call, the image viewer, a popup)
  /// was popped: what arrived meanwhile is read now if the chat is seen.
  @override
  void didPopNext() => _markReadHelper.markIfViewing();

  @override
  void deactivate() {
    ref.read(pushServiceProvider).setActiveConversation(null);
    // Ensure in-memory unread count is zeroed when leaving chat.
    // Must use addPostFrameCallback — Riverpod forbids provider mutation
    // during widget lifecycle (deactivate/dispose) AND during build phase.
    // addPostFrameCallback runs after the frame completes, so all builds
    // are done and state notification is safe.
    final notifier = ref.read(conversationListProvider.notifier);
    final convId = widget.conversationId;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      // The list itself may be gone by then: the screen was taken down with
      // the whole app (a reset or a restart rebuilds every provider).
      if (notifier.mounted) notifier.markAsRead(convId);
    });
    super.deactivate();
  }

  @override
  void dispose() {
    // QA-7: a 1:1 opened from the friend list and left with nothing written
    // leaves no empty row behind.
    unawaited(_conversations.discardIfStillEmpty(widget.conversationId));
    _chatDeletedSub?.cancel();
    viewingRouteObserver.unsubscribe(this);
    _markReadHelper.dispose();
    _scrollController.dispose();
    _linkDraft.dispose();
    super.dispose();
  }

  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scrollController.hasClients) {
        // reverse: true → position 0.0 is the bottom (newest messages)
        _scrollController.animateTo(
          0.0,
          duration: const Duration(milliseconds: 200),
          curve: Curves.easeOut,
        );
      }
    });
  }

  /// Scroll to a specific message by ID (for reply quote tap).
  void _scrollToMessage(String messageId) {
    final chatState = ref.read(chatProvider(widget.conversationId));
    final index = chatState.messages.indexWhere((m) => m.id == messageId);
    if (index < 0 || !_scrollController.hasClients) return;

    // reverse: true → older messages are at higher scroll offsets
    final reverseIndex = chatState.messages.length - 1 - index;
    final estimatedOffset = reverseIndex * 60.0;
    _scrollController.animateTo(
      estimatedOffset.clamp(0.0, _scrollController.position.maxScrollExtent),
      duration: const Duration(milliseconds: 300),
      curve: Curves.easeOut,
    );
  }

  void _showAttachmentSheet() {
    showModalBottomSheet(
      context: context,
      backgroundColor: SnowColors.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (_) => AttachmentPickerSheet(
        // Tier 2A — when this conversation has disappearing TTL active, the
        // sheet hides "File" and shows an informational banner.
        disappearingActive: ref
                .read(chatProvider(widget.conversationId))
                .disappearingTTL !=
            null,
        onImagesSelected: (paths) async {
          final notifier =
              ref.read(chatProvider(widget.conversationId).notifier);
          if (paths.length == 1) {
            notifier.sendFileMessage(
              filePath: paths.first,
              fileName: paths.first.split('/').last,
              mimeType: 'image/jpeg',
            );
          } else {
            for (final path in paths) {
              await notifier.sendFileMessage(
                filePath: path,
                fileName: path.split('/').last,
                mimeType: 'image/jpeg',
              );
            }
          }
        },
        onFileSelected: (path, name, mimeType) {
          ref
              .read(chatProvider(widget.conversationId).notifier)
              .sendFileMessage(
                filePath: path,
                fileName: name,
                mimeType: mimeType ?? 'application/octet-stream',
              );
        },
        onAddFriend: () => _handleAddFriend(),
      ),
    );
  }

  /// Phase 9.1: Add friend(s) from the current chat room.
  /// - 1:1: directly send friend request to the other participant.
  /// - Group: show member list → user picks → batch friend request.
  Future<void> _handleAddFriend() async {
    final conversations = ref.read(conversationListProvider);
    final conversation = conversations
        .where((c) => c.id == widget.conversationId)
        .firstOrNull;
    final isDirect = conversation?.type == ConversationType.direct;

    if (isDirect) {
      // 1:1 chat: add the other participant (a request — or the acceptance
      // of theirs), unless it is in the list already.
      final otherSnowId = conversation?.otherParticipant(_myId) ?? '';
      if (otherSnowId.isEmpty) return;
      final entry = await ref.read(contactStoreProvider).entry(otherSnowId);
      final String message;
      if (entry?.label == ContactLabel.friend) {
        message = 'Already your friend.';
      } else if (entry?.label == ContactLabel.requestSent) {
        message = 'Request sent already.';
      } else {
        final accepting = entry?.label == ContactLabel.requestReceived &&
            entry!.isVisible;
        // DR-7: adding (or accepting) vouches for the account.
        final go = await confirmOrgUnconfirmed(
          context: context,
          proofs: ref.read(orgProofServiceProvider),
          snowId: otherSnowId,
          action: accepting ? OrgConfirmAction.acceptFriend : OrgConfirmAction.addFriend,
        );
        if (!go || !mounted) return;
        try {
          final title = conversation?.title;
          await ref.read(contactProvider.notifier).request(otherSnowId,
              displayName: title == otherSnowId ? null : title);
          message = accepting ? 'You are now friends.' : 'Request sent.';
        } catch (_) {
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
              content: Text('Could not send the friend request.'),
              behavior: SnackBarBehavior.floating,
            ));
          }
          return;
        }
      }
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(message),
          behavior: SnackBarBehavior.floating,
        ));
      }
    } else {
      // Group chat: show member picker
      await _showGroupFriendPicker();
    }
  }

  /// Show a multi-select dialog of group members for friend requests.
  Future<void> _showGroupFriendPicker() async {
    // The members of a group are the ones this device holds (the server
    // holds no list of them). Accounts already in this user's list, and
    // blocked ones, are not offered.
    final inMyList = {
      for (final c in ref.read(contactProvider))
        if (c.inMyList) c.snowChatId,
    };
    final blocked = ref.read(blockedAccountsProvider).valueOrNull ?? const {};
    final members = [
      for (final m in ref.read(groupDetailProvider(widget.conversationId)).members)
        if (m.snowchatId != _myId &&
            !inMyList.contains(m.snowchatId) &&
            !blocked.contains(m.snowchatId))
          <String, dynamic>{'snowchatId': m.snowchatId, 'displayName': m.displayName},
    ];

    if (!mounted) return;
    if (members.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        content: Text('Everyone here is in your friends already.'),
        behavior: SnackBarBehavior.floating,
      ));
      return;
    }

    final selected = <String>{};

    await showModalBottomSheet(
      context: context,
      backgroundColor: SnowColors.surface,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (sheetContext) => StatefulBuilder(
        builder: (ctx, setSheetState) => SafeArea(
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text('Add Friends',
                    style: TextStyle(
                        color: SnowColors.textPrimary,
                        fontSize: 18,
                        fontWeight: FontWeight.w600)),
                const SizedBox(height: 12),
                ...members.map((m) {
                  final snowId = m['snowchatId'] as String;
                  final name = m['displayName'] as String? ?? snowId.substring(0, 12);
                  final isSelected = selected.contains(snowId);
                  return CheckboxListTile(
                    value: isSelected,
                    onChanged: (v) => setSheetState(() {
                      if (v == true) {
                        selected.add(snowId);
                      } else {
                        selected.remove(snowId);
                      }
                    }),
                    title: Text(name,
                        style: const TextStyle(color: SnowColors.textPrimary)),
                    subtitle: Text(snowId.substring(0, 16),
                        style: const TextStyle(
                            color: SnowColors.textTertiary, fontSize: 12)),
                    activeColor: SnowColors.primary,
                    checkColor: SnowColors.background,
                  );
                }),
                const SizedBox(height: 12),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: SizedBox(
                    width: double.infinity,
                    child: ElevatedButton(
                      onPressed: selected.isEmpty
                          ? null
                          : () => Navigator.pop(sheetContext),
                      child: Text('Add ${selected.length} Friend(s)'),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );

    // Send friend requests
    if (selected.isNotEmpty && mounted) {
      var sentOk = 0;
      for (final snowId in selected) {
        // DR-7: each request vouches for its account.
        final go = await confirmOrgUnconfirmed(
          context: context,
          proofs: ref.read(orgProofServiceProvider),
          snowId: snowId,
          action: OrgConfirmAction.addFriend,
        );
        if (!mounted) return;
        if (!go) continue;
        try {
          await ref.read(contactProvider.notifier).request(snowId);
          sentOk++;
        } catch (_) {
          // Not an account: skipped.
        }
      }
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(sentOk == 1
              ? '1 friend request sent.'
              : '$sentOk friend requests sent.'),
          behavior: SnackBarBehavior.floating,
        ));
      }
    }
  }

  void _sendMessage(String text) {
    final notifier = ref.read(chatProvider(widget.conversationId).notifier);
    // Only a preview ready now goes with the message — never waited for.
    notifier.sendMessage(text, linkPreview: _linkDraft.takeFor(text));
    notifier.onUserStoppedTyping();
    // Update preview only (no unreadCount increment for own messages).
    // Pass recipientId so a new conversation entry is created for the sender.
    ref.read(conversationListProvider.notifier).updatePreview(
      widget.conversationId,
      text: text,
      senderId: _myId,
      messageTime: DateTime.now(),
      recipientId: notifier.recipientId,
    );
    _scrollToBottom();
  }

  /// Mark incoming messages as read when the chat is visible.
  /// Now delegated to MarkReadHelper which writes directly to drift DB.
  void _markAsRead() {
    _markReadHelper.markAllVisibleAsRead();
  }

  /// Show context menu on long press of a message.
  Future<void> _showContextMenu(Message message, bool isMine) async {
    final action = await showMessageContextMenu(
      context,
      message: message,
      isMine: isMine,
    );
    if (action == null || !mounted) return;

    final notifier = ref.read(chatProvider(widget.conversationId).notifier);

    switch (action) {
      case MessageAction.reply:
        notifier.setReplyTo(message);
        break;
      case MessageAction.report:
        await _report(message.senderSnowchatId, preselectedMessageId: message.id);
        break;
      case MessageAction.copy:
        // W-18: marked sensitive (Android hides it in the clipboard preview, iOS keeps it
        // on this device); no lifetime — the user copies a message to paste it somewhere.
        final copied = await SecureClipboard.copy(message.plaintext, sensitive: true);
        if (!mounted) break;
        if (!copied) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Could not copy the message')),
          );
        }
        break;
      case MessageAction.deleteForMe:
        notifier.deleteMessageForMe(message.id);
        break;
      case MessageAction.deleteForEveryone:
        final result = await notifier.deleteMessageForEveryone(message.id);
        if (!mounted) break;
        if (result == UnsendResult.unsent) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Message unsent')),
          );
        } else {
          // Couldn't propagate — the message was KEPT (not silently deleted) so
          // it can be retried. Offer an explicit delete-for-me rather than doing
          // it automatically (which would recreate the false "removed for
          // everyone" belief).
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: const Text("Couldn't unsend — check your connection"),
              action: SnackBarAction(
                label: 'Delete for me',
                onPressed: () => notifier.deleteMessageForMe(message.id),
              ),
            ),
          );
        }
        break;
    }
  }

  /// Leave the group: the dialog the info screen shows too (a frozen group
  /// is only removed from this device; an owner hands the group on).
  Future<void> _confirmLeaveGroup() async {
    final group =
        ref.read(gv2GroupViewProvider(widget.conversationId)).valueOrNull;
    if (group == null) return;
    final choice = await askGv2Leave(context, group);
    if (choice == null || !mounted) return;
    _runGroupChange(
      (chat) => choice == Gv2LeaveChoice.leaveAndDelete
          ? chat.leaveAndDeleteMyMessages()
          : chat.leaveGroup(),
    );
  }

  /// A leave or an end of this group is under way: a second tap does
  /// nothing (it ran a second change that failed after the first one was
  /// made, and said so).
  bool _groupChangeRunning = false;

  /// Make a change that takes this account out of the group. When it was
  /// made the chat goes from the list — also when this screen was closed
  /// meanwhile — and the screen closes; when not, the reason is shown.
  void _runGroupChange(Future<void> Function(ChatNotifier chat) change) {
    if (_groupChangeRunning) return;
    _groupChangeRunning = true;
    final chat = ref.read(chatProvider(widget.conversationId).notifier);
    final list = ref.read(conversationListProvider.notifier);
    final id = widget.conversationId;
    Future.microtask(() async {
      try {
        await change(chat);
      } catch (e) {
        _showGroupFailure(e);
        return;
      } finally {
        _groupChangeRunning = false;
      }
      try {
        list.removeConversation(id);
      } catch (_) {
        // The list was taken down meanwhile (a reset): nothing to update.
      }
      if (mounted) context.pop();
    });
  }

  /// A change of a group protocol v2 group could not be made (the v1 paths
  /// never throw here): say why; this account is still in the group and
  /// nothing was removed.
  void _showGroupFailure(Object error) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        backgroundColor: SnowColors.error,
        duration: const Duration(seconds: 4),
        content: Text(gv2FailureText(error)),
      ),
    );
  }

  /// Phase 11 + Vuln 3 (Stage 3): Clear Chat dialog.
  ///
  /// [localOnly] true → regular group member: skip server call, clean up local only.
  /// [localOnly] false → 1:1 or group admin/owner: existing server fan-out path.
  void _confirmClearChat({bool localOnly = false}) {
    final title = localOnly ? 'Clear locally only' : 'Clear chat';
    final body = localOnly
        ? 'Messages will be removed from your device only. '
            'Other members of this group will still see them.'
        : 'All messages will be removed from this chat. '
            'The chat itself will remain in your list.';

    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: SnowColors.surface,
        title: Text(
          title,
          style: const TextStyle(color: SnowColors.textPrimary),
        ),
        content: Text(
          body,
          style: const TextStyle(color: SnowColors.textSecondary),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text(
              'Cancel',
              style: TextStyle(color: SnowColors.textSecondary),
            ),
          ),
          TextButton(
            onPressed: () {
              Navigator.of(ctx).pop();
              Future.microtask(() async {
                if (!mounted) return;
                final notifier = ref
                    .read(chatProvider(widget.conversationId).notifier);
                if (localOnly) {
                  // Local-only path is silent on failure (drift only).
                  await notifier.clearChatLocally();
                  if (!mounted) return;
                  ref
                      .read(conversationListProvider.notifier)
                      .clearPreview(widget.conversationId);
                  return;
                }
                // P1-2: server-side clearChat now rethrows on failure (403,
                // 401, network). Surface a SnackBar and skip local wipe so
                // cross-device state stays consistent. The user can pick
                // "Clear locally only" from the same menu if they really
                // want to drop their local copy.
                try {
                  await notifier.clearChat();
                  if (!mounted) return;
                  ref
                      .read(conversationListProvider.notifier)
                      .clearPreview(widget.conversationId);
                } catch (e) {
                  if (!mounted) return;
                  if (gv2IsGroupId(widget.conversationId)) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(
                        backgroundColor: SnowColors.error,
                        duration: Duration(seconds: 4),
                        content: Text(
                          'The group could not be told to clear the chat. '
                          'Nothing was removed.',
                        ),
                      ),
                    );
                    return;
                  }
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(
                      backgroundColor: SnowColors.error,
                      duration: const Duration(seconds: 4),
                      content: Text(
                        'Could not clear chat on the server (${_friendlyClearChatError(e)}). '
                        'Local messages were kept to stay in sync with your other devices. '
                        'Use "Clear locally only" if you really want to drop your local copy.',
                      ),
                    ),
                  );
                }
              });
            },
            child: const Text(
              'Clear',
              style: TextStyle(color: SnowColors.error),
            ),
          ),
        ],
      ),
    );
  }

  /// P1-2: short human label for the SnackBar after a server clearChat error.
  /// Maps Dio 403 → "permission", 401 → "auth", anything else → "network".
  String _friendlyClearChatError(Object e) {
    final s = e.toString();
    if (s.contains('403')) return 'permission';
    if (s.contains('401')) return 'auth';
    if (s.contains('SocketException') || s.contains('TimeoutException')) {
      return 'offline';
    }
    return 'network';
  }

  /// Remove what is left of a group protocol v2 group this account is no
  /// longer in: this device's copy only.
  void _confirmRemoveGroup() {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: SnowColors.surface,
        title: const Text(
          'Remove chat',
          style: TextStyle(color: SnowColors.textPrimary),
        ),
        content: const Text(
          'The messages and media of this group will be removed from this '
          'device.',
          style: TextStyle(color: SnowColors.textSecondary),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text(
              'Cancel',
              style: TextStyle(color: SnowColors.textSecondary),
            ),
          ),
          TextButton(
            onPressed: () {
              Navigator.of(ctx).pop();
              Future.microtask(() async {
                if (!mounted) return;
                await ref
                    .read(chatProvider(widget.conversationId).notifier)
                    .deleteChat();
                if (!mounted) return;
                ref
                    .read(conversationListProvider.notifier)
                    .removeConversation(widget.conversationId);
                if (mounted) context.pop();
              });
            },
            child: const Text(
              'Remove',
              style: TextStyle(color: SnowColors.error),
            ),
          ),
        ],
      ),
    );
  }

  /// What a group protocol v2 group's standing means for this chat, as a
  /// strip under the app bar; null when there is nothing to say.
  Widget? _gv2StandingBanner(Gv2Standing? standing) {
    final (IconData icon, Color color, String text)? what = switch (standing) {
      Gv2Standing.awaitingConfirm => (
          Icons.hourglass_top_rounded,
          SnowColors.textSecondary,
          'Waiting for a member to confirm this device. What you write is '
              'sent once that happens.',
        ),
      Gv2Standing.withheld => (
          Icons.sync_problem_rounded,
          Colors.amber.shade800,
          'The server is holding back changes of this group. What you write '
              'is sent once this device has them.',
        ),
      Gv2Standing.serverKeysDiffer => (
          Icons.key_off_rounded,
          SnowColors.error,
          'The server is not using the keys this app trusts. Groups are '
              'paused; what you write is sent once that is fixed.',
        ),
      Gv2Standing.updateRequired => (
          Icons.system_update_rounded,
          Colors.amber.shade800,
          'This group uses something this version does not know. Update '
              'SnowChat to go on.',
        ),
      Gv2Standing.frozen => (
          Icons.gpp_bad_rounded,
          SnowColors.error,
          'The server showed two different histories of this group. It is '
              'read-only now. Leave the group to remove it.',
        ),
      Gv2Standing.gone => (
          Icons.logout_rounded,
          SnowColors.textSecondary,
          'You are no longer in this group.',
        ),
      Gv2Standing.notReady => (
          Icons.cloud_off_rounded,
          SnowColors.textSecondary,
          'Groups are not running on this device yet. They start once it '
              'can reach the server.',
        ),
      Gv2Standing.invited => (
          Icons.mail_outline_rounded,
          SnowColors.textSecondary,
          'You are invited to this group. Accept the invite in Chats to '
              'write here.',
        ),
      Gv2Standing.moved => (
          Icons.restart_alt_rounded,
          SnowColors.textSecondary,
          'A member started this group over. Accept the new invite in Chats; '
              'this group is read-only now.',
        ),
      _ => null,
    };
    if (what == null) return null;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
      color: what.$2.withValues(alpha: 0.12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(what.$1, size: 16, color: what.$2),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              what.$3,
              style: TextStyle(color: what.$2, fontSize: 12, height: 1.3),
            ),
          ),
        ],
      ),
    );
  }

  /// Delete Chat — 1:1 only.
  /// Removes conversation + messages for both sides.
  void _confirmDeleteChat() {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: SnowColors.surface,
        title: const Text(
          'Delete chat',
          style: TextStyle(color: SnowColors.textPrimary),
        ),
        content: const Text(
          'Messages and media in this chat will be removed. '
          'The other person will also lose this conversation.',
          style: TextStyle(color: SnowColors.textSecondary),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text(
              'Cancel',
              style: TextStyle(color: SnowColors.textSecondary),
            ),
          ),
          TextButton(
            onPressed: () {
              Navigator.of(ctx).pop();
              Future.microtask(() async {
                if (!mounted) return;
                // P2: for 1:1 also clean up TOFU pin + Safety Number verification row.
                final conv = ref
                    .read(conversationListProvider)
                    .where((c) => c.id == widget.conversationId)
                    .firstOrNull;
                final peer = (conv?.type == ConversationType.direct)
                    ? conv?.otherParticipant(_myId)
                    : null;
                await ref
                    .read(chatProvider(widget.conversationId).notifier)
                    .deleteChat();
                if (peer != null && peer.isNotEmpty) {
                  try {
                    // B-2: drop the identity record; the bound latch is kept
                    // so this peer can never be downgraded to unbound keys.
                    await ref.read(verifiedIdentityStoreProvider).remove(peer);
                    await ref
                        .read(identityVerificationDaoProvider)
                        .deleteByPeer(peer);
                  } catch (e) {
                    debugPrint('[ChatScreen] purge identity state failed: $e');
                  }
                }
                if (!mounted) return;
                ref
                    .read(conversationListProvider.notifier)
                    .removeConversation(widget.conversationId);
                if (mounted) context.pop();
              });
            },
            child: const Text(
              'Delete',
              style: TextStyle(color: SnowColors.error),
            ),
          ),
        ],
      ),
    );
  }

  /// Delete Group (room demolition) — owner only.
  /// Permanently destroys the group for all members.
  void _confirmDeleteGroup() {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: SnowColors.surface,
        title: const Text(
          'Delete group',
          style: TextStyle(color: SnowColors.textPrimary),
        ),
        content: const Text(
          'This will permanently delete the group, all messages, '
          'and remove all members. This cannot be undone.',
          style: TextStyle(color: SnowColors.textSecondary),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text(
              'Cancel',
              style: TextStyle(color: SnowColors.textSecondary),
            ),
          ),
          TextButton(
            onPressed: () {
              Navigator.of(ctx).pop();
              _runGroupChange((chat) => chat.deleteGroup());
            },
            child: const Text(
              'Delete',
              style: TextStyle(color: SnowColors.error),
            ),
          ),
        ],
      ),
    );
  }

  /// Block a 1:1 contact. Server stops delivering messages from the blocker
  /// to us. The peer is NOT notified that they have been blocked. The chat
  /// is also deleted locally so the user doesn't see the contact anymore.
  void _confirmBlockContact(String snowchatId) {
    if (snowchatId.isEmpty) return;
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: SnowColors.surface,
        title: const Text(
          'Block contact',
          style: TextStyle(color: SnowColors.textPrimary),
        ),
        content: const Text(
          'Blocked contacts can no longer send you messages. They will not be '
          'notified that you blocked them. This chat will also be removed from '
          'this device.',
          style: TextStyle(color: SnowColors.textSecondary),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text(
              'Cancel',
              style: TextStyle(color: SnowColors.textSecondary),
            ),
          ),
          TextButton(
            onPressed: () {
              Navigator.of(ctx).pop();
              Future.microtask(() async {
                if (!mounted) return;
                final contacts = ref.read(contactProvider.notifier);
                // At the cap nothing is blocked — and the chat is kept.
                if (!await contacts.canBlock(snowchatId)) {
                  if (!mounted) return;
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(content: Text(blockLimitText)),
                  );
                  return;
                }
                // 1. Block: on this device at once (what the account sends
                //    is dropped from now on), the server next (BlockList).
                unawaited(contacts.blockContact(snowchatId).catchError((Object e) {
                  debugPrint('[Chat] block not done: ${e.runtimeType}');
                }));
                // 2. Local chat cleanup
                await _removeChatAfterBlock();
              });
            },
            child: const Text(
              'Block',
              style: TextStyle(color: SnowColors.error),
            ),
          ),
        ],
      ),
    );
  }

  /// The local cleanup of a 1:1 chat whose peer was blocked: the chat goes from this device and the screen closes.
  Future<void> _removeChatAfterBlock() async {
    await ref.read(chatProvider(widget.conversationId).notifier).deleteChat();
    if (!mounted) return;
    ref.read(conversationListProvider.notifier).removeConversation(widget.conversationId);
    if (mounted) context.pop();
  }

  /// Report [snowId], met in this chat (design 2026-12-15-app-review-1028 §4.1): the report screen offers this
  /// chat's text messages ([preselectedMessageId] checked). A report that also blocked the peer of a 1:1 chat
  /// removes the chat, as Block does; in a group the account is blocked and the group stays.
  Future<void> _report(String snowId, {String? preselectedMessageId}) async {
    if (snowId.isEmpty || snowId == _myId) return;
    final isGroupChat = gv2IsGroupId(widget.conversationId);
    final outcome = await openReportAccount(
      context,
      snowId: snowId,
      name: resolvePeerName(ref, snowId),
      reportContext: isGroupChat ? ReportContext.group : ReportContext.direct,
      conversationId: widget.conversationId,
      preselectedMessageId: preselectedMessageId,
    );
    if (outcome == null || !outcome.blocked || isGroupChat || !mounted) return;
    await _removeChatAfterBlock();
  }

  Future<void> _showTimerSelector() async {
    final notifier = ref.read(chatProvider(widget.conversationId).notifier);
    final currentTtl = ref.read(chatProvider(widget.conversationId)).disappearingTTL;
    final selected = await showDisappearingTimerSelector(
      context,
      currentTtl: currentTtl,
    );
    if (mounted) {
      notifier.setDisappearingTimer(selected);
    }
  }

  /// Resolve a snow ID into a display name for the reply-quote bubble.
  ///
  /// Search order:
  ///  1. Any locally loaded message from the same sender — its
  ///     senderDisplayName is the most accurate label and works for
  ///     both 1:1 and group chats without needing the contact directory.
  ///  2. The friend list on this device.
  ///  3. Null — the bubble falls back to a shortened snow ID.
  ///
  /// Cheap O(N) scan over the messages list — only called for messages
  /// that actually have a reply quote, and the messages list is bounded
  /// by what's currently rendered in the chat screen.
  String? _resolveReplyDisplayName(
      List<Message> messages, String? senderId) {
    if (senderId == null) return null;
    // QA-9: a reply to one of this user's own messages names "You", as the
    // reply bar does — never this account's own short id.
    if (senderId == _myId) return 'You';
    for (final m in messages) {
      if (m.senderSnowchatId == senderId &&
          m.senderDisplayName != null &&
          m.senderDisplayName!.isNotEmpty) {
        return m.senderDisplayName;
      }
    }
    final contacts = ref.read(contactProvider);
    for (final c in contacts) {
      if (c.snowChatId == senderId &&
          c.displayName != null &&
          c.displayName!.isNotEmpty) {
        return c.displayName;
      }
    }
    return null;
  }

  static String? _ttlDisplayLabel(int? ttl) {
    if (ttl == null) return null;
    // Disappearing options (disappearing_timer_selector.dart): 60, 300, 1800, 3600.
    // Bug 2026-05-06 — earlier this branched on `ttl <= 300` first, so the
    // 60-second selection (1m) fell through to the 5m branch. Order from
    // smallest to largest so each bucket maps to its own label.
    if (ttl <= 60) return '1m';
    if (ttl <= 300) return '5m';
    if (ttl <= 1800) return '30m';
    return '1h';
  }

  @override
  Widget build(BuildContext context) {
    final chatState = ref.watch(chatProvider(widget.conversationId));
    debugPrint('[ChatScreen:build] conversation=${logRef(widget.conversationId)} '
        'messages=${chatState.messages.length}');
    // Keep this room's translation cache alive for as long as the screen is
    // open — independent of how many bubbles watch it. Without a screen-level
    // subscription an empty room had no listener, the autoDispose cache was
    // disposed on the next frame and the first incoming translation was lost.
    ref.listen(translationCacheProvider(widget.conversationId), (_, __) {});
    final conversations = ref.watch(conversationListProvider);
    final conversation = conversations
        .where((c) => c.id == widget.conversationId)
        .firstOrNull;

    // A group protocol v2 group is known by its id (its row may not be in
    // the list yet). Its standing — what this account may do there — comes
    // from this device's copy of the group.
    final isGv2 = gv2IsGroupId(widget.conversationId);
    final gv2Async =
        isGv2 ? ref.watch(gv2GroupViewProvider(widget.conversationId)) : null;
    final gv2View = gv2Async?.valueOrNull;
    final gv2OnDevice = ref.watch(gv2GroupsOnDeviceProvider);
    // A group this device holds no row of — on a device that can read its
    // groups — is one this account is not in. A device that cannot read
    // them (or a read that failed) never says so: that would offer to
    // remove the chat of a group the user is still in.
    final Gv2Standing? gv2Standing;
    if (!isGv2 || gv2Async == null || gv2Async.isLoading) {
      gv2Standing = null;
    } else if (gv2Async.hasError || !gv2OnDevice) {
      gv2Standing = Gv2Standing.notReady;
    } else {
      gv2Standing = gv2View?.standing ?? Gv2Standing.gone;
    }
    final gv2Gone = gv2Standing == Gv2Standing.gone;
    // What the group takes (Gv2GroupView.canWrite: a member, groups running,
    // not frozen). Invited again after a removal, or still being created:
    // nothing yet — a send was refused only after the list showed it.
    final gv2CanWrite = gv2View?.canWrite ?? false;
    // The only kind of group.
    final isGroup = isGv2;
    // QA-25: a 1:1 peer the server and the identity directory say no longer
    // exists — a failed message says so instead of offering a retry that can
    // only be refused again.
    final peerGone = !isGroup &&
        (ref.watch(contactEntriesProvider).valueOrNull?.any(
                    (e) => e.snowId == widget.conversationId && e.isUnavailable) ??
            false);

    String title;
    if (conversation != null) {
      if (isGroup) {
        title = conversation.title ?? 'Group';
      } else {
        // The name order of a 1:1 peer (design §5.6) — never the server.
        final peer = conversation.otherParticipant(_myId);
        title = peer == null
            ? conversation.displayName(_myId)
            : resolvePeerName(ref, peer, conversationTitle: conversation.title);
      }
    } else if (isGv2) {
      title = gv2View?.title ?? 'Group';
    } else {
      // New conversation not yet in list — the recipient's name from this
      // device.
      final recipientId = ref.watch(chatProvider(widget.conversationId).notifier).recipientId;
      title = (recipientId != null && recipientId.isNotEmpty)
          ? resolvePeerName(ref, recipientId)
          : 'Chat';
    }
    // A group whose name isn't known on this device yet would show a bare
    // "Group". Fall back to the member names instead — they are local.
    if (isGroup && (title == 'Group' || title == 'Chat' || title.isEmpty)) {
      final rosterName =
          groupDisplayNameFallback(ref, widget.conversationId, mySnowId: _myId);
      if (rosterName != null && rosterName.isNotEmpty) title = rosterName;
    }
    final otherSnowId = conversation?.otherParticipant(_myId) ?? '';
    final ttlLabel = _ttlDisplayLabel(chatState.disappearingTTL);
    final isDirect = conversation?.type == ConversationType.direct;


    // Owner check: needed to show "Delete Group" menu item (owner only)
    final groupId = widget.conversationId;
    final isCreator = isGroup
        ? ref.watch(groupDetailProvider(groupId)).members.any(
            (m) => m.snowchatId == _myId && m.userId == ref.watch(groupDetailProvider(groupId)).creatorId,
          )
        : false;
    // Vuln 3 (Stage 3): Clear Chat for everyone — the members honour it from
    // an owner or admin only, so a regular member's button does the
    // local-only purge. GroupMember exposes only isAdmin, so reuse the
    // pre-computed isCreator (=OWNER). Only while this account can still
    // write in the group.
    final isGroupAdminOrOwner = isGroup
        ? (gv2Standing != null && gv2CanWrite) &&
            (isCreator ||
                ref.watch(groupDetailProvider(groupId)).members.any(
                      (m) => m.snowchatId == _myId && m.isAdmin,
                    ))
        : false;
    // Ending a group needs the owner of a group that can be changed.
    final canDeleteGroup = gv2View?.canEnd ?? false;

    // _markAsRead() is already called in initState via addPostFrameCallback
    // Do NOT call it here in build() — causes Riverpod state modification during build

    // A narrow screen (a 320 dp phone): the translation button moves into
    // the menu, so the header keeps room for the name and the trust shield
    // (with four buttons the title got 28 dp — no name, the shield cut).
    final compact = MediaQuery.sizeOf(context).width < 360;

    return Scaffold(
      backgroundColor: SnowColors.background,
      appBar: AppBar(
        leading: IconButton(
          icon: const Icon(Icons.arrow_back_rounded),
          onPressed: () => context.pop(),
        ),
        titleSpacing: 0,
        title: GestureDetector(
          onTap: isGroup
              ? () => context.push('/group-info/${conversation?.groupId ?? widget.conversationId}')
              : null,
          behavior: HitTestBehavior.opaque,
          child: Row(
            children: [
              SnowAvatar(
                snowId: isGroup ? (conversation?.groupId ?? widget.conversationId) : otherSnowId,
                size: 34,
                displayName: title,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        if (!isGroup && otherSnowId.isNotEmpty)
                          TrustShield(peer: otherSnowId, name: title),
                      ],
                    ),
                    if (isGroup)
                      const Text(
                        'Group chat',
                        style: TextStyle(
                          fontSize: 12,
                          color: SnowColors.textTertiary,
                          fontWeight: FontWeight.w400,
                        ),
                      )
                    else if (chatState.isTyping)
                      const Text(
                        'typing...',
                        style: TextStyle(
                          fontSize: 12,
                          color: SnowColors.primary,
                          fontWeight: FontWeight.w400,
                        ),
                      )
                    else if (ttlLabel != null)
                      Text(
                        'Messages disappear after $ttlLabel',
                        style: const TextStyle(
                          fontSize: 11,
                          color: SnowColors.textTertiary,
                          fontWeight: FontWeight.w400,
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
        actions: [
          // Translation icon + native-character badge (i18n-safe, in place of a flag)
          if (!compact) _buildTranslateIcon(conversation),
          // Phase 8.2 VoIP: 1:1 voice call (group deferred to V3 — §19.4)
          if (!isGroup && otherSnowId.isNotEmpty)
            IconButton(
              icon: const Icon(
                Icons.call_rounded,
                color: SnowColors.textSecondary,
                size: 22,
              ),
              tooltip: 'E2EE Voice Call',
              onPressed: () async {
                // Zero-Trace policy dialog on first call (§23.6); Cancel
                // calls nobody (QA-12).
                if (!await VoipPolicyDialog.showIfNeeded(context)) return;
                if (!context.mounted) return;
                final notifier = ref.read(callProvider.notifier);
                // Phase F: apply user-setting Always Relay. OR'd across both
                // sides — if either is true, both ends are forced through TURN.
                final alwaysRelay =
                    ref.read(settingsProvider).callAlwaysRelay;
                // The peer's name is the header's: the name order of a 1:1
                // peer (resolvePeerName — the friend list, the chat's name, a
                // certificate, the short snowId).
                final recipientName = title;
                try {
                  // /call navigation is handled by app.dart's ref.listen<CallState>
                  // immediately on state=outgoing transition. Here we fire-and-
                  // forget without await — during startCall()'s WebRTC setup
                  // (~3-5s) the UI shows OutgoingCallScreen instantly. The
                  // previous await pattern caused a 5-6s UI lag because
                  // navigation only happened after setup completed.
                  unawaited(notifier.startCall(
                    recipientSnowchatId: otherSnowId,
                    alwaysRelay: alwaysRelay,
                    remoteDisplayName: recipientName,
                  ).catchError((Object e) {
                    if (context.mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(content: Text(callStartFailureText(e))),
                      );
                    }
                  }));
                } catch (e) {
                  if (context.mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(content: Text(callStartFailureText(e))),
                    );
                  }
                }
              },
            ),
          PopupMenuButton<String>(
            icon: const Icon(Icons.more_vert_rounded),
            color: SnowColors.surface,
            onSelected: (value) {
              switch (value) {
                case 'translate':
                  _showTranslationSheet(conversation);
                  break;
                case 'group_info':
                  context.push(
                    '/group-info/${conversation?.groupId ?? widget.conversationId}',
                  );
                  break;
                case 'edit_name':
                  // The name this user gives the peer on this device.
                  if (otherSnowId.isNotEmpty) {
                    unawaited(showPeerNameSheet(context, otherSnowId));
                  }
                  break;
                case 'verify_identity':
                  // P0-2: Safety Number verification for the 1:1 peer.
                  if (otherSnowId.isNotEmpty) {
                    final encodedName = Uri.encodeQueryComponent(title);
                    context.push(
                        '/safety/$otherSnowId?name=$encodedName');
                  }
                  break;
                case 'block':
                  _confirmBlockContact(otherSnowId);
                  break;
                case 'report':
                  unawaited(_report(otherSnowId));
                  break;
                case 'clear':
                  // Vuln 3 (Stage 3): regular group members can only clear locally
                  _confirmClearChat(
                    localOnly: isGroup && !isGroupAdminOrOwner,
                  );
                  break;
                case 'leave':
                  unawaited(_confirmLeaveGroup());
                  break;
                case 'delete_group':
                  _confirmDeleteGroup();
                  break;
                case 'delete':
                  _confirmDeleteChat();
                  break;
                case 'remove_group_chat':
                  _confirmRemoveGroup();
                  break;
              }
            },
            itemBuilder: (_) {
              return <PopupMenuEntry<String>>[
              // On a narrow screen: the translation button
              if (compact)
                const PopupMenuItem(
                  value: 'translate',
                  child: Row(
                    children: [
                      Icon(Icons.translate,
                          color: SnowColors.textSecondary, size: 20),
                      SizedBox(width: 12),
                      Text('Translation',
                          style: TextStyle(color: SnowColors.textPrimary)),
                    ],
                  ),
                ),
              // Group info (group only)
              if (isGroup)
                const PopupMenuItem(
                  value: 'group_info',
                  child: Row(
                    children: [
                      Icon(Icons.info_outline_rounded,
                          color: SnowColors.textSecondary, size: 20),
                      SizedBox(width: 12),
                      Text('Group info',
                          style: TextStyle(color: SnowColors.textPrimary)),
                    ],
                  ),
                ),
              // 1:1: the name this user gives the peer
              if (isDirect && otherSnowId.isNotEmpty)
                const PopupMenuItem(
                  value: 'edit_name',
                  child: Row(
                    children: [
                      Icon(Icons.edit_outlined,
                          color: SnowColors.textSecondary, size: 20),
                      SizedBox(width: 12),
                      Text('Edit name',
                          style: TextStyle(color: SnowColors.textPrimary)),
                    ],
                  ),
                ),
              // 1:1: Verify Safety Number (P0-2)
              if (isDirect && otherSnowId.isNotEmpty)
                const PopupMenuItem(
                  value: 'verify_identity',
                  child: Row(
                    children: [
                      Icon(Icons.verified_user_outlined,
                          color: SnowColors.textSecondary, size: 20),
                      SizedBox(width: 12),
                      Text('Verify safety number',
                          style: TextStyle(color: SnowColors.textPrimary)),
                    ],
                  ),
                ),
              // 1:1: Report (design 2026-12-15-app-review-1028 §4.1)
              if (isDirect && otherSnowId.isNotEmpty)
                const PopupMenuItem(
                  value: 'report',
                  child: Row(
                    children: [
                      Icon(Icons.flag_outlined,
                          color: SnowColors.error, size: 20),
                      SizedBox(width: 12),
                      Text('Report',
                          style: TextStyle(color: SnowColors.error)),
                    ],
                  ),
                ),
              // 1:1: Block contact
              if (isDirect && otherSnowId.isNotEmpty)
                const PopupMenuItem(
                  value: 'block',
                  child: Row(
                    children: [
                      Icon(Icons.block_rounded,
                          color: SnowColors.error, size: 20),
                      SizedBox(width: 12),
                      Text('Block contact',
                          style: TextStyle(color: SnowColors.error)),
                    ],
                  ),
                ),
              // Clear chat
              // Vuln 3 (Stage 3):
              //   - 1:1: 'Clear chat'
              //   - Group admin/owner: 'Clear chat for everyone' (told to the members)
              //   - Group regular member: 'Clear locally only' (nothing sent)
              PopupMenuItem(
                  value: 'clear',
                  child: Row(
                    children: [
                      const Icon(Icons.cleaning_services_rounded,
                          color: SnowColors.textSecondary, size: 20),
                      const SizedBox(width: 12),
                      Text(
                        isGroup
                            ? (isGroupAdminOrOwner
                                ? 'Clear chat for everyone'
                                : 'Clear locally only')
                            : 'Clear chat',
                        style: const TextStyle(color: SnowColors.textPrimary),
                      ),
                    ],
                  ),
                ),
              // Leave group (a member, with groups running on this device)
              if (isGroup && (gv2View?.canLeave ?? false))
                const PopupMenuItem(
                  value: 'leave',
                  child: Row(
                    children: [
                      Icon(Icons.exit_to_app_rounded,
                          color: SnowColors.error, size: 20),
                      SizedBox(width: 12),
                      Text('Leave group',
                          style: TextStyle(color: SnowColors.error)),
                    ],
                  ),
                ),
              // Delete group (owner only)
              if (isGroup && canDeleteGroup)
                const PopupMenuItem(
                  value: 'delete_group',
                  child: Row(
                    children: [
                      Icon(Icons.delete_forever_rounded,
                          color: SnowColors.error, size: 20),
                      SizedBox(width: 12),
                      Text('Delete group',
                          style: TextStyle(color: SnowColors.error)),
                    ],
                  ),
                ),
              // Remove what is left of a v2 group this account is not in
              if (gv2Gone)
                const PopupMenuItem(
                  value: 'remove_group_chat',
                  child: Row(
                    children: [
                      Icon(Icons.delete_outline_rounded,
                          color: SnowColors.error, size: 20),
                      SizedBox(width: 12),
                      Text('Remove chat',
                          style: TextStyle(color: SnowColors.error)),
                    ],
                  ),
                ),
              // Delete chat (1:1 only)
              if (isDirect)
                const PopupMenuItem(
                  value: 'delete',
                  child: Row(
                    children: [
                      Icon(Icons.delete_outline_rounded,
                          color: SnowColors.error, size: 20),
                      SizedBox(width: 12),
                      Text('Delete chat',
                          style: TextStyle(color: SnowColors.error)),
                    ],
                  ),
                ),
            ];},
          ),
        ],
      ),
      body: Stack(
        children: [
          // Snowflake pattern wallpaper
          const SnowflakeBackground(),
          Column(
        children: [
          // Group protocol v2: why this group cannot be used as usual.
          ?_gv2StandingBanner(gv2Standing),
          // 1:1: where the peer stands in this user's friend list (§5.7).
          if (isDirect && otherSnowId.isNotEmpty)
            ContactStatusBanner(
              peerSnowId: otherSnowId,
              // The chat's own name (never the snowId standing in for one).
              peerName: conversation?.title == otherSnowId
                  ? null
                  : conversation?.title,
              onBlock: () => _confirmBlockContact(otherSnowId),
              onReport: () => unawaited(_report(otherSnowId)),
            ),
          // Stage 4 (§6.4): on an organisation build, whether the peer is one
          // of the organisation's accounts. Nothing on a public build.
          if (isDirect && otherSnowId.isNotEmpty) OrgStatusBar(snowId: otherSnowId),
          // P0-2: Safety Number change banner (1:1 only).
          // Visible iff the IdentityVerifications row reports a recent
          // mismatch and the user hasn't dismissed it for this screen.
          if (isDirect && otherSnowId.isNotEmpty && !_identityBannerDismissed)
            Consumer(builder: (ctx, cref, _) {
              final dao = cref.watch(identityVerificationDaoProvider);
              return StreamBuilder<dynamic>(
                stream: dao.watchByPeer(otherSnowId),
                builder: (_, snap) {
                  final row = snap.data;
                  if (row == null) return const SizedBox.shrink();
                  // The red warning: a refused key the user has not read
                  // about yet — whether or not the peer was verified.
                  final lastChangedAt = row.lastChangedAt as int?;
                  if (lastChangedAt == null) {
                    return const SizedBox.shrink();
                  }
                  return IdentityChangeBanner(
                    peerDisplayName: title,
                    onVerify: () {
                      final encodedName = Uri.encodeQueryComponent(title);
                      context.push(
                          '/safety/$otherSnowId?name=$encodedName');
                    },
                    onDismiss: () =>
                        setState(() => _identityBannerDismissed = true),
                  );
                },
              );
            }),
          // Messages list
          Expanded(
            child: chatState.isLoading
                ? const Center(
                    child: CircularProgressIndicator(
                      color: SnowColors.primary,
                    ),
                  )
                : chatState.messages.isEmpty
                    ? _buildEmptyChat()
                    : ListView.builder(
                        reverse: true, // Chat standard: newest at bottom, auto-scroll
                        controller: _scrollController,
                        padding: const EdgeInsets.symmetric(
                          horizontal: SnowSizes.md,
                          vertical: SnowSizes.sm,
                        ),
                        itemCount: chatState.messages.length +
                            (chatState.isTyping ? 1 : 0),
                        itemBuilder: (context, index) {
                          // reverse=true: index 0 = bottom (newest)
                          // Typing indicator at the very bottom (index 0)
                          if (chatState.isTyping && index == 0) {
                            return const Padding(
                              padding: EdgeInsets.only(left: 4, top: 8),
                              child: Align(
                                alignment: Alignment.centerLeft,
                                child: TypingIndicator(),
                              ),
                            );
                          }

                          // Adjust index for typing indicator offset
                          final msgIndex = chatState.isTyping ? index - 1 : index;
                          // Reverse: map to actual message (newest first → oldest last)
                          final actualIndex = chatState.messages.length - 1 - msgIndex;
                          if (actualIndex < 0 || actualIndex >= chatState.messages.length) {
                            return const SizedBox.shrink();
                          }

                          final message = chatState.messages[actualIndex];
                          final isMine = message.isMine(_myId);

                          // Check if we should show timestamp header
                          // In reversed list, compare with the NEXT message (visually above)
                          final showDate = actualIndex == 0 ||
                              _shouldShowDate(
                                chatState.messages[actualIndex - 1].timestamp,
                                message.timestamp,
                              );

                          // Group chat: show sender name above other people's messages
                          bool showSenderName = false;
                          if (isGroup && !isMine && message.type != MessageType.system) {
                            showSenderName = true;
                            // Hide if consecutive text from same sender
                            // (always show for file/image — visually distinct)
                            if (actualIndex > 0 &&
                                message.type == MessageType.text) {
                              final prevMsg = chatState.messages[actualIndex - 1];
                              if (prevMsg.senderSnowchatId == message.senderSnowchatId &&
                                  prevMsg.type != MessageType.system) {
                                showSenderName = false;
                              }
                            }
                          }

                          // Determine sender role for bubble color
                          final senderRole = _getSenderRole(
                            ref, widget.conversationId,
                            message.senderSnowchatId, isGroup, isMine,
                          );

                          return Column(
                            children: [
                              if (showDate) _buildDateHeader(message.timestamp),
                              if (message.type == MessageType.system)
                                SystemMessageBubble(
                                  message: message,
                                  screenEnteredAt: _screenEnteredAt,
                                )
                              else
                                Column(
                                  crossAxisAlignment: isMine
                                      ? CrossAxisAlignment.end
                                      : CrossAxisAlignment.start,
                                  children: [
                                    if (showSenderName)
                                      Padding(
                                        padding: const EdgeInsets.only(left: 12, bottom: 2, top: 4),
                                        child: _SenderNameWithRole(
                                          senderSnowchatId: message.senderSnowchatId,
                                          envelopeName: message.senderDisplayName,
                                          color: _senderColor(message.senderSnowchatId),
                                          roomId: widget.conversationId,
                                        ),
                                      ),
                                    Builder(builder: (ctx) {
                                      // Read auto-translation data (memory only)
                                      final translations = ref.watch(
                                          translationCacheProvider(widget.conversationId));
                                      final entry = translations[message.id];
                                      // 2026-05-08 Phase 2 — resolve the
                                      // reply-quote sender's display name
                                      // from the loaded messages list so
                                      // the bubble shows "Benjamin" /
                                      // "pajooman003" instead of a snow
                                      // ID. Falls back to contacts, then
                                      // null (bubble's last-ditch is the
                                      // shortened snow ID).
                                      final replyToDisplay =
                                          _resolveReplyDisplayName(
                                        chatState.messages,
                                        message.replyToSenderId,
                                      );
                                      return MessageBubble(
                                        message: message,
                                        isMine: isMine,
                                        senderRole: senderRole,
                                        onLongPress: () =>
                                            _showContextMenu(message, isMine),
                                        onTapReply: message.replyToId != null
                                            ? () => _scrollToMessage(
                                                message.replyToId!)
                                            : null,
                                        translatedText: entry?.translatedText,
                                        isTranslating: entry?.isLoading ?? false,
                                        replyToSenderDisplayName:
                                            replyToDisplay,
                                        // A failed 1:1 message of this
                                        // user: the 1:1 outbox sends it
                                        // again (v2 groups have their own).
                                        recipientGone: peerGone,
                                        onRetry: isMine &&
                                                message.status ==
                                                    MessageStatus.failed &&
                                                !isGroup &&
                                                !peerGone
                                            ? () => ref
                                                .read(chatProvider(widget
                                                        .conversationId)
                                                    .notifier)
                                                .retryFailedMessage(message.id)
                                            : null,
                                      );
                                    }),
                                    if (message.expiresAt != null)
                                      Padding(
                                        padding: EdgeInsets.only(
                                          left: isMine ? 0 : 12,
                                          right: isMine ? 12 : 0,
                                          bottom: 2,
                                        ),
                                        child: MessageTimerBadge(
                                          expiresAt: message.expiresAt!,
                                        ),
                                      ),
                                  ],
                                ),
                            ],
                          );
                        },
                      ),
          ),

          // Reply preview bar (shown when replying to a message)
          if (chatState.replyToMessage != null)
            ReplyPreviewBar(
              replyTo: chatState.replyToMessage!,
              senderName: chatState.replyToMessage!.isMine(_myId)
                  ? 'You'
                  : _shortId(chatState.replyToMessage!.senderSnowchatId),
              onClose: () {
                ref
                    .read(chatProvider(widget.conversationId).notifier)
                    .clearReplyTo();
              },
            ),

          // Input bar — not in a v2 group nothing can be written in (this
          // account is no longer in it or only invited, it is frozen or
          // still being created, or groups are not running here yet).
          if (isGv2 && gv2Standing != null && !gv2CanWrite)
            SafeArea(
              top: false,
              child: Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(
                  horizontal: SnowSizes.md,
                  vertical: 14,
                ),
                color: SnowColors.surface,
                child: Text(
                  switch (gv2Standing) {
                    Gv2Standing.gone =>
                      'You cannot send messages to this group.',
                    Gv2Standing.notReady =>
                      'Groups are not running on this device yet.',
                    Gv2Standing.invited =>
                      'Accept the invite to write in this group.',
                    Gv2Standing.creating =>
                      'This group is still being created.',
                    Gv2Standing.moved =>
                      'This group moved to a new one.',
                    _ => 'This group is read-only.',
                  },
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    color: SnowColors.textTertiary,
                    fontSize: 13,
                  ),
                ),
              ),
            )
          else
          MessageInput(
            onSend: _sendMessage,
            onAttachment: _showAttachmentSheet,
            onTimerTap: _showTimerSelector,
            disappearingTTL: chatState.disappearingTTL,
            linkPreviewDraft: _linkDraft,
            // WhatsApp / Telegram style — long-press mic in the input bar
            // pops the VoiceRecorder overlay; release sends. The overlay
            // owns recording lifecycle; the chat provider only sees a
            // completed file path + duration.
            onVoiceRecording: (path, duration) {
              ref
                  .read(chatProvider(widget.conversationId).notifier)
                  .sendVoiceMessage(
                    audioPath: path,
                    durationSeconds: duration,
                  );
            },
            onTypingChanged: () {
              ref
                  .read(chatProvider(widget.conversationId).notifier)
                  .onUserTyping();
            },
          ),
        ],
      ),
        ],
      ),
    );
  }

  /// Shorten a SnowChat ID for display.
  String _shortId(String snowId) {
    if (snowId.length > 10) {
      return '${snowId.substring(0, 10)}...';
    }
    return snowId;
  }

  /// Translation status icon — native-character badge (i18n-safe, in place of a flag).
  /// OFF: gray translate icon; ON: blue + bottom-right badge (the Hangul glyph for Korean/A/あ/中/Fr/De...)
  Widget _buildTranslateIcon(Conversation? conversation) {
    final enabled = conversation?.autoTranslateEnabled ?? false;
    final targetLang = conversation?.autoTranslateTargetLang
        ?? ref.watch(settingsProvider).preferredLanguage;
    final badge = SupportedLanguages.badgeChar(targetLang);
    const activeColor = Color(0xFF00D2FF);

    return IconButton(
      tooltip: enabled ? 'Auto-translate to $targetLang' : 'Translation off',
      onPressed: () => _showTranslationSheet(conversation),
      icon: Stack(
        clipBehavior: Clip.none,
        children: [
          Icon(
            Icons.translate,
            color: enabled ? activeColor : SnowColors.textSecondary,
            size: 22,
          ),
          if (enabled)
            Positioned(
              right: -6,
              bottom: -4,
              child: Container(
                constraints: const BoxConstraints(minWidth: 14, minHeight: 14),
                padding: const EdgeInsets.symmetric(horizontal: 3, vertical: 1),
                decoration: BoxDecoration(
                  color: activeColor,
                  borderRadius: BorderRadius.circular(7),
                  border: Border.all(color: SnowColors.background, width: 1),
                ),
                child: Text(
                  badge,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 9,
                    fontWeight: FontWeight.w700,
                    height: 1.1,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  /// Translation settings BottomSheet — ON/OFF switch + target-language selection.
  void _showTranslationSheet(Conversation? conversation) {
    final convId = widget.conversationId;
    final dao = ref.read(conversationDaoProvider);
    final listNotifier = ref.read(conversationListProvider.notifier);
    final globalLang = ref.read(settingsProvider).preferredLanguage;

    showModalBottomSheet<void>(
      context: context,
      backgroundColor: SnowColors.surface,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      constraints: BoxConstraints(
        maxHeight: MediaQuery.of(context).size.height * 0.75,
      ),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheet) {
          final currentConv = ref.read(conversationListProvider).firstWhere(
                (c) => c.id == convId,
                orElse: () => conversation ?? Conversation(
                  id: convId,
                  participantIds: const [],
                  createdAt: DateTime.now(),
                ),
              );
          final enabled = currentConv.autoTranslateEnabled;
          final currentTarget = currentConv.autoTranslateTargetLang ?? globalLang;
          final languages = SupportedLanguages.forPlatform();

          return SafeArea(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                // Toggle row
                SwitchListTile.adaptive(
                  title: const Text(
                    'Auto-translate this chat',
                    style: TextStyle(
                      color: SnowColors.textPrimary,
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  subtitle: const Text(
                    'Incoming messages translated on-device',
                    style: TextStyle(
                      color: SnowColors.textTertiary,
                      fontSize: 12,
                    ),
                  ),
                  value: enabled,
                  activeColor: const Color(0xFF00D2FF),
                  onChanged: (v) {
                    dao.setAutoTranslate(convId, enabled: v);
                    listNotifier.toggleAutoTranslate(convId, enabled: v);
                    setSheet(() {});
                  },
                ),
                const Divider(height: 1),
                // Target language list
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: Text(
                      'Translate to',
                      style: TextStyle(
                        color: enabled
                            ? SnowColors.textSecondary
                            : SnowColors.textTertiary,
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        letterSpacing: 0.5,
                      ),
                    ),
                  ),
                ),
                Flexible(
                  child: ListView(
                    shrinkWrap: true,
                    children: languages.map((lang) {
                      final isSelected = lang.name == currentTarget;
                      return ListTile(
                        enabled: enabled,
                        leading: Container(
                          width: 28,
                          height: 28,
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                            color: isSelected && enabled
                                ? const Color(0xFF00D2FF)
                                : SnowColors.background,
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Text(
                            lang.badgeChar,
                            style: TextStyle(
                              color: isSelected && enabled
                                  ? Colors.white
                                  : SnowColors.textSecondary,
                              fontSize: 13,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                        title: Text(
                          lang.nativeLabel,
                          style: TextStyle(
                            color: enabled
                                ? SnowColors.textPrimary
                                : SnowColors.textTertiary,
                            fontSize: 15,
                          ),
                        ),
                        trailing: isSelected && enabled
                            ? const Icon(
                                Icons.check_rounded,
                                color: Color(0xFF00D2FF),
                              )
                            : null,
                        onTap: enabled
                            ? () {
                                dao.setAutoTranslateTarget(convId, lang.name);
                                listNotifier.setAutoTranslateTarget(
                                    convId, lang.name);
                                setSheet(() {});
                              }
                            : null,
                      );
                    }).toList(),
                  ),
                ),
                const SizedBox(height: 8),
              ],
            ),
          );
        },
      ),
    );
  }

  Widget _buildEmptyChat() {
    return const Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.lock_rounded,
            size: 48,
            color: SnowColors.textTertiary,
          ),
          SizedBox(height: SnowSizes.md),
          Text(
            'Messages are end-to-end encrypted',
            style: TextStyle(
              color: SnowColors.textTertiary,
              fontSize: 14,
            ),
          ),
        ],
      ),
    );
  }

  /// Get sender role from group detail (watched for reactivity).
  static SenderRole _getSenderRole(
    WidgetRef ref, String roomId, String senderSnowchatId,
    bool isGroup, bool isMine,
  ) {
    if (!isGroup || isMine) return SenderRole.none;
    final gd = ref.watch(groupDetailProvider(roomId));
    if (gd.creatorId.isEmpty || gd.members.isEmpty) return SenderRole.none;

    final isOwner = gd.members.any(
      (m) => m.snowchatId == senderSnowchatId && m.userId == gd.creatorId,
    );
    if (isOwner) return SenderRole.owner;

    final isAdmin = gd.members.any(
      (m) => m.snowchatId == senderSnowchatId && m.isAdmin,
    );
    if (isAdmin) return SenderRole.admin;

    return SenderRole.none;
  }

  Widget _buildDateHeader(DateTime date) {
    final now = DateTime.now();
    String label;
    if (date.year == now.year &&
        date.month == now.month &&
        date.day == now.day) {
      label = 'Today';
    } else if (date.year == now.year &&
        date.month == now.month &&
        date.day == now.day - 1) {
      label = 'Yesterday';
    } else {
      label =
          '${date.month}/${date.day}/${date.year}';
    }

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 12),
      child: Center(
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
          decoration: BoxDecoration(
            color: SnowColors.surfaceVariant,
            borderRadius: BorderRadius.circular(12),
          ),
          child: Text(
            label,
            style: const TextStyle(
              color: SnowColors.textTertiary,
              fontSize: 12,
            ),
          ),
        ),
      ),
    );
  }

  bool _shouldShowDate(DateTime prev, DateTime current) {
    return prev.day != current.day ||
        prev.month != current.month ||
        prev.year != current.year;
  }

  /// Consistent color per sender based on snowchatId hash.
  static const _senderColors = [
    Color(0xFF25D366), // green
    Color(0xFF34B7F1), // blue
    Color(0xFFE91E63), // pink
    Color(0xFF9C27B0), // purple
    Color(0xFFFF9800), // orange
    Color(0xFF00BCD4), // cyan
    Color(0xFFFFEB3B), // yellow
    Color(0xFF4CAF50), // dark green
  ];

  Color _senderColor(String snowchatId) {
    final hash = snowchatId.hashCode.abs();
    return _senderColors[hash % _senderColors.length];
  }

}

// ---------------------------------------------------------------------------
// Sender name with Owner/Admin role badge
// ---------------------------------------------------------------------------

class _SenderNameWithRole extends ConsumerWidget {
  const _SenderNameWithRole({
    required this.senderSnowchatId,
    required this.envelopeName,
    required this.color,
    required this.roomId,
  });

  final String senderSnowchatId;
  /// Server-supplied sender name; null for sealed / receive-first senders, in
  /// which case the name is resolved from roster/contacts/friends.
  final String? envelopeName;
  final Color color;
  final String roomId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final groupState = ref.watch(groupDetailProvider(roomId));
    final detail = groupState;

    // Resolve a human name (roster → contacts → friends → truncated snow-id)
    // instead of rendering the raw snow-id when the envelope carries no name.
    final displayName = resolveSenderName(
      ref,
      senderSnowchatId,
      roomId: roomId,
      envelopeName: envelopeName,
    );

    // Determine role
    String? roleLabel;
    Color? roleBgColor;
    IconData? roleIcon;

    if (detail.creatorId.isNotEmpty) {
      // Check if sender is creator (Owner)
      final isOwner = detail.members.any(
        (m) => m.snowchatId == senderSnowchatId &&
               m.userId == detail.creatorId,
      );
      if (isOwner) {
        roleLabel = 'Owner';
        roleBgColor = const Color(0xFFFFAB00);
        roleIcon = Icons.star_rounded;
      } else {
        // Check if sender is admin
        final isAdmin = detail.members.any(
          (m) => m.snowchatId == senderSnowchatId && m.isAdmin,
        );
        if (isAdmin) {
          roleLabel = 'Admin';
          roleBgColor = const Color(0xFF00F782);
          roleIcon = Icons.shield_rounded;
        }
      }
    }

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          displayName,
          style: TextStyle(
            color: color,
            fontSize: 12,
            fontWeight: FontWeight.w600,
          ),
        ),
        if (roleLabel != null) ...[
          const SizedBox(width: 5),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
            decoration: BoxDecoration(
              color: roleBgColor!.withValues(alpha: 0.2),
              borderRadius: BorderRadius.circular(4),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(roleIcon, size: 10, color: roleBgColor),
                const SizedBox(width: 2),
                Text(
                  roleLabel,
                  style: TextStyle(
                    color: roleBgColor,
                    fontSize: 9,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ],
            ),
          ),
        ],
      ],
    );
  }
}
