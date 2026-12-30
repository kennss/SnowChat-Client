/// @file        message_repository.dart
/// @description Message data layer — drift DB read/write, server API fetch, socket-receive handlers
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-04-01
/// @lastUpdated 2026-12-30 (F-02: partly_sent). Earlier 2026-12-22 (downloads belong to AttachmentDownloader and removals to message_removal.dart: a resumed download was stored without its key (audit P-01), and a deleted message left its file behind (P-09)). Earlier 2026-11-22 (no account or conversation id in a log line — logRef). Earlier 2026-11-22 (no message-status listener: the status of an outgoing 1:1 message is the
///              1:1 outbox's — it maps the server's status events, which name the random wire id, back
///              to its message (DirectOutbox) — and a v2 group's is its outbox's; startSocketListeners,
///              onMessageStatusChanged, parseStatus, updateOutgoingStatusWithAttachment, dispose() and the unused
///              socket expiry helpers are gone).
///              Earlier 2026-11-21 (persistOutgoingMessage makes a 1:1 room's row when it is gone — after the
///              peer deleted the chat, messages sent from the still-open screen had no row and the
///              chat vanished from the list on restart). Earlier 2026-11-21 (P5.6: a received attachment is written only under a checked file id and extension (AttachmentStorage.relativePathFor)). Earlier 2026-11-20 (v1 groups removed: recipientId / groupId are fixed by the chat's id; the per-chat message_deleted listener is gone — a remote unsend is applied once, by GlobalMessageRouter; deleteConversationLocally wipes the Signal session of the room's peer (its id) and translates its comments). Earlier 2026-11-11 (at-rest level 1: received attachments are written via AttachmentStorage.ensureDirectory() (iOS backup-excluded, CompleteUnlessOpen)). Earlier 2026-08-05 (added persistOutgoingMessage(): initial insert of a sent text/file/voice message now refreshes the drift `conversations` snippet in one transaction (via MessageDao.insertOutgoingMessage), mirroring the incoming path — the outgoing send path previously wrote only the message row, so an outgoing-last conversation hydrated from the drift cache as "No messages yet" after restart). Earlier 2026-08-03 (deleteConversationLocally: resolve the peer via ConversationDao.participantIdsOf() (tolerant CSV parse) instead of jsonDecode — participantIds is CSV so jsonDecode threw FormatException, left peerSnowIdToWipe null, and silently skipped the Signal session wipe, reintroducing the 2026-05-04 stale-ratchet/session_reset loop after deleting a 1:1). Earlier 2026-07-15 (read receipts now sealed E2EE: persistServerMessages sends via EncryptedMessageHandler.sendSealedReadReceipt for direct chats viewed in real-time, replacing plaintext SocketManager.sendReadReceipt). Earlier 2026-04-26 (header English translation; previous: 2026-04-12 Phase 10 P0-B: added decryption_failed mapping in parseOutgoingStatus)
///
/// @functions
///  - MessageRepository: message data layer (drift SSoT, server fetch)
///  - loadFromDrift(): load messages from drift DB
///  - fetchFromServer(): fetch messages from server API (offline support)
///  - persistMessage(): persist a single message into drift DB
///  - persistServerMessages(): batch-persist messages fetched from server
///  - watchMessages(): return a drift watch stream
///  - convertToMessage(): LocalMessage -> Message conversion
///  - updateConversationListPreview(): update conversation-list preview
///  - deleteMessageLocally(): delete a single message + attachments + local files
///  - deleteConversationLocally(): delete the entire conversation + all attachments + local files + conversation row
///  - clearMessagesLocally(): delete messages + attachments + local files (keep conversation row — Clear Chat)

import 'dart:async';
import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../app/providers.dart';
import '../../../core/crypto/encrypted_message_handler.dart';
// Phase 6: SenderKeyDistributionMessage import removed (handled by MessageQueue)
import '../../../core/network/api_client.dart';
// Phase 6: api_endpoints removed — fetch is via MessageQueue.fetchPending()
import '../../../core/messaging/attachment_downloader.dart';
import '../../../core/network/file_service.dart';
import '../../../core/storage/daos/attachment_dao.dart';
import '../../../core/storage/daos/message_dao.dart';
import '../../../core/storage/message_removal.dart';
import '../../../core/storage/database.dart' hide Conversation;
import '../models/message.dart';
import 'conversation_list_provider.dart';
import 'expiring_message_manager.dart';
import 'mark_read_helper.dart';
import '../../../core/diagnostics/log_ref.dart';
import '../../../core/errors/device_failure.dart' show errorLabel;

/// Data layer for chat messages. Handles drift DB, server API, and socket events.
/// Separated from ChatNotifier to follow Signal's Repository pattern.
class MessageRepository {
  final String conversationId;
  final MessageDao _messageDao;
  final AttachmentDao? _attachmentDao;
  final ApiClient? _apiClient;
  final FileService? _fileService;
  final AttachmentDownloader? _downloader;
  final EncryptedMessageHandler? _e2eeHandler;
  final String _myId;
  final Ref? _ref;
  final ExpiringMessageManager? _expiringManager;

  /// The peer's snowId of a 1:1 room (its id); null for a group.
  final String? recipientId;

  /// The id of a group protocol v2 group (its id); null for a 1:1 room.
  final String? groupId;
  bool get isGroup => groupId != null;

  /// Callback for when a new incoming message is received via socket.
  /// ChatNotifier sets this to update UI state immediately.
  void Function(Message message)? onIncomingMessage;

  MessageRepository({
    required this.conversationId,
    required MessageDao messageDao,
    AttachmentDao? attachmentDao,
    ApiClient? apiClient,
    FileService? fileService,
    AttachmentDownloader? downloader,
    EncryptedMessageHandler? e2eeHandler,
    required String myId,
    this.recipientId,
    this.groupId,
    Ref? ref,
    ExpiringMessageManager? expiringManager,
  })  : _messageDao = messageDao,
        _attachmentDao = attachmentDao,
        _apiClient = apiClient,
        _fileService = fileService,
        _downloader = downloader,
        _e2eeHandler = e2eeHandler,
        _myId = myId,
        _ref = ref,
        _expiringManager = expiringManager;

  /// Access ExpiringMessageManager for TTL scheduling.
  ExpiringMessageManager? get expiringManager => _expiringManager;

  /// Access FileService for attachment upload/download.
  FileService? get fileService => _fileService;

  /// Access ApiClient for server API calls (1:1 clear / delete).
  ApiClient? get apiClient => _apiClient;

  /// Access AttachmentDao for sender-side attachment creation.
  AttachmentDao? get attachmentDao => _attachmentDao;

  /// Update outgoing message status in drift DB (ID replacement + status).
  void updateOutgoingStatusInDrift(String messageId, String newStatus,
      {String? serverMessageId}) {
    _messageDao
        .updateOutgoingStatus(messageId, newStatus,
            serverMessageId: serverMessageId)
        .catchError((e) {
      debugPrint('[MessageRepo] updateOutgoingStatus failed: ${errorLabel(e)}');
    });
  }

  /// Physically delete a message + attachments + local files from drift.
  /// Used by deleteForMe, deleteForEveryone, and remote deletion.
  Future<void> deleteMessageLocally(String messageId) async {
    try {
      await removeMessages(_messageDao.attachedDatabase, [messageId]);
    } catch (e) {
      debugPrint('[MessageRepo] deleteMessageLocally failed: ${errorLabel(e)}');
    }
  }

  /// Delete the entire conversation locally (WhatsApp/Signal "Delete chat"
  /// pattern). Removes:
  ///   1. All attachment files under snowchat_attachments/
  ///   2. All attachment rows for messages in this conversation
  ///   3. All message rows for this conversation
  ///   4. The conversation row itself
  ///
  /// The peer is unaffected — there is no server-side leave for 1:1. If they
  /// message us again the conversation is auto-recreated by MessageQueue's
  /// _processPrivate1to1.findOrCreate path.
  Future<void> deleteConversationLocally() async {
    try {
      // 2026-05-04 regression fix: for a 1:1 the peer's Signal session is
      // wiped below. The room's id is the peer's snowId (recipientId).
      final peerSnowIdToWipe = recipientId;

      await removeConversation(_messageDao.attachedDatabase, conversationId);

      // 2026-05-04 regression fix: for a 1:1 the Signal SessionStore is wiped
      // too. Deleting only the drift rows and keeping the ratchet state makes
      // the next exchange with the same peer try to decrypt with stale state
      // → fail → archiveAndResetSession → both sides reset at once → X3DH
      // bootstrap race → different sessions → endless session_reset loop
      // (user report "after deleting a 1:1 chat, messaging with the same peer
      // + group communication all broken" 2026-05-04). deleteSessionForPeer
      // does not notify the peer — only our side is cleaned, and the peer's
      // next prekey message triggers an X3DH bootstrap that converges on a
      // fresh session naturally.
      if (peerSnowIdToWipe != null && _ref != null) {
        try {
          final sessionMgr = _ref!.read(signalSessionManagerProvider);
          await sessionMgr.deleteSessionForPeer(peerSnowIdToWipe);
        } catch (e) {
          debugPrint('[MessageRepo] signal session wipe for '
              '${logRef(peerSnowIdToWipe)} failed (non-fatal): ${errorLabel(e)}');
        }
      }
    } catch (e) {
      debugPrint('[MessageRepo] deleteConversationLocally failed: ${errorLabel(e)}');
    }
  }

  /// Phase 11: Clear Chat — delete all messages + attachments + local files
  /// but KEEP the conversation row. The chat stays in the list (empty).
  Future<void> clearMessagesLocally() async {
    try {
      await clearConversation(_messageDao.attachedDatabase, conversationId);
    } catch (e) {
      debugPrint('[MessageRepo] clearMessagesLocally failed: ${errorLabel(e)}');
    }
  }

  // ---------------------------------------------------------------------------
  // Drift DB operations
  // ---------------------------------------------------------------------------

  /// Load messages from drift DB (SSoT).
  Future<List<Message>> loadFromDrift() async {
    try {
      final rows = await _messageDao.getMessagesForConversation(conversationId);
      return rows.map(convertToMessage).toList();
    } catch (e) {
      debugPrint('[MessageRepo:${logRef(conversationId)}] Drift load failed: ${errorLabel(e)}');
      return [];
    }
  }

  /// Watch drift DB for real-time message changes.
  Stream<List<LocalMessage>> watchMessages() {
    return _messageDao.watchMessages(conversationId);
  }

  /// Persist a single message to drift DB (fire-and-forget).
  Future<void> persistMessage(LocalMessagesCompanion companion) async {
    try {
      await _messageDao.upsertMessage(companion);
    } catch (e) {
      debugPrint('[MessageRepo:${logRef(conversationId)}] Drift persist failed: ${errorLabel(e)}');
    }
  }

  /// Persist an outgoing message AND refresh the conversation's last-message
  /// snippet in one transaction — mirroring the incoming path
  /// (MessageDao.insertIncomingMessage). The plain persistMessage() writes only
  /// the message row, so an outgoing-last conversation would hydrate from the
  /// drift `conversations` cache with a stale/empty preview ("No messages yet")
  /// after restart. Used for the initial insert of a sent text/file/voice
  /// message (status updates keep using persistMessage — they must not move the
  /// snippet). [snippetText] is the Chats-list preview text; [sentTimestamp] is
  /// epoch-ms.
  Future<void> persistOutgoingMessage(
    LocalMessagesCompanion companion, {
    required String snippetText,
    required int sentTimestamp,
  }) async {
    try {
      // A 1:1 room whose row is gone — the peer deleted the chat (both sides)
      // while this screen stayed open — gets it back, as the receive path
      // does (findOrCreate). insertOutgoingMessage only refreshes an existing
      // row, so the message was stored with no chat to show it after a
      // restart. A v2 group's row is never made here (recipientId is null).
      final peer = recipientId;
      final ref = _ref;
      if (peer != null && ref != null) {
        await ref.read(conversationDaoProvider).findOrCreate(
              id: conversationId,
              type: 'direct',
              participantIds: [_myId, peer],
              title: peer,
            );
      }
      await _messageDao.insertOutgoingMessage(
        message: companion,
        conversationId: conversationId,
        snippetText: snippetText,
        sentTimestamp: sentTimestamp,
      );
    } catch (e) {
      debugPrint(
          '[MessageRepo:${logRef(conversationId)}] Drift outgoing persist failed: ${errorLabel(e)}');
    }
  }

  /// Batch-persist server-fetched messages to drift DB.
  /// Own messages → read=true. Others' messages → read=false (unread).
  /// Skip own file messages — local sendFileMessage + ACK handles these
  /// correctly with proper attachment bindings. Re-inserting with CUID
  /// before the ACK arrives would break the attachment messageId link.
  void persistServerMessages(List<Message> messages) {
    final isViewing = MarkReadHelper.isConversationActive(conversationId);
    for (final msg in messages) {
      final isOwn = msg.senderSnowchatId == _myId;
      // Skip own file messages: local message + ACK flow handles ID replacement
      // and attachment messageId binding atomically.
      if (isOwn && msg.type == MessageType.file) continue;
      // Skip E2EE messages from server — they have no plaintext (text=null).
      // The decrypted plaintext was stored in drift during real-time socket reception.
      // Re-upserting would overwrite the decrypted content with empty text.
      if (msg.plaintext.isEmpty && msg.type == MessageType.text) continue;
      final metadataJson =
          msg.metadata != null ? jsonEncode(msg.metadata) : null;
      // Sealed E2EE read receipt for a peer message viewed in real-time
      // (direct chats only — groups don't carry 1:1 read receipts). Fire-
      // and-forget: a lost receipt only costs a blue check on the peer.
      if (!isOwn &&
          isViewing &&
          !isGroup &&
          msg.id.isNotEmpty &&
          msg.senderSnowchatId.isNotEmpty &&
          _e2eeHandler != null) {
        unawaited(_e2eeHandler!
            .sendSealedReadReceipt(
                recipientId: msg.senderSnowchatId, readIds: [msg.id])
            .catchError((Object e) {
          debugPrint('[MessageRepository] sealed read receipt failed (dropped): ${errorLabel(e)}');
        }));
      }
      persistMessage(LocalMessagesCompanion(
        id: Value(msg.id),
        conversationId: Value(msg.conversationId),
        senderSnowchatId: Value(msg.senderSnowchatId),
        plaintext: Value(msg.plaintext),
        dateSent: Value(msg.timestamp.millisecondsSinceEpoch),
        dateReceived: Value(msg.timestamp.millisecondsSinceEpoch),
        type: Value(msg.type.name),
        metadata: Value(metadataJson),
        read: Value(isOwn || isViewing),
        outgoingStatus: Value(msg.status.name),
        senderDisplayName: Value(msg.senderDisplayName),
        replyToId: Value(msg.replyToId),
        // 2026-05-08 schema v10 — round-trip the quote fields so the
        // bubble's `replyToPreview != null` render guard actually sees
        // the data after drift's watch stream replaces in-memory state.
        replyToPreview: Value(msg.replyToPreview),
        replyToSenderId: Value(msg.replyToSenderId),
      ));
    }
  }

  // ---------------------------------------------------------------------------
  // Server API fetch
  // ---------------------------------------------------------------------------

  /// Fetch messages from server. Phase 3: all IDs are server CUIDs.
  /// Phase 6: Trigger the global MessageQueue to fetch from the server queue.
  /// The queue handles decryption + drift insert; no return value needed.
  /// Returns null so callers can keep the existing flow (legacy callers used
  /// the return value to call persistServerMessages, but the queue persists
  /// directly).
  Future<List<Message>?> fetchFromServer() async {
    if (_ref == null) return null;
    try {
      await _ref!.read(messageQueueProvider).fetchPending();
    } catch (e) {
      debugPrint('[MessageRepo] queue fetchPending failed: ${errorLabel(e)}');
    }
    return null;
  }

  /// Update conversation list preview with the latest message.
  void updateConversationListPreview(List<Message> messages) {
    if (messages.isEmpty || _ref == null) return;
    final sorted = [...messages]
      ..sort((a, b) => a.timestamp.compareTo(b.timestamp));
    final lastMsg = sorted.last;
    try {
      _ref!.read(conversationListProvider.notifier).updatePreview(
            conversationId,
            text: lastMsg.plaintext,
            senderId: lastMsg.senderSnowchatId,
            messageTime: lastMsg.timestamp,
          );
    } catch (_) {}
  }

  // ---------------------------------------------------------------------------
  // Attachment download
  // ---------------------------------------------------------------------------

  /// Attachment rows, and their downloads, for messages that were stored
  /// without them.
  Future<void> ensureAttachmentsForFileMessages() async => _downloader?.ensureFor(conversationId);

  /// Downloads that did not finish, and stored files that are gone.
  Future<void> resumePendingDownloads() async => _downloader?.resume();

  // ---------------------------------------------------------------------------
  // Converters
  // ---------------------------------------------------------------------------

  /// Convert drift LocalMessage to app Message model.
  static Message convertToMessage(LocalMessage row) {
    // Parse metadata JSON string back to Map
    Map<String, dynamic>? metadata;
    if (row.metadata != null && row.metadata!.isNotEmpty) {
      try {
        final decoded = jsonDecode(row.metadata!);
        if (decoded is Map) metadata = Map<String, dynamic>.from(decoded);
      } catch (_) {}
    }

    // Restore expiry from drift columns
    final expiresAtMs = (row.expiresIn > 0 && row.expireStarted > 0)
        ? row.expireStarted + row.expiresIn * 1000
        : null;

    return Message(
      id: row.id,
      conversationId: row.conversationId,
      senderSnowchatId: row.senderSnowchatId,
      plaintext: row.plaintext,
      timestamp: DateTime.fromMillisecondsSinceEpoch(row.dateSent),
      type: parseMessageType(row.type),
      status: parseOutgoingStatus(row.outgoingStatus),
      metadata: metadata,
      expiresAt: expiresAtMs != null
          ? DateTime.fromMillisecondsSinceEpoch(expiresAtMs)
          : null,
      ttlSeconds: row.expiresIn > 0 ? row.expiresIn : null,
      senderDisplayName: row.senderDisplayName,
      replyToId: row.replyToId,
      // 2026-05-08 schema v10 — drift columns added so the quote bubble
      // can render after a watch-stream rebuild without losing context.
      replyToPreview: row.replyToPreview,
      replyToSenderId: row.replyToSenderId,
      isDeleted: row.remoteDeleted,
    );
  }

  static MessageType parseMessageType(String type) {
    return MessageType.values.firstWhere(
      (t) => t.name == type,
      orElse: () => MessageType.text,
    );
  }

  static MessageStatus parseOutgoingStatus(String status) {
    switch (status) {
      case 'sending':
        return MessageStatus.sending;
      case 'sent':
        return MessageStatus.sent;
      case 'delivered':
        return MessageStatus.delivered;
      case 'read_by_recipient':
      case 'read':
        return MessageStatus.read;
      case 'partly_sent':
        return MessageStatus.partlySent;
      case 'failed':
        return MessageStatus.failed;
      case 'decryption_failed':
        return MessageStatus.decryptionFailed;
      default:
        return MessageStatus.sent;
    }
  }
}
