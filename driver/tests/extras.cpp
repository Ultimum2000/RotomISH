#include <cstdlib>
// Drives the real transport path with the Dec 6 Ubuntu recording: feature replies as
// recorded before enabling, golden comparison with what Ubuntu left active.
#include "../RotomISH/Stream.hpp"
#include <cassert>
#include <cstring>
#include <fstream>
#include <iostream>
#include <map>
#include <sstream>
#include <vector>
using U=unsigned; using B=unsigned char; using Bytes=std::vector<B>; using Key=std::pair<U,U>;
struct Hub {
    Stream s; Descriptors h; B buf[Descriptors::capacity]={}; U out[32]={};
    std::map<Key,Bytes> feature; std::vector<Bytes> sets; int mute=-1;
    void send(const Bytes &x) {
        for (U i=0;i<x.size();) {
            U n=std::min<U>(124,x.size()-i), in[32]={};
            memcpy(in+1,x.data()+i,n); i+=n;
            in[0]=(n<<16)|0x103|(i==x.size()?0x80000000U:0);
            s.receive(h,0x80000404+n,in,buf); assert(!s.error);
        }
    }
    static Bytes frame(U cmd,U id,U status,const Bytes &p) {
        Bytes x={B(cmd),B(id),B(status),0,B(p.size()),B(p.size()>>8)};
        x.insert(x.end(),p.begin(),p.end()); return x;
    }
    // One host turn. Answers a completed request. False when the host had nothing to do.
    bool turn() {
        s.extras.tick();
        U door=s.next(h,out);
        if (!door) return false;
        if (door==0x8000040c) { ++h.credits; return true; }
        Bytes m;
        for (;;) {
            U n=(door&1023)-4; auto b=reinterpret_cast<B *>(out+1);
            m.insert(m.end(),b,b+n);
            if (out[0]&0x80000000U) break;
            door=s.next(h,out); assert(door);
        }
        Key k{m[1],m[6]};
        if (int(m[1]*16+m[6])==mute) { ++h.credits; return true; } // read, never answered
        if (m[0]==2) {
            assert(m.size()==7);
            assert(feature.count(k)); const Bytes f=feature[k];
            send(frame(0x82,k.first,255,f));
        } else {
            assert(m[0]==3);
            Bytes body(m.begin()+6,m.end());
            assert(body.size()==feature[k].size());
            feature[k]=body; sets.push_back(m);
            send(frame(0x83,k.first,0,{}));
        }
        return true;
    }
    void settle() { for (U i=0;i<20000;i++) turn(); }
};
int main() {
    std::ifstream walk(std::getenv("ROTOM_WALK")); assert(walk);
    std::map<Key,Bytes> before, after; std::map<Key,std::vector<Bytes>> data;
    std::string line;
    while (std::getline(walk,line)) {
        std::istringstream row(line); std::string ts,kind,node,hex; row>>ts>>kind>>node>>hex;
        if (kind!="HID") continue;
        U id=node=="hidraw6"?4:node=="hidraw4"?2:node=="hidraw3"?1:0;
        Bytes p; for (U i=0;i<hex.size();i+=2) p.push_back(std::stoi(hex.substr(i,2),nullptr,16));
        Key k{id,p[0]};
        if (p.size()<280) data[k].push_back(p);
        else if (p[1]==1) before[k]=p; else after[k]=p;
    }
    // The hinge comes from the Dec 26 lid test. Only the first 13 bytes of its feature
    // reports and the first data report are in the pasted summary.
    before[{2,5}]=Bytes(289); after[{2,5}]=Bytes(289);
    const B head[]={5,1,2,1,6,10,0,0,0,100,0,0,0};
    std::copy(head,head+13,before[{2,5}].begin()); std::copy(head,head+13,after[{2,5}].begin());
    after[{2,5}][1]=2; after[{2,5}][4]=2;
    Bytes angle(64); angle[0]=5; angle[1]=2; angle[2]=6;
    angle[27]=121; angle[29]=118; angle[31]=101; angle[32]=1;
    auto fresh=[&]{
        Hub t; t.h.address=3; t.s.mode=Stream::run; t.s.matched=t.s.configured=3; t.feature=before;
        for (U id:{2U,4U}) {
            const auto root=std::getenv("ROTOM_CAPTURE_ROOT");
            if (!root) {
                // Offline generated data has no proprietary device descriptors. Exercise rejection,
                // then supply the match state as a test fixture. Real replay checks both paths.
                Bytes bad(id==2?3762:3634,0);
                t.s.match(id,bad.data(),bad.size());
                assert(!(t.s.extras.matched & (1U<<id)));
                t.s.extras.matched |= 1U<<id;
                continue;
            }
            std::string n=std::to_string(id);
            std::ifstream f(std::string(root)+"/rotom-hid-20261225-062114-195846/0"+n+"-"+n+"-Report.bin",std::ios::binary);
            Bytes d((std::istreambuf_iterator<char>(f)),{}); assert(!d.empty());
            d[9]^=1; t.s.match(id,d.data(),d.size()); assert(!(t.s.extras.matched>>id&1));
            d[9]^=1; t.s.match(id,d.data(),d.size()); assert(t.s.extras.matched>>id&1);
        }
        return t;
    };
    const U all=(1U<<Extras::total)-1;
    Hub t=fresh(); auto &x=t.s.extras;
    x.want=all; t.s.samples[1]=9; t.settle();
    assert(t.sets.empty()); // waits for the accelerometer
    t.s.samples[1]=10; x.want=1; t.settle();
    assert(x.state[0]==Extras::on && t.sets.size()==2);
    Bytes lidOn=after[{2,5}]; lidOn[9]=200; assert(t.feature[(Key{2,5})]==lidOn);
    for (U i=1;i<Extras::total;i++) assert(x.state[i]==Extras::off);
    x.want=all; t.settle();
    for (U i=1;i<Extras::total;i++) {
        assert(x.state[i]==Extras::on);
        Key k{x.spec[i].device,x.spec[i].report};
        Bytes want=after[k]; assert(!want.empty());
        want[9]=B(x.spec[i].interval); // Ubuntu used 100 ms for all
        assert(t.feature[k]==want);
        for (auto &p:data[k]) {
            t.turn(); t.send(Hub::frame(5,k.first,0,p));
            int v[4]={}; assert(G8::decode(p.data(),p.size(),v));
            assert(!memcmp(v,x.values[i],sizeof v));
        }
        assert(x.samples[i]==data[k].size() && x.samples[i]>2000);
    }
    t.send(Hub::frame(5,2,255,angle)); assert(x.samples[0]==1);
    assert(x.values[0][0]==121 && x.values[0][1]==118 && x.values[0][2]==357);
    angle.pop_back(); t.send(Hub::frame(5,2,0,angle)); assert(x.samples[0]==1);
    assert(!t.s.bad && t.s.samples[1]==10 && !x.timeouts && !x.stray);
    x.want=1; t.settle(); // the others go back to exactly the recorded idle report but the rate
    for (U i=1;i<Extras::total;i++) {
        Key k{x.spec[i].device,x.spec[i].report}; Bytes f=t.feature[k]; f[9]=before[k][9];
        assert(x.state[i]==Extras::off && f==before[k]);
    }
    assert(x.state[0]==Extras::on);
    Hub m=fresh(); m.s.samples[1]=10; m.mute=1*16+4; m.s.extras.want=all; m.settle();
    auto &y=m.s.extras; // a silent gyroscope leaves the rest alone
    assert(y.state[0]==Extras::on && y.state[1]==Extras::failed && y.timeouts==1);
    for (U i=2;i<Extras::total;i++) assert(y.state[i]==Extras::on);
    m.send(Hub::frame(0x82,1,255,before[{1,4}])); assert(y.stray==1 && !m.s.error && !m.s.bad);
    std::cout<<"PASS hinge angles, 8 sensors on and off matching fixtures, "<<t.s.diag.messages<<" messages, faults isolated\n";
}
