/// @file        sealed_sender_provider_test.dart
/// @description sealedSenderServiceProvider is derived (B-1, design 2026-12-09-sealed-sender-provider):
///              null while nobody is signed in, a service once an account is, the same instance across
///              token refreshes, null again at sign-out and a new one at the next sign-in. Watchers hear
///              the null → service change once — the lazy-wire of EncryptedMessageHandler relies on that —
///              and a provider that reads it while being built no longer trips Riverpod's debug assert
///              ("Providers are not allowed to modify other providers during their initialization").
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-09
/// @lastUpdated 2026-12-09
///
/// @functions
///  - main(): the cases above
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:snowchat/app/providers.dart';
import 'package:snowchat/core/crypto/sealed_sender.dart';

void main() {
  ProviderContainer signedOut() {
    final c = ProviderContainer(overrides: [
      authTokenProvider.overrideWith((ref) => null),
    ]);
    addTearDown(c.dispose);
    return c;
  }

  test('follows sign-in and sign-out, not token refreshes', () {
    final c = signedOut();
    expect(c.read(sealedSenderServiceProvider), isNull);

    c.read(authTokenProvider.notifier).state = 'token-1';
    final first = c.read(sealedSenderServiceProvider);
    expect(first, isNotNull, reason: 'this test build pins the dev keys');

    c.read(authTokenProvider.notifier).state = 'token-2';
    expect(identical(c.read(sealedSenderServiceProvider), first), isTrue,
        reason: 'a refreshed token keeps the service');

    c.read(authTokenProvider.notifier).state = null;
    expect(c.read(sealedSenderServiceProvider), isNull);

    c.read(authTokenProvider.notifier).state = 'token-3';
    final second = c.read(sealedSenderServiceProvider);
    expect(second, isNotNull);
    expect(identical(second, first), isFalse, reason: 'a new sign-in, a new service');
  });

  test('a listener hears null → service once, and nothing on a refresh', () {
    final c = signedOut();
    final heard = <(SealedSenderService?, SealedSenderService?)>[];
    c.listen<SealedSenderService?>(sealedSenderServiceProvider, (prev, next) => heard.add((prev, next)));

    c.read(authTokenProvider.notifier).state = 'token-1';
    c.read(sealedSenderServiceProvider);
    c.read(authTokenProvider.notifier).state = 'token-2';
    c.read(sealedSenderServiceProvider);

    expect(heard, hasLength(1));
    expect(heard.single.$1, isNull);
    expect(heard.single.$2, isNotNull);
  });

  test('read while another provider is being built: no assert, the service is there', () {
    final user = Provider<bool>((ref) => ref.watch(sealedSenderServiceProvider) != null);
    final c = ProviderContainer(overrides: [
      authTokenProvider.overrideWith((ref) => 'token-1'),
    ]);
    addTearDown(c.dispose);
    expect(c.read(user), isTrue);
  });
}
