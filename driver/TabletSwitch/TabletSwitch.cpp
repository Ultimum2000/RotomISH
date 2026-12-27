// SPDX-License-Identifier: GPL-2.0-only
// TabletSwitch: publishes the convertible's fold state (laptop vs tablet) to macOS.
// Binds to the ACPI device GTBS0001 from SSDT-TBSW. Event-driven: HP's EC queries
// _Q30/_Q31 notify the device; we re-read RAWS and tell user-space clients.
// It only reports the fold and carries behaviour toggles. The sensors, rotation and
// auto-brightness never depend on it.
// Toggles: setProperties {"TrackpadEnabled": bool, "KeyboardEnabled": bool}, either or both.
// Unfolding always re-enables both.
#include <IOKit/IOService.h>
#include <IOKit/IOLib.h>
#include <IOKit/acpi/IOACPIPlatformDevice.h>
#include <IOKit/IOMessage.h>

#ifndef kIOACPIMessageDeviceNotification
#define kIOACPIMessageDeviceNotification iokit_family_msg(sub_iokit_acpi, 0x10)
#endif

#include <IOKit/IOWorkLoop.h>
#include <IOKit/IOTimerEventSource.h>
#include "../RotomISH/Debug.hpp"

class TabletSwitch : public IOService {
    OSDeclareDefaultStructors(TabletSwitch)
    IOACPIPlatformDevice *ec = nullptr;
    IOWorkLoop *loop = nullptr;
    IOTimerEventSource *timer = nullptr;
    UInt32 pending = 0, observed = 0, retries = 0, reads = 0, changes = 0;
    int mode = -1;
    UInt32 settle = 0;
    IOLock *lock = nullptr;
    bool ready = false;
    bool trackpadOff = false, keyboardOff = false;
    void free() override;
    static void sample(OSObject *owner, IOTimerEventSource *);
    void cleanup();
    UInt32 tell(const char *name, UInt32 type, bool enable);
    void trackpad(bool enable);
    void keyboard(bool enable);
public:
    IOReturn setProperties(OSObject *) override;
    bool start(IOService *) override;
    void stop(IOService *) override;
    IOReturn message(UInt32, IOService *, void *) override;
};
OSDefineMetaClassAndStructors(TabletSwitch, IOService)

void TabletSwitch::sample(OSObject *owner, IOTimerEventSource *timer) {
    auto *s = static_cast<TabletSwitch *>(owner);
    IOLockLock(s->lock);
    auto events = s->pending;
    IOLockUnlock(s->lock);
    if (events != s->observed) {
        s->retries = 0;
        s->settle = 2;
    }
    s->observed = events;
    s->setProperty("Events", events, 32);
    // One EC read per sample. Same bit polarity as SSDT-TBSW.TMOD.
    UInt32 raw = 0;
    auto rc = s->ec->evaluateInteger("RAWS", &raw);
    s->setProperty("ReadStatus", static_cast<UInt32>(rc), 32);
    s->setProperty("Reads", ++s->reads, 32);
    ROTOM_LOG("switch: read=%08x raw=%02x events=%u", static_cast<UInt32>(rc), raw, events);
    if (rc != kIOReturnSuccess || raw > 255) {
        s->setProperty("StateValid", kOSBooleanFalse);
        IOLockLock(s->lock);
        if (s->ready && events == s->pending && s->retries < 6)
            timer->setTimeoutMS(250U << s->retries++);
        IOLockUnlock(s->lock);
        return;
    }
    s->retries = 0;
    int next = (raw & 0x40) == 0;
    if (s->mode >= 0 && next != s->mode) ++s->changes;
    if (!next && s->trackpadOff) s->trackpad(true);
    if (!next && s->keyboardOff) s->keyboard(true);
    s->mode = next;
    s->setProperty("Transitions", s->changes, 32);
    s->setProperty("ECVBPS", raw, 32);
    s->setProperty("TabletMode", next ? kOSBooleanTrue : kOSBooleanFalse);
    s->setProperty("StateValid", kOSBooleanTrue);
    // Two finite rechecks after an EC burst. Never count them as notifications.
    IOLockLock(s->lock);
    if (s->ready && events == s->pending && s->settle) {
        timer->setTimeoutMS(s->settle == 2 ? 1500 : 3000);
        --s->settle;
    }
    IOLockUnlock(s->lock);
    s->messageClients(kIOMessageServicePropertyChange);
}

bool TabletSwitch::start(IOService *provider) {
    if (!IOService::start(provider)) return false;
    ec = OSDynamicCast(IOACPIPlatformDevice, provider);
    if (!ec) return false;
    lock = IOLockAlloc();
    if (!lock) return false;
    loop = IOWorkLoop::workLoop();
    timer = IOTimerEventSource::timerEventSource(this, sample);
    if (!loop || !timer || loop->addEventSource(timer) != kIOReturnSuccess) {
        OSSafeReleaseNULL(timer);
        OSSafeReleaseNULL(loop);
        return false;
    }
    setProperty("StateValid", kOSBooleanFalse);
    // Present from the start, so the app can tell this driver supports them.
    setProperty("TrackpadEnabled", kOSBooleanTrue);
    setProperty("KeyboardEnabled", kOSBooleanTrue);
    // How many drivers the last toggle reached. 0 until a toggle is used.
    setProperty("TrackpadsFound", 0ULL, 32);
    setProperty("KeyboardsFound", 0ULL, 32);
    if (timer->setTimeoutMS(750) != kIOReturnSuccess) { cleanup(); return false; }
    IOLockLock(lock);
    ready = true;
    IOLockUnlock(lock);
    registerService();
    return true;
}

// Tells a driver class to turn its input on or off. The argument is a bool, true = enabled.
UInt32 TabletSwitch::tell(const char *name, UInt32 type, bool enable) {
    UInt32 found = 0;
    auto *match = serviceMatching(name);
    if (auto *it = match ? getMatchingServices(match) : nullptr) {
        while (auto *service = OSDynamicCast(IOService, it->getNextObject())) {
            bool value = enable;
            service->message(type, this, &value);
            ++found;
        }
        it->release();
    }
    OSSafeReleaseNULL(match);
    return found;
}
// Same message VoodooPS2 keyboards send to VoodooI2C to turn a touchpad on or off.
// Matches the precision touchpad class only, so the touchscreen keeps working.
void TabletSwitch::trackpad(bool enable) {
    auto found = tell("VoodooI2CPrecisionTouchpadHIDEventDriver", iokit_vendor_specific_msg(100), enable);
    trackpadOff = !enable && found;
    ROTOM_LOG("trackpad %s, %u found", enable ? "on" : "off", found);
    setProperty("TrackpadEnabled", trackpadOff ? kOSBooleanFalse : kOSBooleanTrue);
    setProperty("TrackpadsFound", found, 32);
}
// kPS2K_setKeyboardStatus in VoodooPS2 2.3.7. It drops key presses in the built-in keyboard's
// driver and still passes releases. USB and Bluetooth keyboards use other drivers.
void TabletSwitch::keyboard(bool enable) {
    auto found = tell("ApplePS2Keyboard", iokit_vendor_specific_msg(200), enable);
    keyboardOff = !enable && found;
    ROTOM_LOG("keyboard %s, %u found", enable ? "on" : "off", found);
    setProperty("KeyboardEnabled", keyboardOff ? kOSBooleanFalse : kOSBooleanTrue);
    setProperty("KeyboardsFound", found, 32);
}
IOReturn TabletSwitch::setProperties(OSObject *properties) {
    auto *dict = OSDynamicCast(OSDictionary, properties);
    auto *pad = dict ? OSDynamicCast(OSBoolean, dict->getObject("TrackpadEnabled")) : nullptr;
    auto *keys = dict ? OSDynamicCast(OSBoolean, dict->getObject("KeyboardEnabled")) : nullptr;
    if (!pad && !keys) return kIOReturnUnsupported;
    if (!loop) return kIOReturnNotReady;
    // Serialised with sample(), which also calls trackpad() and keyboard().
    return loop->runAction([](OSObject *self, void *padValue, void *keysValue, void *, void *) -> IOReturn {
        auto *s = static_cast<TabletSwitch *>(self);
        auto *pad = static_cast<OSBoolean *>(padValue);
        auto *keys = static_cast<OSBoolean *>(keysValue);
        bool padOff = pad && !pad->isTrue(), keysOff = keys && !keys->isTrue();
        // Turning on is always allowed. Never turn anything off while the switch says laptop.
        if (pad && !padOff) s->trackpad(true);
        if (keys && !keysOff) s->keyboard(true);
        if ((padOff || keysOff) && s->mode == 0) return kIOReturnNotPermitted;
        if (padOff) s->trackpad(false);
        if (keysOff) s->keyboard(false);
        return (padOff && !s->trackpadOff) || (keysOff && !s->keyboardOff) ? kIOReturnNoDevice : kIOReturnSuccess;
    }, this, pad, keys);
}

void TabletSwitch::cleanup() {
    if (trackpadOff) trackpad(true);
    if (keyboardOff) keyboard(true);
    IOLockLock(lock);
    ready = false;
    IOLockUnlock(lock);
    if (timer) {
        timer->cancelTimeout();
        loop->removeEventSource(timer);
        OSSafeReleaseNULL(timer);
    }
    OSSafeReleaseNULL(loop);
}
void TabletSwitch::free() {
    if (lock) IOLockFree(lock);
    IOService::free();
}
void TabletSwitch::stop(IOService *provider) {
    cleanup();
    IOService::stop(provider);
}
IOReturn TabletSwitch::message(UInt32 type, IOService *provider, void *arg) {
    if (type == kIOACPIMessageDeviceNotification && lock) {
        IOLockLock(lock);
        if (!ready) { IOLockUnlock(lock); return kIOReturnNotReady; }
        ++pending;
        auto rc = timer->setTimeoutMS(30);
        IOLockUnlock(lock);
        return rc;
    }
    return IOService::message(type, provider, arg);
}
