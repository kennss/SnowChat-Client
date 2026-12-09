# Server profiles

One JSON file of dart-defines per server (design 2026-12-08-enterprise-admin-hidden-communities §6.2, stage 3-1), read by `lib/core/config/server_profile.dart`.

- `dev.json` — the development server on this machine (:3100). A build given no profile is this one.
- `orgdev.json` — the development organisation server (ORG_MODE, :3110) with the dev organisation keys (public by construction).
- `prod.json` — the public server.
- `private/` — customer profiles (gitignored). Same keys; ORG_KEYS / ORG_RESERVE_KEYS / ORG_RECOVERY_KEY from `snowchat-admin org init`.
- ORG_UNPROVEN_POLICY (organisation profiles): `warn` (default) or `block` — what the app does with an account the organisation has not confirmed (design 2026-12-08 §6.4). MDM may only make it stricter.

Build: `flutter run --dart-define-from-file=profiles/orgdev.json`. Releases: `scripts/build_release.sh <profile>` and `scripts/build_release_ios.sh <profile>`, which check the file with `tool/require_release_profile.dart` first.

All keys are public keys. No secret belongs in a profile.
