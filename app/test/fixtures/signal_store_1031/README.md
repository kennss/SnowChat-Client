# Signal state of build 1031

Written on 2026-12-22 by the unchanged code of build 1.0.0+1031 (commit f0018c8), for
`test/core/crypto/old_signal_store_test.dart`. Every key in here was made for this fixture.

- `signal_session_store.bin` — the encrypted session store file of an account that talked to 40 others.
- `v28.db.gz` — a database of schema v28 with one row in `signal_sessions`.
- `world.json.gz` — the other side: the account's secure storage (`storage`), and 16 of the 40 peers, two of each
  `kind` (active, unanswered, archived, unansweredArchived, skipped, opened, manySessions, late). A peer has the
  messages on their way to the account (`pending`), those it opened (`seen`), the plaintexts kept as opened (`opened`),
  a message sent to the peer and not read yet (`toPeer`), and its own state as build 1031 stored it (`store`,
  `storage`). `fresh` is a first message, with a one-time prekey, of an account not known yet.
- `reinstalled.bin` — the store file build 1031 wrote when it was installed again on the state after the move: two new
  sessions, signed prekey 3.

The one-time prekeys of the file (ids 1 to 61) were made by the service directly, not by the session manager, so the
storage in world.json.gz has no `signal_next_prekey_id`. The test sets it to 62; without it new prekeys would take the
ids of the moved ones.
