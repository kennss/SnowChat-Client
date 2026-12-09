/// @file        chat_route.dart
/// @description The path of a chat room for navigation that starts outside a
///              screen — a notification tap, the in-app message banner. Only
///              the two room id forms the app has are let through: a 1:1
///              room is the peer's snowId, a group protocol v2 room is its
///              64-hex group id (R-02, finding F-05).
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-09
/// @lastUpdated 2026-12-09
///
/// @functions
///  - chatRoutePath(roomId): `/chat/<roomId>` for a well-formed room id, else null.
///
/// Notes:
///  - A value that is neither form is refused, not cleaned: a dot segment or a
///    percent-encoded separator could otherwise be normalised out of /chat/
///    into another screen (Dart Uri resolves "../" in a path).
library;

import '../core/crypto/identity_binding.dart';
import '../core/group_v2/gv2_codec.dart' show gv2IsGroupId;

/// `/chat/<roomId>` when [roomId] is a snowId or a v2 group id; null otherwise.
String? chatRoutePath(String? roomId) {
  if (roomId == null) return null;
  if (!IdentityBindingV1.isValidSnowId(roomId) && !gv2IsGroupId(roomId)) {
    return null;
  }
  return '/chat/${Uri.encodeComponent(roomId)}';
}
