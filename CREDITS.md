# Credits and licences

RotomISH driver 0.5.0 and companion 0.4.1 are distributed under [GPL-2.0-only](LICENSE). The references below retain their own licences. The source and binary packages include the RotomISH components, example configuration and documentation. Obtain the operating system, SDKs, bootloader and other drivers separately.

## Sensor hub and rotation

| Project | Licence at the reviewed source | Contribution to this work |
|---|---|---|
| Intel and Linux contributors, [intel-ish-hid](https://github.com/torvalds/linux/tree/v6.18/drivers/hid/intel-ish-hid), [hid-sensor-hub](https://github.com/torvalds/linux/blob/v6.18/drivers/hid/hid-sensor-hub.c), [IIO HID sensors](https://github.com/torvalds/linux/tree/v6.18/drivers/iio/common/hid-sensors) | GPL-2.0-only for the reviewed drivers, see [kernel licensing](https://docs.kernel.org/process/license-rules.html) | Registers, bus negotiation, message lengths, power and reporting order. Ubuntu input and IIO traces provided independent checks. |
| yankedi and HP EliteBook Tiger Lake macOS Contributors, [TGLIshAls](https://github.com/yankedi/HP-Elite-Dragonfly-G2-Hackintosh/tree/f55138b11b67bf2b822f1f17b983919d0f8db57c/mac-for-elitebook/drivers/TGLIshAls) | [BSD-3-Clause](https://github.com/yankedi/HP-Elite-Dragonfly-G2-Hackintosh/blob/f55138b11b67bf2b822f1f17b983919d0f8db57c/mac-for-elitebook/drivers/TGLIshAls/LICENSE) for this subdirectory | Tiger Lake light sensor and protocol reference on the Dragonfly G2. [Licence text](licenses/TGLIshAls-BSD-3-Clause.txt) included. |
| AlexFullmoon, [YogaISH](https://github.com/AlexFullmoon/YogaSMC/commit/556a6cb7edd6607bb1162b1bb796a73ee6a62f51), built on Zhen-zen and contributors’ [YogaSMC](https://github.com/zhen-zen/YogaSMC) | GPL-2.0-only for YogaISH, GPL v2 for YogaSMC | The closest reference for the driver's design: polling the hub without interrupts and the start-up order. Evidence that starting the hub can enable firmware posture events. |
| yjmd2222, [IntelISH and IntelISHRotation](https://github.com/yjmd2222/IntelISH/tree/926a60b858843e4cea0ea7a86db55d3798762a5e) | [GPL v2](https://github.com/yjmd2222/IntelISH/blob/926a60b858843e4cea0ea7a86db55d3798762a5e/LICENSE), GPL-2.0-only in the reviewed source | Earlier HP implementation, rotation and companion comparison. Related [FBReannounce](https://github.com/yjmd2222/fbreannounce) is GPL v2. |
| Os-Cacace and [Touchintosh](https://github.com/Os-Cacace/Touchintosh/tree/b5b8c5e756fc1ed22d938fd9003428afa82455cf) contributors | [MIT](https://github.com/Os-Cacace/Touchintosh/blob/b5b8c5e756fc1ed22d938fd9003428afa82455cf/LICENSE) for app and installer, [GPL v2](https://github.com/Os-Cacace/Touchintosh/tree/b5b8c5e756fc1ed22d938fd9003428afa82455cf/Driver/IntelISH) for its IntelISH port | Comparison of rotation, gestures, pen and keyboard designs. No Touchintosh driver patch is applied. |
| wqhqq1, [ThinkBook 16 G7+ kexts](https://github.com/wqhqq1/Thinkbook16-G7p-kexts/tree/b2d1846be490978ae3931c14b14e8d29341a03e6) | GPL-2.0-only for ThinkBookISHProbe, other parts under their own licences | Comparison with another ISH light sensor driver, from its documentation. No code from it is included. |

## Interoperability and build tools

| Project | Licence or terms | Role |
|---|---|---|
| Acidanthera [VoodooPS2](https://github.com/acidanthera/VoodooPS2/blob/7eab4a344d901d1e4aa6ece4189ecde5a7356287/LICENSE.md) | APSL 2.0 at repository root | Built-in keyboard enable message. |
| Alexandre Daoud and contributors, [VoodooI2C](https://github.com/VoodooI2C/VoodooI2C/blob/2134ba8a7792f277a30ceb781535cb245298ddc8/LICENSE.txt) | GPL v3 in the repository licence file | I²C input stack. |
| [VoodooI2CHID](https://github.com/VoodooI2C/VoodooI2CHID/tree/63332412418fee744bff507acb012796c023aa82) | No standalone grant found at this revision. Source files carry Alexandre Daoud’s copyright. | Existing touchpad service and touchscreen HID reports. No satellite code or binary is included. |
| [VoodooInput](https://github.com/acidanthera/VoodooInput) and [VoodooGPIO](https://github.com/VoodooI2C/VoodooGPIO) | GPL v2 and GPL v3 respectively | Associated input stack. No direct link to these modules. |
| [OpenCorePkg](https://github.com/acidanthera/OpenCorePkg) | BSD-3-Clause at root | Boot-time loading and ACPI configuration. |
| [MacKernelSDK](https://github.com/acidanthera/MacKernelSDK/tree/05094e5e88cec7caedbfb35e8449ed0db94bf95b) | [APSL 2.0](https://github.com/acidanthera/MacKernelSDK/blob/05094e5e88cec7caedbfb35e8449ed0db94bf95b/LICENSE.txt) and individual header notices | Additional HID service headers. |
| Apple Xcode, macOS SDK and system frameworks | Apple developer terms and individual source notices | Compiler, IOKit, AppKit, SwiftUI, CoreGraphics, ScreenCaptureKit and ServiceManagement. |
| [ACPICA](https://github.com/acpica/acpica) | BSD-3-Clause option, see individual notices | iASL compiles the project’s own SSDT. |

## Other research

The review also covered [TOSMotionSensor](https://github.com/jslegendre/TOSMotionSensor) (GPL v2), [BigSurface](https://github.com/Xiashangning/BigSurface) (GPL v3), and [iio-sensor-proxy](https://gitlab.freedesktop.org/hadess/iio-sensor-proxy) ([GPL v3 packaging](https://www.archlinux.de/packages/extra/x86_64/iio-sensor-proxy)) as examples on other hardware or systems. [Lilu](https://github.com/acidanthera/Lilu), [VirtualSMC](https://github.com/acidanthera/VirtualSMC) and [WhateverXe](https://github.com/b00t0x/WhateverXe) are separate projects under BSD-3-Clause at their repository roots. The G8 uses WhateverXe for graphics. RotomISH communicates with the framebuffer through macOS.

Thanks to the maintainers and hardware testers. Claude Code and OpenAI Codex assisted with development and review.
