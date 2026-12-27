#include "../RotomISH/Bus.hpp"
#include <cassert>
#include <cstdio>
int main(){
    unsigned in[32]={}, out[5]={};
    Bus b;
    assert(b.next(0,out)==0x80030c04 && out[0]==1);
    assert(!b.next(3,out));
    in[0]=1;
    b.receive(0x80040c04,in);
    assert(!b.next(1,out));
    assert(b.next(3,out)==0x80000408 && out[1]==0x01000001);
    Bus rejected=b;
    in[0]=0x80040000; in[1]=0x81;
    rejected.receive(0x80000408,in); assert(rejected.phase==Bus::failed);
    in[1]=0x181;
    b.receive(0x80000408,in);
    assert(b.next(3,out)==0x80000408 && out[1]==4);
    in[0]=0x80240000; in[1]=0x84; in[2]=0x3e;
    b.receive(0x80000428,in);
    for(unsigned i=1;i<=5;i++){
        assert(b.next(3,out)==0x80000408 && out[1]==(5|(i<<8)));
        unsigned prop[9]={0x80200000,0x85|(i<<8)};
        if(i==3){
            prop[2]=0x33aecd58; prop[3]=0x4e54b679;
            prop[4]=0x4da0d99b; prop[5]=0x26c2f034;
        }
        Bus wrong=b;
        prop[1]|=0x10000; wrong.receive(0x80000424,prop); assert(wrong.phase==Bus::failed);
        prop[1]&=0xffff; b.receive(0x80000424,prop);
    }
    assert(!b.next(3,out) && b.clients==5 && b.hid==3);
    assert(b.next(3,out)==0x8000040c && out[1]==3 && out[0]==0x8008000d);
    assert(!b.next(3,out));
    in[0]=0x800c000d; in[1]=1;
    b.receive(0x80000410,in);
    assert(b.next(3,out)==0x80000414 && out[3]==3 && out[4]==0);
    assert(!b.next(3,out) && b.phase==Bus::done);
    Bus alt;
    in[0]=99; alt.receive(0x80030c04,in);
    assert(alt.next(0,out)==0x80040c04 && out[0]==99);
    for(unsigned bad : (unsigned[]){0x80000481U,0x80030c01U,0x80000408U,0x80000400U}){
        Bus test; test.receive(bad,in); assert(test.phase==Bus::failed);
    }
    puts("PASS reset, HBM negotiation, five clients, GUID match, system state, malformed/error responses");
}
