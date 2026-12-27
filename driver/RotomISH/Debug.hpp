// SPDX-License-Identifier: GPL-2.0-only
#pragma once
// The debug build (build.sh debug) writes setup steps, every setup message header and errors to
// the kernel log. The release build compiles all of it out, so its code is unchanged.
// Only headers are logged. Report bodies are not, because they can hold sensor serial numbers.
#ifdef ROTOM_DEBUG
#include <IOKit/IOLib.h>
#define ROTOM_LOG(format, ...) IOLog("RotomISH: " format "\n", ##__VA_ARGS__)
#else
#define ROTOM_LOG(format, ...) do {} while (0)
#endif
