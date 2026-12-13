# SQLCipher 4.10 fixture

`sqlcipher410_raw_key.db` — a database written by **SQLCipher 4.10.0 community**, the library of
builds up to 1023 (`sqlcipher_flutter_libs` 0.6.8). `test/core/storage/sqlcipher410_fixture_test.dart`
opens it with the current library through the app's own open path, so every test run checks that the
database of an existing install still opens.

- sha256: `127d1dc429b629dff4d1ae46b6d1bcd55a5982409a9a13959672168e88170197`
- Key: the 64-hex raw key in the test file (test-only).
- Written with: `PRAGMA key = "x'<key>'"`, `secure_delete = ON`, `journal_mode = WAL` (checkpointed, no
  sidecars), `user_version = 27`.
- Content: `messages` (300 rows inserted, ids 251–300 deleted → 250), `attachments` (one 20,000-byte blob,
  byte i = (i·31 + 7) mod 256 — larger than a page, so it uses overflow pages), index `messages_conv`.

How it was made (2026-12-12): SQLCipher 4.10.0 built from the release tarball
(sha256 `676b636f…ab241`) on macOS arm64 with `--with-tempstore=yes`,
`-DSQLITE_HAS_CODEC -DSQLITE_EXTRA_INIT=sqlcipher_extra_init -DSQLITE_EXTRA_SHUTDOWN=sqlcipher_extra_shutdown
-DSQLCIPHER_CRYPTO_CC`, loaded by `package:sqlite3` 3.9.3 with `source: system` and that library's path.
`PRAGMA cipher_version` reported `4.10.0 community`.

Never rewrite this file with the current library — it would stop testing what old builds wrote.
