/// @file        peer_names_test.dart
/// @description The names of design 2026-12-07-nickname-rename-notice-alias on a real database:
///              the rename line (onPeerRenamed) — only when a newer certificate names another
///              name than the one this device knew (the last certificate's, else a restored contact
///              row's), never for a first name or a renewal with the same name; the name this user
///              gives an account (setAlias) — shown before the certificate's by nameOf /
///              cachedName / warmUp, kept in the 1:1 title when a new certificate arrives, removed
///              by an empty name, refused (nothing changed) by the input rules; this account's own
///              certificate tells onOwnName the name the server keeps — after a fetch, and at
///              warmUp from the stored one. Also normalizePeerAlias.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-07
/// @lastUpdated 2026-12-07
///
/// @functions
///  - main(): the cases above
library;

import 'dart:typed_data';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pinenacl/ed25519.dart' as ed;
import 'package:snowchat/core/contacts/contact_store.dart';
import 'package:snowchat/core/contacts/name_cert_service.dart';
import 'package:snowchat/core/contacts/name_certificate.dart';
import 'package:snowchat/core/contacts/peer_alias.dart';
import 'package:snowchat/core/storage/database.dart';

import 'name_cert_support.dart';

const _alice = 'snow0123456789abcdef0123456789abcdef';
const _bob = 'snow1123456789abcdef0123456789abcdef';
const _me = 'snow2123456789abcdef0123456789abcdef';

void main() {
  setUpAll(() => driftRuntimeOptions.dontWarnAboutMultipleDatabases = true);

  group('normalizePeerAlias', () {
    String? stored(String raw) => switch (normalizePeerAlias(raw)) {
          PeerAliasName(:final alias) => alias,
          _ => null,
        };

    test('trimmed, every run of whitespace one space', () {
      expect(stored('  Uncle   Joe  '), 'Uncle Joe');
      expect(stored('Uncle\n\tJoe'), 'Uncle Joe');
      expect(stored('\u{C5C4}\u{B9C8}'), '\u{C5C4}\u{B9C8}'); // "Mom" in Hangul
    });

    test('empty after trimming: cleared', () {
      expect(normalizePeerAlias('   '), isA<PeerAliasCleared>());
      expect(normalizePeerAlias(''), isA<PeerAliasCleared>());
    });

    test('controls and bidirectional controls: refused', () {
      for (final bad in [
        'a\u{0000}b',
        'a\u{007F}b',
        'a\u{0085}b',
        'a\u{200E}b',
        'a\u{202E}b',
        'a\u{2067}b',
        'a\u{061C}b',
      ]) {
        final r = normalizePeerAlias(bad);
        expect(r, isA<PeerAliasRefused>(), reason: bad.runes.toList().toString());
        expect((r as PeerAliasRefused).reason, PeerAliasRefusal.notAllowed);
      }
    });

    test('at most 32 characters, counted as the user sees them', () {
      expect(stored('a' * 32), 'a' * 32);
      final r = normalizePeerAlias('a' * 33);
      expect((r as PeerAliasRefused).reason, PeerAliasRefusal.tooLong);
      // A family emoji (several code points joined by ZWJ) is one character.
      final family = '\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}';
      expect(stored(family * 32), family * 32);
    });
  });

  group('the service', () {
    final ed.SigningKey key = testServerKey();
    final pinned = [Uint8List.fromList(key.verifyKey.asTypedList)];
    final now = DateTime.utc(2026, 12, 7, 12).millisecondsSinceEpoch;

    late SnowDatabase db;
    late NameCertService service;
    late ContactStore store;
    late int clock;
    late String? ownName;
    late List<(String, String, String?)> renames;
    late List<String?> ownNames;
    late int aliasChanges;

    String cert(String snowId, String? name, int issuedAtMs) =>
        NameCertificate.parse(signNameCert(
                key: key, snowId: snowId, name: name, issuedAtMs: issuedAtMs))
            .base64;

    NameCertService make() => NameCertService(
          dao: db.contactDao,
          conversations: db.conversationDao,
          fetchOwn: () async => signNameCert(
              key: key, snowId: _me, name: ownName, issuedAtMs: clock),
          trustedKeys: pinned,
          mySnowId: () => _me,
          nowMs: () => clock,
        )
          ..onPeerRenamed = (peer, from, to) async {
            renames.add((peer, from, to));
          }
          ..onOwnName = (name) async {
            ownNames.add(name);
          }
          ..onAliasChanged = () => aliasChanges++;

    setUp(() async {
      db = SnowDatabase(NativeDatabase.memory());
      clock = now;
      ownName = 'me';
      renames = [];
      ownNames = [];
      aliasChanges = 0;
      service = make();
      store = ContactStore(
        dao: db.contactDao,
        send: (_, _) async {},
        vouch: (_, _) async {},
        nowMs: () => clock,
      );
      await db.conversationDao.findOrCreate(
          id: _alice, type: 'direct', participantIds: [_me, _alice], title: _alice);
    });
    tearDown(() => db.close());

    test('the rename line: only a newer certificate with another name than '
        'the one known — not the first name, not a renewal', () async {
      expect(await service.receive(_alice, cert(_alice, 'Alice', now - 30)), isTrue);
      expect(renames, isEmpty, reason: 'a first name is not a rename');
      expect(await service.receive(_alice, cert(_alice, 'Alice', now - 20)), isTrue);
      expect(renames, isEmpty, reason: 'a renewal with the same name');
      expect(await service.receive(_alice, cert(_alice, 'Alicia', now - 10)), isTrue);
      expect(renames, [(_alice, 'Alice', 'Alicia')]);
      expect((await db.conversationDao.getConversation(_alice))!.title, 'Alicia');
      // The name removed.
      expect(await service.receive(_alice, cert(_alice, null, now)), isTrue);
      expect(renames.last, (_alice, 'Alicia', null));
      // An older certificate changes nothing and writes no line.
      expect(await service.receive(_alice, cert(_alice, 'Old', now - 40)), isFalse);
      expect(renames, hasLength(2));
    });

    test('a contact row restored with a name (no certificate yet): the first '
        'certificate with another name is a rename', () async {
      await store.request(_bob, nickname: 'Bob');
      expect(await service.receive(_bob, cert(_bob, 'Robert', now)), isTrue);
      expect(renames, [(_bob, 'Bob', 'Robert')]);
    });

    test('the name this user gives: shown first, kept in the title when a new '
        'certificate arrives, removed by an empty name', () async {
      await store.request(_alice);
      await service.receive(_alice, cert(_alice, 'Alice', now - 10));

      expect(await service.setAlias(_alice, '  Mom  '), isA<PeerAliasName>());
      expect(aliasChanges, 1);
      expect(await service.nameOf(_alice), 'Mom');
      expect(service.cachedName(_alice), 'Mom');
      expect(service.cachedAlias(_alice), 'Mom');
      expect(await service.certifiedNameOf(_alice), 'Alice');
      expect((await db.conversationDao.getConversation(_alice))!.title, 'Mom');
      final entry = (await store.entry(_alice))!;
      expect(entry.alias, 'Mom');
      expect(entry.nickname, 'Alice');
      expect(entry.shownName, 'Mom');

      // The account renames itself: the line, but the title stays the alias.
      await service.receive(_alice, cert(_alice, 'Alicia', now));
      expect(renames.single, (_alice, 'Alice', 'Alicia'));
      expect((await db.conversationDao.getConversation(_alice))!.title, 'Mom');
      expect(await service.certifiedNameOf(_alice), 'Alicia');

      // A new start reads it back.
      final again = make();
      await again.warmUp();
      expect(again.cachedName(_alice), 'Mom');
      expect(again.cachedAlias(_alice), 'Mom');

      // Removed: the account's own name again.
      expect(await service.setAlias(_alice, '   '), isA<PeerAliasCleared>());
      expect(await service.nameOf(_alice), 'Alicia');
      expect(service.cachedAlias(_alice), isNull);
      expect((await db.conversationDao.getConversation(_alice))!.title, 'Alicia');
    });

    test('a name the input rules refuse changes nothing', () async {
      await service.setAlias(_alice, 'Mom');
      final r = await service.setAlias(_alice, 'Mom\u{202E}');
      expect(r, isA<PeerAliasRefused>());
      expect(await service.aliasOf(_alice), 'Mom');
      expect(aliasChanges, 1);
    });

    test('an account with no name and no alias: the title falls back to the '
        'snowId when the alias goes', () async {
      await service.setAlias(_alice, 'Someone');
      expect((await db.conversationDao.getConversation(_alice))!.title, 'Someone');
      await service.setAlias(_alice, '');
      expect(await service.nameOf(_alice), isNull);
      expect(service.cachedName(_alice), isNull);
      expect((await db.conversationDao.getConversation(_alice))!.title, _alice);
    });

    test("this account's own certificate tells the name the server keeps — "
        'after a fetch, and at warmUp from the stored one', () async {
      ownName = 'android te';
      expect(await service.certToAttach(_alice), isNotNull);
      expect(ownNames, ['android te']);

      final again = make();
      await again.warmUp();
      expect(ownNames, ['android te', 'android te']);
    });
  });
}
