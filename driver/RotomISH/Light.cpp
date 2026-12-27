// SPDX-License-Identifier: GPL-2.0-only
// RotomLight: gives the G8's ambient light readings to macOS as a HID light sensor, so that macOS can
// run its own automatic brightness. It matches on RotomISH once LightReady is set, and only reads
// RotomISH's LightReading. It never touches the hardware or RotomISH's gate.
#include <IOKit/IOLib.h>
#include <IOKit/IOTimerEventSource.h>
#include <IOKit/IOWorkLoop.h>
#include <IOKit/hid/IOHIDEvent.h>
#include <IOKit/hid/IOHIDEventService.h>
#include <kern/clock.h>
#include "Debug.hpp"
#include "Light.hpp"

const LightReading *rotomLightReading(IOService *);

class RotomLight : public IOHIDEventService {
    OSDeclareDefaultStructors(RotomLight)
    const LightReading *reading=nullptr;
    IOWorkLoop *loop=nullptr;
    IOTimerEventSource *timer=nullptr;
    IOLock *lock=nullptr;               // guards millilux, stamp and valid
    OSString *transport=nullptr, *product=nullptr;
    LightPolicy policy;                 // timer only
    unsigned events=0;                  // timer only
    unsigned millilux=0;
    AbsoluteTime stamp=0;
    bool valid=false;

    static void fire(OSObject *object,IOTimerEventSource *source) {
        static_cast<RotomLight *>(object)->look();
        source->setTimeoutMS(LightPolicy::period);
    }
    void look() {
        unsigned value=0,count=0;
        reading->load(value,count);
        AbsoluteTime now=0; UInt64 ns=0;
        clock_get_uptime(&now);
        absolutetime_to_nanoseconds(now,&ns);
        const bool send=policy.step(ns,count,value);
        if (!policy.fresh) return;
        IOLockLock(lock);
        millilux=value; stamp=now; valid=true;
        IOLockUnlock(lock);
        if (!send) return;
        auto *event=IOHIDEvent::ambientLightSensorEvent(now,LightPolicy::lux(value));
        if (!event) return;
        dispatchEvent(event);
        event->release();
        setProperty("LightEvents",++events,32);
        setProperty("LightLux",LightPolicy::lux(value),32);
    }
    // Removing the timer waits for a running look(), so nothing reads RotomISH after this.
    void quiet() {
        if (!timer) return;
        timer->cancelTimeout();
        if (timer->getWorkLoop()) loop->removeEventSource(timer);
        OSSafeReleaseNULL(timer);
    }
public:
    // Called by IOHIDEventService::start before it asks for strings, the workloop or usages.
    bool handleStart(IOService *provider) override {
        if (!IOHIDEventService::handleStart(provider)) return false;
        reading=rotomLightReading(provider);
        lock=IOLockAlloc();
        loop=IOWorkLoop::workLoop();
        transport=OSString::withCString("ISH");
        product=OSString::withCString("RotomISH Ambient Light Sensor");
        timer=IOTimerEventSource::timerEventSource(this,fire);
        if (!reading || !lock || !loop || !transport || !product || !timer ||
            loop->addEventSource(timer)!=kIOReturnSuccess) return false;
        setProperty("Built-In",kOSBooleanTrue);
        setProperty("LightEvents",events,32);
        return true;
    }
    bool start(IOService *provider) override {
        if (!IOHIDEventService::start(provider)) { quiet(); return false; }
        if (timer->setTimeoutMS(LightPolicy::period)!=kIOReturnSuccess) setProperty("LightError","Timer failed");
        ROTOM_LOG("light sensor published to macOS");
        return true;
    }
    void stop(IOService *provider) override {
        quiet();
        IOHIDEventService::stop(provider);
    }
    void free() override {
        quiet();
        if (lock) { IOLockFree(lock); lock=nullptr; }
        OSSafeReleaseNULL(transport);
        OSSafeReleaseNULL(product);
        // The base class still has event sources on this loop, so it goes last.
        auto *last=loop;
        loop=nullptr;
        IOHIDEventService::free();
        if (last) last->release();
    }
    IOWorkLoop *getWorkLoop() const override { return loop ? loop : IOHIDEventService::getWorkLoop(); }
    OSString *getTransport() override { return transport; }
    OSString *getProduct() override { return product; }
    UInt32 getPrimaryUsagePage() override { return 0xff00; }    // Apple vendor page
    UInt32 getPrimaryUsage() override { return 4; }             // ambient light sensor
    // The latest real reading with its own time, or nothing if there has not been one.
    IOHIDEvent *copyEvent(IOHIDEventType type,IOHIDEvent *matching,IOOptionBits options) override {
        if (type!=kIOHIDEventTypeAmbientLightSensor) return IOHIDEventService::copyEvent(type,matching,options);
        if (!lock) return nullptr;
        IOLockLock(lock);
        const bool have=valid;
        const unsigned value=millilux;
        const AbsoluteTime when=stamp;
        IOLockUnlock(lock);
        return have ? IOHIDEvent::ambientLightSensorEvent(when,LightPolicy::lux(value)) : nullptr;
    }
};
OSDefineMetaClassAndStructors(RotomLight,IOHIDEventService)
