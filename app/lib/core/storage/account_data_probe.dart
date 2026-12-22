/// @file        account_data_probe.dart
/// @description Whether this phone holds an account's data worth a warning before it is erased (design
///              Documentation/TO-DO/2026-12-19-account-switch-isolation-design.md §4.2) — judged by content, not by
///              files or keys every install has: a row in a table that is the account's data (AccountDataTables),
///              a peer's verification record or a chat removed on this phone in secure storage, or a file in the
///              attachments folder. Anything that cannot be read counts as data (unknown = there is some).
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-20
/// @lastUpdated 2026-12-22 (signal_state is sorted by the kind of its records: prekeys are on every install, a session is
///              evidence; signal_sessions is empty since v29). Earlier 2026-12-20
///
/// @functions
///  - AccountDataTables.evidence / support: every drift table of SnowDatabase, sorted (a test checks all are)
///  - AccountDataTables.signalStateEvidence: the kinds of signal_state records that are the account's data
///  - AccountDataProbe.hasAccountData(): the answer (attachments first, then secure storage, then the database)
///
/// Notes:
///  - The attachments folder is looked at before the database is touched: opening a database whose key is
///    gone purges that folder (encrypted_database.dart), which would hide the evidence.
///  - The support tables hold this device's own keys, caches and protocol state: they exist for any account,
///    also a fresh one with no chat, and say nothing a warning would protect.
///  - Nothing is logged but the outcome.
library;

import 'dart:io';

import 'package:drift/drift.dart' show Variable;
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../crypto/signal_state_store.dart' show StateKind;
import 'database.dart';
import 'local_file_protection.dart';
import 'secure_storage.dart';
import 'secure_storage_keys.dart';

/// Every table of [SnowDatabase] by its SQL name, in one of two sets.
abstract final class AccountDataTables {
  /// The account's data: a row here means chats, contacts, settings or
  /// history the user could lose.
  static const Set<String> evidence = {
    'local_messages',
    'conversations',
    'local_attachments',
    'direct_outbox', // messages not sent yet
    'contact_list',
    'peer_names', // names learned from peers' name certificates
    'peer_aliases',
    'blocked_accounts',
    'identity_verifications',
    'org_peer_proofs', // peers an organisation confirmed
    'gv2_groups',
    'gv2_members',
    'gv2_pending',
    'gv2_inbox', // group messages not opened yet
    'gv2_outbox', // group messages not sent yet
    'gv2_links',
    'gv2_join_requests',
    'gv2_hidden_listings', // the user's choice
  };

  /// This device's own keys, caches and protocol state — present for any
  /// account, even one with no chat.
  static const Set<String> support = {
    'signal_state', // its own rule: signalStateEvidence
    'signal_sessions', // empty since v29
    'signal_pre_keys', // empty since v29
    'gv2_server_keys',
    'gv2_auth_credentials',
    'gv2_endorsements',
    'gv2_seen',
    'gv2_heads',
    'gv2_sender_keys',
    'gv2_key_deliveries',
    'gv2_message_ids',
    'gv2_backup_state',
    'gv2_removed_accounts',
    'gv2_listings',
    'contact_sync_state',
    'sealed_consumed',
  };

  /// Records of signal_state that exist only because the account talked to
  /// someone; its prekeys and meta records are on every install.
  static const Set<String> signalStateEvidence = {
    StateKind.session,
    StateKind.archive,
    StateKind.base,
    StateKind.remote,
    StateKind.opened,
  };
}

class AccountDataProbe {
  AccountDataProbe({
    required SecureStorageService storage,
    required Future<SnowDatabase> Function() database,
    Future<Directory> Function()? documentsDirectory,
  })  : _storage = storage,
        _database = database,
        _documentsDirectory = documentsDirectory ?? getApplicationDocumentsDirectory;

  final SecureStorageService _storage;
  final Future<SnowDatabase> Function() _database;
  final Future<Directory> Function() _documentsDirectory;

  /// Whether the phone holds account data (§4.2). Never throws: what cannot
  /// be read counts as data.
  Future<bool> hasAccountData() async {
    final bool found = await _attachments() || await _secureStorage() || await _databaseRows();
    debugPrint('[AccountDataProbe] account data: $found');
    return found;
  }

  Future<bool> _attachments() async {
    try {
      final docs = await _documentsDirectory();
      final dir = Directory(p.join(docs.path, AttachmentStorage.directoryName));
      return dir.existsSync() && dir.listSync(followLinks: false).isNotEmpty;
    } catch (e) {
      debugPrint('[AccountDataProbe] attachments unreadable (${e.runtimeType})');
      return true;
    }
  }

  Future<bool> _secureStorage() async {
    try {
      final keys = (await _storage.readAll()).keys;
      return keys.any((k) =>
          SecureStorageKeys.accountDataEvidenceKeys.contains(k) ||
          SecureStorageKeys.accountDataEvidencePrefixes.any(k.startsWith));
    } catch (e) {
      debugPrint('[AccountDataProbe] secure storage unreadable (${e.runtimeType})');
      return true;
    }
  }

  Future<bool> _databaseRows() async {
    try {
      final db = await _database();
      final names = {for (final t in db.allTables) t.actualTableName};
      for (final name in AccountDataTables.evidence) {
        // A table this schema does not have is a classification error: count
        // it as data rather than skip it.
        if (!names.contains(name)) return true;
        final rows = await db
            .customSelect('SELECT 1 FROM "$name" LIMIT ?', variables: [Variable.withInt(1)])
            .get();
        if (rows.isNotEmpty) return true;
      }
      final talked = await (db.select(db.signalState)
            ..where((t) => t.kind.isIn(AccountDataTables.signalStateEvidence))
            ..limit(1))
          .get();
      return talked.isNotEmpty;
    } catch (e) {
      debugPrint('[AccountDataProbe] database unreadable (${e.runtimeType})');
      return true;
    }
  }
}
