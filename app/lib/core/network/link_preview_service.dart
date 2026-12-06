/// @file        link_preview_service.dart
/// @description Builds the link preview of a message on the SENDER's device (SC-39, design 2026-11-30-audit-1130-fixes
///              §2.1-4, Signal's way): while the message is written, the page of its first https link is fetched over
///              a checked connection, its title / description / site name / image are read, and the image is made
///              into a small JPEG. The preview then travels inside the E2EE message (LinkPreview); a receiver never
///              fetches anything. Built only while the "Link Previews" switch is on (the composer checks it).
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-03-30
/// @lastUpdated 2026-12-01 (SC-39 §2.1: rewritten for the sender side — the receiver-side fetch (http.get of any URL in
///              a received message, Image.network of its og:image) and its cache are gone; a dedicated HttpClient
///              connects to the checked IP literal with TLS SNI and certificate checks for the original host (no DNS at
///              connect time — no rebinding); every resolved address must be public (public_address.dart); https only,
///              no cookies, a generic User-Agent, no redirect followed by the client — each hop (at most 3) is checked
///              again; one 5-second deadline per fetch, redirects included; Content-Type and decompressed-size limits
///              (HTML 512 KiB, image 2 MiB); the image's size is read from its header before it is decoded and a
///              source over the pixel cap is dropped; the thumbnail is re-encoded as a JPEG of at most 320 px and
///              16 KiB; nothing is logged — SC-08 — the old failure line printed the URL).
///              Earlier 2026-04-26 (header English translation)
///
/// @functions
///  - LinkPreviewService.build(url): the preview of a link as written in the message, or null (never throws)
///  - LinkPreviewService.fetch(uri, …): the checked fetch — addresses, hops, deadline, type and size limits
///  - parseLinkPreviewHtml(html): the title, description, site name and image URL of a page
///  - LinkPreviewTransport / LinkPreviewHttpResponse: one request to a checked address (tests replace it)
///  - LinkPreviewImageProcessor: source image → JPEG thumbnail (tests replace it)
///  - LinkPreviewRefused: why a fetch was given up (never carries the URL)
///
/// Notes:
///  - The connection is made to the address that was checked, never to a name: the client's connectionFactory
///    looks the host up in the addresses this fetch checked and refuses any other (and any proxy).
///  - Sizes are counted on the decompressed body (HttpClient.autoUncompress). A page longer than 512 KiB is cut
///    there (its head is what is read); an image over 2 MiB is refused.
///  - maxSourcePixels bounds the decode of a fetched image (width × height from the header, before any pixel is
///    decoded): 4096 × 4096.
///  - Nothing here logs: URLs, titles and addresses come from messages.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_image_compress/flutter_image_compress.dart';

import '../link_preview/link_preview.dart';
import '../link_preview/public_address.dart';
import '../text/text_limits.dart';

/// Resolves a host name to its A and AAAA addresses.
typedef LinkPreviewResolver = Future<List<InternetAddress>> Function(String host);

/// A fetch given up. [reason] never names the URL or an address.
class LinkPreviewRefused implements Exception {
  final String reason;
  const LinkPreviewRefused(this.reason);

  @override
  String toString() => 'LinkPreviewRefused($reason)';
}

/// The answer to one request (no redirect followed).
class LinkPreviewHttpResponse {
  final int status;

  /// The Location header, as sent.
  final String? location;

  /// Lowercase media type of the Content-Type header (no parameters).
  final String? mimeType;

  /// Content-Length, when the server gave one.
  final int? contentLength;

  /// The body, decompressed.
  final Stream<List<int>> body;

  const LinkPreviewHttpResponse({
    required this.status,
    required this.body,
    this.location,
    this.mimeType,
    this.contentLength,
  });
}

/// One request over a connection to an address the caller checked.
abstract interface class LinkPreviewTransport {
  /// GET [uri] over a connection to [address] (TLS for [uri]'s host). Does
  /// not follow redirects.
  Future<LinkPreviewHttpResponse> open(Uri uri, InternetAddress address);

  /// Tear down every connection at once (the deadline, or the end).
  void close();
}

/// Makes the thumbnail of a fetched image.
abstract interface class LinkPreviewImageProcessor {
  /// A JPEG of [source] of at most [maxBytes] and 320 px on its longest
  /// side, or null (not an image, over the pixel cap, cannot be made small
  /// enough).
  Future<Uint8List?> thumbnail(Uint8List source, int maxBytes);
}

/// A fetched body and the URI it finally came from (after redirects).
class LinkPreviewFetched {
  final Uri uri;
  final Uint8List bytes;
  const LinkPreviewFetched(this.uri, this.bytes);
}

/// What a page says about itself.
class LinkPreviewPageMeta {
  final String? title;
  final String? description;
  final String? siteName;
  final String? image;
  const LinkPreviewPageMeta({this.title, this.description, this.siteName, this.image});
}

class LinkPreviewService {
  /// Redirects followed at most (each hop checked again).
  static const int maxRedirects = 3;

  /// Decompressed body limits.
  static const int htmlMaxBytes = 512 * 1024;
  static const int imageMaxBytes = 2 * 1024 * 1024;

  static const Set<String> htmlTypes = {'text/html'};
  static const Set<String> imageTypes = {'image/jpeg', 'image/png', 'image/webp', 'image/gif'};

  static const Set<int> _redirectStatuses = {301, 302, 303, 307, 308};

  LinkPreviewService({
    LinkPreviewResolver? resolver,
    LinkPreviewTransport Function()? transport,
    LinkPreviewImageProcessor? images,
    this.deadline = const Duration(seconds: 5),
  }) : _resolver = resolver ?? _systemResolver,
       _transport = transport ?? PinnedHttpTransport.new,
       _images = images ?? const FlutterThumbnailer();

  /// One fetch, redirects included, ends within this.
  final Duration deadline;

  final LinkPreviewResolver _resolver;
  final LinkPreviewTransport Function() _transport;
  final LinkPreviewImageProcessor _images;

  static Future<List<InternetAddress>> _systemResolver(String host) => InternetAddress.lookup(host);

  /// The preview of [url] — a link exactly as it is written in the message —
  /// or null when there is none to make (not https, a refused address, no
  /// title or description, a deadline passed). Never throws, never logs.
  Future<LinkPreview?> build(String url) async {
    try {
      final page = await fetch(Uri.parse(url), types: htmlTypes, maxBytes: htmlMaxBytes, cutAtLimit: true);
      final meta = parseLinkPreviewHtml(utf8.decode(page.bytes, allowMalformed: true));
      final title = _cut(meta.title, linkPreviewTitleMax);
      final description = _cut(meta.description, linkPreviewDescriptionMax);
      final siteName = _cut(meta.siteName, linkPreviewSiteNameMax);
      if (title == null && description == null) return null;
      final text = LinkPreview(url: url, title: title, description: description, siteName: siteName);
      if (!text.fitsWire) return null;

      final imageRef = meta.image;
      if (imageRef == null) return text;
      final budget = LinkPreview.imageBudget(url: url, title: title, description: description, siteName: siteName);
      if (budget <= 0) return text;
      try {
        final imageUri = page.uri.resolve(imageRef);
        final fetched = await fetch(imageUri, types: imageTypes, maxBytes: imageMaxBytes, cutAtLimit: false);
        final jpeg = await _images.thumbnail(fetched.bytes, budget);
        if (jpeg == null || jpeg.length > budget || !isJpeg(jpeg)) return text;
        return LinkPreview(url: url, title: title, description: description, siteName: siteName, image: jpeg);
      } catch (_) {
        return text; // an imageless card
      }
    } catch (_) {
      return null;
    }
  }

  static String? _cut(String? value, int max) {
    if (value == null) return null;
    final cut = truncateAtGrapheme(value, max).trim();
    return cut.isEmpty ? null : cut;
  }

  /// GET [uri] the checked way: https only; every address its host resolves
  /// to must be public, and the connection goes to one of those addresses;
  /// redirects are followed here, at most [maxRedirects], each hop checked
  /// again; the whole of it within [deadline]. The final answer must be 200
  /// with a media type in [types]; its decompressed body is read up to
  /// [maxBytes] — cut there when [cutAtLimit], refused otherwise.
  Future<LinkPreviewFetched> fetch(
    Uri uri, {
    required Set<String> types,
    required int maxBytes,
    required bool cutAtLimit,
  }) async {
    final transport = _transport();
    final timer = Timer(deadline, transport.close);
    try {
      return await _hops(
        transport,
        uri,
        types,
        maxBytes,
        cutAtLimit,
      ).timeout(deadline, onTimeout: () => throw const LinkPreviewRefused('deadline'));
    } finally {
      timer.cancel();
      transport.close();
    }
  }

  Future<LinkPreviewFetched> _hops(
    LinkPreviewTransport transport,
    Uri start,
    Set<String> types,
    int maxBytes,
    bool cutAtLimit,
  ) async {
    var uri = start;
    for (var hop = 0; ; hop++) {
      final address = await _checkedAddress(uri);
      final response = await transport.open(uri, address);
      if (_redirectStatuses.contains(response.status)) {
        await response.body.listen(null).cancel();
        final location = response.location;
        if (hop >= maxRedirects) throw const LinkPreviewRefused('too many redirects');
        if (location == null || location.isEmpty) throw const LinkPreviewRefused('redirect without a location');
        uri = uri.resolve(location);
        continue;
      }
      if (response.status != 200) {
        await response.body.listen(null).cancel();
        throw const LinkPreviewRefused('status');
      }
      if (!types.contains(response.mimeType)) {
        await response.body.listen(null).cancel();
        throw const LinkPreviewRefused('content type');
      }
      final length = response.contentLength;
      if (!cutAtLimit && length != null && length > maxBytes) {
        await response.body.listen(null).cancel();
        throw const LinkPreviewRefused('too large');
      }
      return LinkPreviewFetched(uri, await _read(response.body, maxBytes, cutAtLimit));
    }
  }

  /// The address to connect to for [uri]: all of its host's addresses must
  /// be public (an IP literal is checked as it is).
  Future<InternetAddress> _checkedAddress(Uri uri) async {
    if (uri.scheme != 'https' || uri.host.isEmpty || uri.userInfo.isNotEmpty) {
      throw const LinkPreviewRefused('not https');
    }
    final literal = InternetAddress.tryParse(uri.host);
    final addresses = literal != null ? [literal] : await _resolver(uri.host);
    if (addresses.isEmpty || !addresses.every(isPublicAddress)) {
      throw const LinkPreviewRefused('address not public');
    }
    return addresses.first;
  }

  static Future<Uint8List> _read(Stream<List<int>> body, int maxBytes, bool cutAtLimit) async {
    final out = BytesBuilder(copy: false);
    await for (final chunk in body) {
      final room = maxBytes - out.length;
      if (chunk.length > room) {
        if (!cutAtLimit) throw const LinkPreviewRefused('too large');
        out.add(chunk.sublist(0, room));
        break; // cancels the stream
      }
      out.add(chunk);
    }
    return out.takeBytes();
  }
}

/// The production transport: a dedicated HttpClient whose connections go to
/// the address the fetch checked — never to a name it would resolve again —
/// with TLS (SNI and certificate verification) for the original host. No
/// proxy, no cookies (HttpClient keeps none), a generic User-Agent, no
/// redirect followed.
class PinnedHttpTransport implements LinkPreviewTransport {
  static const String userAgent = 'Mozilla/5.0 (compatible)';

  final HttpClient _client = HttpClient();

  /// Host → the address checked for it in this fetch.
  final Map<String, InternetAddress> _checked = {};

  PinnedHttpTransport() {
    _client
      ..findProxy = ((_) => 'DIRECT')
      ..userAgent = userAgent
      ..autoUncompress = true;
    _client.connectionFactory = (Uri uri, String? proxyHost, int? proxyPort) async {
      final address = _checked[uri.host];
      if (proxyHost != null || address == null || uri.scheme != 'https') {
        throw const LinkPreviewRefused('connection not checked');
      }
      final task = await Socket.startConnect(address, uri.port);
      final secure = task.socket.then((socket) => SecureSocket.secure(socket, host: uri.host));
      return ConnectionTask.fromSocket(secure, task.cancel);
    };
  }

  @override
  Future<LinkPreviewHttpResponse> open(Uri uri, InternetAddress address) async {
    _checked[uri.host] = address;
    final request = await _client.getUrl(uri);
    request
      ..followRedirects = false
      ..persistentConnection = false;
    request.headers.set(HttpHeaders.acceptHeader, 'text/html, image/jpeg, image/png, image/webp, image/gif');
    final response = await request.close();
    return LinkPreviewHttpResponse(
      status: response.statusCode,
      location: response.headers.value(HttpHeaders.locationHeader),
      mimeType: response.headers.contentType?.mimeType.toLowerCase(),
      contentLength: response.contentLength >= 0 ? response.contentLength : null,
      body: response,
    );
  }

  @override
  void close() => _client.close(force: true);
}

/// The production thumbnailer: the header is read first
/// (ui.ImageDescriptor.encoded) and a source over [maxSourcePixels] is never
/// decoded; the image is decoded straight to at most 320 px on its longest
/// side and encoded as JPEG, at lower quality — then smaller — until it fits.
class FlutterThumbnailer implements LinkPreviewImageProcessor {
  const FlutterThumbnailer();

  static const int maxSourcePixels = 4096 * 4096;
  static const List<int> _sides = [320, 240, 160, 120];
  static const List<int> _qualities = [80, 65, 50, 35];

  @override
  Future<Uint8List?> thumbnail(Uint8List source, int maxBytes) async {
    final buffer = await ui.ImmutableBuffer.fromUint8List(source);
    ui.ImageDescriptor? descriptor;
    try {
      descriptor = await ui.ImageDescriptor.encoded(buffer);
      final w = descriptor.width;
      final h = descriptor.height;
      if (w <= 0 || h <= 0 || w * h > maxSourcePixels) return null;
      for (final side in _sides) {
        final longest = w > h ? w : h;
        final scale = longest > side ? side / longest : 1.0;
        final tw = (w * scale).round().clamp(1, side);
        final th = (h * scale).round().clamp(1, side);
        final png = await _decodeToPng(descriptor, tw, th);
        if (png == null) return null;
        for (final quality in _qualities) {
          final jpeg = await FlutterImageCompress.compressWithList(
            png,
            minWidth: tw,
            minHeight: th,
            quality: quality,
            format: CompressFormat.jpeg,
            keepExif: false,
          );
          if (jpeg.length <= maxBytes && isJpeg(jpeg)) return jpeg;
        }
      }
      return null;
    } finally {
      descriptor?.dispose();
      buffer.dispose();
    }
  }

  static Future<Uint8List?> _decodeToPng(ui.ImageDescriptor descriptor, int width, int height) async {
    final codec = await descriptor.instantiateCodec(targetWidth: width, targetHeight: height);
    try {
      final frame = await codec.getNextFrame();
      final image = frame.image;
      try {
        final data = await image.toByteData(format: ui.ImageByteFormat.png);
        return data?.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
      } finally {
        image.dispose();
      }
    } finally {
      codec.dispose();
    }
  }
}

final RegExp _metaTag = RegExp(r'<meta\b[^>]*>', caseSensitive: false);
final RegExp _attribute = RegExp('([a-zA-Z_:-]+)\\s*=\\s*(?:"([^"]*)"|\'([^\']*)\'|([^\\s"\'>]+))');
final RegExp _titleTag = RegExp(r'<title[^>]*>([\s\S]*?)</title>', caseSensitive: false);
final RegExp _entity = RegExp(r'&(#[0-9]{1,7}|#[xX][0-9a-fA-F]{1,6}|[a-zA-Z]{2,8});');
final RegExp _spaces = RegExp(r'\s+');

const Map<String, String> _namedEntities = {
  'amp': '&',
  'lt': '<',
  'gt': '>',
  'quot': '"',
  'apos': "'",
  'nbsp': ' ',
  'middot': '·',
  'ndash': '–',
  'mdash': '—',
  'hellip': '…',
};

String? _clean(String? raw) {
  if (raw == null) return null;
  final decoded = raw.replaceAllMapped(_entity, (m) {
    final name = m.group(1)!;
    if (name.startsWith('#')) {
      final hex = name.length > 1 && (name[1] == 'x' || name[1] == 'X');
      final code = int.tryParse(name.substring(hex ? 2 : 1), radix: hex ? 16 : 10);
      if (code == null || code <= 0 || code > 0x10FFFF || (code >= 0xD800 && code <= 0xDFFF)) return '';
      return String.fromCharCode(code);
    }
    return _namedEntities[name.toLowerCase()] ?? m.group(0)!;
  });
  final text = decoded.replaceAll(_spaces, ' ').trim();
  return text.isEmpty ? null : text;
}

/// The title, description, site name and image URL (as written) a page
/// gives in its Open Graph / Twitter / description meta tags and its title.
LinkPreviewPageMeta parseLinkPreviewHtml(String html) {
  final meta = <String, String>{};
  for (final tag in _metaTag.allMatches(html)) {
    final attrs = <String, String>{};
    for (final a in _attribute.allMatches(tag.group(0)!)) {
      attrs[a.group(1)!.toLowerCase()] = a.group(2) ?? a.group(3) ?? a.group(4) ?? '';
    }
    final key = (attrs['property'] ?? attrs['name'])?.toLowerCase();
    final content = attrs['content'];
    if (key == null || content == null) continue;
    meta.putIfAbsent(key, () => content);
  }
  final titleTag = _titleTag.firstMatch(html)?.group(1);
  return LinkPreviewPageMeta(
    title: _clean(meta['og:title']) ?? _clean(meta['twitter:title']) ?? _clean(titleTag),
    description: _clean(meta['og:description']) ?? _clean(meta['twitter:description']) ?? _clean(meta['description']),
    siteName: _clean(meta['og:site_name']),
    image: _clean(meta['og:image:secure_url']) ?? _clean(meta['og:image']) ?? _clean(meta['twitter:image']),
  );
}
