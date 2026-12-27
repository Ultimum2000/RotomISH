#include <cstdlib>
// Replay captured bodies with controlled host-interface headers through the real
// fragmentation and credit path. Synthetic statuses are not firmware evidence.
#include "../RotomISH/Stream.hpp"
#include <cassert>
#include <cstring>
#include <fstream>
#include <iostream>
#include <sstream>
#include <vector>
#include <map>
using B=unsigned char;
using U=unsigned;
using Bytes=std::vector<B>;
Bytes frame(U cmd,U id,U status,const Bytes &p) {
    Bytes x={B(cmd),B(id),B(status),0,B(p.size()),B(p.size()>>8)};
    x.insert(x.end(),p.begin(),p.end());
    return x;
}
Bytes batch(std::initializer_list<Bytes> records,U status=0) {
    Bytes body={0,0,B(records.size()),0};
    for(const auto &x:records) {
        body.push_back(B(x.size())); body.push_back(B(x.size()>>8));
        body.insert(body.end(),x.begin(),x.end());
    }
    return frame(0x86,0,status,body);
}
struct Fixture {
    Stream s;
    Descriptors h;
    B buf[Descriptors::capacity]={};
    U out[32]={};
    Fixture() { h.address=3; s.mode=Stream::run; s.idle=12; }
    void feed(const Bytes &x) {
        assert(s.next(h,out)==0x8000040c && out[1]==0x10308);
        for(U pos=0;pos<x.size();) {
            U n=std::min<U>(124,x.size()-pos), in[32]={};
            memcpy(in+1,x.data()+pos,n); pos+=n;
            in[0]=(n<<16)|0x103|(pos==x.size()?Stream::BusBit:0);
            s.receive(h,0x80000404+n,in,buf);
            assert(!s.error);
        }
    }
};
int main() {
    std::ifstream walk(std::getenv("ROTOM_WALK")); assert(walk);
    assert(walk);
    std::string line;
    Fixture good, silent, bundled;
    Bytes example[2];
    while(std::getline(walk,line)) {
        std::istringstream row(line);
        std::string ts,kind,node,hex;
        row>>ts>>kind>>node>>hex;
        U id=node=="hidraw3";
        if(kind!="HID" || (!id && node!="hidraw2") || hex.substr(0,2)!="06" ||
            hex.size()!=(id?272U:62U)) continue;
        Bytes p;
        for(U i=0;i<hex.size();i+=2) p.push_back(std::stoi(hex.substr(i,2),nullptr,16));
        example[id]=p;
        auto valid=frame(5,id,0,p), drop=frame(0x85,id,255,p);
        good.feed(valid); silent.feed(drop);
        valid[4]=valid[5]=0; // embedded body length fallback
        bundled.feed(batch({drop,valid},255));
    }
    for(U id:{0U,1U}) {
        U n=id?2861:1003;
        auto &a=good.s.diag.sensor[id], &b=silent.s.diag.sensor[id], &c=bundled.s.diag.sensor[id];
        assert(a.single==n && a.ok==n && good.s.samples[id]==n && !a.status255);
        assert(b.single==n && !b.ok && b.status255==n && b.shape255==n && !silent.s.samples[id]);
        assert(!c.single && c.batched==2*n && c.status255==n && c.shape255==n && c.ok==n);
        assert(bundled.s.samples[id]==n && c.lastStatus==0 && c.lastReport==6);
    }
    assert(!silent.s.bad && silent.s.idle==12 && !silent.s.light && !silent.s.axes[2]);
    assert(!good.s.bad && !bundled.s.bad && !bundled.s.idle && !good.s.idle);
    assert(bundled.s.diag.batches==3864 && bundled.s.diag.batchNonzero==3864 && bundled.s.diag.batch255==3864);
    assert(good.s.diag.messages==3864 && good.s.diag.runningMessages==3864 &&
           good.s.diag.runningFragments==1003+2*2861 && good.s.diag.runningGrants==3864);
    silent.s.diag.publish([](auto k,auto v){std::cout<<k<<" = "<<v<<"\n";},0);
    Fixture errors;
    auto &d=errors.s.diag;
    auto &a=d.sensor[0];
    auto p=example[0];
    errors.feed(frame(5,0,17,p));
    errors.feed(frame(5,0,0,{}));
    errors.feed(frame(5,0,255,{}));
    p[0]=4; errors.feed(frame(5,0,0,p));
    p[0]=6; p[1]=0; errors.feed(frame(5,0,0,p));
    errors.feed(frame(5,0,255,p));
    assert(a.single==6 && a.otherStatus==1 && a.status255==2 && !a.shape255);
    assert(a.length==1 && a.report==1 && a.decode==1 && errors.s.bad==1 && errors.s.idle==12);
    errors.feed(frame(5,7,9,p));
    errors.feed(batch({frame(5,9,8,p),frame(4,0,0,{})}));
    assert(d.otherSingle==1 && d.otherBatched==1 && d.lastOther.device==9 && d.nonInput==1);
    Bytes over=frame(5,0,0,{}); over[4]=31;
    errors.feed(batch({over}));
    assert(d.oversize==1 && a.batched==0 && errors.s.bad==1);
    errors.feed(frame(6,0,0,{0,0,1,0,255,255}));
    errors.feed(frame(6,0,0,{0,0,1,0}));
    errors.feed(frame(6,0,0,{}));
    assert(d.malformed==3 && errors.s.bad==4);
    errors.feed(over); errors.feed({1,2,3});
    assert(d.truncated==2 && d.lastUnexpected.bytes==31 && errors.s.bad==6);
    errors.feed(frame(0x88,1,7,{}));
    assert(d.unexpected==1 && d.lastUnexpected.command==0x88 && errors.s.bad==7);
    U in[32]={0x80010104,0};
    errors.s.receive(errors.h,0x80000405,in,errors.buf);
    assert(d.otherPair==1);
    // No body reads beyond boundaries, including short packet tails.
    auto both=batch({frame(5,0,255,example[0]),frame(5,1,0,example[1])});
    for(U n=1;n<both.size();++n) {
        Fixture t;
        Bytes cut(both.begin(),both.begin()+n);
        if(n>=6) {cut[4]=B(n-6);cut[5]=B((n-6)>>8);}
        t.feed(cut);
        assert(!t.s.samples[0] && !t.s.samples[1]);
    }
    // With matched descriptors, status 255 is accepted only with the exact layout.
    for(U id:{0U,1U}) for(U kind=0;kind<6;kind++) {
        Fixture t; t.s.matched=kind==1?1:3;
        auto b=example[id]; U status=255;
        if(kind==2) status=17;
        if(kind==3) b[2]=5;
        if(kind==4) b.pop_back();
        if(kind==5) b[0]=7;
        t.feed(frame(5,id,status,b));
        assert(t.s.samples[id]==(kind==0));
        assert(!t.s.bad);
    }
    std::map<std::string,std::string> lines;
    auto record=[&](auto k,auto v){lines[k]=v;};
    d.publish(record,0);
    assert(lines.size()==8 && lines["LightInput"].find("status255=2 ")!=std::string::npos);
    errors.s=Stream{};
    errors.s.diag.publish(record,0);
    assert(lines["InputLastRun"]=="command=256 device=256 status=256 bytes=0");
    assert(lines["LightInput"].find("single=0 batched=0 accepted=0 status255=0 ")==0);
    assert(lines["InputTraffic"].find("fragments=0 messages=0 ")==0);
    std::cout<<"PASS 3864 valid, 3864 filtered, 7728 batched members, reasons, bounds and reset\n";
}
