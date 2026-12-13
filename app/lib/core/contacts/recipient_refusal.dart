/// @file        recipient_refusal.dart
/// @description QA-25: what the 1:1 outbox learns about a recipient goes to the friend list. The server took a send
///              (the "unavailable" count is cleared) or refused it with USER_NOT_FOUND (counted). A refusal is
///              checked at once with the identity directory — a second, separate answer: an account the
///              directory does not know either reads "Account unavailable" now (friend list, the chat's bar, the
///              failed bubble) instead of after ContactStore.unavailableAfterFailures refusals in a row. Without an
///              answer from the directory only the refusal is counted, as before.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-11
/// @lastUpdated 2026-12-11
///
/// @functions
///  - noteRecipientAnswer(): the outbox's answer about a recipient, to the friend list
///
/// Notes:
///  - The directory is asked only after a send was refused: opening a chat never asks the server whether
///    an account exists.
library;

import 'account_presence.dart';
import 'contact_store.dart';

/// The server took a send to [peer] ([notFound] false) or refused it as not existing ([notFound] true).
/// Never throws for a directory that cannot answer.
Future<void> noteRecipientAnswer({
  required ContactStore store,
  required AccountPresenceCheck presence,
  required String peer,
  required bool notFound,
}) async {
  if (!notFound) return store.noteRecipientReached(peer);
  await store.noteRecipientNotFound(peer);
  try {
    // A "not found" marks the row through the check's onNotFound (ContactStore.noteAccountNotFound).
    await presence.check(peer, fresh: true);
  } catch (_) {
    // The directory could not answer: the count goes on as before.
  }
}
