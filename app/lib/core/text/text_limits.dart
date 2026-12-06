/// @file        text_limits.dart
/// @description Length limits of what a user sends (SC-40, design 2026-11-30-audit-1130-fixes §2.2, decision D6),
///              counted in UTF-16 code units — the unit that decides the sealed size — and cut only at grapheme
///              boundaries (never half a surrogate pair, never half an emoji sequence).
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-01
/// @lastUpdated 2026-12-01
///
/// @functions
///  - truncateAtGrapheme(text, maxCodeUnits): the longest prefix of whole graphemes within the limit
///  - CodeUnitLengthFormatter: a text field formatter enforcing a code-unit limit
///
/// Notes:
///  - messageMaxCodeUnits 8,192: even with every character escaped as \uXXXX by JSON (6 bytes) the body
///    stays at 49,152 bytes, inside the 64 KiB sealed plaintext.
///  - Text set by code (controller.text = …) bypasses a formatter; the send path checks the sealed size
///    itself (sealedMessageFits / encodeSealedPlaintext).
library;

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart' show StringCharacters;

/// Longest message body, in UTF-16 code units (D6).
const int messageMaxCodeUnits = 8192;

/// Longest quoted preview carried with a reply.
const int replyPreviewMaxCodeUnits = 200;

/// The longest prefix of [text] made of whole graphemes and at most
/// [maxCodeUnits] UTF-16 code units long.
String truncateAtGrapheme(String text, int maxCodeUnits) {
  if (text.length <= maxCodeUnits) return text;
  final out = StringBuffer();
  var used = 0;
  for (final g in text.characters) {
    if (used + g.length > maxCodeUnits) break;
    out.write(g);
    used += g.length;
  }
  return out.toString();
}

/// Enforces [maxCodeUnits] on a text field. While an input method is
/// composing (Hangul, kana) nothing is cut — the same rule as
/// LengthLimitingTextInputFormatter — so a syllable is never broken.
class CodeUnitLengthFormatter extends TextInputFormatter {
  CodeUnitLengthFormatter(this.maxCodeUnits);

  final int maxCodeUnits;

  @override
  TextEditingValue formatEditUpdate(TextEditingValue oldValue, TextEditingValue newValue) {
    if (newValue.text.length <= maxCodeUnits) return newValue;
    if (newValue.composing.isValid && !newValue.composing.isCollapsed) return newValue;
    final text = truncateAtGrapheme(newValue.text, maxCodeUnits);
    final offset = newValue.selection.baseOffset.clamp(0, text.length);
    return TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: offset),
    );
  }
}
