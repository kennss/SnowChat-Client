/// @file        link_preview_test.dart
/// @description SC-39 (design 2026-11-30-audit-1130-fixes §2.1): the link preview's wire object is exactly 24,576 UTF-8
///              bytes whatever its title's language and with or without its image, and `pad` is never kept; the
///              receiver's rules refuse a url not in the body, an http url, a field over its limit and an image that is
///              not a JPEG of at most 16 KiB — the preview only; the address checker refuses private and special
///              ranges (IPv4 and IPv6); the sender's fetch connects only to checked addresses, also after a redirect,
///              follows at most 3 redirects, and keeps to its type, size and time limits; the composer's draft never
///              makes a send wait — a message sent before its preview is ready goes without it.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-01
/// @lastUpdated 2026-12-01
///
/// @functions
///  - _Transport: answers requests by URL and records which address each went to (no network)
///  - _Thumbnails: the thumbnailer, replaced (no platform codec in tests)
///  - main(): the cases above
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:snowchat/core/link_preview/link_preview.dart';
import 'package:snowchat/core/link_preview/public_address.dart';
import 'package:snowchat/core/network/link_preview_service.dart';
import 'package:snowchat/features/chat/providers/link_preview_draft.dart';

/// A JPEG-signed byte string of [length] bytes.
Uint8List _jpeg(int length) {
  final out = Uint8List(length);
  for (var i = 0; i < length; i++) {
    out[i] = (i * 31 + 7) & 0xFF;
  }
  out
    ..[0] = 0xFF
    ..[1] = 0xD8
    ..[2] = 0xFF;
  return out;
}

int _wireSize(Map<String, dynamic> wire) => utf8.encode(jsonEncode(wire)).length;

LinkPreviewHttpResponse _html(String body, {String type = 'text/html'}) =>
    LinkPreviewHttpResponse(status: 200, mimeType: type, body: Stream.value(utf8.encode(body)));

LinkPreviewHttpResponse _redirect(String location) =>
    LinkPreviewHttpResponse(status: 302, location: location, body: const Stream.empty());

class _Transport implements LinkPreviewTransport {
  _Transport(this.routes);

  final Map<String, LinkPreviewHttpResponse Function()> routes;
  final opened = <(Uri, InternetAddress)>[];
  bool closed = false;

  @override
  Future<LinkPreviewHttpResponse> open(Uri uri, InternetAddress address) async {
    opened.add((uri, address));
    final route = routes[uri.toString()];
    if (route == null) throw StateError('no route');
    return route();
  }

  @override
  void close() => closed = true;
}

class _Thumbnails implements LinkPreviewImageProcessor {
  final budgets = <int>[];

  @override
  Future<Uint8List?> thumbnail(Uint8List source, int maxBytes) async {
    budgets.add(maxBytes);
    return _jpeg(maxBytes < 2000 ? maxBytes : 2000);
  }
}

void main() {
  const url = 'https://example.com/a';
  const body = 'look at this $url please';

  group('wire object', () {
    test('exactly 24,576 bytes: Korean or English title, with or without an image', () {
      final korean = LinkPreview(url: url, title: '\u{AC00}' * linkPreviewTitleMax, description: '\u{B098}' * 300, siteName: '\u{B2E4}' * 100);
      final english = LinkPreview(url: url, title: 'A page');
      final budget = LinkPreview.imageBudget(url: url, title: korean.title, description: korean.description, siteName: korean.siteName);
      final withImage = LinkPreview(
        url: url,
        title: korean.title,
        description: korean.description,
        siteName: korean.siteName,
        image: _jpeg(budget),
      );
      final fullImage = LinkPreview(url: url, title: 'A page', image: _jpeg(linkPreviewImageMaxBytes));
      for (final p in [korean, english, withImage, fullImage]) {
        expect(_wireSize(p.toWire()), linkPreviewWireBytes);
      }
      expect(budget, greaterThan(0));
    });

    test('pad is base64 alphabet, sized per preview, and never stored', () {
      final wire = LinkPreview(url: url, title: 'A page').toWire();
      expect(wire['pad'], matches(RegExp(r'^[A-Za-z0-9+/]+$')));
      final stored = LinkPreview.accept(wire, body)!.toStored();
      expect(stored.containsKey('pad'), isFalse);
      expect(stored, {'url': url, 'title': 'A page'});
    });

    test('a peer\'s own metadata key never survives; the accepted one is stored', () {
      final peer = {'fileName': 'x', linkPreviewMetadataKey: {'url': 'https://evil.example/'}};
      expect(withLinkPreview(peer, null), {'fileName': 'x'});
      final accepted = LinkPreview(url: url, title: 'T');
      expect(withLinkPreview(null, accepted), {linkPreviewMetadataKey: {'url': url, 'title': 'T'}});
      expect(withLinkPreview(null, null), isNull);
    });
  });

  group('receiver rules — only the preview goes', () {
    Map<String, dynamic> wire({String u = url, String? title = 'T', Object? image}) =>
        {'url': u, 'title': ?title, 'image': ?image, 'pad': 'AAAA'};

    test('an imageless preview is accepted', () {
      final p = LinkPreview.accept(wire(), body)!;
      expect(p.image, isNull);
      expect(p.host, 'example.com');
    });

    test('url not in the body, http, over-limit fields, non-JPEG or oversized image: refused', () {
      expect(LinkPreview.accept(wire(u: 'https://other.example/'), body), isNull);
      expect(LinkPreview.accept(wire(u: 'http://example.com/a'), 'look http://example.com/a'), isNull);
      expect(LinkPreview.accept(wire(title: 'x' * (linkPreviewTitleMax + 1)), body), isNull);
      expect(LinkPreview.accept({...wire(), 'description': 'x' * (linkPreviewDescriptionMax + 1)}, body), isNull);
      expect(LinkPreview.accept({...wire(), 'siteName': 'x' * (linkPreviewSiteNameMax + 1)}, body), isNull);
      final longUrl = 'https://example.com/${'a' * linkPreviewUrlMax}';
      expect(LinkPreview.accept(wire(u: longUrl), 'see $longUrl'), isNull);
      final png = Uint8List.fromList([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]);
      expect(LinkPreview.accept(wire(image: base64Encode(png)), body), isNull);
      expect(LinkPreview.accept(wire(image: base64Encode(_jpeg(linkPreviewImageMaxBytes + 1))), body), isNull);
      expect(LinkPreview.accept(wire(image: 'not base64!'), body), isNull);
      expect(LinkPreview.accept({...wire(), 'title': 7}, body), isNull);
      expect(LinkPreview.accept('not an object', body), isNull);
      // The largest image and the longest fields are fine.
      expect(LinkPreview.accept(wire(image: base64Encode(_jpeg(linkPreviewImageMaxBytes))), body), isNotNull);
      expect(LinkPreview.accept(wire(title: '\u{AC00}' * linkPreviewTitleMax), body), isNotNull);
    });

    test('the composer previews the first https link, as written', () {
      expect(LinkPreview.firstUrlIn('see http://a.example and https://b.example/x.'), 'https://b.example/x');
      expect(LinkPreview.firstUrlIn('(https://b.example/y)'), 'https://b.example/y');
      expect(LinkPreview.firstUrlIn('no link here'), isNull);
    });
  });

  group('address check', () {
    InternetAddress a(String s) => InternetAddress(s);

    test('public addresses pass', () {
      for (final s in ['93.184.216.34', '8.8.8.8', '2606:2800:220:1:248:1893:25c8:1946', '2a00:1450:4001:80b::200e']) {
        expect(isPublicAddress(a(s)), isTrue, reason: s);
      }
    });

    test('private and special-purpose ranges are refused', () {
      for (final s in [
        '0.1.2.3', '10.0.0.1', '100.64.0.1', '127.0.0.1', '169.254.169.254', '172.16.0.1', '172.31.255.255',
        '192.0.0.8', '192.0.2.1', '192.168.1.1', '198.18.0.1', '198.19.255.255', '198.51.100.1', '203.0.113.1',
        '224.0.0.1', '240.0.0.1', '255.255.255.255', //
        '::', '::1', '::ffff:10.0.0.1', '::ffff:8.8.8.8', '::10.0.0.1', '64:ff9b::a00:1', '2002:a00:1::1',
        '2001::1', '2001:db8::1', 'fc00::1', 'fd12:3456::1', 'fe80::1', 'fec0::1', 'ff02::1', '100::1',
      ]) {
        expect(isPublicAddress(a(s)), isFalse, reason: s);
      }
    });
  });

  group('the sender\'s fetch', () {
    late Map<String, List<InternetAddress>> dns;
    late _Transport transport;
    late _Thumbnails thumbnails;
    late LinkPreviewService service;

    final public1 = InternetAddress('93.184.216.34');
    final public2 = InternetAddress('8.8.8.8');

    setUp(() {
      dns = {
        'example.com': [public1],
        'cdn.example.net': [public2],
        'internal.example': [InternetAddress('192.168.1.10')],
        'mixed.example': [public1, InternetAddress('10.0.0.5')],
      };
      transport = _Transport({});
      thumbnails = _Thumbnails();
      service = LinkPreviewService(
        resolver: (host) async => dns[host] ?? (throw const SocketException('no such host')),
        transport: () => transport,
        images: thumbnails,
        deadline: const Duration(milliseconds: 300),
      );
    });

    const page = '<html><head><title>Fallback</title>'
        '<meta property="og:title" content="Tom &amp; Jerry">'
        '<meta content="A cat &#38; a mouse" property="og:description">'
        '<meta property="og:site_name" content="Example">'
        '</head><body></body></html>';

    test('a page on a public address: built, the connection made to the checked address', () async {
      transport.routes[url] = () => _html(page);
      final p = (await service.build(url))!;
      expect(p.title, 'Tom & Jerry');
      expect(p.description, 'A cat & a mouse');
      expect(p.siteName, 'Example');
      expect(p.image, isNull);
      expect(transport.opened.single.$2, public1);
      expect(transport.closed, isTrue);
    });

    test('a host with any non-public address is not fetched', () async {
      transport.routes['https://mixed.example/'] = () => _html(page);
      transport.routes['https://internal.example/'] = () => _html(page);
      expect(await service.build('https://mixed.example/'), isNull);
      expect(await service.build('https://internal.example/'), isNull);
      expect(await service.build('https://127.0.0.1/'), isNull);
      expect(await service.build('https://[::1]/'), isNull);
      expect(transport.opened, isEmpty);
    });

    test('a redirect to a private address — by name or as an IP literal — is not followed', () async {
      transport.routes[url] = () => _redirect('https://internal.example/admin');
      transport.routes['https://internal.example/admin'] = () => _html(page);
      expect(await service.build(url), isNull);
      expect(transport.opened.map((o) => o.$1.host), ['example.com']);

      transport.opened.clear();
      transport.routes[url] = () => _redirect('https://169.254.169.254/latest/meta-data');
      expect(await service.build(url), isNull);
      expect(transport.opened.map((o) => o.$1.host), ['example.com']);

      transport.opened.clear();
      transport.routes[url] = () => _redirect('http://example.com/plain');
      expect(await service.build(url), isNull);
      expect(transport.opened, hasLength(1));
    });

    test('at most 3 redirects, each hop checked and connected on its own', () async {
      transport.routes[url] = () => _redirect('/b');
      transport.routes['https://example.com/b'] = () => _redirect('https://cdn.example.net/c');
      transport.routes['https://cdn.example.net/c'] = () => _redirect('/d');
      transport.routes['https://cdn.example.net/d'] = () => _html(page);
      expect((await service.build(url))?.title, 'Tom & Jerry');
      expect(transport.opened.map((o) => o.$2), [public1, public1, public2, public2]);

      transport.opened.clear();
      transport.routes['https://cdn.example.net/d'] = () => _redirect('/e');
      transport.routes['https://cdn.example.net/e'] = () => _html(page);
      expect(await service.build(url), isNull);
      expect(transport.opened, hasLength(4));
    });

    test('only text/html pages; a page over 512 KiB is read up to the limit', () async {
      transport.routes[url] = () => _html(page, type: 'application/json');
      expect(await service.build(url), isNull);

      final long = page + ('x' * (LinkPreviewService.htmlMaxBytes + 1000));
      transport.routes[url] = () => _html(long);
      expect((await service.build(url))?.title, 'Tom & Jerry');
    });

    test('the image: fetched the checked way, a thumbnail within the budget; '
        'over 2 MiB or not an image type gives a card without image', () async {
      const withImage = '<meta property="og:title" content="T">'
          '<meta property="og:image" content="https://cdn.example.net/i.png">';
      transport.routes[url] = () => _html(withImage);
      transport.routes['https://cdn.example.net/i.png'] = () =>
          LinkPreviewHttpResponse(status: 200, mimeType: 'image/png', body: Stream.value([1, 2, 3]));
      final p = (await service.build(url))!;
      expect(isJpeg(p.image!), isTrue);
      expect(thumbnails.budgets.single, lessThanOrEqualTo(linkPreviewImageMaxBytes));
      expect(_wireSize(p.toWire()), linkPreviewWireBytes);

      transport.routes['https://cdn.example.net/i.png'] = () => LinkPreviewHttpResponse(
            status: 200,
            mimeType: 'image/png',
            body: Stream.value(Uint8List(LinkPreviewService.imageMaxBytes + 1)),
          );
      expect((await service.build(url))!.image, isNull);

      transport.routes['https://cdn.example.net/i.png'] = () => _html('<svg/>', type: 'image/svg+xml');
      expect((await service.build(url))!.image, isNull);

      transport.routes[url] = () => _html('<meta property="og:title" content="T">'
          '<meta property="og:image" content="https://internal.example/i.png">');
      expect((await service.build(url))!.image, isNull);
      expect(transport.opened.where((o) => o.$1.host == 'internal.example'), isEmpty);
    });

    test('one deadline for the fetch: a server that never answers gives nothing', () async {
      final never = Completer<LinkPreviewHttpResponse>();
      transport.routes[url] = () => throw StateError('unused');
      final slow = _SlowTransport(never.future);
      final s = LinkPreviewService(
        resolver: (host) async => [public1],
        transport: () => slow,
        images: thumbnails,
        deadline: const Duration(milliseconds: 50),
      );
      final started = DateTime.now();
      expect(await s.build(url), isNull);
      expect(DateTime.now().difference(started), lessThan(const Duration(seconds: 2)));
      expect(slow.closed, isTrue);
    });

    test('a page with neither title nor description gives no preview', () async {
      transport.routes[url] = () => _html('<html><body>nothing</body></html>');
      expect(await service.build(url), isNull);
    });
  });

  group('composer draft', () {
    test('a message sent before its preview is ready goes without it; the late preview is dropped', () async {
      final pending = Completer<LinkPreview?>();
      final draft = LinkPreviewDraft(build: (_) => pending.future, enabled: () async => true, pause: Duration.zero);
      draft.textChanged(body);
      await pumpEventQueue();
      expect(draft.loading, isTrue);
      expect(draft.takeFor(body), isNull);
      pending.complete(LinkPreview(url: url, title: 'T'));
      await pumpEventQueue();
      expect(draft.ready, isNull);
      expect(draft.takeFor(body), isNull);
      draft.dispose();
    });

    test('a ready preview goes with the text that still holds its link', () async {
      final draft = LinkPreviewDraft(
        build: (u) async => LinkPreview(url: u, title: 'T'),
        enabled: () async => true,
        pause: Duration.zero,
      );
      draft.textChanged(body);
      await pumpEventQueue();
      expect(draft.ready?.url, url);
      expect(draft.takeFor('the link was removed'), isNull);

      draft.textChanged(body);
      await pumpEventQueue();
      expect(draft.takeFor(body)?.url, url);
      draft.dispose();
    });

    test('switch off: nothing is built; a closed card stays closed for its link', () async {
      var builds = 0;
      Future<LinkPreview?> build(String u) async {
        builds++;
        return LinkPreview(url: u, title: 'T');
      }

      final off = LinkPreviewDraft(build: build, enabled: () async => false, pause: Duration.zero);
      off.textChanged(body);
      await pumpEventQueue();
      expect(builds, 0);
      expect(off.takeFor(body), isNull);
      off.dispose();

      final on = LinkPreviewDraft(build: build, enabled: () async => true, pause: Duration.zero);
      on.textChanged(body);
      await pumpEventQueue();
      expect(on.ready, isNotNull);
      on.dismiss();
      on.textChanged('$body!');
      await pumpEventQueue();
      expect(on.ready, isNull);
      expect(builds, 1);
      on.dispose();
    });
  });
}

class _SlowTransport implements LinkPreviewTransport {
  _SlowTransport(this.answer);
  final Future<LinkPreviewHttpResponse> answer;
  bool closed = false;

  @override
  Future<LinkPreviewHttpResponse> open(Uri uri, InternetAddress address) => answer;

  @override
  void close() => closed = true;
}
