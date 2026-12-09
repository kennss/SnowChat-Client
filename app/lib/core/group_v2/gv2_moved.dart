/// @file        gv2_moved.dart
/// @description Group protocol v2 — the "moved" notice (design 2026-12-08-enterprise-admin-hidden-communities
///              §6.6, appendix A.9): a content message whose app payload is {"type":"gv2_moved","v":1}. A
///              member that started a group over sends it into the old group; a member's app that takes it
///              closes the old group for writing and pairs it with the invite of the same sender. It is the only
///              content a roster (a community) carries.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-09
/// @lastUpdated 2026-12-09
///
/// @functions
///  - gv2MovedPayload(): the app payload of a moved notice of this build's version
///  - gv2MovedKindOf(payload): whether an app payload is a moved notice this build reads, one of a
///    version it does not read, or no moved notice at all
///
/// Notes:
///  - The payload names nothing — not the new group, not the old one: the receiver pairs it with a
///    waiting invite of the same sender and kind (design §6.6). The sender is the envelope's
///    authenticated sender.
///  - Exactly the two keys of version 1; anything else of type gv2_moved is a version this build
///    does not read and is dropped — never shown as a message.
library;

import 'dart:convert';
import 'dart:typed_data';

/// The app payload type of a moved notice.
const String gv2MovedType = 'gv2_moved';

/// The version this build writes and reads.
const int gv2MovedVersion = 1;

/// What an app payload is, as far as the moved notice goes.
enum Gv2MovedKind {
  /// Not a moved notice: an ordinary message.
  none,

  /// A moved notice of this build's version.
  moved,

  /// Of type gv2_moved, but not a version (or shape) this build reads.
  unknown,
}

/// The app payload of a moved notice: {"type":"gv2_moved","v":1}.
Uint8List gv2MovedPayload() =>
    Uint8List.fromList(utf8.encode(jsonEncode({'type': gv2MovedType, 'v': gv2MovedVersion})));

/// What [payload] (an app message payload, UTF-8 JSON) is.
Gv2MovedKind gv2MovedKindOf(List<int> payload) {
  final Object? decoded;
  try {
    decoded = jsonDecode(utf8.decode(payload));
  } on FormatException {
    return Gv2MovedKind.none;
  }
  if (decoded is! Map || decoded['type'] != gv2MovedType) return Gv2MovedKind.none;
  return decoded.length == 2 && decoded['v'] == gv2MovedVersion
      ? Gv2MovedKind.moved
      : Gv2MovedKind.unknown;
}
