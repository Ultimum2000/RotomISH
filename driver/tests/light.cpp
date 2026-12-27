#include <cstdlib>
// RotomLight's decisions, run as the driver runs them, plus the recorded Ubuntu light samples.
#include "../RotomISH/Light.hpp"
#include "../RotomISH/G8Report.hpp"
#include <cassert>
#include <fstream>
#include <iostream>
#include <sstream>
#include <string>
#include <vector>
using ull=unsigned long long;
constexpr ull ms=1000000ULL;
int main() {
    // Whole lux, rounded, capped.
    assert(LightPolicy::lux(0)==0 && LightPolicy::lux(499)==0 && LightPolicy::lux(500)==1);
    assert(LightPolicy::lux(12345)==12 && LightPolicy::lux(32767000)==32767);
    assert(LightPolicy::lux(32767500)==32767 && LightPolicy::lux(~0U)==32767);
    // The larger of 0.5 lux and 2%, in both directions.
    assert(!LightPolicy::changed(1000,1500) && LightPolicy::changed(1000,1501) && LightPolicy::changed(1501,1000));
    assert(!LightPolicy::changed(1000000,1020000) && LightPolicy::changed(1000000,1020001));
    assert(LightPolicy::changed(0,~0U) && LightPolicy::changed(~0U,0));

    LightPolicy p; ull t=5000*ms;
    assert(!p.step(t,0,0) && !p.fresh);                        // nothing sampled yet
    assert(p.step(t+=200*ms,5,100000));                        // first real reading goes out
    assert(!p.step(t+=200*ms,7,100900) && p.fresh);            // small change waits
    assert(p.step(t+=200*ms,9,140000));                        // large change goes at once
    int beats=0;
    for (int i=0;i<50;i++) beats+=p.step(t+=200*ms,10+i,140000);
    assert(beats==10);                                         // steady light: once a second
    for (int i=0;i<500;i++) assert(!p.step(t+=200*ms,59,i*9999) && !p.fresh);   // samples stopped: silence
    assert(p.step(t+=200*ms,60,140000));                       // resumed, last event is old
    assert(!p.step(t+=200*ms,61,140000));
    LightPolicy w; w.seen=~0U; w.any=true;                     // the counter may wrap
    assert(w.step(2000*ms,0,9000));

    LightReading r; unsigned v=1,n=1;
    r.load(v,n); assert(!v && !n);
    r.store(777); r.store(888); r.load(v,n); assert(v==888 && n==2);

    std::ifstream walk(std::getenv("ROTOM_WALK")); assert(walk);
    assert(walk);
    std::string line; std::vector<unsigned> all;
    while (std::getline(walk,line)) {
        std::istringstream row(line); std::string ts,kind,node,hex;
        row>>ts>>kind>>node>>hex;
        if (kind!="HID" || node!="hidraw2" || hex.substr(0,2)!="06" || hex.size()!=62) continue;
        unsigned char b[31]; int out[4]={};
        for (unsigned i=0;i<31;i++) b[i]=static_cast<unsigned char>(std::stoi(hex.substr(2*i,2),nullptr,16));
        assert(G8::decode(b,31,out) && out[0]>=0);
        all.push_back(static_cast<unsigned>(out[0]));
    }
    assert(all.size()==1003);
    // Samples at the requested 100 ms, looked at every 200 ms as the driver does.
    LightPolicy q; LightReading live; unsigned sent=0,low=~0U,high=0,last=0; ull at=ms, lastAt=at;
    for (size_t i=0;i<all.size();i++) {
        live.store(all[i]);
        if (i%2==0) continue;
        at+=200*ms; live.load(v,n);
        if (q.step(at,n,v)) {
            assert(v==all[i]);                                 // only values the sensor gave
            last=v; lastAt=at; sent++;
            low=std::min(low,LightPolicy::lux(v)); high=std::max(high,LightPolicy::lux(v));
        } else assert(!LightPolicy::changed(last,v));
        assert(at-lastAt<1000*ms);
    }
    assert(sent>=100);
    std::cout<<"PASS light: 1003 samples, "<<sent<<" events, "<<low<<" to "<<high<<" lux\n";
}
