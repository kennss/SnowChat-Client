/// @file        peer_alias.dart
/// @description The name this user gives an account on this device (design
///              2026-12-07-nickname-rename-notice-alias §4): the input rules. The name is seen
///              only here and need not be unique, so the server's nickname rules (NFKC, look-alike
///              skeletons) do not apply — only what would make it lie about the screen: control
///              characters and bidirectional controls are refused, runs of whitespace become one
///              space, at most [peerAliasMaxChars] characters.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-07
/// @lastUpdated 2026-12-07
///
/// @functions
///  - normalizePeerAlias(raw): the name to store, a clear, or a refusal
///  - PeerAliasInput / PeerAliasName / PeerAliasCleared / PeerAliasRefused: its outcome
///
/// Notes:
///  - A character is a grapheme cluster (an emoji with a ZWJ is one), as the user counts.
library;

import 'package:flutter/widgets.dart' show StringCharacters;

/// The longest name, in characters (grapheme clusters).
const int peerAliasMaxChars = 32;

/// What the user typed, read as a name.
sealed class PeerAliasInput {
  const PeerAliasInput();
}

/// A name to store (normalized, not empty).
final class PeerAliasName extends PeerAliasInput {
  final String alias;
  const PeerAliasName(this.alias);
}

/// Nothing left after trimming: the name is removed.
final class PeerAliasCleared extends PeerAliasInput {
  const PeerAliasCleared();
}

enum PeerAliasRefusal {
  /// Longer than [peerAliasMaxChars] characters.
  tooLong,

  /// Holds a control or a bidirectional control character.
  notAllowed,
}

final class PeerAliasRefused extends PeerAliasInput {
  final PeerAliasRefusal reason;
  const PeerAliasRefused(this.reason);
}

final RegExp _whitespaceRun = RegExp(r'\s+');

/// Whether [rune] is a C0 / C1 control or a character that changes the
/// direction of the text around it (marks, embeddings, overrides, isolates,
/// the Arabic letter mark).
bool _refusedRune(int rune) =>
    rune < 0x20 ||
    (rune >= 0x7F && rune <= 0x9F) ||
    rune == 0x061C ||
    rune == 0x200E ||
    rune == 0x200F ||
    (rune >= 0x202A && rune <= 0x202E) ||
    (rune >= 0x2066 && rune <= 0x2069);

/// [raw] as a name: trimmed, every run of whitespace (a line break included)
/// one space; empty → [PeerAliasCleared]; a refused character or more than
/// [peerAliasMaxChars] characters → [PeerAliasRefused].
PeerAliasInput normalizePeerAlias(String raw) {
  final name = raw.trim().replaceAll(_whitespaceRun, ' ');
  if (name.isEmpty) return const PeerAliasCleared();
  if (name.runes.any(_refusedRune)) {
    return const PeerAliasRefused(PeerAliasRefusal.notAllowed);
  }
  if (name.characters.length > peerAliasMaxChars) {
    return const PeerAliasRefused(PeerAliasRefusal.tooLong);
  }
  return PeerAliasName(name);
}
