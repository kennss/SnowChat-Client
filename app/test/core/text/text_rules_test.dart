/// @file        text_rules_test.dart
/// @description The app's tables of the text rules (lib/core/text/text_tables.dart, design
///              2026-12-23-closing-design §3) against the vectors the server's test reads too
///              (test/fixtures/text_rules_v1.json): with these tables and the plain algorithms of The Unicode
///              Standard, Dart gives what the server gives — normalization, case folding, confusable prototypes and
///              both nickname keys for every code point; nicknames, titles, bodies, times, search forms and every
///              emoji sequence of the Unicode version.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-23
/// @lastUpdated 2026-12-23
///
/// @functions
///  - _Rules: the algorithms over TextTables, as server/src/text/{unicode,rules,nickKeys}.ts has them. They live in
///    this test until the app checks names itself (stage 2 of the design), which moves them to lib/core/text/.
///  - _digest(fn): SHA-256 over "CP:result" of every code point the function changes, as the generator makes it.
library;

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:snowchat/core/text/text_tables.dart';

int _hex(String s) => int.parse(s, radix: 16);

class _Ranges {
  final List<int> _bounds = [];

  _Ranges(String table) {
    for (final part in table.split('|')) {
      final ends = part.split('-');
      _bounds
        ..add(_hex(ends.first))
        ..add(_hex(ends.last));
    }
  }

  bool has(int cp) {
    var lo = 0;
    var hi = _bounds.length ~/ 2 - 1;
    while (lo <= hi) {
      final mid = (lo + hi) >> 1;
      if (cp < _bounds[mid * 2]) {
        hi = mid - 1;
      } else if (cp > _bounds[mid * 2 + 1]) {
        lo = mid + 1;
      } else {
        return true;
      }
    }
    return false;
  }
}

class _Rules {
  static const int _sBase = 0xAC00, _lBase = 0x1100, _vBase = 0x1161, _tBase = 0x11A7;
  static const int _lCount = 19, _vCount = 21, _tCount = 28;
  static const int _nCount = _vCount * _tCount, _sCount = _lCount * _nCount;
  static const int _zwj = 0x200D, _vs16 = 0xFE0F;

  final Map<int, (bool, List<int>)> _decompositions = {};
  final Map<(int, int), int> _compositions = {};
  final Map<int, int> _classes = {};
  final Map<int, List<int>> _folds = _mapped(TextTables.caseFolds);
  final Map<int, List<int>> _confusables = _mapped(TextTables.confusables);
  final _Ranges _trimmed = _Ranges(TextTables.nickTrimmed);
  final _Ranges _allowed = _Ranges(TextTables.nickAllowed);
  final _Ranges _nonspacing = _Ranges(TextTables.nonspacingMarks);
  final _Ranges _otherMarks = _Ranges(TextTables.otherMarks);
  final _Ranges _invisible = _Ranges(TextTables.invisible);
  final _Ranges _bodyForbidden = _Ranges(TextTables.bodyForbidden);
  final _Ranges _titleForbidden = _Ranges(TextTables.titleForbidden);

  _Rules() {
    for (final entry in TextTables.decompositions.split('|')) {
      final at = entry.indexOf(RegExp('[:!~]'));
      final from = _hex(entry.substring(0, at));
      final to = entry.substring(at + 1).split(' ').map(_hex).toList();
      _decompositions[from] = (entry[at] != '~', to);
      if (entry[at] == ':') _compositions[(to[0], to[1])] = from;
    }
    for (final entry in TextTables.combiningClasses.split('|')) {
      final [range, ccc] = entry.split(':');
      final ends = range.split('-').map(_hex);
      for (var cp = ends.first; cp <= ends.last; cp++) {
        _classes[cp] = int.parse(ccc);
      }
    }
  }

  static Map<int, List<int>> _mapped(String table) => {
        for (final entry in table.split('|'))
          _hex(entry.split(':').first): entry.split(':').last.split(' ').map(_hex).toList(),
      };

  void _decompose(int cp, bool compat, List<int> out) {
    final s = cp - _sBase;
    if (s >= 0 && s < _sCount) {
      out
        ..add(_lBase + s ~/ _nCount)
        ..add(_vBase + (s % _nCount) ~/ _tCount);
      if (s % _tCount != 0) out.add(_tBase + s % _tCount);
      return;
    }
    final d = _decompositions[cp];
    if (d == null || (!d.$1 && !compat)) {
      out.add(cp);
      return;
    }
    for (final part in d.$2) {
      _decompose(part, compat, out);
    }
  }

  void _reorder(List<int> cps) {
    for (var i = 1; i < cps.length; i++) {
      final cp = cps[i];
      final ccc = _classes[cp] ?? 0;
      if (ccc == 0) continue;
      var j = i;
      while (j > 0 && (_classes[cps[j - 1]] ?? 0) > ccc) {
        cps[j] = cps[j - 1];
        j--;
      }
      cps[j] = cp;
    }
  }

  int? _composed(int a, int b) {
    final l = a - _lBase, v = b - _vBase;
    if (l >= 0 && l < _lCount && v >= 0 && v < _vCount) return _sBase + (l * _vCount + v) * _tCount;
    final s = a - _sBase, t = b - _tBase;
    if (s >= 0 && s < _sCount && s % _tCount == 0 && t > 0 && t < _tCount) return a + t;
    return _compositions[(a, b)];
  }

  List<int> _compose(List<int> cps) {
    final out = <int>[];
    var starter = -1;
    var lastClass = 0;
    for (final cp in cps) {
      final ccc = _classes[cp] ?? 0;
      if (starter >= 0 && (out.length - 1 == starter || (lastClass != 0 && lastClass < ccc))) {
        final c = _composed(out[starter], cp);
        if (c != null) {
          out[starter] = c;
          continue;
        }
      }
      if (ccc == 0) starter = out.length;
      lastClass = ccc;
      out.add(cp);
    }
    return out;
  }

  String normalize(String text, {required bool compose, required bool compat}) {
    final cps = <int>[];
    for (final cp in text.runes) {
      _decompose(cp, compat, cps);
    }
    _reorder(cps);
    return String.fromCharCodes(compose ? _compose(cps) : cps);
  }

  String nfc(String s) => normalize(s, compose: true, compat: false);
  String nfd(String s) => normalize(s, compose: false, compat: false);
  String nfkc(String s) => normalize(s, compose: true, compat: true);
  String nfkd(String s) => normalize(s, compose: false, compat: true);

  static String _replaced(String text, Map<int, List<int>> map) =>
      String.fromCharCodes([for (final cp in text.runes) ...(map[cp] ?? [cp])]);

  String fold(String s) => _replaced(s, _folds);
  String prototypes(String s) => _replaced(s, _confusables);
  String searchForm(String s) => fold(nfkc(s)).replaceAll('i\u{307}', 'i');

  static String _drop(String s) => String.fromCharCodes(s.runes.where((cp) => cp != _zwj && cp != _vs16));

  String keyA(String nick) => nfd(prototypes(_drop(nfd(fold(nfkc(nick))))));

  String keyB(String nick) {
    var b = _drop(nfd(nfkc(nick)));
    for (var round = 0; round < 9; round++) {
      final next = nfd(fold(prototypes(b)));
      if (next == b) return b;
      b = next;
    }
    throw StateError('a nickname key does not settle');
  }

  static bool _wellFormed(String s) => !s.runes.any((cp) => cp >= 0xD800 && cp <= 0xDFFF);

  bool _marksFit(List<int> cps) {
    if (cps.isNotEmpty && cps.first != _zwj && (_nonspacing.has(cps.first) || _otherMarks.has(cps.first))) return false;
    var marks = 0;
    for (final cp in cps) {
      if (_nonspacing.has(cp)) {
        if (++marks > TextTables.maxMarks) return false;
      } else if (!_otherMarks.has(cp)) {
        marks = 0;
      }
    }
    return true;
  }

  /// The stored form, or why it is refused.
  ({String? nick, String? reason}) nick(String raw) {
    const invalid = (nick: null, reason: 'invalid');
    if (!_wellFormed(raw) || raw.contains(String.fromCharCode(0))) return invalid;
    var cps = nfkc(raw).runes.toList();
    var start = 0, end = cps.length;
    while (start < end && _trimmed.has(cps[start])) {
      start++;
    }
    while (end > start && _trimmed.has(cps[end - 1])) {
      end--;
    }
    final form = String.fromCharCodes(cps.sublist(start, end)).replaceAll(RegExp(' {2,}'), ' ');
    if (form.isEmpty) return (nick: null, reason: 'empty');
    if (utf8.encode(form).length > TextTables.nickMaxBytes) return (nick: null, reason: 'tooLong');
    cps = form.runes.toList();
    if (!cps.every(_allowed.has) || !_marksFit(cps) || keyA(form).isEmpty) return invalid;
    return (nick: form, reason: null);
  }

  bool body(String text) => _wellFormed(text) && !text.runes.any(_bodyForbidden.has);

  bool title(String text) {
    final cps = text.runes.toList();
    return body(text) && !cps.any(_titleForbidden.has) && !cps.every(_invisible.has) && _marksFit(cps);
  }

  bool time(num value, int nowMs) =>
      value is int && value >= TextTables.timeMinMs && value <= nowMs + TextTables.timeAheadMs;
}

String _hexOf(int cp) => cp.toRadixString(16).toUpperCase().padLeft(4, '0');

String _digest(String Function(String) fn) {
  final out = StringBuffer();
  for (var cp = 0; cp <= 0x10FFFF; cp++) {
    if (cp >= 0xD800 && cp <= 0xDFFF) continue;
    final ch = String.fromCharCode(cp);
    final result = fn(ch);
    if (result != ch) out.write('${_hexOf(cp)}:${result.runes.map(_hexOf).join(' ')}\n');
  }
  return sha256.convert(ascii.encode(out.toString())).toString();
}

void main() {
  final v = jsonDecode(File('test/fixtures/text_rules_v1.json').readAsStringSync()) as Map<String, dynamic>;
  List<Map<String, dynamic>> cases(String name) => (v[name] as List).cast<Map<String, dynamic>>();
  final rules = _Rules();

  test('the tables are the ones the vectors were made with', () {
    expect(TextTables.tablesId, v['tablesId']);
    expect(TextTables.unicodeVersion, v['unicode']);
  });

  test('every code point: normalization, folding, prototypes and both keys', () {
    final fns = <String, String Function(String)>{
      'nfd': rules.nfd,
      'nfc': rules.nfc,
      'nfkd': rules.nfkd,
      'nfkc': rules.nfkc,
      'fold': rules.fold,
      'prototypes': rules.prototypes,
      'keyA': rules.keyA,
      'keyB': rules.keyB,
    };
    expect({for (final e in fns.entries) e.key: _digest(e.value)}, v['digests']);
  });

  test('normalization of sequences', () {
    for (final n in cases('normalize')) {
      final s = n['text'] as String;
      expect([rules.nfc(s), rules.nfd(s), rules.nfkc(s), rules.nfkd(s)], [n['nfc'], n['nfd'], n['nfkc'], n['nfkd']]);
    }
  });

  test('nicknames: the stored form and its keys, or why it is refused', () {
    for (final n in cases('nick')) {
      final r = rules.nick(n['raw'] as String);
      expect((r.nick, r.reason), (n['nick'], n['reason']), reason: jsonEncode(n));
      if (r.nick != null) expect((rules.keyA(r.nick!), rules.keyB(r.nick!)), (n['a'], n['b']), reason: jsonEncode(n));
    }
  });

  test('names that are the same and names that are not', () {
    for (final p in cases('sameNick')) {
      final x = p['x'] as String, y = p['y'] as String;
      final same = {rules.keyA(x), rules.keyB(x)}.intersection({rules.keyA(y), rules.keyB(y)}).isNotEmpty;
      expect(same, p['same'], reason: jsonEncode(p));
    }
  });

  test('titles, bodies, times and search forms', () {
    for (final t in cases('title')) {
      expect(rules.title(t['text'] as String), t['ok'], reason: jsonEncode(t));
    }
    for (final t in cases('body')) {
      expect(rules.body(t['text'] as String), t['ok'], reason: jsonEncode(t));
    }
    final time = v['time'] as Map<String, dynamic>;
    for (final t in (time['cases'] as List).cast<Map<String, dynamic>>()) {
      expect(rules.time(t['value'] as num, time['nowMs'] as int), t['ok'], reason: jsonEncode(t));
    }
    for (final s in cases('search')) {
      expect(rules.searchForm(s['text'] as String), s['form']);
    }
  });

  test('every emoji sequence of the Unicode version', () {
    final emoji = v['emoji'] as Map<String, dynamic>;
    Iterable<String> sequences(String key) =>
        (emoji[key] as String).split(' ').map((s) => String.fromCharCodes(s.split('-').map(_hex)));
    for (final s in sequences('nickAccepted')) {
      expect(rules.nick(s).nick, isNotNull, reason: s.runes.map(_hexOf).join(' '));
    }
    for (final s in sequences('nickRefused')) {
      expect(rules.nick(s).nick, isNull, reason: s.runes.map(_hexOf).join(' '));
    }
  });
}
