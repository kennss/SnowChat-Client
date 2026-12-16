# Server profiles

One JSON file of dart-defines per server (design 2026-12-08-enterprise-admin-hidden-communities §6.2, stage 3-1), read by `lib/core/config/server_profile.dart`.

- `dev.json` — the development server on this machine (:3100). A build given no profile is this one.
- `orgdev.json` — the development organisation server (ORG_MODE, :3110) with the dev organisation keys (public by construction).
- `prod.json` — the public server.
- `private/` — customer profiles (gitignored). Same keys; ORG_ID / ORG_KEYS / ORG_RESERVE_KEYS / ORG_REVOKED_KEYS / ORG_RECOVERY_KEY from `snowchat-admin org init`.
- ORG_ID (organisation profiles): the organisation id, pinned for good — a later build may drop any key, the id stays. A profile from before R-02 without ORG_ID still parses: its id is derived from its first ORG_KEYS key, as that build did — but a profile that drops or revokes the first key must set ORG_ID (the same value). ORG_REVOKED_KEYS: keys this build never trusts (after a revoke, the next build moves the revoked key here — design 2026-12-08 §6.8, R-02); never active, reserve or recovery. After shipping a build, record its pins in the admin tool: `snowchat-admin org pins --profile <file>`.
- TERMS_URL, TERMS_VERSION, PRIVACY_URL, SUPPORT_EMAIL (every release profile, 2026-12-15): the server operator's Terms of Use page and its version, the privacy notice page and the contact address. The app links them in Settings, asks a new account to agree to TERMS_VERSION, and asks again when the version changes. A customer profile points at the customer's own pages.
- ORG_UNPROVEN_POLICY (organisation profiles): `warn` (default) or `block` — what the app does with an account the organisation has not confirmed (design 2026-12-08 §6.4). MDM may only make it stricter.

Build: `flutter run --dart-define-from-file=profiles/orgdev.json`. Releases: `scripts/build_release.sh <profile>` and `scripts/build_release_ios.sh <profile>`, which check the file with `tool/require_release_profile.dart` first.

All keys are public keys. No secret belongs in a profile.
