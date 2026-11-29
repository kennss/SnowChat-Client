/// @file        delivery_receipts.dart
/// @description A-15 / SC-35 — the delivered mark of a 1:1 message is the recipient device's to
///              give, once the message is stored: a sealed delivery receipt to its sender. This
///              batcher collects the stored messages per sender and sends them as few receipts as it
///              can, and only to accounts this user chose — a stranger gets no receipt, so a message
///              cannot be used to see whether this app is online.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-11-29
/// @lastUpdated 2026-11-29
///
/// @functions
///  - DeliveryReceiptBatcher.add(peer, messageId): a message of [peer] is stored
///  - DeliveryReceiptBatcher.flush(): send what may go now; the rest waits
///  - DeliveryReceiptBatcher.dispose(): stop the timer, drop what is collected
///
/// Notes:
///  - Receipts are sealed_message envelopes too, so they count against this account's own send
///    budget on the server (A-13: 120 a minute, 10,000 a day, messages and controls together). A
///    chatty peer must not spend that budget, so:
///      - delay: the first receipt to a peer waits this long (a burst becomes one receipt);
///      - peerInterval: after a receipt to a peer, the next one to it waits this long — the ids in
///        between go together;
///      - maxPerMinute / maxPerDay: receipts this app sends at most (all peers together; counted in
///        this process). Past the minute budget receipts wait for the next minute; past the day
///        budget what is collected is dropped until the day turns.
///  - Not sent (no socket, no sealed channel yet): the ids go back and leave with the next flush —
///    flush() is called again when the socket connects (providers). Kept in memory only, at most
///    maxPendingPerPeer ids per peer and maxPeers peers (the oldest go first).
///  - Best effort: an error is dropped (a lost receipt costs only the delivered mark — a read
///    receipt still comes). Never throws.
library;

import 'dart:async';

import 'package:flutter/foundation.dart';

/// Sends one delivery receipt naming [ids] to [peer]; true when it went out,
/// false when it could not go now (it is tried again later).
typedef DeliveryReceiptSend = Future<bool> Function(String peer, List<String> ids);

/// Whether this user chose [peer] (VerifiedIdentityStore.isVouched).
typedef PeerChosen = Future<bool> Function(String peer);

class DeliveryReceiptBatcher {
  DeliveryReceiptBatcher({
    required DeliveryReceiptSend send,
    required PeerChosen isChosen,
    DateTime Function()? now,
    this.delay = const Duration(seconds: 1),
    this.peerInterval = const Duration(seconds: 30),
    this.maxIdsPerReceipt = 100,
    this.maxPerMinute = 20,
    this.maxPerDay = 1000,
    this.maxPendingPerPeer = 500,
    this.maxPeers = 200,
  })  : _send = send,
        _isChosen = isChosen,
        _now = now ?? DateTime.now;

  final DeliveryReceiptSend _send;
  final PeerChosen _isChosen;
  final DateTime Function() _now;
  final Duration delay;
  final Duration peerInterval;
  final int maxIdsPerReceipt;
  final int maxPerMinute;
  final int maxPerDay;
  final int maxPendingPerPeer;
  final int maxPeers;

  /// peer → message ids stored and not yet receipted (insertion order kept).
  final Map<String, Set<String>> _pending = {};

  /// peer → when its last receipt went.
  final Map<String, DateTime> _lastSent = {};

  /// When the receipts of the last minute went (oldest first).
  final List<DateTime> _minute = [];
  DateTime? _dayStart;
  int _dayCount = 0;

  Timer? _timer;
  bool _flushing = false;
  bool _disposed = false;

  /// The message [messageId] of [peer] is stored on this device. Collected
  /// when this user chose [peer]; ignored otherwise.
  Future<void> add(String peer, String messageId) async {
    if (_disposed) return;
    bool chosen;
    try {
      chosen = await _isChosen(peer);
    } catch (e) {
      debugPrint('[DeliveryReceipts] chosen check failed: ${e.runtimeType}');
      return;
    }
    if (!chosen || _disposed) return;
    _keep(peer, [messageId]);
    _schedule(delay);
  }

  /// Send what may go now — one receipt per peer whose interval has passed,
  /// in chunks of [maxIdsPerReceipt], inside the minute and day budgets. What
  /// may not go yet waits for the next flush. Never throws.
  Future<void> flush() async {
    if (_disposed || _flushing) return;
    _flushing = true;
    _timer?.cancel();
    _timer = null;
    try {
      for (final peer in _pending.keys.toList()) {
        if (_disposed) return;
        final now = _now();
        _rollDay(now);
        if (_dayCount >= maxPerDay) {
          debugPrint('[DeliveryReceipts] day budget spent — collected receipts dropped');
          _pending.clear();
          return;
        }
        final last = _lastSent[peer];
        if (last != null && now.difference(last) < peerInterval) continue;
        final ids = _pending.remove(peer)?.toList() ?? const <String>[];
        for (var i = 0; i < ids.length; i += maxIdsPerReceipt) {
          final end = i + maxIdsPerReceipt > ids.length ? ids.length : i + maxIdsPerReceipt;
          if (!_takeBudget(_now())) {
            _keep(peer, ids.sublist(i)); // the next minute
            break;
          }
          bool sent;
          try {
            sent = await _send(peer, ids.sublist(i, end));
          } catch (e) {
            debugPrint('[DeliveryReceipts] receipt not sent (dropped): ${e.runtimeType}');
            sent = true; // dropped for good: an error would come again
          }
          if (!sent) {
            // Not now (no socket): everything waits for the next flush.
            _keep(peer, ids.sublist(i));
            return;
          }
          _lastSent[peer] = _now();
        }
      }
    } finally {
      _flushing = false;
      if (!_disposed && _pending.isNotEmpty) _schedule(_nextDue());
    }
  }

  void dispose() {
    _disposed = true;
    _timer?.cancel();
    _timer = null;
    _pending.clear();
  }

  /// Collect [ids] for [peer] within the bounds (the oldest go first).
  void _keep(String peer, List<String> ids) {
    final set = _pending.putIfAbsent(peer, () => <String>{})..addAll(ids);
    while (set.length > maxPendingPerPeer) {
      set.remove(set.first);
    }
    while (_pending.length > maxPeers) {
      _pending.remove(_pending.keys.first);
    }
  }

  /// One receipt more inside the minute budget, if there is room.
  bool _takeBudget(DateTime now) {
    _minute.removeWhere((t) => now.difference(t) >= const Duration(minutes: 1));
    if (_minute.length >= maxPerMinute) return false;
    _minute.add(now);
    _dayCount++;
    return true;
  }

  void _rollDay(DateTime now) {
    final start = _dayStart;
    if (start == null || now.difference(start) >= const Duration(days: 1)) {
      _dayStart = now;
      _dayCount = 0;
    }
  }

  /// How long until something collected may go.
  Duration _nextDue() {
    final now = _now();
    var due = peerInterval;
    for (final peer in _pending.keys) {
      final last = _lastSent[peer];
      final wait = last == null ? Duration.zero : peerInterval - now.difference(last);
      if (wait < due) due = wait;
    }
    if (_minute.length >= maxPerMinute) {
      final free = const Duration(minutes: 1) - now.difference(_minute.first);
      if (free > due) due = free;
    }
    return due < delay ? delay : due;
  }

  void _schedule(Duration after) {
    if (_timer != null || _disposed) return;
    _timer = Timer(after, () {
      _timer = null;
      unawaited(flush());
    });
  }
}
