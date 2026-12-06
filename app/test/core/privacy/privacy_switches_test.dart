/// @file        privacy_switches_test.dart
/// @description PrivacySwitches (SC-44 §3.1): the stored value is what counts, and a store that cannot be read
///              (device locked since boot) reads as off.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-01
/// @lastUpdated 2026-12-01
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:snowchat/core/privacy/privacy_switches.dart';
import 'package:snowchat/core/storage/secure_storage.dart';

class _Locked extends Fake implements SecureStorageService {
  @override
  Future<bool> getReadReceipts() => throw StateError('locked');
  @override
  Future<bool> getTypingIndicators() => throw StateError('locked');
  @override
  Future<bool> getLinkPreviews() => throw StateError('locked');
}

class _Stored extends Fake implements SecureStorageService {
  _Stored(this.receipts, this.typing, this.previews);
  final bool receipts, typing, previews;
  @override
  Future<bool> getReadReceipts() async => receipts;
  @override
  Future<bool> getTypingIndicators() async => typing;
  @override
  Future<bool> getLinkPreviews() async => previews;
}

void main() {
  tearDown(() => PrivacySwitches.storage = SecureStorageService.new);

  test('an unreadable store reads as off', () async {
    PrivacySwitches.storage = () => _Locked();
    expect(await PrivacySwitches.readReceipts(), isFalse);
    expect(await PrivacySwitches.typingIndicators(), isFalse);
    expect(await PrivacySwitches.linkPreviews(), isFalse);
  });

  test('the stored values are what counts', () async {
    PrivacySwitches.storage = () => _Stored(false, true, true);
    expect(await PrivacySwitches.readReceipts(), isFalse);
    expect(await PrivacySwitches.typingIndicators(), isTrue);
    expect(await PrivacySwitches.linkPreviews(), isTrue);
  });
}
