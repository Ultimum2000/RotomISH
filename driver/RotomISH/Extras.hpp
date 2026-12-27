// SPDX-License-Identifier: GPL-2.0-only
#pragma once
#include "G8Report.hpp"
// Every sensor besides the light sensor and accelerometer. Nothing here starts until
// accelerometer samples are flowing, and no failure here can stop the main stream.
struct Extras {
    using U=unsigned;
    using B=unsigned char;
    struct Spec { const char *name; U device, report, feature, input, count, interval; };
    static constexpr U hinge=0, total=8;
    // Fixed layouts from the G8 descriptors, all recorded in Ubuntu. The hinge has the generic
    // "custom" usage. Report 5 was identified on 2026-12-26 by folding the lid: three u16
    // degrees, hinge (0 closed, 180 flat, 360 tablet), then screen and keyboard tilt.
    Spec spec[total]={
        {"Hinge",2,5,289,64,3,200},
        {"Gyroscope",1,4,289,135,3,100}, {"Gravity",4,7,289,39,3,200},
        {"Compass",2,4,293,44,4,200}, {"Inclinometer",2,3,289,41,3,200},
        {"DeviceOrientation",2,2,289,37,4,200}, {"CompassOrientation",4,3,289,35,4,200},
        {"RelativeOrientation",4,4,289,35,4,200}
    };
    enum State { off, on, failed };
    enum Step { idle, get, power, set, verify, stopGet, stop };
    State state[total]={};
    U samples[total]={}, matched=0, want=1U<<hinge;
    int values[total][4]={};
    Step step=idle;
    U row=0, ticks=0, timeouts=0, stray=0, revision=0;
    bool sent=false;
    void match(U id,const B *data,U n) {
        U size=id==2?3762:id==4?3634:0, h=2166136261U;
        if (!size || n!=size) return;
        for (U i=0;i<n;i++) h=(h^data[i])*16777619U;
        if (h==(id==2?0x0d117456U:0x569b61eaU)) matched|=1U<<id;
    }
    // Devices 0 and 1 were matched before the main stream started.
    bool known(U device) const { return device<2 || (matched>>device&1); }
    bool wanted(U i) const { return want>>i&1; }
    bool writing() const { return step==power || step==set || step==stop; }
    U device() const { return spec[row].device; }
    U report() const { return spec[row].report; }
    U feature() const { return spec[row].feature; }
    void go(Step s) { step=s; sent=false; ticks=0; }
    void fail() {
        state[row]=failed;
        ++revision; go(idle);
    }
    // Chooses the next piece of work. True when a request should go out.
    bool plan() {
        if (step!=idle) return !sent;
        for (U i=0;i<total;i++) {
            if (!known(spec[i].device) || state[i]==failed) continue;
            if (wanted(i)==(state[i]==on)) continue;
            row=i; go(wanted(i)?get:stopGet); return true;
        }
        return false;
    }
    void tick() {
        if (step==idle || !sent) return;
        if (++ticks>400) { ++timeouts; fail(); }
    }
    // Body offsets are the same as for the main two sensors, see Stream::Feature.
    static bool sane(const B *p) {
        return p[1]>=1 && p[1]<=3 && p[3]>=1 && p[3]<=3 && p[4]>=1 && p[4]<=6;
    }
    // body is the outgoing message after its six-byte header.
    void reply(U cmd,U id,U status,const B *p,U n,B *body) {
        const bool w=writing();
        if (step==idle || !sent || cmd!=(w?0x83U:0x82U) || id!=device() ||
            (n && p[0]!=report())) { ++stray; return; }
        if (w) {
            if (status || n>1) return fail();
            if (step==power) {
                body[1]=2;
                const U t=spec[row].interval;
                body[9]=B(t); body[10]=B(t>>8); body[11]=body[12]=0;
                go(set);
            } else if (step==set) go(verify);
            else { state[row]=off; ++revision; go(idle); }
            return;
        }
        // Status 255 marks good GET replies on this firmware.
        if ((status && status!=255) || n!=feature() || !sane(p)) return fail();
        if (step==verify) {
            if (p[1]!=2 || p[4]!=2) return fail();
            state[row]=on; ++revision; go(idle);
            return;
        }
        for (U i=0;i<n;i++) body[i]=p[i];
        if (step==get) { body[4]=2; go(power); }
        else { body[1]=1; body[4]=6; go(stop); }
    }
    // True when the report belongs to one of these sensors, accepted or not.
    bool input(U id,U status,const B *p,U n) {
        if (!n) return false;
        for (U i=0;i<total;i++) {
            const Spec &s=spec[i];
            if (id!=s.device || p[0]!=s.report) continue;
            if ((status && status!=255) || n!=s.input || p[1]!=2 || p[2]!=6) return true;
            if (i==hinge) {
                for (U k=0;k<3;k++) values[i][k]=int(U(p[27+2*k])|U(p[28+2*k])<<8);
            } else if (!G8::decode(p,n,values[i])) return true;
            ++samples[i];
            return true;
        }
        return false;
    }
    static const char *word(State s) { return s==on?"on":s==failed?"failed":"off"; }
};
