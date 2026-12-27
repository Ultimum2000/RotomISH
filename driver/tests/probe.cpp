#include <cstdlib>
#include "../RotomISH/Stream.hpp"
#include <cassert>
#include <cstring>
#include <fstream>
#include <sstream>
#include <vector>
#include <iostream>
using U=unsigned;
using B=unsigned char;
using Bytes=std::vector<B>;
int main() {
    Descriptors h; h.address=3;
    Stream s;
    U out[32]={};
    B buf[Descriptors::capacity]={};
    auto send=[&](U cmd,U id,const Bytes &p){
        Bytes frame={B(cmd),B(id),B(cmd==0x82?255:0),0,B(p.size()),B(p.size()>>8)};
        frame.insert(frame.end(),p.begin(),p.end());
        for(U i=0;i<frame.size();) {
            U in[32]={};
            U n=std::min<U>(124,frame.size()-i);
            memcpy(in+1,frame.data()+i,n); i+=n;
            in[0]=(n<<16)|0x103|(i==frame.size()?0x80000000:0);
            s.receive(h,0x80000404+n,in,buf);
            assert(!s.error);
        }
    };
    auto request=[&](){
        assert(s.next(h,out)==0x8000040c && out[1]==0x10308);
        assert(!s.next(h,out));
        U fc[]={0x80080000,0x10308,0};
        s.receive(h,0x8000040c,fc,buf);
        Bytes msg;
        do {
            U door=s.next(h,out), n=(door&1023)-4;
            assert(n<=124 && (out[0]&65535)==0x103 && ((out[0]>>16)&511)==n);
            auto b=reinterpret_cast<B *>(out+1);
            msg.insert(msg.end(),b,b+n);
        } while (!(out[0]&0x80000000));
        assert(s.awaiting && !h.credits);
        return msg;
    };
    std::ifstream walk(std::getenv("ROTOM_WALK")); assert(walk);
    std::string line; Bytes f[2], on[2]; std::vector<Bytes> reports[2];
    while(std::getline(walk,line)) {
        std::istringstream row(line);
        std::string ts,kind,node,hex;
        row>>ts>>kind>>node>>hex;
        if(kind!="HID" || (node!="hidraw2" && node!="hidraw3") || hex.substr(0,2)!="06") continue;
        int id=node=="hidraw3";
        Bytes p;
        for(U i=0;i<hex.size();i+=2) p.push_back(std::stoi(hex.substr(i,2),nullptr,16));
        if(p.size()==(id?289:317)) (p[1]==1?f:on)[id]=p; // before and after Ubuntu enabled it
        else reports[id].push_back(p);
    }
    for(U id:{1U,0U}){
        const auto root=std::getenv("ROTOM_CAPTURE_ROOT");
        if (!root) {
            // Offline generated data has no proprietary device descriptors. Exercise rejection,
            // then supply the match state as a test fixture. Real replay checks both paths.
            Bytes bad(id==0?3890:3482,0);
            s.match(id,bad.data(),bad.size());
            assert(!(s.matched & (1U<<id)));
            s.matched |= 1U<<id;
            continue;
        }
        std::string stem=id?"01-1":"00-0";
        std::ifstream file(std::string(root)+"/rotom-hid-20261225-062114-195846/"+stem+"-Report.bin",std::ios::binary);
        Bytes desc((std::istreambuf_iterator<char>(file)),{});
        assert(!desc.empty());
        desc[0]^=1; s.match(id,desc.data(),desc.size()); assert(!(s.matched&(1<<id)));
        desc[0]^=1; s.match(id,desc.data(),desc.size());
    }
    assert(s.matched==3);
    for (U id:{0U,1U}) for(U kind=0;kind<10;kind++){
        Stream t; t.device=id; t.awaiting=true; t.matched=3;
        Bytes p(6+f[id].size());
        p[0]=0x82; p[1]=id; p[2]=255;
        std::copy(f[id].begin(),f[id].end(),p.begin()+6);
        if(kind==0) p[2]=254;
        if(kind==1) p[6]=5;
        if(kind==2) p.pop_back();
        if(kind==3) p[10]=0;
        if(kind==4) p[7]=4;
        if(kind==5) t.matched=1;
        if(kind==6) { t.mode=Stream::set; p[0]=0x83; }
        if(kind==7) t.mode=Stream::verify;
        if(kind==8) p[2]=0;
        if(kind==9) p[10]=7;
        t.packet(p.data(),p.size()-6);
        if(kind==8) assert(t.mode==Stream::powerSet && !t.rejected);
        else assert(t.rejected==(1U<<id));
    }
    for(U id:{1U,0U}){
        Bytes get={2,B(id),0,0,0,0,6};
        assert(request()==get);
        send(0x82,id,f[id]);
        auto msg=request();
        assert(!msg[4] && !msg[5]);
        assert(msg.size()==f[id].size()+6 && msg[0]==3 && msg[1]==id);
        auto expected=f[id];
        expected[4]=2;
        assert(std::equal(expected.begin(),expected.end(),msg.begin()+6));
        assert(s.mode==Stream::powerSet && !s.next(h,out));
        for (U invalid:{5U,6U}) {
            Stream copy=s;
            B ack[]={0x83,B(id),B(invalid==6?255:0),0,1,0,B(invalid)};
            copy.packet(ack,1);
            assert((copy.rejected&(1U<<id)) && copy.mode!=Stream::set);
        }
        send(0x83,id,{6});
        assert(s.mode==Stream::set);
        msg=request();
        assert(msg.size()==expected.size()+6 && msg[0]==3 && msg[1]==id && !msg[4] && !msg[5]);
        expected[1]=2;
        expected[9]=100; expected[10]=expected[11]=expected[12]=0;
        assert(std::equal(expected.begin(),expected.end(),msg.begin()+6));
        // Golden check: byte for byte what Ubuntu left active while samples flowed.
        auto ubuntu=on[id];
        assert(ubuntu.size()==f[id].size() && ubuntu[1]==2 && ubuntu[3]==1 && ubuntu[4]==2);
        assert(std::equal(ubuntu.begin(),ubuntu.end(),msg.begin()+6));
        send(0x83,id,{6});
        assert(request()==get);
        expected[1]=1; send(0x82,id,expected);
    }
    assert(s.revision==8);
    for(U id:{0U,1U}) {
        auto row=s.replies[id];
        assert(row[Stream::powerSet].status==0 && row[Stream::powerSet].report==6);
        assert(row[0].status==255 && row[Stream::verify].status==255);
        assert(row[0].bytes==f[id].size() && row[0].report==6);
        assert(row[Stream::set].bytes==1 && row[Stream::set].status==0 && row[Stream::set].report==6);
        assert(row[Stream::verify].reporting==1 && row[Stream::verify].power==2);
    }
    for(U phase=0;phase<Stream::run;phase++) {
        Stream test;
        test.mode=Stream::Mode(phase); test.awaiting=true;
        B error[]={B(phase==Stream::powerSet || phase==Stream::set?0x83:0x82),1,255,0,0,0};
        test.packet(error,0);
        assert(test.rejected==2 && test.device==0 && test.replies[1][phase].status==255);
        assert(test.revision==1 && !test.configured);
    }
    assert(s.mode==Stream::run && !s.configured && s.rejected==3);
    // Check the transition from the full v64.5 setup sequence, including the
    // final receive grant and a fresh credit from the firmware.
    {
        Stream test=s;
        Descriptors client=h;
        assert(test.diag.messages==8 && test.diag.fragments==16 && !test.diag.runningFragments);
        assert(test.next(client,out)==0x8000040c && test.diag.runningGrants==1);
        U fc[]={0x80080000,0x10308,0};
        test.receive(client,0x8000040c,fc,buf);
        for (test.idle=1;test.idle<150;++test.idle) assert(!test.next(client,out));
        assert(test.next(client,out)==0x8000040b);
        assert(out[0]==0x80070103 && out[1]==0x104 && out[2]==0x60000);
        assert(!client.credits && !test.samples[1] && test.direct.queued);
    }
    assert(s.probeReadback() && !s.setupFailed());
    for(U id:{0U,1U}) for(U k=0;k<10;k++) {
        Stream t=s;
        auto &ack=t.replies[id][Stream::set], &r=t.replies[id][Stream::verify];
        switch(k) {
            case 0: ack.status=255; break;
            case 1: ack.bytes=0; break;
            case 2: ack.report=5; break;
            case 3: r.power=6; break;
            case 4: r.reporting=3; break;
            case 5: r.bytes--; break;
            case 6: r.report=5; break;
            case 7: r.status=254; break;
            case 8: t.matched=1; break;
            case 9: t.rejected=2; break;
        }
        assert(t.setupFailed());
    }
    for(U id:{0U,1U}){
        for(auto &p:reports[id]) {
            assert(s.next(h,out)==0x8000040c);
            send(5,id,p);
            assert(!memcmp(id?(void*)s.axes:(void*)&s.light,p.data()+27,id?12:4));
        }
    }
    assert(s.samples[0]==1003 && s.samples[1]==2861 && !s.bad);
    send(6,0,{0,0,1,0,255,255}); assert(s.bad==1);
    U invalid[32]={0x80050103}; s.receive(h,0x8000040c,invalid,buf); assert(s.error);
    std::cout<<"PASS descriptor checks, feature read/write/verify, 1003 ALS and 2861 XYZ reports, malformed inputs\n";
}
