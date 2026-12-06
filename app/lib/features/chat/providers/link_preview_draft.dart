/// @file        link_preview_draft.dart
/// @description The link preview of the message being written (SC-39, design 2026-11-30-audit-1130-fixes §2.1-4): the
///              first https link of the text is previewed while the user writes — after a short pause, only while
///              the "Link Previews" switch is on — and shown above the input. At send the message takes the preview
///              only if it is ready then: sending never waits for one (waiting would delay the message by up to the
///              fetch deadline, or let a later message go first).
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-01
/// @lastUpdated 2026-12-01
///
/// @functions
///  - LinkPreviewDraft.textChanged(text): follow the text — a new link starts a preview, no link clears it
///  - LinkPreviewDraft.takeFor(text): the ready preview whose link is in the sent text, or null; the draft starts over
///  - LinkPreviewDraft.dismiss(): the user closed the card — this link is not previewed again while it stays
///
/// Notes:
///  - A preview that comes back after the text moved on (another link, or the message was sent) is dropped
///    (a generation counter), so it can never go with a later message.
///  - Nothing here logs: links come from the user's text.
library;

import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../../core/link_preview/link_preview.dart';

class LinkPreviewDraft extends ChangeNotifier {
  LinkPreviewDraft({
    required Future<LinkPreview?> Function(String url) build,
    required Future<bool> Function() enabled,
    this.pause = const Duration(milliseconds: 600),
  })  : _build = build,
        _enabled = enabled;

  /// How long the text must rest on a link before it is previewed.
  final Duration pause;

  final Future<LinkPreview?> Function(String url) _build;
  final Future<bool> Function() _enabled;

  String? _url;
  String? _dismissed;
  LinkPreview? _ready;
  bool _loading = false;
  int _generation = 0;
  Timer? _timer;
  bool _disposed = false;

  /// The link being previewed (loading or ready), or null.
  String? get url => _url;

  /// The preview, once it is ready.
  LinkPreview? get ready => _ready;

  /// Whether a preview is being built for [url].
  bool get loading => _loading;

  /// The text changed: a new first link starts a preview (after [pause]);
  /// no link — or the one the user closed — shows nothing.
  void textChanged(String text) {
    final url = LinkPreview.firstUrlIn(text);
    if (url == _url) return;
    _restart(url);
    if (url != null && url != _dismissed) {
      final generation = _generation;
      _timer = Timer(pause, () => unawaited(_start(url, generation)));
    }
    _notify();
  }

  Future<void> _start(String url, int generation) async {
    if (!await _enabled() || generation != _generation || _disposed) return;
    _loading = true;
    _notify();
    LinkPreview? preview;
    try {
      preview = await _build(url);
    } catch (_) {
      preview = null;
    }
    if (generation != _generation || _disposed) return;
    _loading = false;
    _ready = preview;
    _notify();
  }

  /// The preview to send with [text]: the one ready now, when its link is in
  /// [text] — never waited for. The draft starts over either way.
  LinkPreview? takeFor(String text) {
    final ready = _ready;
    _dismissed = null;
    _restart(null);
    _notify();
    return ready != null && text.contains(ready.url) ? ready : null;
  }

  /// The user closed the card: nothing for this link until the text moves
  /// to another one.
  void dismiss() {
    final url = _url;
    _restart(url);
    _dismissed = url;
    _notify();
  }

  void _restart(String? url) {
    _timer?.cancel();
    _timer = null;
    _generation++;
    _url = url;
    _ready = null;
    _loading = false;
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _timer?.cancel();
    _generation++;
    super.dispose();
  }
}
