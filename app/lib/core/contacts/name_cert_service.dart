/// @file        name_cert_service.dart
/// @description Names from name certificates (design 2026-11-22-friend-graph-off-server §5.6,
///              contract §12.3, §12.4). Sending: this account's own certificate is fetched from
///              the server (POST /users/name-cert, renewed when older than seven days) and
///              attached to the first message to a peer, to every contact_added, and to the next
///              message after the certificate became newer than the last one announced to that
///              peer. Receiving: a certificate in a sealed message is checked offline against the
///              pinned server keys and, when newer than the stored one, renames the peer — its
///              contact row, its 1:1 conversation title. Nothing asks the server who a sender is.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-11-22
/// @lastUpdated 2026-12-07 (design 2026-12-07-nickname-rename-notice-alias: the name this user gives an
///              account (PeerAliases — setAlias() / aliasOf()) comes before the certificate's in
///              nameOf / cachedName / warmUp / resolveName and in the 1:1 title; certifiedNameOf() is the
///              account's own; a newer certificate whose name differs from the one this device knew
///              calls onPeerRenamed (the rename line), never for a first name or a renewal; this
///              account's own certificate — fetched, or the stored one at warmUp — tells onOwnName the
///              name the server keeps, so the device shows what others see). Earlier 2026-11-22 (review fixes: the own certificate is renewed by this device's own clock —
///              seven days after it was fetched here, not after the server's issue time — and checked
///              for signature and subject only (a phone whose clock is off still sends it); a fetch
///              that failed is not tried again before a growing wait (30 s doubling to an hour), so
///              a server that refuses (429) or cannot be reached is not asked on every send;
///              invalidateOwn() — the account was renamed: the next send fetches a new certificate
///              and carries it to every peer; forgetAnnounced() — a peer started a new session and
///              may have lost this account's name). Earlier 2026-11-22 (the own certificate is stored with a write of its two columns only —
///              ContactDao.patchSyncState — so it never puts back a sync state column the contact
///              backup changed meanwhile, e.g. the restore's)
///
/// @functions
///  - NameCertService.ownCertificate(): this account's certificate (cached, renewed 7 days after it
///    was fetched; a failed fetch waits before the next)
///  - NameCertService.invalidateOwn(): the account was renamed — the cached certificate goes
///  - NameCertService.forgetAnnounced(): a peer may have lost this account's name — sent again
///  - NameCertService.certToAttach(): the certificate to put in the next message to a peer, or null
///  - NameCertService.markAnnounced(): the server took a message carrying the certificate
///  - NameCertService.receive(): a certificate a peer sent — verified, newer only; a changed name
///    calls onPeerRenamed
///  - NameCertService.nameOf(): the name this device shows for a peer (alias → contact →
///    certificate)
///  - NameCertService.certifiedNameOf(): the peer's own name (contact → certificate), no alias
///  - NameCertService.aliasOf() / setAlias() / cachedAlias(): the name this user gives a peer on this
///    device
///  - NameCertService.onPeerRenamed / onOwnName / onAliasChanged / onNameChanged: what the app
///    does with a change
///  - NameCertService.warmUp() / cachedName(): the known names in memory, for a synchronous read
///    (an incoming call must be named before its signaling event returns)
///  - NameCertService.resolveName(): nameOf, else the 1:1 conversation's title (the name order of §5.6
///    for a 1:1 peer — never a server lookup)
///
/// Notes:
///  - A peer's name is the server's word, as before (§6) — what changes is that the server
///    does not see who asks.
///  - Never throws for what the server or a peer can cause; nothing of a certificate is logged.
library;


import 'package:drift/drift.dart' show Value;
import 'package:flutter/foundation.dart';

import '../storage/daos/contact_dao.dart';
import '../storage/daos/conversation_dao.dart';
import '../storage/database.dart';
import 'contact_backup.dart' show drawContactWritePeriodMs;
import 'name_certificate.dart';
import 'peer_alias.dart';

/// The eventType of the local system line a peer's rename writes in its 1:1
/// room (metadata: from, to — to is null when the name was removed).
const String peerRenamedEventType = 'peer_renamed';

class NameCertService {
  final ContactDao _dao;
  final ConversationDao _conversations;
  final Future<Uint8List> Function() _fetchOwn;
  final List<Uint8List>? _trustedKeys;
  final String Function() _me;
  final int Function() _nowMs;

  /// [fetchOwn] asks the server for this account's certificate
  /// (POST /users/name-cert); [trustedKeys] are the Sealed Sender server keys
  /// pinned in the build (null: no certificate is ever believed); [mySnowId]
  /// is this account.
  NameCertService({
    required ContactDao dao,
    required ConversationDao conversations,
    required Future<Uint8List> Function() fetchOwn,
    required List<Uint8List>? trustedKeys,
    required String Function() mySnowId,
    int Function()? nowMs,
  })  : _dao = dao,
        _conversations = conversations,
        _fetchOwn = fetchOwn,
        _trustedKeys = trustedKeys,
        _me = mySnowId,
        _nowMs = nowMs ?? (() => DateTime.now().millisecondsSinceEpoch);

  Future<NameCertificate?>? _fetching;

  /// Bumped by [invalidateOwn]: a fetch that started before it does not
  /// store what it got (the name it carries may be the old one).
  int _generation = 0;

  /// Failed fetches in a row, and when the next fetch may go (local clock).
  int _failures = 0;
  int _retryAtMs = 0;

  /// The first wait after a failed fetch; doubled per failure up to
  /// [fetchBackoffMax].
  static const Duration fetchBackoffBase = Duration(seconds: 30);
  static const Duration fetchBackoffMax = Duration(hours: 1);

  /// The names known on this device (contact rows first, then
  /// certificates), by account — [cachedName]. Filled by [warmUp] and kept
  /// in step by [receive] and [nameOf].
  final Map<String, String> _cache = {};

  /// The names this user gives accounts, by account — [cachedAlias]. Filled
  /// by [warmUp], kept in step by [setAlias].
  final Map<String, String> _aliases = {};

  /// Called when a peer's name changed on this device (the conversation
  /// list and the contact list re-read it).
  void Function(String peer)? onNameChanged;

  /// A newer certificate of [peer] names [to] (null: no name any more)
  /// where this device knew it as [from] (not empty) — the rename line.
  /// Awaited before receive() returns, so the line comes before the message
  /// that carried the certificate. Not called for a first name or for a
  /// renewal with the same name.
  Future<void> Function(String peer, String from, String? to)? onPeerRenamed;

  /// This account's own certificate (signature checked) names [name] (null:
  /// no name) — what the server keeps and others see. Called after each
  /// fetch and once by [warmUp] with the stored certificate.
  Future<void> Function(String? name)? onOwnName;

  /// The user changed the name they give an account (the contact backup is
  /// written soon).
  void Function()? onAliasChanged;

  /// This account's certificate: the cached one while it was fetched less
  /// than [nameCertRefreshAfter] ago (this device's clock — the server's
  /// issue time is not compared with it), else a new one from the server.
  /// When the server cannot give one (or a failed fetch is still waited
  /// out), the cached one while it was fetched less than [nameCertMaxAge]
  /// ago — a receiver may still take it; otherwise null. Concurrent calls
  /// share one fetch.
  Future<NameCertificate?> ownCertificate() async {
    final state = await _dao.syncState();
    final cached = _parse(state?.ownNameCert);
    final fetchedAt = state?.ownNameCertAtMs;
    final now = _nowMs();
    // A fetch time ahead of the clock (the clock was set back) says
    // nothing about the age: renewed, and kept meanwhile.
    final age = (cached == null || fetchedAt == null) ? null : now - fetchedAt;
    if (age != null && age >= 0 && age < nameCertRefreshAfter.inMilliseconds) {
      return cached;
    }
    if (now >= _retryAtMs) {
      final fresh = await (_fetching ??=
          _fetchAndStore().whenComplete(() => _fetching = null));
      if (fresh != null) return fresh;
    }
    if (age != null && age < nameCertMaxAge.inMilliseconds) return cached;
    return null;
  }

  static NameCertificate? _parse(Uint8List? bytes) {
    if (bytes == null) return null;
    try {
      return NameCertificate.parse(bytes);
    } on FormatException {
      return null;
    }
  }

  Future<NameCertificate?> _fetchAndStore() async {
    final keys = _trustedKeys;
    if (keys == null) return null;
    final generation = _generation;
    try {
      final cert = NameCertificate.parse(await _fetchOwn());
      // The server's certificate must be signed by a pinned key and name
      // this account — else it is not carried at all. Its age is not
      // judged by this device's clock (the receivers judge it by theirs).
      cert.verifyOrigin(trustedKeys: keys, expectedSnowId: _me());
      if (generation != _generation) return null; // renamed meanwhile
      await _dao.ensureSyncState(
        periodMs: drawContactWritePeriodMs(),
        nowMs: _nowMs(),
      );
      // Only these two columns: the backup writes the same row on its own
      // queue (a whole-row write here could undo its restore).
      await _dao.patchSyncState(ContactSyncStatesCompanion(
        ownNameCert: Value(cert.bytes),
        ownNameCertAtMs: Value(_nowMs()),
      ));
      _failures = 0;
      _retryAtMs = 0;
      await _tellOwnName(cert.name);
      return cert;
    } catch (e) {
      _failures++;
      final shift = _failures - 1 > 16 ? 16 : _failures - 1;
      var wait = fetchBackoffBase.inMilliseconds * (1 << shift);
      if (wait > fetchBackoffMax.inMilliseconds) {
        wait = fetchBackoffMax.inMilliseconds;
      }
      _retryAtMs = _nowMs() + wait;
      debugPrint('[NameCert] own certificate not renewed: ${e.runtimeType}');
      return null;
    }
  }

  Future<void> _tellOwnName(String? name) async {
    try {
      await onOwnName?.call(name);
    } catch (e) {
      debugPrint('[NameCert] own name not applied: ${e.runtimeType}');
    }
  }

  /// This account's name changed on the server (a profile update it took):
  /// the cached certificate names the old one. It goes; the next send
  /// fetches a new one at once (no waiting out an earlier failure), and —
  /// newer than what each peer was sent — it goes to every peer with the
  /// next message. Never throws.
  Future<void> invalidateOwn() async {
    _generation++;
    _fetching = null;
    _failures = 0;
    _retryAtMs = 0;
    try {
      await _dao.patchSyncState(const ContactSyncStatesCompanion(
        ownNameCert: Value(null),
        ownNameCertAtMs: Value(null),
      ));
    } catch (e) {
      debugPrint('[NameCert] own certificate not dropped: ${e.runtimeType}');
    }
  }

  /// [peer] started a new session with this device (it reinstalled, or
  /// reset the session): it may have lost the name it had for this account.
  /// The next message to it carries the certificate again. Never throws.
  Future<void> forgetAnnounced(String peer) async {
    try {
      await _dao.transaction(() async {
        final row = await _dao.peerName(peer);
        if (row == null || row.announcedIssuedAtMs == null) return;
        await _dao.putPeerName(PeerNameRow(
          peer: peer,
          name: row.name,
          issuedAtMs: row.issuedAtMs,
          announcedIssuedAtMs: null,
        ));
      });
    } catch (e) {
      debugPrint('[NameCert] announced name not reset: ${e.runtimeType}');
    }
  }

  /// The certificate to put in the next message to [peer]: this
  /// account's certificate when the peer was never sent one, or was sent an
  /// older one; null otherwise (or when there is none). [always] (a
  /// contact_added) returns it whenever there is one.
  Future<NameCertificate?> certToAttach(String peer, {bool always = false}) async {
    final own = await ownCertificate();
    if (own == null) return null;
    if (always) return own;
    final announced = (await _dao.peerName(peer))?.announcedIssuedAtMs;
    if (announced != null && announced >= own.issuedAtMs) return null;
    return own;
  }

  /// The server took a message to [peer] carrying the certificate issued at
  /// [issuedAtMs]. The announced time only moves forward.
  Future<void> markAnnounced(String peer, int issuedAtMs) =>
      _dao.transaction(() async {
        final row = await _dao.peerName(peer);
        final current = row?.announcedIssuedAtMs;
        if (current != null && current >= issuedAtMs) return;
        await _dao.putPeerName(PeerNameRow(
          peer: peer,
          name: row?.name,
          issuedAtMs: row?.issuedAtMs,
          announcedIssuedAtMs: issuedAtMs,
        ));
      });

  /// A certificate ([encoded], base64) that [sender] — the authenticated
  /// sender of a sealed message — carried. Believed only when a pinned key
  /// signed it, it names [sender], it is within its age window, and it is
  /// newer than the one stored for [sender]; then the peer's contact row and
  /// 1:1 conversation title take the name. Returns whether the name changed
  /// (or was learned). Never throws.
  Future<bool> receive(String sender, Object? encoded) async {
    final keys = _trustedKeys;
    final cert = NameCertificate.tryParseBase64(encoded);
    if (keys == null || cert == null) return false;
    try {
      cert.verify(trustedKeys: keys, expectedSnowId: sender, nowMs: _nowMs());
    } on NameCertException catch (e) {
      debugPrint('[NameCert] certificate refused (${e.reason.name})');
      return false;
    }
    final (changed, previous) = await _dao.transaction(() async {
      final row = await _dao.peerName(sender);
      final stored = row?.issuedAtMs;
      if (stored != null && stored >= cert.issuedAtMs) return (false, null);
      final contact = await _dao.row(sender);
      // The name this device knew: the last certificate's, else the contact
      // row's (a restored row has a name but no certificate yet).
      final previous = stored != null ? row?.name : contact?.nickname;
      await _dao.putPeerName(PeerNameRow(
        peer: sender,
        name: cert.name,
        issuedAtMs: cert.issuedAtMs,
        announcedIssuedAtMs: row?.announcedIssuedAtMs,
      ));
      if (contact != null) {
        await _dao.putRow(contact.copyWith(
          nickname: Value(cert.name),
          nameIssuedAtMs: Value(cert.issuedAtMs),
          updatedAtMs: _nowMs(),
        ));
      }
      return (true, previous);
    });
    if (!changed) return false;
    // The 1:1 room shows the name this device shows (an alias stays).
    final shown = await nameOf(sender);
    if (shown != null && shown.isNotEmpty) {
      try {
        // A 1:1 room is keyed by the peer's snowId.
        if (await _conversations.getConversation(sender) != null) {
          await _conversations.updateTitle(sender, shown);
        }
      } catch (e) {
        debugPrint('[NameCert] conversation title not updated: ${e.runtimeType}');
      }
    }
    final from = previous?.trim() ?? '';
    final to = cert.name?.trim() ?? '';
    if (from.isNotEmpty && from != to) {
      try {
        await onPeerRenamed?.call(sender, from, to.isEmpty ? null : to);
      } catch (e) {
        debugPrint('[NameCert] rename line not written: ${e.runtimeType}');
      }
    }
    onNameChanged?.call(sender);
    return true;
  }

  /// The name this device shows for [peer]: the one this user gives it
  /// ([aliasOf]), else [certifiedNameOf]; null when none.
  Future<String?> nameOf(String peer) async {
    final alias = await _dao.aliasOf(peer);
    final name = (alias != null && alias.isNotEmpty)
        ? alias
        : await certifiedNameOf(peer);
    if (name != null) {
      _cache[peer] = name;
    } else {
      _cache.remove(peer);
    }
    return name;
  }

  /// The peer's own name, whatever this user calls it: its contact row's,
  /// else the newest certificate's; null when none.
  Future<String?> certifiedNameOf(String peer) async {
    final fromContact = (await _dao.row(peer))?.nickname;
    if (fromContact != null && fromContact.isNotEmpty) return fromContact;
    final fromCert = (await _dao.peerName(peer))?.name;
    return (fromCert != null && fromCert.isNotEmpty) ? fromCert : null;
  }

  /// The name this user gives [peer] on this device, or null.
  Future<String?> aliasOf(String peer) => _dao.aliasOf(peer);

  /// Give [peer] the name [raw] on this device (normalizePeerAlias); a name
  /// that is empty after trimming removes it. A refusal changes nothing.
  /// Otherwise the 1:1 room's title becomes the name shown now, and the
  /// lists re-read it (onNameChanged); the contact backup is written soon
  /// (onAliasChanged). Returns the outcome.
  Future<PeerAliasInput> setAlias(String peer, String raw) async {
    final input = normalizePeerAlias(raw);
    switch (input) {
      case PeerAliasRefused():
        return input;
      case PeerAliasCleared():
        await _dao.deleteAlias(peer);
        _aliases.remove(peer);
      case PeerAliasName(:final alias):
        await _dao.putAlias(peer, alias, _nowMs());
        _aliases[peer] = alias;
    }
    final shown = await nameOf(peer);
    if (await _conversations.getConversation(peer) != null) {
      // No name at all: the snowId stands in, as for a room nobody named.
      await _conversations.updateTitle(peer, shown ?? peer);
    }
    onNameChanged?.call(peer);
    onAliasChanged?.call();
    return input;
  }

  /// Read every known name into memory (certificates first, contact rows
  /// over them, the names this user gives over both — the order of
  /// [nameOf]), and tell [onOwnName] the name of this account's stored
  /// certificate. Never throws.
  Future<void> warmUp() async {
    try {
      for (final row in await _dao.allPeerNames()) {
        final name = row.name;
        if (name != null && name.isNotEmpty) _cache[row.peer] = name;
      }
      for (final row in await _dao.allRows()) {
        final name = row.nickname;
        if (name != null && name.isNotEmpty) _cache[row.snowId] = name;
      }
      for (final row in await _dao.allAliases()) {
        if (row.alias.isNotEmpty) {
          _cache[row.peer] = row.alias;
          _aliases[row.peer] = row.alias;
        }
      }
    } catch (e) {
      debugPrint('[NameCert] names not read: ${e.runtimeType}');
    }
    await _tellStoredOwnName();
  }

  /// The name in this account's stored certificate, when its signature and
  /// subject check out (no clock: the device may be off).
  Future<void> _tellStoredOwnName() async {
    final keys = _trustedKeys;
    if (keys == null || onOwnName == null) return;
    try {
      final cert = _parse((await _dao.syncState())?.ownNameCert);
      if (cert == null) return;
      cert.verifyOrigin(trustedKeys: keys, expectedSnowId: _me());
      await _tellOwnName(cert.name);
    } catch (e) {
      debugPrint('[NameCert] stored own certificate not read: ${e.runtimeType}');
    }
  }

  /// The name of [peer] as last read on this device ([warmUp], [nameOf],
  /// [receive]), or null. Synchronous.
  String? cachedName(String peer) => _cache[peer];

  /// The name this user gives [peer], as last read on this device ([warmUp],
  /// [setAlias]), or null. Synchronous.
  String? cachedAlias(String peer) => _aliases[peer];

  /// The name of [peer] for display: [nameOf], else its 1:1 conversation's
  /// title when that is not the snowId itself; null when none (the caller
  /// shows the short snowId). Never asks the server.
  Future<String?> resolveName(String peer) async {
    final known = await nameOf(peer);
    if (known != null) return known;
    final title = (await _conversations.getConversation(peer))?.title;
    if (title != null && title.isNotEmpty && title != peer) return title;
    return null;
  }
}
