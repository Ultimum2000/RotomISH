# RotomISH

Tablet mode, screen rotation and ambient light for the **HP EliteBook x360 1040 G8** running macOS. The Intel sensor hub driver and menu bar companion work together.

**Driver 0.5.0 · app 0.4.1**

Tested on one G8 with macOS Tahoe 26.7.2 and OpenCore 1.0.8. Keep a bootable recovery USB and a backup of your working EFI.

| When you… | What RotomISH does |
|---|---|
| Fold the screen back | Switches to tablet mode and can disable the built-in keyboard and trackpad. Unfolding restores input. |
| Turn the tablet | Rotates the built-in panel after the orientation settles. Lock it from the menu bar, keyboard or with Control + Option + Command + R. |
| Tap into a text field | Can open the multitouch keyboard and make room for it by moving or resizing the window. |
| Move between bright and dim rooms | Publishes an ambient light sensor for macOS automatic brightness. |
| Expand the sensor panel | Requests additional readings including gravity, gyroscope and orientation. |

![Landscape keyboard with a rotation lock and docking controls](docs/images/keyboard-landscape.png)

[Portrait keyboard](docs/images/keyboard-portrait.png) · [Example panel with simulated readings](docs/images/panel-unlocked-light.png) · [Changes](CHANGELOG.md) · [Credits](CREDITS.md)

## What has been tested

| Works on the test machine | Not tested yet |
|---|---|
| Loading at boot, and light, motion and lid angle readings with no dropped samples | Lid angle in flat, tent and tablet position (only the open laptop position was compared) |
| All three readings after a three-hour hibernate | Many sleep and wake cycles, and rotation to the other side or upside down (tent) |
| macOS automatic brightness, also after waking | The BIOS setting "Automatic Keyboard Backlit" together with this driver |
| Folding to tablet and back, with the built-in keyboard and trackpad going off and on | The debug driver on real hardware, and going back to an older driver |
| Screen rotation to one sideways position and back, folded and unfolded | The **Allow** button in everyday use |
| The on-screen keyboard with direct touch | Other laptops, BIOS versions and macOS versions |

The on-screen keyboard does not open by itself in every app, because not every app tells macOS that a text field was tapped. Open it from the menu bar there.

## Known issues

- **"Rotation failed" although the screen turned (app 0.4.1).** If a turn takes longer than 2.5 seconds, the app reports a failure and switches auto-rotate off. Turn auto-rotate back on in the menu bar panel. A fix is planned for the next app version.

## Hardware boundary

The driver checks PCI 8086:A0FC, subsystem 103C:8720, revision 20 hex and model-specific HID layouts. Even another Tiger Lake convertible may need different tables and reports. The fold switch relies on HP’s TABLETPC SSDT. VoodooPS2 and VoodooI2C with VoodooI2CHID supply the input devices. The companion builds for both Intel and Apple silicon. The driver is Intel-only and targets macOS 26.5 or later.

## Installing

1. Download one complete package from the release page. Release is for ordinary use. Debug adds driver and app diagnostics. Do not load both variants. From the extracted package root run `shasum -a 256 -c SHA256SUMS`. Stop on any mismatch.
2. Follow the [driver guide](driver/DRIVER.md). Merge only the relevant entries from [the OpenCore snippet](opencore/config-snippet.plist) into your existing config. The snippet is incomplete by design. Keep both ACPI renames together with the supplied SSDT. Disable older RotomISH and standalone TabletSwitch entries. Validate the merged config with the matching OpenCore version before booting.
3. Once the driver is running, unfold the computer and run `bash app/install-app.sh` as your normal user. The script only installs the companion. The app is ad hoc signed and has no Apple notarization. Check the source and provenance before running it.
4. Allow Accessibility for typing, window fitting and edge swipes. Input Monitoring enables direct touch while the keyboard is visible. While one is missing, the panel shows an **Allow** button that opens the right page and shows the app in Finder, so you can drag it into the list. The optional slide animation requires screen capture permission. Turn off **Open at login** in the panel if you prefer to start the app yourself.

### Upgrading from an earlier test build

The companion now uses `org.g8hackintosh.RotomISH.Companion`. The installer may ask you to switch off the old login item. The first normal launch copies recognised switches and the profile once, preserving existing new settings. It leaves the original domain intact and skips temporary desktop state. macOS permissions do not migrate. Ad hoc builds can prompt again after updates.

### Recovery

Unfold first. Turn off **Open at login**, then run `bash app/uninstall-app.sh` to move this companion to the Trash. The installer keeps the previous app in `~/Library/Application Support/RotomISH/Backups/`. Restore the previous copy and its login preference if needed. For driver issues, restore the known-good EFI or follow [driver rollback](driver/DRIVER.md#rollback). Never leave the two EC renames enabled without their SSDT.

## Build and test from source

Use Xcode with the macOS SDK, Python 3 and the [pinned MacKernelSDK headers](driver/DRIVER.md#building). From the source root run

```sh
bash driver/build-all.sh
bash app/build-app.sh
```

Each script writes release and debug bundles to its component’s `build/` and `build-debug/` directories under `driver/RotomISH/` or `app/App/`. Each writes component checksums. For a debug app built from source run `bash app/install-app.sh debug`. The public tests generate HID data locally. A separate private replay checks the actual G8 reports. The source archive contains no recordings.

## Reporting a problem

Run `bash rotomish-dump.sh`. It writes one text file to the Desktop, or to an existing folder you name last. It includes OS and driver versions, status and sample counts, and counts of recent log messages and visible crash reports. A running companion (0.4.0 or later) can also report its keyboard permissions and counters. Some sections may be unavailable under restricted access.

With the debug builds, add the log messages of the driver and app:

```sh
bash rotomish-dump.sh --logs        # the last 15 minutes
bash rotomish-dump.sh --logs-boot   # since startup, can take a few minutes
```

Only messages RotomISH is known to write are included. Any other line is counted and left out. The messages hold times, window positions and sizes, setup steps, errors and touch counts.

The script omits raw reports, typed text, key presses, window titles, other log contents, crash details, addresses and identifiers specific to the machine. Review the report before sharing. Include what you expected and how to reproduce the problem. Do not attach your EFI or raw captures.

[GPL-2.0-only](LICENSE) · [Project acknowledgements and external licences](CREDITS.md)
