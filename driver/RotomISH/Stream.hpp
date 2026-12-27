// SPDX-License-Identifier: GPL-2.0-only
#pragma once
#include "Descriptors.hpp"
#include "G8Report.hpp"
#include "InputDiagnostics.hpp"
#include "Extras.hpp"
// One ongoing ISHTP connection. Only use the captured G8 report layouts.
// No external input path, no host memory buffers shared with the device.
struct Stream {
    using U=unsigned;
    using B=unsigned char;
    enum Mode { get, powerSet, set, verify, run };
    Mode mode=get;
    bool writing() const { return mode==powerSet || mode==set; }
    U device=1, matched=0, configured=0, rejected=0, bad=0, ticks=0, idle=0;
    U samples[2]={}, light=0, pos=0, length=0, used=0, lastStatus=0;
    // Rows are ALS and accelerometer. Columns are GET, power SET, reporting SET and readback.
    struct Reply { U status, bytes, report, reporting, power; };
    Reply replies[2][run]={};
    InputDiagnostics diag;
    Extras extras;
    // The extra sensors wait for proof that the accelerometer works.
    bool settled() const { return mode==run && samples[1]>=10; }
    // Diagnostic only. One explicit input read for G8 accelerometer report 6
    // per silent setup. Never count a solicited reply as live streaming data.
    struct DirectRead {
        U eligible=0, noCredit=0, queued=0, replied=0;
        U status=256, bytes=0, report=256, state=256, event=256;
    } direct;
    U requestInput(Descriptors &h,U *out) {
        if (idle<150 || idle>500 || direct.queued || samples[0] || samples[1] ||
            diag.runningFragments || used || pos || !probeReadback()) return 0;
        direct.eligible=1;
        if (!h.credits) { ++direct.noCredit; return 0; }
        --h.credits;
        // ISHTP HOSTIF_GET_INPUT_REPORT (4), device 1, zero flags and
        // hostif size, report ID 6. The transport carries all seven bytes.
        out[0]=BusBit | (7U<<16) | 256U | h.address;
        out[1]=0x104U;
        out[2]=6U<<16;
        direct.queued=1;
        return 0x8000040b;
    }
    U revision=0;
    int axes[3]={};
    B message[323]={};
    bool grant=true, awaiting=false, active=false;
    const char *error=nullptr;
    void match(U id,const B *data,U n) {
        extras.match(id,data,n);
        if (id>1 || n!=(id?3482U:3890U)) return;
        U hash=2166136261U;
        for (U i=0;i<n;i++) hash=(hash^data[i])*16777619U;
        if (hash==(id?0x81a714fbU:0x32ab8166U)) matched|=1U<<id;
    }
    static U word(const B *p) { return p[0]+256U*p[1]; }
    // Feature report 6 body, from the captured descriptors: report ID, Reporting
    // State, Sensor State, Connection Type, Power State, Minimum Report Interval
    // (u32), Report Interval (u32). Selectors start at 1: All Events 2, D0 2.
    // Ubuntu while streaming on this G8: 06 02 02 01 02 0a000000 64000000.
    enum Feature { reportingAt=1, connectionAt=3, powerAt=4, intervalAt=9 };
    U size() const { return device?289:317; }
    // G8 v64.2: both sensors reached D0 but still read back No Events.
    // Allow the existing idle timeout to decide. Do not mark either configured.
    bool probeReadback() const {
        if (mode!=run || matched!=3 || rejected!=3 || configured) return false;
        for (U id=0; id<2; ++id) {
            const Reply &ack=replies[id][set], &r=replies[id][verify];
            if (ack.status || ack.bytes!=1 || ack.report!=6 ||
                r.status!=255 || r.bytes!=(id?289U:317U) || r.report!=6 ||
                r.reporting!=1 || r.power!=2) return false;
        }
        return true;
    }
    bool setupFailed() const {
        return mode==run && !configured && !samples[0] && !samples[1] && !probeReadback();
    }
    void advance(bool ok) {
        (ok?configured:rejected)|=1U<<device;
        if (device) { device=0; mode=get; }
        else mode=run;
    }
    // The header is present. The caller supplies the actual bounded body size.
    void input(const B *header,U n,bool batched) {
        const U id=header[1], status=header[2];
        const B *p=header+6;
        if (extras.input(id,status,p,n)) return;
        if (id>1) {
            ++(batched?diag.otherBatched:diag.otherSingle);
            diag.lastOther.record(header,n);
            return;
        }
        auto &d=diag.sensor[id];
        ++(batched?d.batched:d.single);
        d.lastStatus=status; d.lastBytes=n; d.lastReport=n?p[0]:256;
        const U expected=id?136U:31U;
        if (status) {
            if (status==255) {
                ++d.status255;
                // Count the ones that carry the known markers.
                if (n==expected && p[0]==6 && p[1]==2 && p[2]==6) ++d.shape255;
            } else ++d.otherStatus;
            // This firmware marks good GET replies 255 too, and Linux never checks
            // the status of input reports. Accept 255 only with the exact layout.
            if (status!=255 || matched!=3 || n!=expected ||
                p[0]!=6 || p[1]!=2 || p[2]!=6) return;
        }
        if (n!=expected) { ++d.length; return; }
        if (p[0]!=6) { ++d.report; return; }
        int values[4]={};
        if (!G8::decode(p,n,values)) { ++d.decode; ++bad; return; }
        if (id) for(U i=0;i<3;i++) axes[i]=values[i];
        else light=static_cast<U>(values[0]);
        ++d.ok; ++samples[id]; idle=0;
    }
    void packet(const B *p,U n) {
        U cmd=p[0], id=p[1];
        const B *data=p+6;
        if (mode==run) diag.lastRun.record(p,n);
        if (mode==run && cmd==0x84 && id==1 && direct.queued && !direct.replied) {
            direct.replied=1;
            direct.status=p[2]; direct.bytes=n;
            if (n) direct.report=data[0];
            if (n>1) direct.state=data[1];
            if (n>2) direct.event=data[2];
            return;
        }
        if (settled() && (cmd==0x82 || cmd==0x83)) {
            extras.reply(cmd,id,p[2],data,n,message+6);
            return;
        }
        if (cmd==5 || cmd==0x85) { input(p,n,false); return; }
        if (cmd==6 || cmd==0x86) {
            ++diag.batches;
            diag.lastEnvelope.record(p,n);
            if(p[2]) ++diag.batchNonzero;
            if(p[2]==255) ++diag.batch255;
            // Preserve v64.4: individual subreport statuses govern acceptance.
            if(n<4) { ++diag.malformed; ++bad; return; }
            U offset=4;
            for(U i=0;i<data[2];i++) {
                if(n-offset<2) { ++diag.malformed; ++bad; return; }
                U bytes=word(data+offset); offset+=2;
                if(bytes<6 || bytes>n-offset) { ++diag.malformed; ++bad; return; }
                auto sub=data+offset;
                U count=word(sub+4);
                if(count==0) count=bytes-6;
                if(count>bytes-6) { ++diag.oversize; diag.lastUnexpected.record(sub,count); }
                else if((sub[0]&127)!=5) { ++diag.nonInput; diag.lastUnexpected.record(sub,count); }
                else input(sub,count,true);
                offset+=bytes;
            }
            return;
        }
        if (!awaiting || id!=device || cmd!=(writing()?0x83U:0x82U) || mode==run || device>1) {
            ++diag.unexpected; diag.lastUnexpected.record(p,n); ++bad; return;
        }
        awaiting=false; ticks=0; lastStatus=p[2];
        replies[id][mode]={lastStatus,n,n?U(data[0]):256U,n>=5?U(data[reportingAt]):256U,n>=5?U(data[powerAt]):256U};
        ++revision;
        // G8 firmware returned 0xff with full report 6 on both GETs.
        // Keep the original status in diagnostics. Never relax SET acknowledgments.
        if (lastStatus && !(lastStatus==255 && !writing() && matched==3 &&
                n==size() && data[0]==6 && data[reportingAt]>=1 && data[reportingAt]<=3 &&
                data[connectionAt]>=1 && data[connectionAt]<=3 &&
                data[powerAt]>=1 && data[powerAt]<=6)) return advance(false);
        if(writing()) {
            if(n && (n!=1 || data[0]!=6)) return advance(false);
            if(mode==set) { mode=verify; return; }
            // Only after the power acknowledgment, request All Events at the trial rate.
            B *f=message+6;
            f[reportingAt]=2;
            // 100 ms for both, as Ubuntu had it. The keyboard light depends on this sensor.
            const U interval=100;
            f[intervalAt]=B(interval); f[intervalAt+1]=B(interval>>8);
            f[intervalAt+2]=f[intervalAt+3]=0;
            mode=set;
            return;
        }
        if(n!=size() || data[0]!=6) return advance(false);
        if(mode==verify) { advance(data[reportingAt]==2 && data[powerAt]==2); return; }
        // First SET changes only the power field in the original feature body.
        for(U i=0;i<n;i++) message[6+i]=data[i];
        message[6+powerAt]=2;
        mode=powerSet;
    }
    void receive(Descriptors &h,U door,const U *in,B *buf) {
        U n=door&1023, proto=(door>>10)&15;
        if(n>128 || !(door&BusBit)) { error="Bad stream doorbell"; return; }
        if(proto==3) {
            if(((door>>16)&15)==3) error="Firmware reset";
            return;
        }
        if(proto!=1 || n<=4 || ((in[0]>>16)&511)!=n-4) { error="Bad fragment"; return; }
        U pair=in[0]&65535;
        if(!pair) {
            if(n>=8 && ((in[1]>>8)&65535)==(h.address|256)) {
                if((in[1]&255)==8 && h.credits<255) ++h.credits;
                if((in[1]&255)==7) error="Disconnected";
            }
            return;
        }
        if(pair!=(h.address|256)) { ++diag.otherPair; return; }
        ++diag.fragments;
        if(mode==run) ++diag.runningFragments;
        if(n-4>Descriptors::capacity-used) { error="Oversized input"; return; }
        const auto *b=reinterpret_cast<const B *>(in+1);
        for(U i=0;i<n-4;i++) buf[used++]=b[i];
        if(!(in[0]&BusBit)) return;
        grant=true;
        ++diag.messages;
        if(mode==run) ++diag.runningMessages;
        U offset=0;
        while (used-offset>=6) {
            U size=word(buf+offset+4);
            if(size>used-offset-6) { diag.lastUnexpected.record(buf+offset,size); break; }
            packet(buf+offset,size);
            offset+=6+size;
        }
        if(offset!=used) { ++diag.truncated; ++bad; }
        used=0;
    }
    static constexpr U BusBit=0x80000000U;
    U next(Descriptors &h,U *out) {
        if(error) return 0;
        if(grant && !pos) {
            grant=false;
            ++diag.grants;
            if(mode==run) ++diag.runningGrants;
            out[0]=0x80080000; out[1]=0x10008|(h.address<<8); out[2]=0;
            return 0x8000040c;
        }
        if(awaiting) return 0;
        const bool extra=mode==run;
        if(extra && !pos) {
            if(!settled()) return requestInput(h,out);
            if(!extras.plan()) return 0;
        }
        if(!pos) {
            if(!h.credits) return 0;
            --h.credits;
            const bool w=extra?extras.writing():writing();
            U n=!w?1:extra?extras.feature():size();
            length=n+6;
            message[0]=w?3:2; message[1]=B(extra?extras.device():device);
            message[2]=message[3]=0; // Linux ishtp-hid-client.c leaves the outgoing hostif size zero.
            // Actual bytes still travel in the length-delimited ISHTP fragments.
            message[4]=message[5]=0; message[6]=B(extra?extras.report():6);
        }
        U n=length-pos; if(n>124) n=124;
        out[0]=h.address|256|(n<<16);
        for(U i=0;i<(n+3)/4;i++) out[i+1]=0;
        for(U i=0;i<n;i++) out[1+i/4]|=U(message[pos++])<<(8*(i%4));
        if(pos==length) { out[0]|=BusBit; pos=0; (extra?extras.sent:awaiting)=true; }
        return 0x80000404+n;
    }
};
