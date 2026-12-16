/// @file        terms_agreement_test.dart
/// @description Agreement to the Terms of Use (design 2026-12-15-app-review-1028 §4.3): a device that agreed to no
///              version, or to another one, is asked; agreeing keeps the version in force (the build's profile —
///              the dev profile in a test run).
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-15
/// @lastUpdated 2026-12-15
library;

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:snowchat/core/config/server_profile.dart';
import 'package:snowchat/core/storage/secure_storage.dart';
import 'package:snowchat/features/legal/terms_agreement.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('the dev profile names a version in force', () {
    expect(activeServerProfile.termsVersion, isNotEmpty);
  });

  test('none agreed → asked; agreed → not; another version agreed → asked again', () async {
    FlutterSecureStorage.setMockInitialValues({});
    final storage = SecureStorageService();
    expect(await termsAgreementNeeded(storage), isTrue);
    await recordTermsAgreement(storage);
    expect(await storage.read(termsAgreedVersionKey), activeServerProfile.termsVersion);
    expect(await termsAgreementNeeded(storage), isFalse);
    await storage.write(termsAgreedVersionKey, '2000-01-01');
    expect(await termsAgreementNeeded(storage), isTrue);
  });
}
