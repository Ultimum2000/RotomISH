# RotomISH driver

A macOS driver for the Intel Integrated Sensor Hub (ISH) in the HP EliteBook x360 1040 G8. It talks to the
hub directly and gives macOS:

- **Ambient light**, as a normal HID light sensor. macOS runs its own "Automatically adjust brightness".
- **Motion** (accelerometer), which the app uses for rotation.
- Lid angle, screen tilt and keyboard tilt. The layout was measured in Ubuntu. In macOS it has been checked in the open laptop position only.
- Gyroscope, gravity, compass, inclinometer and three orientation sensors, only while the app shows them.
- **The fold switch** (laptop or tablet), with controls that turn off the built-in keyboard and trackpad.

## What it needs

- HP EliteBook x360 1040 G8, Tiger Lake: PCI `8086:A0FC`, subsystem `103C:8720`, revision `20`. It refuses anything else.
- OpenCore. Tested with OpenCore 1.0.8 on macOS Tahoe 26.7.2. The build targets macOS 26.5 or later.
- For the fold switch: `SSDT-TBSW` and the two renames below.
- For the keyboard and trackpad controls: VoodooPS2 2.3.7 and VoodooI2C with VoodooI2CHID.

## Install

Back up your EFI first, and keep a USB stick that boots.

1. Disable the previous RotomISH entry, if present. Copy `RotomISH.kext` to `EFI/OC/Kexts` and add it under Kernel > Add, after the VoodooPS2 and VoodooI2C entries.
   `ExecutablePath` is `Contents/MacOS/RotomISH`, `PlistPath` is `Contents/Info.plist`.
2. Copy the supplied `ACPI/SSDT-TBSW.aml` (or compile the adjacent DSL with `iasl`) to `EFI/OC/ACPI` and add it under ACPI > Add.
3. Add two entries under ACPI > Patch. Both use Count `1`, TableSignature `53534454` (SSDT) and OemTableId
   `5441424C45545043` (TABLETPC):

   | Comment | Find | Replace |
   |---|---|---|
   | _Q30 to XQ30 | `5F513330` | `58513330` |
   | _Q31 to XQ31 | `5F513331` | `58513331` |

4. If you used the older standalone `TabletSwitch.kext`, remove its entry. This driver contains it.
5. Restart. `ioreg -r -c RotomISH -d1 -w0` should show `"InitStatus" = "Bus ready"` and `"StreamStatus" = "Both observed"`.

Steps 2 and 3 are only for the fold switch. The hub can start independently. Install or remove the SSDT and both patches as a unit.

## Rollback

- Only the macOS light sensor: add the boot argument `-rotomnolight`.
- All of it: disable the RotomISH entry in OpenCore, then the SSDT and both renames together. Never leave the
  renames on without the SSDT, or HP's own fold handling stops running.

## Reporting a problem

1. Swap in the debug kext from the release (same name and identifier) and restart.
2. Make the problem happen, then run `bash rotomish-dump.sh --logs` in the top folder. For a problem during startup use `--logs-boot`, which reads everything since the last startup and can take a few minutes. It saves one text file to the Desktop.
3. The report holds selected status fields and the debug messages of the driver and app. It omits sensor readings and every other log line. Review it before sharing.

The debug kext logs setup messages and errors, never the contents of sensor reports.

## Known limits

- One laptop model. The sensor layouts are checked against this model's exact descriptors. Another firmware
  with different descriptors gets no sensor data, by design. Porting means recording that machine's layouts first.
- The compass reads far too strong a field in some positions, in Linux as well. Don't trust its heading.
- The fold switch says "tablet" in tent position too. The app does not use the lid angle to distinguish these positions.
- The driver polls the hub every 5 to 20 ms and uses no interrupts. The battery cost hasn't been measured.
- The hub is set up again after sleep. If a sensor stops while running, it stays off until the next sleep or restart.
- Other macOS versions are untested. The light sensor depends on how macOS 26.7.2 finds its sensors.

See [what has been tested](../README.md#what-has-been-tested). The debug driver has only been built and tested offline, not loaded on hardware.

## Building

Xcode command line tools, plus the headers of [MacKernelSDK](https://github.com/acidanthera/MacKernelSDK) at commit
`05094e5e88cec7caedbfb35e8449ed0db94bf95b`, placed in `driver/MacKernelSDK/Headers` or supplied via the absolute path in `ROTOMISH_HEADERS`. Run these commands from `driver/`.

- `bash RotomISH/build.sh` makes the release kext, `bash RotomISH/build.sh debug` the debug one.
- `bash build-all.sh` builds both and runs all eight tests under AddressSanitizer and UndefinedBehaviorSanitizer in both modes. Python 3 generates synthetic samples. The public tests reject malformed descriptors and simulate a positive match. Private replay uses actual descriptors and trace data via `ROTOM_CAPTURE_ROOT`.

## Credits

See [CREDITS.md](../CREDITS.md). Licence: GPL-2.0-only.
