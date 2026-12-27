# Changes

## 2026-12-27 · First public release

### Driver 0.5.0

- Uses `org.g8hackintosh.RotomISH`. Includes the fold switch and macOS ambient light service.
- Adds lid angle, screen tilt and keyboard tilt from the G8’s custom sensor report.
- Provides separate release and debug builds. The debug driver logs setup and message headers.
- Adds public synthetic fixtures to the driver tests. The private traces stay separate.

### Companion 0.4.1 · build 10

- Adds an **Allow** button to the panel while Accessibility or Input Monitoring is missing. It asks macOS, opens the right Settings page and shows the app in Finder.
- Tries the touchscreen again as soon as macOS reports the permission, without reopening the keyboard.

### Companion 0.4.0 · build 9

- Uses `org.g8hackintosh.RotomISH.Companion`. Migrates known choices once from `com.g8.RotomISH.Companion` and keeps existing new preferences.
- Adds a debug build, `--version` and a live counter request in `--status`. Both variants are universal binaries.
- Defaults to ad hoc signing. Set `ROTOMISH_SIGN_NAME` only to opt into your own signing identity.
- Retains the 0.3.2 keyboard, window fitting, fold profiles and rotation controls. The new identifier requires new privacy approvals.

### Packaging

- Adds `--logs` and `--logs-boot` to the problem report, which include the debug messages of the driver and app.
- Adds a scoped OpenCore example, a local problem report, component checksums and matching source for each variant.
- Checks both app files in the installer manifest and refuses an unexpected installed bundle identifier. Defers writing the login preference until replacement.
