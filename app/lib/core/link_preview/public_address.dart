/// @file        public_address.dart
/// @description Whether an address is a public unicast address a link preview may connect to (SC-39, design
///              2026-11-30-audit-1130-fixes §2.1-4): every A / AAAA address a host resolves to must pass, so a link in a
///              message can never make this device reach its own network, the carrier's, or a translation prefix
///              that leads to one. Ranges from the IANA IPv4 / IPv6 special-purpose address registries.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-01
/// @lastUpdated 2026-12-01
///
/// @functions
///  - isPublicAddress(address): false for every refused range below
///
/// Notes:
///  - IPv4 refused: 0.0.0.0/8, 10/8, 100.64/10 (shared / CGN), 127/8, 169.254/16, 172.16/12, 192.0.0/24,
///    192.0.2/24, 192.88.99/24 (6to4 relay), 192.168/16, 198.18/15, 198.51.100/24, 203.0.113/24, 224/4
///    (multicast), 240/4 (reserved, includes the broadcast address).
///  - IPv6: only global unicast (2000::/3) passes — which already leaves out unspecified, loopback, the
///    IPv4-mapped and IPv4-compatible forms, NAT64 64:ff9b::/96 and 64:ff9b:1::/48, discard 100::/64,
///    fc00::/7, fe80::/10, fec0::/10 and multicast ff00::/8 — and within it Teredo 2001::/32,
///    ORCHID 2001:10::/28, documentation 2001:db8::/32 and 6to4 2002::/16 are refused.
library;

import 'dart:io';
import 'dart:typed_data';

/// [prefixBits] leading bits of [address] equal those of [network].
bool _inPrefix(Uint8List address, List<int> network, int prefixBits) {
  for (var bit = 0; bit < prefixBits; bit++) {
    final byte = bit >> 3;
    final mask = 0x80 >> (bit & 7);
    final want = byte < network.length ? network[byte] : 0;
    if ((address[byte] & mask) != (want & mask)) return false;
  }
  return true;
}

const List<(List<int>, int)> _refusedV4 = [
  ([0, 0, 0, 0], 8),
  ([10, 0, 0, 0], 8),
  ([100, 64, 0, 0], 10),
  ([127, 0, 0, 0], 8),
  ([169, 254, 0, 0], 16),
  ([172, 16, 0, 0], 12),
  ([192, 0, 0, 0], 24),
  ([192, 0, 2, 0], 24),
  ([192, 88, 99, 0], 24),
  ([192, 168, 0, 0], 16),
  ([198, 18, 0, 0], 15),
  ([198, 51, 100, 0], 24),
  ([203, 0, 113, 0], 24),
  ([224, 0, 0, 0], 4),
  ([240, 0, 0, 0], 4),
];

const List<(List<int>, int)> _refusedV6InGlobal = [
  ([0x20, 0x01, 0x00, 0x00], 32), // Teredo
  ([0x20, 0x01, 0x00, 0x10], 28), // ORCHID (deprecated)
  ([0x20, 0x01, 0x0d, 0xb8], 32), // documentation
  ([0x20, 0x02], 16), // 6to4
];

/// Whether [address] is a public unicast address (see the notes).
bool isPublicAddress(InternetAddress address) {
  final raw = address.rawAddress;
  switch (address.type) {
    case InternetAddressType.IPv4:
      if (raw.length != 4) return false;
      return !_refusedV4.any((r) => _inPrefix(raw, r.$1, r.$2));
    case InternetAddressType.IPv6:
      if (raw.length != 16) return false;
      if (!_inPrefix(raw, const [0x20], 3)) return false;
      return !_refusedV6InGlobal.any((r) => _inPrefix(raw, r.$1, r.$2));
    default:
      return false;
  }
}
