/// @file        gv2_roster_scale_bench.dart
/// @description P5.5 offline measurements (design 2026-12-08-enterprise-admin-hidden-communities §3.1, §9, §10):
///              what a roster group of N members costs one device in CPU time and bytes, with the REAL app code
///              and no server — zkgroup member ciphertexts, member payload v2 with a name certificate and an
///              organisation proof, the checks of all three, the change log that creates the group and invites
///              N - 1 accounts in changes of gv2MaxChangeActions followed by N - 1 ACCEPTs (built, then replayed
///              through the client state machine and through Gv2Transport.log), and the snapshot a joiner
///              downloads (parsed by Gv2Transport.snapshot). The tests are defined here and registered by
///              test/benchmark/gv2_roster_scale_bench_test.dart (host, SNOWCHAT_BENCH=1) and
///              integration_test/gv2_roster_scale_bench_test.dart (an EMPTY measurement device only).
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-08
/// @lastUpdated 2026-12-08
///
/// @functions
///  - defineGv2RosterScaleBench(enabled, where): one test per N (256, 1,024); prints a table (N, operation,
///    total ms, items, per item µs, bytes).
///  - _bench(n): builds the synthetic group of n members and measures (a) to (e).
///  - _Account: a deterministic synthetic account (keys, account id, snowId) and its member key in the group.
///  - _Row / _printTable(): the measurements and the table printer.
///  - _medianMs() / _medianMsAsync(): median wall time of [_runs] runs.
///  - _Loopback: a 127.0.0.1 HTTP server that answers /gv2/log and /gv2/snapshot with the server's JSON shapes
///    (server/src/services/GroupV2Service.ts log() / snapshot()), so the real Gv2Transport parses them.
///  - _logPages(): splits the log as the server does (LOG_PAGE_MAX entries, LOG_PAGE_BYTES of entry bytes).
///  - _snapshotJson() / _snapshotRawBytes(): the server's snapshot answer for a state, and its raw field bytes.
///
/// Notes:
///  - Run: cd app && SNOWCHAT_BENCH=1 flutter test test/benchmark/gv2_roster_scale_bench_test.dart
///  - flutter test runs the Dart code on the host VM in JIT mode; zkgroup is the native Rust library. A phone (AOT,
///    slower cores) is measured separately — an integration_test wrapper can run this same code on a device.
///  - Inputs are deterministic (seeds are SHA-256 of labels). Sealed payloads take fresh random nonces as in the
///    app, so their bytes differ between runs but never their sizes.
///  - The server's keys (log head key, Sealed Sender name-certificate key) and the organisation key are stand-ins
///    made from labels; the code that signs and checks with them is the app's own.
///  - The server-side page limits are copied here as constants (the app does not define them): LOG_PAGE_MAX = 200
///    entries and LOG_PAGE_BYTES = 1,000,000 bytes per page (server/src/services/GroupV2Service.ts:79,81).
///  - Nothing here reaches beyond 127.0.0.1: no database, no device, no key material printed.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as hash;
import 'package:flutter/foundation.dart' show debugPrintSynchronously;
import 'package:flutter_test/flutter_test.dart';
import 'package:pinenacl/ed25519.dart' as ed;
import 'package:snowchat/core/contacts/name_certificate.dart';
import 'package:snowchat/core/crypto/key_derivation.dart';
import 'package:snowchat/core/group_v2/gv2_codec.dart';
import 'package:snowchat/core/group_v2/gv2_keys.dart';
import 'package:snowchat/core/group_v2/gv2_payloads_v2.dart';
import 'package:snowchat/core/group_v2/gv2_state_machine.dart';
import 'package:snowchat/core/group_v2/gv2_sync.dart' show gv2VerifyHead;
import 'package:snowchat/core/group_v2/gv2_transport.dart';
import 'package:snowchat/core/org/org_formats.dart';
import 'package:snowchat_zkgroup/snowchat_zkgroup.dart';

/// Group sizes measured: this build's limit and the roster target (design §3.1).
const List<int> _sizes = [256, 1024];

/// Runs per measurement whose median is reported (where a run is cheap enough to repeat).
const int _runs = 3;

/// Server page limits (server/src/services/GroupV2Service.ts:79 and :81).
const int _logPageMax = 200;
const int _logPageBytes = 1000000;

/// Fixed time of the synthetic payloads: 2026-12-08T00:00:00Z (Unix ms).
const int _issuedAtMs = 1796688000000;

/// The name certificate was issued one day before the member certificate; it is checked one hour after it.
const int _nameCertIssuedAtMs = _issuedAtMs - 24 * 60 * 60 * 1000;
const int _checkAtMs = _issuedAtMs + 60 * 60 * 1000;

/// The organisation invite (QR) expires 14 days after it is made.
const int _orgInviteExpiresAtMs = _issuedAtMs + 14 * 24 * 60 * 60 * 1000;


Uint8List _sha(String label) => Uint8List.fromList(hash.sha256.convert(utf8.encode(label)).bytes);

Uint8List _sign(ed.SigningKey key, Uint8List message) =>
    Uint8List.fromList(key.sign(message).signature.asTypedList);

Uint8List _pub(ed.SigningKey key) => Uint8List.fromList(key.verifyKey.asTypedList);

Uint8List _u16(int v) => (ByteData(2)..setUint16(0, v, Endian.big)).buffer.asUint8List();

Uint8List _u64(int v) => (ByteData(8)..setUint64(0, v, Endian.big)).buffer.asUint8List();

bool _sameBytes(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

/// One synthetic account and its per-group member key.
class _Account {
  final int index;
  final ed.SigningKey accountKey;
  final Uint8List accountPub;
  final Uint8List accountId;
  final String snowId;
  final Gv2SigningKey memberKey;

  _Account._(this.index, this.accountKey, this.accountPub, this.memberKey)
      : accountId = Uint8List.fromList(accountPub.sublist(0, 16)),
        snowId = KeyDerivation.deriveSnowChatId(accountPub);

  factory _Account(int index, Uint8List groupId) {
    final seed = _sha('p55 bench — account $index');
    final key = ed.SigningKey(seed: seed);
    return _Account._(index, key, _pub(key), Gv2SigningKey.fromSeed(gv2DeriveMemberSeed(seed, groupId)));
  }
}

/// One line of the table.
class _Row {
  final int n;
  final String operation;
  final double totalMs;
  final int items;
  final int? bytes;
  final String note;

  const _Row(this.n, this.operation, this.totalMs, this.items, {this.bytes, this.note = ''});

  double get perItemUs => items == 0 ? 0 : totalMs * 1000 / items;
}

double _median(List<double> values) {
  final sorted = [...values]..sort();
  return sorted[sorted.length ~/ 2];
}

double _elapsedMs(Stopwatch w) => w.elapsedMicroseconds / 1000;

/// Median wall time (ms) of [runs] runs of [body].
double _medianMs(void Function() body, {int runs = _runs}) {
  final times = <double>[];
  for (var r = 0; r < runs; r++) {
    final w = Stopwatch()..start();
    body();
    times.add(_elapsedMs(w));
  }
  return _median(times);
}

Future<double> _medianMsAsync(Future<void> Function() body, {int runs = _runs}) async {
  final times = <double>[];
  for (var r = 0; r < runs; r++) {
    final w = Stopwatch()..start();
    await body();
    times.add(_elapsedMs(w));
  }
  return _median(times);
}

String _pad(String s, int width, {bool right = false}) =>
    s.length >= width ? s : (right ? s.padLeft(width) : s.padRight(width));

void _printTable(String title, List<_Row> rows) {
  String line(String n, String op, String total, String items, String per, String bytes, String note) =>
      '${_pad(n, 5)} | ${_pad(op, 62)} | ${_pad(total, 10, right: true)} | ${_pad(items, 6, right: true)} | '
      '${_pad(per, 11, right: true)} | ${_pad(bytes, 11, right: true)} | $note';
  final lines = <String>[
    '',
    '=== $title ===',
    line('N', 'operation', 'total ms', 'items', 'per item µs', 'bytes', 'note'),
    line('-----', '-' * 62, '-' * 10, '-' * 6, '-' * 11, '-' * 11, '----'),
    for (final r in rows)
      line(
        '${r.n}',
        r.operation,
        r.totalMs == 0 ? '' : r.totalMs.toStringAsFixed(1),
        '${r.items}',
        r.totalMs == 0 ? '' : r.perItemUs.toStringAsFixed(1),
        r.bytes == null ? '' : '${r.bytes}',
        r.note,
      ),
  ];
  for (final l in lines) {
    debugPrintSynchronously(l);
  }
}

/// The pages the server would serve from revision 0: at most [_logPageMax] entries and [_logPageBytes] entry
/// bytes per page (always at least one entry) — GroupV2Service.log().
List<List<int>> _logPages(List<Uint8List> encoded) {
  final pages = <List<int>>[];
  var i = 0;
  while (i < encoded.length) {
    final page = <int>[];
    var bytes = 0;
    while (i < encoded.length && page.length < _logPageMax) {
      if (page.isNotEmpty && bytes + encoded[i].length > _logPageBytes) break;
      page.add(i);
      bytes += encoded[i].length;
      i++;
    }
    pages.add(page);
  }
  return pages;
}

/// A local server for Gv2Transport: answers POST /gv2/log by the "from" of the request and POST /gv2/snapshot by
/// its "at", with JSON bodies prepared beforehand.
class _Loopback {
  final HttpServer _server;
  final Map<int, String> logFrom;
  final Map<int, String> snapshotAt;

  _Loopback._(this._server, this.logFrom, this.snapshotAt) {
    _server.listen((request) async {
      final body = jsonDecode(await utf8.decoder.bind(request).join()) as Map<String, dynamic>;
      final String? answer;
      if (request.uri.path.endsWith('/gv2/log')) {
        answer = logFrom[body['from'] as int];
      } else if (request.uri.path.endsWith('/gv2/snapshot')) {
        answer = snapshotAt[body['at'] as int];
      } else {
        answer = null;
      }
      request.response
        ..statusCode = answer == null ? 404 : 200
        ..headers.contentType = ContentType.json
        ..write(answer ?? '{"error":{"code":"not_found"}}');
      await request.response.close();
    });
  }

  static Future<_Loopback> start({
    required Map<int, String> logFrom,
    required Map<int, String> snapshotAt,
  }) async =>
      _Loopback._(await HttpServer.bind(InternetAddress.loopbackIPv4, 0), logFrom, snapshotAt);

  String get baseUrl => 'http://127.0.0.1:${_server.port}';

  Future<void> close() => _server.close(force: true);
}

/// The server's snapshot answer for [state] (GroupV2Service.snapshot(): members and invites in key order).
String _snapshotJson(Gv2GroupState state, Uint8List headSig) => jsonEncode({
      'version': state.version,
      'revision': state.revision,
      'chain': base64Encode(state.chain),
      'headSig': base64Encode(headSig),
      'deleted': state.deleted,
      'titlePayload': base64Encode(state.titlePayload),
      'members': [
        for (final e in state.members.entries)
          {
            'ciphertext': base64Encode(gv2Unhex(e.key)),
            'role': e.value.role,
            'memberPub': base64Encode(e.value.memberPub),
            'joinedRevision': e.value.joinedRevision,
            'memberPayload': base64Encode(e.value.memberPayload),
          },
      ],
      'pending': [
        for (final e in state.pending.entries)
          {
            'ciphertext': base64Encode(gv2Unhex(e.key)),
            'invitedBy': base64Encode(e.value.invitedBy),
            'invitePub': base64Encode(e.value.invitePub),
            'revision': e.value.revision,
          },
      ],
    });

/// Raw bytes of a snapshot's fields (no JSON, no base64): chain, head signature, title, and per member
/// ciphertext ‖ role ‖ memberPub ‖ joinedRevision ‖ memberPayload, per invite ciphertext ‖ invitedBy ‖ invitePub ‖
/// revision.
int _snapshotRawBytes(Gv2GroupState state) {
  var bytes = gv2HashLen + gv2SignatureLen + state.titlePayload.length;
  for (final m in state.members.values) {
    bytes += gv2CiphertextLen + 1 + gv2PublicKeyLen + 4 + m.memberPayload.length;
  }
  bytes += state.pending.length * (2 * gv2CiphertextLen + gv2PublicKeyLen + 4);
  return bytes;
}

Future<List<_Row>> _bench(int n) async {
  final rows = <_Row>[];
  void add(String op, double ms, int items, {int? bytes, String note = ''}) =>
      rows.add(_Row(n, op, ms, items, bytes: bytes, note: note));

  // ---------------------------------------------------------------------------
  // Deterministic inputs (untimed): a roster master key, N accounts, the certificates the server and the
  // organisation issued to them beforehand.
  // ---------------------------------------------------------------------------
  late Uint8List masterKey;
  late Uint8List groupId;
  for (var c = 0;; c++) {
    final candidate = _sha('p55 bench — master key $n #$c');
    final id = ZkGroup.groupParams(candidate).groupId;
    if (gv2GroupKindOf(candidate, id) == Gv2GroupKind.roster) {
      masterKey = candidate;
      groupId = Uint8List.fromList(id);
      break;
    }
  }
  final stateKey = gv2DeriveStateKey(masterKey, groupId);
  final accounts = [for (var i = 0; i < n; i++) _Account(i, groupId)];

  final sealedServerKey = ed.SigningKey(seed: _sha('p55 bench — sealed sender name-certificate key'));
  final sealedServerPub = _pub(sealedServerKey);
  final headKey = Gv2SigningKey.fromSeed(_sha('p55 bench — server log head key'));
  final orgKey = ed.SigningKey(seed: _sha('p55 bench — organisation key'));
  final orgPub = _pub(orgKey);
  final orgId = orgIdOf(orgPub);

  final nameCerts = <Uint8List>[];
  final orgProofs = <Uint8List>[];
  for (final a in accounts) {
    final name = utf8.encode('Employee ${a.index.toString().padLeft(4, '0')}');
    final body = Uint8List.fromList([
      nameCertVersion,
      ..._u64(_nameCertIssuedAtMs),
      a.snowId.length,
      ...ascii.encode(a.snowId),
      ..._u16(name.length),
      ...name,
    ]);
    nameCerts.add(Uint8List.fromList([...body, ..._sign(sealedServerKey, NameCertificate.signedMessage(body))]));

    final enrollKey = ed.SigningKey(seed: _sha('p55 bench — organisation invite ${a.index}'));
    final enrollPub = _pub(enrollKey);
    orgProofs.add(OrgInviteProof(
      enrollPub: enrollPub,
      expiresAtMs: _orgInviteExpiresAtMs,
      orgSig: _sign(orgKey, orgInviteMessage(orgId, enrollPub, _orgInviteExpiresAtMs)),
      enrollSig: _sign(enrollKey, orgEnrollMessage(orgId, a.accountPub)),
    ).encode());
  }
  expect(nameCerts.every((c) => c.length >= gv2NameCertMinLen && c.length <= gv2NameCertMaxLen), isTrue);
  expect(orgProofs.every((p) => p.length == 170), isTrue);

  // ---------------------------------------------------------------------------
  // (a) zkgroup member ciphertexts.
  // ---------------------------------------------------------------------------
  final ciphertexts = List<Uint8List>.filled(n, Uint8List(0));
  add('(a) ZkGroup.encryptMember', _medianMs(() {
    for (var i = 0; i < n; i++) {
      ciphertexts[i] = ZkGroup.encryptMember(masterKey: masterKey, accountId: accounts[i].accountId);
    }
  }), n, bytes: n * gv2CiphertextLen, note: 'bytes = N × 65 ciphertext');
  final decrypted = List<Uint8List>.filled(n, Uint8List(0));
  add('(a) ZkGroup.decryptMember', _medianMs(() {
    for (var i = 0; i < n; i++) {
      decrypted[i] = ZkGroup.decryptMember(masterKey: masterKey, ciphertext: ciphertexts[i]);
    }
  }), n);
  for (var i = 0; i < n; i++) {
    expect(_sameBytes(decrypted[i], accounts[i].accountId), isTrue);
  }

  // ---------------------------------------------------------------------------
  // (b) member payload v2: member certificate, name certificate slot, organisation proof slot.
  // ---------------------------------------------------------------------------
  final certSigs = List<Uint8List>.filled(n, Uint8List(0));
  add('(b) member cert signing (account key, Ed25519 sign)', _medianMs(() {
    for (var i = 0; i < n; i++) {
      certSigs[i] = _sign(
        accounts[i].accountKey,
        gv2MemberCertMessage(groupId: groupId, memberPub: accounts[i].memberKey.publicKey, issuedAtMs: _issuedAtMs),
      );
    }
  }), n);
  final payloads = List<Uint8List>.filled(n, Uint8List(0));
  add('(b) gv2SealMemberPayloadV2 (encode 472 + SecretBox)', _medianMs(() {
    for (var i = 0; i < n; i++) {
      payloads[i] = gv2SealMemberPayloadV2(
        stateKey,
        Gv2MemberPayloadV2(
          accountPublicKey: accounts[i].accountPub,
          issuedAtMs: _issuedAtMs,
          certSignature: certSigs[i],
          nameCertificate: nameCerts[i],
          orgProof: orgProofs[i],
        ),
      );
    }
  }), n, bytes: n * gv2MaxMemberPayload, note: 'bytes = N × sealed 512');
  expect(payloads.every((p) => p.length == gv2MaxMemberPayload), isTrue);
  final opened = List<Gv2MemberPayloadV2?>.filled(n, null);
  add('(b) gv2OpenMemberPayloadV2 (SecretBox open + decode)', _medianMs(() {
    for (var i = 0; i < n; i++) {
      opened[i] = gv2OpenMemberPayloadV2(stateKey, payloads[i]).value;
    }
  }), n);
  expect(opened.every((p) => p != null && p.nameCertificate != null && p.orgProof != null), isTrue);

  // ---------------------------------------------------------------------------
  // (c) the checks a member makes of every other member.
  // ---------------------------------------------------------------------------
  var ok = 0;
  add('(c) gv2VerifyMemberCert', _medianMs(() {
    ok = 0;
    for (var i = 0; i < n; i++) {
      final p = opened[i]!;
      if (gv2VerifyMemberCert(
        accountPublicKey: p.accountPublicKey,
        groupId: groupId,
        memberPub: accounts[i].memberKey.publicKey,
        issuedAtMs: p.issuedAtMs,
        signature: p.certSignature,
      )) {
        ok++;
      }
    }
  }), n, note: '1 Ed25519 verify each');
  expect(ok, n);
  add('(c) NameCertificate.parse + verify (subject from accountPub)', _medianMs(() {
    ok = 0;
    for (var i = 0; i < n; i++) {
      final p = opened[i]!;
      NameCertificate.parse(p.nameCertificate!).verify(
        trustedKeys: [sealedServerPub],
        expectedSnowId: KeyDerivation.deriveSnowChatId(p.accountPublicKey),
        nowMs: _checkAtMs,
      );
      ok++;
    }
  }), n, note: '1 Ed25519 verify each');
  expect(ok, n);
  add('(c) OrgAccountProof.parse + verifyOrgAccountProof (invite kind)', _medianMs(() {
    ok = 0;
    for (var i = 0; i < n; i++) {
      final p = opened[i]!;
      if (verifyOrgAccountProof(
        proof: OrgAccountProof.parse(p.orgProof!)!,
        orgId: orgId,
        accountPub: p.accountPublicKey,
        activeOrgKeys: [orgPub],
      )) {
        ok++;
      }
    }
  }), n, note: '2 Ed25519 verifies each');
  expect(ok, n);

  // ---------------------------------------------------------------------------
  // (d) the change log: CREATE (owner), INVITE changes of gv2MaxChangeActions, one ACCEPT per invitee.
  // ---------------------------------------------------------------------------
  final owner = accounts.first;
  final invitees = accounts.sublist(1);
  final inviteKeys = {
    for (final a in invitees) a.index: Gv2SigningKey.fromSeed(_sha('p55 bench — one-time invite key ${a.index}')),
  };
  final title = gv2SealTitleV2(
    stateKey,
    Gv2TitleV2(
      groupKind: Gv2GroupKind.roster,
      serverKeyHash: _sha('p55 bench — server key hash'),
      name: 'P5.5 roster $n',
      description: 'Synthetic roster for the P5.5 measurements',
      category: 0,
      avatarHash: Uint8List(gv2HashLen),
      linkEpoch: 0x50350001,
      revoked: const [],
    ),
  );
  expect(title.length, gv2MaxTitlePayload);

  final entries = <Gv2Entry>[];
  final chains = <Uint8List>[];
  Gv2GroupState? state;
  void append(_Account actor, List<Gv2Action> actions, Gv2SigningKey key, {Uint8List? member, Uint8List? titleBytes}) {
    final previous = state;
    final signed = gv2SignEntry(
      state: previous,
      groupId: groupId,
      draft: Gv2EntryDraft(
        version: gv2ProtocolVersion,
        revision: previous == null ? 0 : previous.revision + 1,
        prevChain: previous == null ? gv2GenesisPrevChain() : previous.chain,
        actor: ciphertexts[actor.index],
        actions: actions,
        memberPayload: member ?? Uint8List(0),
        titlePayload: titleBytes ?? Uint8List(0),
      ),
      key: key,
    );
    entries.add(signed.entry);
    chains.add(signed.next.chain);
    state = signed.next;
  }

  final buildWatch = Stopwatch()..start();
  append(owner, [Gv2Create(owner.memberKey.publicKey)], owner.memberKey,
      member: payloads[owner.index], titleBytes: title);
  for (var i = 0; i < invitees.length; i += gv2MaxChangeActions) {
    final end = i + gv2MaxChangeActions > invitees.length ? invitees.length : i + gv2MaxChangeActions;
    append(owner, [for (final a in invitees.sublist(i, end)) Gv2Invite(ciphertexts[a.index], inviteKeys[a.index]!.publicKey)],
        owner.memberKey);
  }
  final pendingState = state!;
  final lastInviteRevision = pendingState.revision;
  final inviteChanges = entries.length - 1;
  for (final a in invitees) {
    append(
      a,
      [
        Gv2Accept(
          a.memberKey.publicKey,
          gv2SignInviteAccept(
            inviteKey: inviteKeys[a.index]!,
            groupId: groupId,
            ciphertext: ciphertexts[a.index],
            memberPub: a.memberKey.publicKey,
          ),
        ),
      ],
      a.memberKey,
      member: payloads[a.index],
    );
  }
  final buildMs = _elapsedMs(buildWatch);
  final head = state!;
  expect(head.members.length, n);
  expect(head.pending, isEmpty);

  final encoded = [for (final e in entries) gv2EncodeEntry(e)];
  final logBytes = encoded.fold<int>(0, (s, e) => s + e.length);
  add('(d) build + sign log (writer side, gv2SignEntry, 1 run)', buildMs, entries.length,
      bytes: logBytes,
      note: '1 CREATE + $inviteChanges INVITE (≤$gv2MaxChangeActions) + ${invitees.length} ACCEPT; bytes = encoded log');
  add('(d)   CREATE entry (owner payload + title v2)', 0, 1, bytes: encoded.first.length);
  add('(d)   INVITE entry of $gv2MaxChangeActions actions', 0, 1, bytes: encoded[1].length);
  add('(d)   ACCEPT entry (with sealed member payload v2)', 0, 1, bytes: encoded.last.length);

  final headSigs = [
    for (var r = 0; r < chains.length; r++) headKey.sign(gv2HeadMessage(groupId, r, chains[r])),
  ];
  final pages = _logPages(encoded);
  final logFrom = <int, String>{};
  var logJsonBytes = 0;
  for (var p = 0; p < pages.length; p++) {
    final page = pages[p];
    final json = jsonEncode({
      'head': {
        'revision': head.revision,
        'chain': base64Encode(head.chain),
        'headSig': base64Encode(headSigs.last),
      },
      'removed': false,
      'entries': [
        for (final r in page)
          {'revision': r, 'entry': base64Encode(encoded[r]), 'headSig': base64Encode(headSigs[r])},
      ],
      'more': p < pages.length - 1,
    });
    logFrom[page.first] = json;
    logJsonBytes += utf8.encode(json).length;
  }

  add('(d) replay log in memory (decode + gv2ApplyEntry)', _medianMs(() {
    Gv2GroupState? s;
    for (final bytes in encoded) {
      s = gv2ApplyEntry(s, groupId, gv2DecodeEntry(bytes));
    }
    expect(_sameBytes(s!.chain, head.chain), isTrue);
  }), entries.length, note: 'per entry: 1 Ed25519 verify + state copy + state hash over the roster');

  // The CREATE that the app's create() writes instead: every invite in the revision-0 entry.
  final createAll = gv2SignEntry(
    state: null,
    groupId: groupId,
    draft: Gv2EntryDraft(
      version: gv2ProtocolVersion,
      revision: 0,
      prevChain: gv2GenesisPrevChain(),
      actor: ciphertexts[owner.index],
      actions: [
        Gv2Create(owner.memberKey.publicKey),
        for (final a in invitees) Gv2Invite(ciphertexts[a.index], inviteKeys[a.index]!.publicKey),
      ],
      memberPayload: payloads[owner.index],
      titlePayload: title,
    ),
    key: owner.memberKey,
  );
  final createAllBytes = gv2EncodeEntry(createAll.entry);
  add('(d) alt: one CREATE with all ${invitees.length} invites (decode + apply)', _medianMs(() {
    gv2ApplyEntry(null, groupId, gv2DecodeEntry(createAllBytes));
  }), 1,
      bytes: createAllBytes.length,
      note: 'Gv2GroupActions.create() path; base64 ${base64Encode(createAllBytes).length}');

  // ---------------------------------------------------------------------------
  // (e) the snapshot a joiner downloads, and the log through the real transport.
  // ---------------------------------------------------------------------------
  final snapshotHead = _snapshotJson(head, headSigs.last);
  final snapshotPending = _snapshotJson(pendingState, headSigs[lastInviteRevision]);
  final loopback = await _Loopback.start(
    logFrom: logFrom,
    snapshotAt: {head.revision: snapshotHead, lastInviteRevision: snapshotPending},
  );
  final transport = Gv2Transport(
    authenticatedPost: (_) async => throw StateError('not used'),
    baseUrl: loopback.baseUrl,
  );
  try {
    final presentation = Uint8List(8);
    add('(d) replay log via Gv2Transport.log (127.0.0.1) + head check', await _medianMsAsync(() async {
      Gv2GroupState? s;
      var from = 0;
      while (true) {
        final page = await transport.log(groupId: groupId, presentation: presentation, from: from);
        for (final e in page.entries) {
          s = gv2ApplyEntry(s, groupId, gv2DecodeEntry(e.entry));
        }
        final last = page.entries.last;
        expect(
          gv2VerifyHead(
            headPublicKey: headKey.publicKey,
            groupId: groupId,
            revision: last.revision,
            chain: s!.chain,
            headSig: last.headSig,
          ),
          isTrue,
        );
        if (!page.more) break;
        from = last.revision + 1;
      }
      expect(s.revision, head.revision);
    }), entries.length,
        bytes: logJsonBytes,
        note: '${pages.length} page(s) of ≤$_logPageMax entries; bytes = JSON of all pages');

    late Gv2Snapshot parsed;
    add('(e) Gv2Transport.snapshot at head (127.0.0.1 + parse)', await _medianMsAsync(() async {
      parsed = await transport.snapshot(groupId: groupId, presentation: presentation, at: head.revision);
    }), n, bytes: utf8.encode(snapshotHead).length, note: 'bytes = JSON body, $n members, 0 invites');
    add('(e)   snapshot at head: raw field bytes', 0, n, bytes: _snapshotRawBytes(head));
    add('(e)   snapshot at head: base64 of the raw field bytes', 0, n,
        bytes: (_snapshotRawBytes(head) + 2) ~/ 3 * 4);
    add('(e)   snapshot at head: gzip of the JSON body', 0, n, bytes: gzip.encode(utf8.encode(snapshotHead)).length,
        note: 'only if the proxy compresses');
    add('(e) gv2StateHash of the snapshot (anchor check)', _medianMs(() {
      expect(_sameBytes(gv2StateHash(parsed.state), entries.last.stateHashAfter), isTrue);
    }), n);
    add('(e) Gv2Transport.snapshot at last INVITE (all pending)', await _medianMsAsync(() async {
      await transport.snapshot(groupId: groupId, presentation: presentation, at: lastInviteRevision);
    }), n, bytes: utf8.encode(snapshotPending).length, note: '1 member + ${n - 1} invites');

    // What a joiner does with the snapshot before it trusts the roster: every member's account and certificates.
    final members = parsed.state.members.entries.toList();
    add('(e) joiner: full member check of the snapshot', _medianMs(() {
      ok = 0;
      for (final e in members) {
        final accountId = ZkGroup.decryptMember(masterKey: masterKey, ciphertext: gv2Unhex(e.key));
        final p = gv2OpenMemberPayloadV2(stateKey, e.value.memberPayload).value!;
        final certOk = _sameBytes(accountId, p.accountPublicKey.sublist(0, 16)) &&
            gv2VerifyMemberCert(
              accountPublicKey: p.accountPublicKey,
              groupId: groupId,
              memberPub: e.value.memberPub,
              issuedAtMs: p.issuedAtMs,
              signature: p.certSignature,
            );
        NameCertificate.parse(p.nameCertificate!).verify(
          trustedKeys: [sealedServerPub],
          expectedSnowId: KeyDerivation.deriveSnowChatId(p.accountPublicKey),
          nowMs: _checkAtMs,
        );
        final orgOk = verifyOrgAccountProof(
          proof: OrgAccountProof.parse(p.orgProof!)!,
          orgId: orgId,
          accountPub: p.accountPublicKey,
          activeOrgKeys: [orgPub],
        );
        if (certOk && orgOk) ok++;
      }
    }), n, note: 'decrypt + open + 4 Ed25519 verifies per member');
    expect(ok, n);
  } finally {
    transport.close();
    await loopback.close();
  }
  return rows;
}

/// Registers the benchmark tests. [where] names the runtime in the summary table (host JIT, device, ...).
void defineGv2RosterScaleBench({required bool enabled, required String where}) {
  final all = <_Row>[];

  group('gv2 roster scale (P5.5)', () {
    for (final n in _sizes) {
      test('N = $n', () async {
        final rows = await _bench(n);
        all.addAll(rows);
        _printTable('P5.5 roster bench, N = $n', rows);
      }, timeout: const Timeout(Duration(minutes: 30)));
    }

    tearDownAll(() {
      if (all.isNotEmpty) _printTable('P5.5 roster bench — all sizes ($where)', all);
    });
  }, skip: enabled ? false : 'set SNOWCHAT_BENCH=1 to run the P5.5 benchmark');
}
