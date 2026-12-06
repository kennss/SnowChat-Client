/// @file        link_preview.dart
/// @description A link preview as it travels inside a message (SC-39, design 2026-11-30-audit-1130-fixes §2.1): the
///              sender builds it while the message is written and sends it inside the E2EE payload; a receiver never
///              fetches anything — it shows only what came with the message, and only when it passes the acceptance
///              rules below. The same object for 1:1 and group (v2) messages.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-01
/// @lastUpdated 2026-12-01
///
/// @functions
///  - LinkPreview: url, title?, description?, siteName?, image? (JPEG bytes) and the host line taken from url
///  - LinkPreview.accept(raw, body): the receiver's rules — null when any of them fails (only the preview goes)
///  - LinkPreview.toWire(): the inner-JSON object, padded with `pad` to exactly linkPreviewWireBytes of UTF-8
///  - LinkPreview.toStored(): what a message row keeps (no pad)
///  - LinkPreview.imageBudget(): the largest JPEG that still fits the wire object next to the given text fields
///  - LinkPreview.firstUrlIn(text): the first https URL of a text, as it is written there
///  - withLinkPreview(metadata, preview): a message's metadata with the preview this device accepted (a peer's own
///    metadata key of that name is dropped)
///  - isJpeg(bytes): the JPEG signature
///
/// Notes:
///  - Wire format (fixed — no compatibility branches): inner JSON field `linkPreview` =
///    {url, title?, description?, siteName?, image?, pad}. `image` is base64 JPEG, left out when there is none.
///    `pad` is random base64-alphabet text making the serialized object exactly 24,576 UTF-8 bytes, so that a
///    thumbnail, the length or the language of a title never shows in the envelope size.
///  - Limits are UTF-16 code units (the unit of SC-40 §2.2): url 2,048, title 200, description 300,
///    siteName 100. Image at most 16 KiB of JPEG.
///  - The url must be https and appear verbatim in the message body (Signal's rule): tapping the card opens a
///    link the user can read in the message itself.
///  - `pad` is never read and never stored (a row would otherwise keep 24 KB per preview).
///  - siteName is the sender's text: it is never put where the host line goes — the host is derived from url.
///  - Pure Dart (no Flutter): read by the 1:1 decrypt and the group sink alike.
///  - Nothing here logs: URLs and titles come from messages.
library;

import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

/// Size of the serialized wire object, in UTF-8 bytes (§2.1-2).
const int linkPreviewWireBytes = 24576;

/// Field limits, in UTF-16 code units (§2.1-3).
const int linkPreviewUrlMax = 2048;
const int linkPreviewTitleMax = 200;
const int linkPreviewDescriptionMax = 300;
const int linkPreviewSiteNameMax = 100;

/// Largest thumbnail, in bytes of JPEG.
const int linkPreviewImageMaxBytes = 16 * 1024;

/// The inner-JSON field of a message that carries the wire object.
const String linkPreviewWireKey = 'linkPreview';

/// The key a message row's metadata keeps an accepted preview under.
const String linkPreviewMetadataKey = 'linkPreview';

const String _base64Alphabet = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';

/// Whether [bytes] start with the JPEG signature (SOI + a marker: FF D8 FF).
bool isJpeg(List<int> bytes) => bytes.length >= 3 && bytes[0] == 0xFF && bytes[1] == 0xD8 && bytes[2] == 0xFF;

/// [metadata] (a message's, as its sender gave it) without any key named
/// [linkPreviewMetadataKey] — a peer cannot put one there — and with
/// [preview] under it when this device accepted one. Null when nothing is
/// left.
Map<String, dynamic>? withLinkPreview(Map<String, dynamic>? metadata, LinkPreview? preview) {
  final out = <String, dynamic>{...?metadata}..remove(linkPreviewMetadataKey);
  if (preview != null) out[linkPreviewMetadataKey] = preview.toStored();
  return out.isEmpty ? null : out;
}

class LinkPreview {
  /// The link, exactly as it is written in the message body.
  final String url;
  final String? title;
  final String? description;
  final String? siteName;

  /// The thumbnail: JPEG, at most [linkPreviewImageMaxBytes].
  final Uint8List? image;

  /// Throws [ArgumentError] when a field breaks the rules of [accept]
  /// (apart from "in the body", which needs the message).
  LinkPreview({required this.url, this.title, this.description, this.siteName, this.image}) {
    if (!_validUrl(url)) throw ArgumentError('link preview: url');
    if (!_within(title, linkPreviewTitleMax) ||
        !_within(description, linkPreviewDescriptionMax) ||
        !_within(siteName, linkPreviewSiteNameMax)) {
      throw ArgumentError('link preview: a text field is too long');
    }
    final img = image;
    if (img != null && (img.length > linkPreviewImageMaxBytes || !isJpeg(img))) {
      throw ArgumentError('link preview: image');
    }
  }

  /// The host the card shows, derived from [url] (never [siteName]).
  String get host => Uri.parse(url).host;

  /// What a message row keeps: the fields, no `pad`.
  Map<String, dynamic> toStored() => _fields(image == null ? null : base64Encode(image!));

  /// The wire object: the fields and `pad`, exactly [linkPreviewWireBytes]
  /// of UTF-8 once serialized. Throws [StateError] when the fields alone are
  /// larger — the builder never makes such a preview ([imageBudget]).
  Map<String, dynamic> toWire() {
    final fields = toStored();
    final padLength = linkPreviewWireBytes - _serializedLength({...fields, 'pad': ''});
    if (padLength < 0) throw StateError('link preview: larger than the wire object');
    final random = Random.secure();
    final pad = String.fromCharCodes(
      List.generate(padLength, (_) => _base64Alphabet.codeUnitAt(random.nextInt(_base64Alphabet.length))),
    );
    return {...fields, 'pad': pad};
  }

  /// Whether the wire object can carry these fields.
  bool get fitsWire => _serializedLength({...toStored(), 'pad': ''}) <= linkPreviewWireBytes;

  /// The largest JPEG (bytes) that still fits the wire object next to these
  /// text fields — at most [linkPreviewImageMaxBytes]; 0 when none fits.
  static int imageBudget({required String url, String? title, String? description, String? siteName}) {
    final text = LinkPreview(url: url, title: title, description: description, siteName: siteName);
    final free = linkPreviewWireBytes - _serializedLength({...text._fields(''), 'pad': ''});
    if (free <= 0) return 0;
    final bytes = (free ~/ 4) * 3;
    return bytes > linkPreviewImageMaxBytes ? linkPreviewImageMaxBytes : bytes;
  }

  Map<String, dynamic> _fields(String? imageBase64) => {
    'url': url,
    'title': ?title,
    'description': ?description,
    'siteName': ?siteName,
    'image': ?imageBase64,
  };

  static int _serializedLength(Map<String, dynamic> object) => utf8.encode(jsonEncode(object)).length;

  static bool _within(String? value, int max) => value == null || value.length <= max;

  static bool _validUrl(String url) {
    if (url.isEmpty || url.length > linkPreviewUrlMax) return false;
    final uri = Uri.tryParse(url);
    return uri != null && uri.scheme == 'https' && uri.host.isNotEmpty && uri.userInfo.isEmpty;
  }

  /// The receiver's rules (§2.1-3) on [raw] — a wire object or a stored
  /// one — for a message whose text is [body]. Null when any rule fails:
  /// not an object; url not https, not in [body] verbatim or too long; a text
  /// field not a string or over its limit; an image that is not base64 of a
  /// JPEG of at most 16 KiB. `pad` and unknown keys are ignored.
  static LinkPreview? accept(Object? raw, String body) {
    if (raw is! Map) return null;
    final url = raw['url'];
    final title = raw['title'];
    final description = raw['description'];
    final siteName = raw['siteName'];
    final image = raw['image'];
    if (url is! String || !_validUrl(url) || !body.contains(url)) return null;
    if ((title != null && title is! String) ||
        (description != null && description is! String) ||
        (siteName != null && siteName is! String) ||
        (image != null && image is! String)) {
      return null;
    }
    Uint8List? jpeg;
    if (image is String) {
      // base64 of 16 KiB is 21,848 characters: anything longer is refused
      // before it is decoded.
      if (image.length > ((linkPreviewImageMaxBytes + 2) ~/ 3) * 4) return null;
      try {
        jpeg = base64Decode(image);
      } on FormatException {
        return null;
      }
      if (jpeg.length > linkPreviewImageMaxBytes || !isJpeg(jpeg)) return null;
    }
    try {
      return LinkPreview(
        url: url,
        title: title as String?,
        description: description as String?,
        siteName: siteName as String?,
        image: jpeg,
      );
    } on ArgumentError {
      return null;
    }
  }

  /// A preview kept in a message row's [metadata], checked again against
  /// [body] (the same rules as on arrival). Null when there is none.
  static LinkPreview? fromMetadata(Map<String, dynamic>? metadata, String body) =>
      metadata == null ? null : accept(metadata[linkPreviewMetadataKey], body);

  /// URLs the composer previews: https only, as written in the text.
  static final RegExp _urlPattern = RegExp(r'https://[^\s<>\[\]{}|\\^`"]+', caseSensitive: false);

  /// Characters that end a sentence rather than a link.
  static const String _trailing = '.,;:!?)\'"';

  /// The first https URL in [text], as written there (trailing sentence
  /// punctuation left out), or null.
  static String? firstUrlIn(String text) {
    for (final match in _urlPattern.allMatches(text)) {
      var url = match.group(0)!;
      while (url.isNotEmpty && _trailing.contains(url[url.length - 1])) {
        url = url.substring(0, url.length - 1);
      }
      if (_validUrl(url)) return url;
    }
    return null;
  }
}
