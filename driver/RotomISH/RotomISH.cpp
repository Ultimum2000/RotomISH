// SPDX-License-Identifier: GPL-2.0-only
#include <IOKit/IOCommandGate.h>
#include <IOKit/pci/IOPCIDevice.h>
#include <IOKit/IOLib.h>
#include <IOKit/IOTimerEventSource.h>
#include <IOKit/IOWorkLoop.h>
#include <kern/clock.h>
#include <pexpert/pexpert.h>
#include "Debug.hpp"
#include "Bus.hpp"
#include "Stream.hpp"
#include "Light.hpp"

class RotomISH : public IOService {
    OSDeclareDefaultStructors(RotomISH)
    IOPCIDevice *pci = nullptr;
    IOMemoryMap *bar = nullptr;
    IOWorkLoop *loop = nullptr;
    IOTimerEventSource *timer = nullptr;
    IOCommandGate *gate = nullptr;
    Bus bus;
    Descriptors hid;
    Stream stream;
    void reportFeatures() {
        const char *names[2][Stream::run]={{"LightGet","LightPowerSet","LightSet","LightVerify"},
                                 {"AccelGet","AccelPowerSet","AccelSet","AccelVerify"}};
        for(unsigned d=0;d<2;d++) for(unsigned i=0;i<Stream::run;i++) {
            const auto &r=stream.replies[d][i];
            char line[96];
            // Empty SET with status zero is distinct from a missing reply.
            if (!r.report && !r.bytes && !r.status) {
                removeProperty(names[d][i]);
                continue;
            }
            snprintf(line,sizeof(line),"status=%u bytes=%u report=%u reporting=%u power=%u",
                     r.status,r.bytes,r.report,r.reporting,r.power);
            setProperty(names[d][i],line);
            ROTOM_LOG("%s %s",names[d][i],line);
        }
    }
    LightReading light;
    bool lightOffered=false;
    // RotomLight matches on LightReady. Offered once per load, and only after real samples.
    void offerLight(unsigned before) {
        if (stream.samples[0]==before || static_cast<int>(stream.light)<0) return;
        light.store(stream.light);
        if (lightOffered || stream.samples[0]<LightPolicy::ready || isInactive()) return;
        lightOffered=true;
        int off=0;
        if (PE_parse_boot_argn("-rotomnolight",&off,sizeof(off))) return;
        setProperty("LightReady",kOSBooleanTrue);
        registerService();
    }
    unsigned diagnosticTicks=0;
#ifdef ROTOM_DEBUG
    const char *lastState=nullptr;
#endif
    void publishInput() {
        stream.diag.publish([this](const char *key,const char *value) {
            setProperty(key,value);
        },stream.used);
        const auto &d=stream.direct;
        char direct[208];
        snprintf(direct,sizeof(direct),
                 "eligible=%u noCredit=%u queued=%u replied=%u status=%u bytes=%u report=%u state=%u event=%u",
                 d.eligible,d.noCredit,d.queued,d.replied,d.status,d.bytes,d.report,d.state,d.event);
        setProperty("AccelDirectRead",direct);
        diagnosticTicks=0;
    }
    void publishStream(const char *state) {
        // Flush at setup transitions and before a timer stops. Sample delivery
        // never requires publishing the diagnostic strings at sample rate.
        if (!stream.active || stream.error || stream.mode!=Stream::run || !powered)
            publishInput();
#ifdef ROTOM_DEBUG
        // Runs for every sample, so only changes are logged.
        if (state!=lastState) { lastState=state; ROTOM_LOG("stream: %s",state); }
#endif
        setProperty("StreamStatus",state);
        setProperty("ProfileMask",stream.matched,32);
        setProperty("ConfiguredMask",stream.configured,32);
        setProperty("RejectedMask",stream.rejected,32);
        setProperty("FeatureDevice",stream.device,32);
        setProperty("FeaturePhase",stream.mode,32);
        setProperty("FeatureStatus",stream.lastStatus,32);
        setProperty("StreamDrops",stream.bad,32);
        setProperty("LightRaw",stream.light,32);
        setProperty("AccelXYZ",stream.axes,sizeof(stream.axes));
        setProperty("LightSamples",stream.samples[0],32);
        setProperty("AccelSamples",stream.samples[1],32);
    }
    // Everything but the hinge costs power, so it runs only while someone is looking.
    // The app renews this every few seconds. It lapses if the app goes away.
    uint64_t allUntil=0;
    unsigned extraTicks=0, extraRevision=0, hingeSeen=0;
#ifdef ROTOM_DEBUG
    unsigned extraLogged=~0U;
#endif
    static uint64_t nanoseconds() {
        uint64_t t=0,ns=0;
        clock_get_uptime(&t); absolutetime_to_nanoseconds(t,&ns);
        return ns;
    }
    void publishExtras(bool all) {
        const auto &x=stream.extras;
        char key[40], line[256];
        for (unsigned i=0;i<Extras::total;i++) {
            if (!all && i!=Extras::hinge) continue;
            snprintf(key,sizeof(key),"%sSamples",x.spec[i].name);
            setProperty(key,x.samples[i],32);
            if (x.samples[i])
                setProperty(x.spec[i].name,(void *)x.values[i],x.spec[i].count*sizeof(int));
        }
        if (!all) return;
        int used=0;
        for (unsigned i=0;i<Extras::total && used>=0 && used<(int)sizeof(line);i++)
            used+=snprintf(line+used,sizeof(line)-used,"%s%s=%s",i?" ":"",x.spec[i].name,Extras::word(x.state[i]));
        setProperty("ExtraSensors",line);
#ifdef ROTOM_DEBUG
        if (extraLogged!=x.revision) { extraLogged=x.revision; ROTOM_LOG("extras: %s timeouts=%u stray=%u",line,x.timeouts,x.stray); }
#endif
        setProperty("ExtraTimeouts",x.timeouts,32);
        setProperty("ExtraStray",x.stray,32);
    }
    void serviceExtras() {
        auto &x=stream.extras;
        const bool all=nanoseconds()<allUntil;
        x.want=all ? (1U<<Extras::total)-1 : 1U<<Extras::hinge;
        x.tick();
        if (extraRevision!=x.revision || (all && ++extraTicks>=20)) {
            extraRevision=x.revision; extraTicks=0; hingeSeen=x.samples[Extras::hinge];
            publishExtras(true);
        } else if (hingeSeen!=x.samples[Extras::hinge]) {
            hingeSeen=x.samples[Extras::hinge];
            publishExtras(false);
        }
    }
    void sample() {
        if (stream.error) return;
        if (stream.mode!=Stream::run && ++stream.ticks>800) stream.error="Feature timeout";
        if (stream.mode==Stream::run && ++stream.idle>750 &&
            !stream.samples[0] && !stream.samples[1]) stream.error="No samples";
        if (stream.error) { publishStream(stream.error); return; }
        const UInt32 before=stream.samples[0]+stream.samples[1];
        const auto mode=stream.mode;
        UInt32 rx=read(0x54),tx=read(0x48);
        if (rx==~0U || tx==~0U) { stream.error="MMIO unavailable"; publishStream(stream.error); return; }
        if (rx&Bus::busy) {
            UInt32 in[32]={};
            unsigned len=rx&1023;
            if (len<=128) for(unsigned i=0;i<(len+3)/4;i++) in[i]=read(0x60+4*i);
            write(0x54,0);
            (void)read(0x34);
            const unsigned priorRevision=stream.revision, priorLight=stream.samples[0];
            stream.receive(hid,rx,in,buffer);
            if(priorRevision!=stream.revision) reportFeatures();
            offerLight(priorLight);
        }
        if (!(tx&Bus::busy)) {
            UInt32 out[32]={};
            auto door=stream.next(hid,out);
            if (door) {
                for(unsigned i=0;i<((door&1023)+3)/4;i++) write(0xe0+4*i,out[i]);
                write(0x48,door);
                (void)read(0x34);
            }
        }
        if (stream.setupFailed())
            stream.error="Feature setup rejected";
        if (stream.error) { publishStream(stream.error); return; }
        if (stream.settled()) serviceExtras();
        if (stream.mode==Stream::run && (mode!=stream.mode || ++diagnosticTicks>=50))
            publishInput();
        if (before!=stream.samples[0]+stream.samples[1] || mode!=stream.mode)
            publishStream(stream.mode!=Stream::run?"Configuring":
                (stream.samples[0] && stream.samples[1]?"Both observed":stream.probeReadback()?"Checking for samples":"Waiting for both"));
        // Drain fragments promptly, back off between reports.
        unsigned delay=(stream.mode!=Stream::run || stream.used || (rx&Bus::busy))?5:20;
        if (timer->setTimeoutMS(delay)!=kIOReturnSuccess) {
            publishInput();
            publishStream("Stream timer failed");
        }
    }
    UInt8 *buffer=nullptr;
    unsigned hidTicks=0;
    void reportHID(const char *state) {
        setProperty("HIDStage",hid.stage,32);
        setProperty("HIDCount",hid.count,32);
        setProperty("DescriptorCount",hid.stored,32);
        setProperty("DescriptorErrors",hid.errors,32);
        setProperty("HIDIndex",hid.index,32);
        setProperty("HIDCommand",hid.command,32);
        setProperty("HIDFrames",hid.frames,32);
        setProperty("HIDLastReply",hid.last,32);
        setProperty("HIDLastStatus",hid.status,32);
        setProperty("DescriptorStatus",state);
        ROTOM_LOG("descriptors: %s stage=%u devices=%u stored=%u errors=%u",state,hid.stage,hid.count,hid.stored,hid.errors);
    }
    void collect() {
        if (stream.active) { sample(); return; }
        if (!buffer || !bus.hid) { reportHID(buffer?"No HID client":"No buffer"); return; }
        hid.address=bus.hid;
        if (++hidTicks>3000) {
            setProperty("HIDTimeoutStage",hid.stage,32);
            reportHID(hid.error?hid.error:"Timeout");
            return;
        }
        auto rx=read(0x54), tx=read(0x48);
        if (rx==~0U || tx==~0U) { reportHID("MMIO unavailable"); return; }
        if (rx&Bus::busy) {
            UInt32 in[32]={};
            unsigned len=rx&1023;
            if (len<=128)
                for (unsigned i=0;i<(len+3)/4;i++) in[i]=read(0x60+4*i);
            write(0x54,0);
            (void)read(0x34);
            ROTOM_LOG("hid rx door=%08x head=%08x",rx,in[0]);
            hid.receive(rx,in,buffer,[this](unsigned cmd,unsigned index,const UInt8 *bytes,unsigned size) {
                char key[32];
                if (cmd==33) return setProperty("HIDDeviceList",(void *)bytes,size);
                if (cmd==1) stream.match(hid.ids[index],bytes,size);
                snprintf(key,sizeof(key),"%sDescriptor%u",cmd?"Report":"HID",index);
                return setProperty(key,(void *)bytes,size);
            });
        }
        if (hid.stage==Descriptors::disconnect && !hid.error && !hid.errors && hid.count==6 && hid.stored==12) {
            if (stream.matched==3) {
                stream.active=true;
                reportHID("Complete");
                publishStream("Configuring");
                sample();
                return;
            }
            publishStream("Unknown G8 profile");
        }
        if (!(tx&Bus::busy)) {
            UInt32 out[3]={};
            auto door=hid.next(out);
            if (door) {
                for (unsigned i=0;i<((door&1023)+3)/4;i++) write(0xe0+4*i,out[i]);
                write(0x48,door);
                (void)read(0x34);
                ROTOM_LOG("hid tx door=%08x head=%08x stage=%u",door,out[0],hid.stage);
            }
        }
        if (hid.stage==Descriptors::finished) {
            reportHID(hid.error?hid.error:(hid.errors?"Partial":"Complete"));
            return;
        }
        if (timer->setTimeoutMS(5)!=kIOReturnSuccess) reportHID("Timer failed");
    }
    UInt32 ticks = 0, host = 0, remap = 0, pimr = 0, fw = 0, wakes = 0;
    bool changed = false, powered = false, enabledMemory = false;
    UInt32 read(unsigned off) {
        return *reinterpret_cast<volatile UInt32 *>(bar->getVirtualAddress()+off);
    }
    void write(unsigned off, UInt32 v) {
        *reinterpret_cast<volatile UInt32 *>(bar->getVirtualAddress()+off)=v;
        OSSynchronizeIO();
    }
    void publish(const char *state) {
        setProperty("InitStatus",state);
        ROTOM_LOG("bus: %s phase=%u fw=%08x tx=%u rx=%u clients=%u hid=%u attempt=%u",state,bus.phase,fw,bus.tx,bus.rx,bus.clients,bus.hid,wakes);
        setProperty("Phase",bus.phase,32);
        setProperty("FirmwareStatus",fw,32);
        setProperty("TxCount",bus.tx,32);
        setProperty("RxCount",bus.rx,32);
        setProperty("ClientCount",bus.clients,32);
        setProperty("HIDAddress",bus.hid,32);
        setProperty("LastDoorbell",bus.lastDoor,32);
        setProperty("LastMessage",bus.lastMsg,32);
        setProperty("Subscribed",bus.subscribed?kOSBooleanTrue:kOSBooleanFalse);
        setProperty("Attempts",wakes,32);
    }
    void restore() {
        if (!changed) return;
        changed=false;
        if (read(0x34)==0xffffffffU) return;
        write(0x368,remap);
        if (!(remap&1)) {
            for (unsigned i=0;i<20 && (read(0x34)&0xf0000);++i) IOSleep(1);
            if (read(0x34)&0xf0000) setProperty("DMAStopTimeout",kOSBooleanTrue);
        }
        write(0x38,host);
        write(8,pimr);
        (void)read(0x34);
    }
    void step() {
        if (!powered) return;
        if (bus.phase==Bus::done) { collect(); return; }
        if (++ticks>800) {
            setProperty("TimeoutPhase",bus.phase,32);
            bus.fail("Timeout");
        }
        fw=read(0x34);
        UInt32 rx=read(0x54), tx=read(0x48);
        if (fw==~0U || tx==~0U || rx==~0U) bus.fail("MMIO unavailable");
        if (bus.phase!=Bus::failed && !changed) {
            host=read(0x38); pimr=read(8); remap=read(0x368);
            setProperty("InitialFWSTS",fw,32);
            setProperty("InitialHost",host,32);
            if (host==~0U || pimr==~0U || remap==~0U || (fw&0xf0000))
                bus.fail("Unsafe initial registers");
            else {
                changed=true;
                write(8,pimr & ~0x101U); // timer-driven, no IRQ handler
                // Discard any stale mailbox left by the previous OS before reset.
                if (rx & Bus::busy) write(0x54,0);
                write(0x38,host|0x80);
                write(0x368,remap|1);
                (void)read(0x34);
                rx=read(0x54); tx=read(0x48);
                if (rx==~0U || tx==~0U) bus.fail("Lost device");
            }
        }
        if (bus.phase!=Bus::failed && (rx&Bus::busy)) {
            UInt32 in[32]={};
            unsigned len=rx&1023;
            if (len<=128)
                for (unsigned i=0;i<(len+3)/4;i++) in[i]=read(0x60+4*i);
            ROTOM_LOG("bus rx door=%08x %08x %08x",rx,in[0],in[1]);
            bus.receive(rx,in);
            write(0x54,0);
            (void)read(0x34);
        }
        if (bus.phase!=Bus::failed && !(tx&Bus::busy)) {
            UInt32 out[5]={};
            UInt32 door=bus.next(fw,out);
            if (door) {
                if (door==0x80040c04) write(0x38,host|0x80);
                for (unsigned i=0;i<(door&1023)/4;i++) write(0xe0+4*i,out[i]);
                write(0x48,door);
                (void)read(0x34);
                ++bus.tx;
                ROTOM_LOG("bus tx door=%08x %08x %08x",door,out[0],out[1]);
            }
        }
        if (bus.phase==Bus::done) {
            reportHID("Collecting");
            publish(bus.hid ? "Bus ready" : "Bus ready without HID");
            collect();
            return;
        }
        if (bus.phase!=Bus::failed && timer->setTimeoutMS(10)==kIOReturnSuccess) return;
        publish(bus.error ? bus.error : "Timer failed");
        restore();
    }
    static void fire(OSObject *o,IOTimerEventSource *) {
        static_cast<RotomISH *>(o)->step();
    }
    void power(bool on) {
        gate->runAction([](OSObject *obj,void *arg,void *,void *,void *) -> IOReturn {
            static_cast<RotomISH *>(obj)->changePower(arg!=nullptr);
            return kIOReturnSuccess;
        }, on ? this : nullptr);
    }
    void changePower(bool on) {
        if (powered!=on) {
            powered=on;
            ROTOM_LOG("power %s",on?"on":"off");
            if (on) {
                stream=Stream{}; extraRevision=hingeSeen=0; publishExtras(true); reportFeatures(); publishStream("Waiting for descriptors");
                hid=Descriptors{}; hidTicks=0;
                removeProperty("HIDTimeoutStage");
                removeProperty("HIDDeviceList");
                for (unsigned i=0;i<Descriptors::limit;i++) {
                    char key[32];
                    snprintf(key,sizeof(key),"ReportDescriptor%u",i);
                    removeProperty(key);
                    snprintf(key,sizeof(key),"HIDDescriptor%u",i);
                    removeProperty(key);
                }
                reportHID("Waiting for bus");
                bus=Bus{}; ticks=0; ++wakes;
                removeProperty("TimeoutPhase");
                publish("Scheduled");
                if (timer->setTimeoutMS(2500)!=kIOReturnSuccess) publish("Schedule failed");
            } else {
                timer->cancelTimeout();
                if (changed && bus.phase==Bus::done && read(0x34)!=~0U && !(read(0x48)&Bus::busy)) {
                    write(0xe0,0x8010000d); write(0xe4,2); write(0xe8,0);
                    write(0xec,3); write(0xf0,2); write(0x48,0x80000414);
                    for (unsigned i=0;i<20 && (read(0x48)&Bus::busy);i++) IOSleep(1);
                }
                restore();
                publishStream("Off");
                publish("Off");
            }
        }

    }
    void releaseResources() {
        if (timer && timer->getWorkLoop()) loop->removeEventSource(timer);
        if (gate && gate->getWorkLoop()) loop->removeEventSource(gate);
        OSSafeReleaseNULL(gate);
        OSSafeReleaseNULL(timer);
        OSSafeReleaseNULL(loop);
        if (buffer) { IOFree(buffer,Descriptors::capacity); buffer=nullptr; }
        OSSafeReleaseNULL(bar);
        if (enabledMemory) pci->setMemoryEnable(false);
        pci->close(this);
    }
public:
    const LightReading *lightReading() const { return &light; }
    bool start(IOService *provider) override;
    // {"AllSensors":true} runs every sensor for the next 15 seconds, false stops them.
    IOReturn setProperties(OSObject *object) override {
        auto dict=OSDynamicCast(OSDictionary,object);
        auto flag=dict?OSDynamicCast(OSBoolean,dict->getObject("AllSensors")):nullptr;
        if (!flag) return kIOReturnUnsupported;
        if (!gate) return kIOReturnNotReady;
        return gate->runAction([](OSObject *obj,void *arg,void *,void *,void *) -> IOReturn {
            static_cast<RotomISH *>(obj)->allUntil=arg?nanoseconds()+15000000000ULL:0;
            return kIOReturnSuccess;
        }, flag->isTrue() ? this : nullptr);
    }
    IOReturn setPowerState(unsigned long state, IOService *device) override {
        if (device==this && loop) power(state!=0);
        return IOPMAckImplied;
    }
    void stop(IOService *provider) override {
        PMstop();
        power(false);
        releaseResources();
        IOService::stop(provider);
    }
};
OSDefineMetaClassAndStructors(RotomISH,IOService)

const LightReading *rotomLightReading(IOService *service) {
    auto hub=OSDynamicCast(RotomISH,service);
    return hub?hub->lightReading():nullptr;
}

bool RotomISH::start(IOService *provider) {
    pci=OSDynamicCast(IOPCIDevice,provider);
    if (!pci || !IOService::start(provider) || pci->configRead32(0)!=0xa0fc8086 ||
        pci->configRead32(0x2c)!=0x8720103c || pci->configRead8(8)!=0x20 ||
        !pci->open(this)) return false;
    auto cmd=pci->configRead16(kIOPCIConfigCommand);
    if (cmd==0xffff) { pci->close(this); return false; }
    setProperty("InitialCommand",cmd,16);
    enabledMemory=!(cmd&kIOPCICommandMemorySpace);
    if (enabledMemory) pci->setMemoryEnable(true);
    bar=pci->mapDeviceMemoryWithRegister(kIOPCIConfigBaseAddress0);
    loop=IOWorkLoop::workLoop();
    gate=IOCommandGate::commandGate(this);
    timer=IOTimerEventSource::timerEventSource(this,fire);
    if (!bar || !bar->getVirtualAddress() || bar->getLength()<0x400 || !loop || !timer || !gate ||
        loop->addEventSource(gate)!=kIOReturnSuccess ||
        loop->addEventSource(timer)!=kIOReturnSuccess) {
        releaseResources(); return false;
    }
    static IOPMPowerState states[2]={
        {1,0,0,0}, {1,kIOPMPowerOn|kIOPMDeviceUsable,kIOPMPowerOn,kIOPMPowerOn}
    };
    buffer=static_cast<UInt8 *>(IOMalloc(Descriptors::capacity));
#ifdef ROTOM_DEBUG
    setProperty("DebugBuild",kOSBooleanTrue);
#endif
    publish("Awaiting power");
    PMinit();
    provider->joinPMtree(this);
    if (registerPowerDriver(this,states,2)!=kIOReturnSuccess) {
        PMstop(); releaseResources(); return false;
    }
    changePowerStateTo(1);
    registerService();
    return true;
}
