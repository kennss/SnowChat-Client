/// @file        sender_certificate_manager.dart
/// @description Sealed Sender certificate cache management. Issues certificates from the server, in-memory cache, TTL-1h auto-renew
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-04-11
/// @lastUpdated 2026-12-22 (certificateFor(identity, own): the account and device it names are checked too — P-11; nothing is kept once disposed). Earlier 2026-12-09 (certificateFor(identity): a certificate for this device's identity key or one fresh fetch, then
///              SealingIdentityMismatch — checked before encrypting, Sealed Sender v3 design §5). Earlier 2026-11-23 (no account, conversation or community id in a log line — logRef). Earlier 2026-04-26 (header English translation)
///
/// @functions
///  - SenderCertificateManager: Certificate cache/renewal management class
///  - SenderCertificateManager.getCertificate(): Return a valid certificate (from cache or fresh from server)
///  - SenderCertificateManager.certificateFor(identityPublicKey): A certificate for this identity key (one refetch)
///  - SenderCertificateManager.invalidate(): Force-invalidate the cached certificate
///  - SenderCertificateManager.dispose(): Release the renewal timer

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';

import '../diagnostics/log_ref.dart';
import '../network/api_client.dart';
import 'identity_binding.dart' show constantTimeEquals;
import 'sender_certificate.dart';
import '../errors/device_failure.dart' show errorLabel;

// ---------------------------------------------------------------------------
// Constants
// ---------------------------------------------------------------------------

/// Certificate endpoint path (appended to ApiClient base URL).
const String _certificateEndpoint = '/auth/sender-certificate';

/// Renew the certificate this many milliseconds before expiry.
/// Algorithm spec: "Schedule renewal at T - 1 hour".
const int _renewalMarginMs = 60 * 60 * 1000; // 1 hour

// ---------------------------------------------------------------------------
// SenderCertificateManager
// ---------------------------------------------------------------------------

/// Manages fetching, caching, and auto-renewing [SenderCertificate] instances
/// from the SnowChat server.
///
/// Thread-safety: all access is serialized through a single [Completer] gate
/// so concurrent callers share the same in-flight fetch rather than issuing
/// duplicate requests.
///
/// Usage:
/// ```dart
/// final manager = SenderCertificateManager(apiClient: apiClient);
/// final cert = await manager.getCertificate();
/// // cert is guaranteed non-expired (or an exception is thrown)
/// ```
/// The server's sender certificate names another identity key, account or device than this one's (Sealed Sender v3 design §5):
/// nothing can be sealed until it does. Thrown before anything is encrypted.
class SealingIdentityMismatch implements Exception {
  const SealingIdentityMismatch();

  @override
  String toString() => 'SealingIdentityMismatch';
}

/// This device: what a sender certificate of ours must name.
typedef OwnAddress = ({String snowId, String deviceId});

class SenderCertificateManager {
  final ApiClient _apiClient;

  /// Cached certificate (null if never fetched or explicitly invalidated).
  SenderCertificate? _cached;

  /// In-flight fetch future. When non-null, concurrent callers await this
  /// instead of issuing a new HTTP request.
  Completer<SenderCertificate>? _inflight;

  /// Timer for proactive renewal before expiry.
  Timer? _renewalTimer;

  /// A fetch that ends after [dispose] keeps nothing and plans nothing.
  bool _disposed = false;

  SenderCertificateManager({
    required ApiClient apiClient,
  }) : _apiClient = apiClient;

  // -------------------------------------------------------------------------
  // Public API
  // -------------------------------------------------------------------------

  /// Return a valid (non-expired) [SenderCertificate].
  ///
  /// - Returns the cached certificate if it is still valid (expiry > now + margin).
  /// - Otherwise, fetches a new one from the server and caches it.
  /// - Concurrent calls share a single in-flight fetch.
  ///
  /// Throws on network errors or if the server returns an error (401, 429, etc.).
  Future<SenderCertificate> getCertificate() async {
    // Fast path: cached certificate is still well within validity.
    final cached = _cached;
    if (cached != null && !_needsRenewal(cached)) {
      return cached;
    }

    // Slow path: need to fetch. Serialize concurrent callers.
    if (_inflight != null) {
      return _inflight!.future;
    }

    final completer = Completer<SenderCertificate>();
    _inflight = completer;

    try {
      final cert = await _fetchFromServer();
      _keep(cert);
      completer.complete(cert);
      return cert;
    } catch (e) {
      completer.future.ignore(); // nobody may be waiting
      completer.completeError(e);
      rethrow;
    } finally {
      _inflight = null;
    }
  }

  /// A certificate whose identity key is [identityPublicKey] — what sealing needs before it encrypts (Sealed
  /// Sender v3 design §5). The cached certificate when it matches; otherwise the cache is dropped and one fresh
  /// certificate fetched (the server issues it for the device's current identity key); when that still does not
  /// match, [SealingIdentityMismatch].
  ///
  /// P-11: the same for the account and the device it names — [own], this
  /// device's. The receiver files the message under them.
  Future<SenderCertificate> certificateFor(Uint8List identityPublicKey, OwnAddress own) async {
    bool isOurs(SenderCertificate c) =>
        c.senderSnowchatId == own.snowId &&
        c.senderDeviceId == own.deviceId &&
        constantTimeEquals(c.senderIdentityKey, identityPublicKey);
    final cert = await getCertificate();
    if (isOurs(cert)) return cert;
    invalidate();
    final fresh = await getCertificate();
    if (isOurs(fresh)) return fresh;
    throw const SealingIdentityMismatch();
  }

  /// Force-invalidate the cached certificate (e.g., after identity key change).
  void invalidate() {
    _cached = null;
    _renewalTimer?.cancel();
    _renewalTimer = null;
  }

  /// Cancel renewal timer and release resources.
  void dispose() {
    _disposed = true;
    _renewalTimer?.cancel();
    _renewalTimer = null;
    _cached = null;
    _inflight = null;
  }

  // -------------------------------------------------------------------------
  // Internal
  // -------------------------------------------------------------------------

  /// Whether [cert] is close enough to expiry that we should proactively renew.
  bool _needsRenewal(SenderCertificate cert) {
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    return cert.expiryMs - nowMs < _renewalMarginMs;
  }

  /// Fetch a fresh certificate from POST /api/v2/auth/sender-certificate.
  ///
  /// The server responds with:
  /// ```json
  /// { "certificate": "<base64 177-byte cert>", "expiresAt": "<ISO 8601>" }
  /// ```
  Future<SenderCertificate> _fetchFromServer() async {
    debugPrint('[SenderCertificateManager] Fetching new sender certificate');

    final response = await _apiClient.post(_certificateEndpoint);
    final data = response.data as Map<String, dynamic>;

    final certBase64 = data['certificate'] as String;
    final certBytes = base64Decode(certBase64);

    final cert = SenderCertificate.fromBytes(Uint8List.fromList(certBytes));

    debugPrint(
      '[SenderCertificateManager] Certificate received: '
      'sender=${logRef(cert.senderSnowchatId)}, '
      'expiry=${DateTime.fromMillisecondsSinceEpoch(cert.expiryMs).toIso8601String()}',
    );

    return cert;
  }

  void _keep(SenderCertificate cert) {
    if (_disposed) return;
    _cached = cert;
    _scheduleRenewal(cert);
  }

  /// Schedule a background renewal at (expiry - margin).
  void _scheduleRenewal(SenderCertificate cert) {
    _renewalTimer?.cancel();

    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final renewAtMs = cert.expiryMs - _renewalMarginMs;
    final delayMs = renewAtMs - nowMs;

    if (delayMs <= 0) {
      // Already past the renewal point -- will be fetched on next getCertificate().
      return;
    }

    _renewalTimer = Timer(Duration(milliseconds: delayMs), () async {
      debugPrint('[SenderCertificateManager] Auto-renewing certificate');
      try {
        final newCert = await _fetchFromServer();
        _keep(newCert);
      } catch (e) {
        // Renewal failure is non-fatal. The next getCertificate() call will
        // retry. Log and move on.
        debugPrint(
          '[SenderCertificateManager] Auto-renewal failed: ${errorLabel(e)} '
          '(will retry on next getCertificate())',
        );
        _cached = null;
      }
    });

    debugPrint(
      '[SenderCertificateManager] Renewal scheduled in '
      '${(delayMs / 1000 / 60).toStringAsFixed(1)} minutes',
    );
  }
}
