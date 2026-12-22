/// @file        trusted_time.dart
/// @description The time that secrets kept by age go by (design Documentation/TO-DO/2026-12-22-audit-fixes-design.md §7,
///              P-18): the phone's clock and the server's, so that neither alone can make this device delete something early.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-22
/// @lastUpdated 2026-12-22
///
/// @functions
///  - TrustedTime.sawServer(ms): the server's time, from an answer of this run
///  - TrustedTime.stampMs: the later of the two clocks — what a record is dated with
///  - TrustedTime.deletionMs: the earlier of the two — what an age is measured with; null before a server time was seen
///  - Stamp.now / settled / olderThan: the date of one record
///
/// Notes:
///  - Nothing is deleted by age before the server's time was seen in this run.
///  - Between answers the server's time goes on with a monotonic clock. Where that clock stands still while the phone
///    sleeps, ages come out shorter — later deletion, never earlier.
///  - A date written before the server's time was known is not sure: it is written again once it is.
library;

import 'package:flutter/foundation.dart' show visibleForTesting;

abstract final class TrustedTime {
  /// The phone's clock (tests move it).
  @visibleForTesting
  static DateTime Function() phone = DateTime.now;

  static int? _serverMs;
  static final Stopwatch _sinceServer = Stopwatch();

  static void sawServer(int ms) {
    _serverMs = ms;
    _sinceServer
      ..reset()
      ..start();
  }

  static bool get serverKnown => _serverMs != null;

  static int get _phoneMs => phone().millisecondsSinceEpoch;

  /// The phone's own clock, for a claim of the server that its own time must not back.
  static int get phoneMs => _phoneMs;
  static int? get _serverNowMs => _serverMs == null ? null : _serverMs! + _sinceServer.elapsedMilliseconds;

  static int get stampMs {
    final server = _serverNowMs, own = _phoneMs;
    return server != null && server > own ? server : own;
  }

  static int? get deletionMs {
    final server = _serverNowMs, own = _phoneMs;
    return server == null || server < own ? server : own;
  }

  @visibleForTesting
  static void reset() {
    phone = DateTime.now;
    _serverMs = null;
    _sinceServer
      ..stop()
      ..reset();
  }
}

/// The date of a record that is deleted by its age.
class Stamp {
  final int ms;

  /// False: written before the server's time was known.
  final bool sure;

  const Stamp(this.ms, {this.sure = true});

  factory Stamp.now() => Stamp(TrustedTime.stampMs, sure: TrustedTime.serverKnown);

  /// This date once the server's time is known: one that was not sure, or lies ahead of both clocks, becomes now.
  Stamp settled() {
    if (!TrustedTime.serverKnown) return this;
    final now = TrustedTime.stampMs;
    return !sure || ms > now ? Stamp(now) : this;
  }

  bool olderThan(Duration age) {
    final now = TrustedTime.deletionMs;
    return sure && now != null && now - ms > age.inMilliseconds;
  }
}
