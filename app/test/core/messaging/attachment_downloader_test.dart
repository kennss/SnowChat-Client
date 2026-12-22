/// @file        attachment_downloader_test.dart
/// @description Attachments of received messages (audit 2026-12-22 P-01 and P-09; design
///              Documentation/TO-DO/2026-12-22-audit-fixes-design.md §6): only the sender's file is ever shown, a removed message takes
///              its file with it, files of builds up to 1031 are checked, and what nothing uses is swept.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-22
/// @lastUpdated 2026-12-22
///
/// @functions
///  - main(): the cases above
library;



import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:snowchat/core/crypto/file_encryptor.dart';
import 'package:snowchat/core/messaging/attachment_downloader.dart';
import 'package:snowchat/core/network/file_service.dart' show FileNotOnServerException;
import 'package:snowchat/core/storage/database.dart';
import 'package:snowchat/core/storage/local_file_protection.dart';
import 'package:snowchat/core/storage/message_removal.dart';
import 'package:snowchat/core/storage/tables/attachments_table.dart';
import 'package:snowchat/core/storage/tables/direct_outbox_table.dart';
import 'package:snowchat/features/chat/providers/expiring_message_manager.dart';
import 'package:snowchat/features/chat/providers/message_repository.dart';

import '../storage/documents_directory.dart';

const _peer = 'snow0123456789abcdef0123456789abcdef';
const _me = 'snowfedcba9876543210fedcba9876543210';
const _fileId = '11111111-2222-4333-8444-555555555555';
const _day = 24 * 3600 * 1000;
const _now = 1800000000000;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory docs;
  late SnowDatabase db;
  late AttachmentDownloader downloads;
  late EncryptedFileResult sealed;
  final real = utf8.encode('the contract the peer sent');
  final forged = utf8.encode('a file the server made up');

  /// What the server answers: bytes, or an error to throw.
  late Object answer;
  Completer<void>? gate;
  var asked = 0;
  var wifi = true;

  setUp(() async {
    docs = useScratchDocuments();
    db = SnowDatabase(NativeDatabase.memory());
    sealed = await FileEncryptor.encryptFile(real);
    answer = sealed.encryptedData;
    gate = null;
    asked = 0;
    wifi = true;
    downloads = AttachmentDownloader(
      attachments: db.attachmentDao,
      messages: db.messageDao,
      fetch: (_) async {
        asked++;
        final now = answer;
        await gate?.future;
        return now is Uint8List ? now : throw now;
      },
      myId: () => _me,
      unmetered: () async => wifi,
      nowMs: () => _now,
    );
  });
  tearDown(() => db.close());

  Map<String, dynamic> metadata({bool key = true}) => {
        'fileId': _fileId,
        'fileName': 'contract.txt',
        'mimeType': 'text/plain',
        if (key) 'fileKey': base64Encode(sealed.fileKey),
        if (key) 'contentHash': sealed.contentHash,
      };

  Future<void> message(String id, {bool key = true, String from = _peer, int ageDays = 0, String type = 'file'}) =>
      db.messageDao.upsertMessage(LocalMessagesCompanion(
        id: Value(id),
        conversationId: const Value(_peer),
        senderSnowchatId: Value(from),
        plaintext: const Value('contract.txt'),
        dateSent: Value(id.hashCode),
        dateReceived: Value(_now - ageDays * _day),
        type: Value(type),
        metadata: Value(jsonEncode(metadata(key: key))),
      ));

  Future<LocalAttachment> row(String messageId) async => (await db.attachmentDao.getForMessage(messageId)).single;
  File fileOf(LocalAttachment a) => File('${docs.path}/${a.localPath}');
  Future<List<String>> names() => AttachmentStorage.fileNames();

  /// Until the download of [messageId] ended.
  Future<LocalAttachment> settled(String messageId) async {
    await downloads.download('att_${messageId}_0');
    return row(messageId);
  }

  /// A file as builds up to 1031 left it: named by the file id, never checked.
  Future<void> old(String messageId, List<int> bytes, {String name = '$_fileId.txt'}) async {
    await AttachmentStorage.ensureDirectory();
    File('${docs.path}/snowchat_attachments/$name').writeAsBytesSync(bytes);
    await db.attachmentDao.insertAttachment(LocalAttachmentsCompanion(
      id: Value('att_${messageId}_0'),
      messageId: Value(messageId),
      contentType: const Value('text/plain'),
      fileName: const Value('contract.txt'),
      remoteFileId: const Value(_fileId),
      localPath: Value('snowchat_attachments/$name'),
      transferState: const Value(TransferState.done),
    ));
  }

  group('download', () {
    test('the file of the sender, under a name made here', () async {
      await message('m1');
      await downloads.take('m1', metadata());
      final a = await settled('m1');
      expect(fileOf(a).readAsBytesSync(), real);
      expect(a.verified, AttachmentCheck.verified);
      expect(a.localPath, isNot(contains(_fileId)));
      expect(a.localPath, endsWith('.txt'));
    });

    test('P-01: a resumed download is checked like the first one', () async {
      await message('m1');
      answer = StateError('offline');
      await downloads.take('m1', metadata());
      expect((await settled('m1')).transferState, TransferState.failed);

      answer = forged;
      await downloads.resume();
      final refused = await settled('m1');
      expect(refused.transferState, TransferState.failed);
      expect(refused.localPath, isNull);
      expect(await names(), isEmpty);

      answer = sealed.encryptedData;
      await downloads.resume();
      expect(fileOf(await settled('m1')).readAsBytesSync(), real);
    });

    test('no key in the message: nothing is stored, nothing asked for', () async {
      await message('m1', key: false);
      await downloads.take('m1', metadata(key: false));
      expect((await settled('m1')).transferState, TransferState.failed);
      expect(asked, 0);
      expect(await names(), isEmpty);
    });

    test('one download at a time for an attachment', () async {
      await message('m1');
      gate = Completer();
      await downloads.take('m1', metadata());
      await downloads.resume();
      await downloads.ensureFor(_peer);
      await pumpEventQueue();
      gate!.complete();
      await settled('m1');
      expect(asked, 1);
      expect(await names(), hasLength(1));
    });

    test('a message deleted while its file comes: no file stays', () async {
      await message('m1');
      gate = Completer();
      await downloads.take('m1', metadata());
      final running = downloads.download('att_m1_0');
      while (asked == 0) {
        await pumpEventQueue();
      }
      await removeMessages(db, ['m1']);
      gate!.complete();
      await running;
      expect(await names(), isEmpty);
      expect(await db.select(db.localAttachments).get(), isEmpty);
    });

    test('a stored file that is gone comes again; rows of a voice message that are missing are made', () async {
      await message('m1', type: 'voice');
      await downloads.ensureFor(_peer);
      fileOf(await settled('m1')).deleteSync();
      await downloads.resume();
      expect(fileOf(await settled('m1')).readAsBytesSync(), real);
    });

    test('two messages that name the same file id have a file each', () async {
      await message('m1');
      await message('m2');
      await downloads.take('m1', metadata());
      await downloads.take('m2', metadata());
      await settled('m1');
      await settled('m2');
      await removeMessages(db, ['m2']);
      expect(fileOf(await row('m1')).existsSync(), isTrue);
    });

    test('metadata of any shape from a sender does no harm', () async {
      for (final bad in <Map<String, dynamic>>[
        {'fileId': 7},
        {'attachments': 'x', 'fileId': null},
        {'attachments': [1, null, {'fileId': []}]},
        {'fileId': _fileId, 'size': 'big', 'mimeType': 3, 'fileName': {}},
      ]) {
        await downloads.take('m1', bad);
      }
      expect((await settled('m1')).transferState, TransferState.failed);
    });
  });

  group('P-09: a removed message takes its file with it', () {
    late File kept;
    setUp(() async {
      await message('m1');
      await downloads.take('m1', metadata());
      kept = fileOf(await settled('m1'));
      expect(kept.existsSync(), isTrue);
    });
    Future<void> gone() async {
      expect(await db.messageDao.getMessageById('m1'), isNull);
      expect(await db.select(db.localAttachments).get(), isEmpty);
      expect(kept.existsSync(), isFalse);
    }

    MessageRepository repository() => MessageRepository(
        conversationId: _peer, messageDao: db.messageDao, attachmentDao: db.attachmentDao, myId: _me, recipientId: _peer);

    test('expired', () async {
      await (db.update(db.localMessages)..where((m) => m.id.equals('m1')))
          .write(const LocalMessagesCompanion(expiresIn: Value(1), expireStarted: Value(1)));
      await ExpiringMessageManager(messageDao: db.messageDao).initialize();
      await gone();
    });
    test('deleted by the user', () async {
      await repository().deleteMessageLocally('m1');
      await gone();
    });
    test('the chat cleared', () async {
      await repository().clearMessagesLocally();
      await gone();
    });
    test('the chat removed', () async {
      await removeConversation(db, _peer);
      await gone();
    });
  });

  test('the swap to the server id takes the attachment along', () async {
    await message('msg_1', from: _me);
    await old('msg_1', real);
    await db.messageDao.updateOutgoingStatus('msg_1', 'sent', serverMessageId: 'srv_1');
    expect((await row('srv_1')).id, 'att_msg_1_0');
  });

  group('files of builds up to 1031', () {
    test('the ciphertext stored as the file is opened in place, at any age, without the network', () async {
      wifi = false;
      await message('m1', ageDays: 400);
      await old('m1', sealed.encryptedData);
      expect(await downloads.checkOld(), isTrue);
      final a = await row('m1');
      expect(fileOf(a).readAsBytesSync(), real);
      expect(a.verified, AttachmentCheck.verified);
      expect(await names(), hasLength(1));
      expect(asked, 0);
    });

    test('younger than 31 days: compared with the server\'s copy, and replaced when it differs', () async {
      await message('m1', ageDays: 30);
      await message('m2', ageDays: 30);
      await old('m1', real, name: 'a.txt');
      await old('m2', forged, name: 'b.txt');
      expect(await downloads.checkOld(), isTrue);
      expect((await row('m1')).localPath, 'snowchat_attachments/a.txt');
      expect(fileOf(await row('m2')).readAsBytesSync(), real);
      expect([(await row('m1')).verified, (await row('m2')).verified], everyElement(AttachmentCheck.verified));
      expect(await names(), hasLength(2));
    });

    test('older, or gone from the server: cannot be checked, and stays', () async {
      await message('m1', ageDays: 32);
      await message('m2', ageDays: 3);
      await old('m1', real, name: 'a.txt');
      await old('m2', real, name: 'b.txt');
      answer = const FileNotOnServerException();
      expect(await downloads.checkOld(), isTrue);
      expect([(await row('m1')).verified, (await row('m2')).verified], everyElement(AttachmentCheck.unverifiable));
      expect(await names(), hasLength(2));
      expect(asked, 1);
    });

    test('no Wi-Fi, a server error or a wrong answer: later', () async {
      await message('m1', ageDays: 3);
      await old('m1', real);
      wifi = false;
      expect(await downloads.checkOld(), isFalse);
      wifi = true;
      answer = StateError('503');
      expect(await downloads.checkOld(), isFalse);
      answer = forged;
      expect(await downloads.checkOld(), isFalse);
      expect((await row('m1')).verified, AttachmentCheck.unchecked);
      expect(fileOf(await row('m1')).readAsBytesSync(), real);
    });

    test('only what others sent', () async {
      await message('m1', from: _me);
      await old('m1', real);
      expect(await downloads.checkOld(), isTrue);
      expect((await row('m1')).verified, AttachmentCheck.unchecked);
      expect(asked, 0);
    });
  });

  group('the sweep', () {
    test('goes over the files of the start only: used ones, a waiting send and new ones stay', () async {
      await message('m1');
      await downloads.take('m1', metadata());
      final used = fileOf(await settled('m1'));
      final waiting = await AttachmentStorage.store(Uint8List(1), 'w.jpg');
      final left = await AttachmentStorage.store(Uint8List(1), 'x.jpg');
      await db.directOutboxDao.put(DirectOutboxJobsCompanion.insert(
        messageId: 'msg_w',
        peer: _peer,
        kind: 'file',
        phase: DirectOutboxPhase.upload,
        payload: jsonEncode({'relativePath': waiting}),
        createdAtMs: _now,
      ));
      // A row whose message went without it (builds up to 1031), and the row of the waiting send.
      await old('gone', real, name: 'orphan.txt');
      await old('msg_w', real, name: 'w2.txt');
      final atStart = await names();
      final later = await AttachmentStorage.store(Uint8List(1), 'later.jpg');

      await downloads.maintain(atStart);
      expect((await names()).toSet(),
          {for (final f in [used.path, waiting, later, 'w2.txt']) f.split('/').last});
      expect(await db.attachmentDao.getForMessage('gone'), isEmpty);
      expect(File('${docs.path}/$left').existsSync(), isFalse);
    });

    test('waits for the check of old files; nothing goes when the database cannot be read', () async {
      await message('m1', ageDays: 3);
      await old('m1', real);
      await AttachmentStorage.store(Uint8List(1), 'x.jpg');
      wifi = false;
      await downloads.maintain(await names());
      expect(await names(), hasLength(2));

      wifi = true;
      await db.customStatement('ALTER TABLE direct_outbox RENAME TO away');
      await downloads.maintain(await names());
      expect(await names(), hasLength(2));
      await db.customStatement('ALTER TABLE away RENAME TO direct_outbox');
      await downloads.maintain(await names());
      expect(await names(), hasLength(1));
    });
  });
}
