/// @file        invite_code.dart
/// @description The one place a community invite code is checked and turned into
///              the internal /invite route (SC-60). A code is what the server makes:
///              12 lower-case hex characters (ChannelService.createInvite:
///              uuidv4 without dashes, first 12). Anything else — in particular a
///              decoded deeplink segment carrying "../" or "?" — is refused, so an
///              invite link can open the invite preview and nothing else.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-06
/// @lastUpdated 2026-12-06
///
/// @functions
///  - normalizeInviteCode(raw): the code trimmed and lower-cased, or null when it is not 12 hex
///  - invitePath(code): the internal /invite/<code> route of a normalized code
library;

final RegExp _inviteCodePattern = RegExp(r'^[0-9a-f]{12}$');

/// [raw] trimmed and lower-cased when it is an invite code (12 hex
/// characters), else null.
String? normalizeInviteCode(String raw) {
  final code = raw.trim().toLowerCase();
  return _inviteCodePattern.hasMatch(code) ? code : null;
}

/// The internal route of [code], which must come from [normalizeInviteCode].
/// Encoded all the same: the route never carries a raw value.
String invitePath(String code) {
  final normalized = normalizeInviteCode(code);
  if (normalized == null) {
    throw ArgumentError.value(code, 'code', 'not an invite code');
  }
  return '/invite/${Uri.encodeComponent(normalized)}';
}
