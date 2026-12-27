#include <cstdlib>
// Run from tablet-2in1/RotomISH. Test the single solicited diagnostic separately
// from passive streaming with a recorded body and synthetic transport framing.
#include "../RotomISH/Stream.hpp"
#include <cassert>
#include <cstring>
#include <fstream>
#include <sstream>
#include <iostream>
#include <vector>
using B=unsigned char;
using U=unsigned;
using Bytes=std::vector<B>;
struct Trial {
    Descriptors h;
    Stream s;
    U out[32]={};
    B buffer[Descriptors::capacity]={};
    Trial() {
        h.address=3;
        s.mode=Stream::run;
        s.matched=s.rejected=3;
        s.idle=150;
        for (U id:{0U,1U}) {
            s.replies[id][Stream::set]={0,1,6,256,256};
            s.replies[id][Stream::verify]={255,id?289U:317U,6,1,2};
        }
        assert(s.probeReadback());
        assert(s.next(h,out)==0x8000040c && out[1]==0x10308);
    }
    void credit() {
        const U in[]={0x80080000,0x10308,0};
        s.receive(h,0x8000040c,in,buffer);
    }
    void request() {
        credit();
        assert(h.credits==1);
        assert(s.next(h,out)==0x8000040b);
        assert(out[0]==0x80070103 && out[1]==0x104 && out[2]==0x60000);
        assert(!h.credits && s.direct.queued && !s.awaiting);
        assert(!s.next(h,out));
    }
    void feed(U cmd,U id,U status,const Bytes &p,U add=0) {
        Bytes bytes={B(cmd),B(id),B(status),0,B(p.size()+add),B((p.size()+add)>>8)};
        bytes.insert(bytes.end(),p.begin(),p.end());
        for(U i=0;i<bytes.size();) {
            U n=std::min<U>(124,bytes.size()-i), in[32]={};
            memcpy(in+1,bytes.data()+i,n);
            i+=n;
            in[0]=(n<<16)|0x103|(i==bytes.size()?Stream::BusBit:0);
            s.receive(h,0x80000404+n,in,buffer);
            assert(!s.error);
        }
    }
};
int main() {
    Bytes accel;
    std::ifstream walk(std::getenv("ROTOM_WALK")); assert(walk);
    std::string line;
    while(std::getline(walk,line)) {
        std::istringstream row(line);
        std::string ts,kind,node,hex;
        row>>ts>>kind>>node>>hex;
        if(kind!="HID" || node!="hidraw3" || hex.size()!=272 || hex.substr(0,6)!="060206") continue;
        for(U i=0;i<hex.size();i+=2) accel.push_back(std::stoi(hex.substr(i,2),nullptr,16));
        break;
    }
    assert(accel.size()==136);
    for(U test=0;test<11;test++) {
        Trial t;
        t.credit();
        auto &s=t.s;
        switch(test) {
            case 0:s.idle=149;break;
            case 1:s.idle=501;break;
            case 2:s.diag.runningFragments=1;break;
            case 3:s.matched=1;break;
            case 4:s.samples[0]=1;break;
            case 5:s.samples[1]=1;break;
            case 6:s.used=1;break;
            case 7:s.awaiting=true;break;
            case 8:s.replies[1][Stream::verify].power=6;break;
            case 9:s.configured=3;break;
            case 10:s.error="Disconnected";break;
        }
        assert(!s.next(t.h,t.out) && !s.direct.queued && t.h.credits==1);
    }
    {
        Trial t;
        for(t.s.idle=150;t.s.idle<=750;t.s.idle++) assert(!t.s.next(t.h,t.out));
        assert(t.s.direct.eligible && !t.s.direct.queued && t.s.direct.noCredit==351);
    }
    {
        Trial t;
        t.request();
        t.credit();
        for(t.s.idle=151;t.s.idle<=750;t.s.idle++) assert(!t.s.next(t.h,t.out));
        assert(!t.s.direct.replied && t.h.credits==1);
    }
    for(U status:{0U,255U,7U}) {
        Trial t;
        t.request();
        t.feed(0x84,1,status,accel);
        const auto &r=t.s.direct;
        assert(r.replied && r.status==status && r.bytes==136 && r.report==6 && r.state==2 && r.event==6);
        assert(!t.s.samples[1] && !t.s.diag.sensor[1].single && t.s.idle==150 && !t.s.bad);
        assert(t.s.next(t.h,t.out)==0x8000040c);
        t.credit();
        assert(!t.s.next(t.h,t.out) && t.h.credits==1);
        t.feed(0x84,1,8,{});
        assert(t.s.bad==1 && r.status==status);
        t.feed(5,1,0,accel);
        assert(t.s.samples[1]==1 && t.s.diag.sensor[1].single==1 && !t.s.idle);
        t.s=Stream{};
        assert(!t.s.direct.queued && !t.s.direct.replied && t.s.direct.status==256);
    }
    for(U n=0;n<=136;n++) {
        Trial t;
        t.request();
        t.feed(0x84,1,0,Bytes(accel.begin(),accel.begin()+n));
        assert(t.s.direct.bytes==n && !t.s.samples[1]);
        assert(t.s.direct.event==(n>=3?6U:256U));
    }
    {
        Trial t;
        t.request();
        t.feed(0x84,1,0,accel,1);
        assert(!t.s.direct.replied && t.s.diag.truncated==1);
        t.feed(0x84,0,0,accel);
        assert(!t.s.direct.replied && t.s.diag.unexpected==1);
        t.feed(0x84,1,0,accel);
        assert(t.s.direct.replied);
    }
    std::cout<<"PASS 7-byte one-shot, credit starvation, silent timeout, 11 gates, 137 reply sizes, duplicates, truncation, no false samples, unsolicited reports and reset\n";
}
