#include "../RotomISH/Descriptors.hpp"
#include <cassert>
#include <cstdio>
#include <cstring>
#include <vector>
#include <algorithm>
using U=unsigned;
using Byte=unsigned char;
int main() {
    Descriptors h;
    h.address=3;
    Byte buf[Descriptors::capacity]={};
    U out[3]={};
    unsigned saved=0;
    auto save=[&](U cmd,U i,const Byte *p,U n) {
        if (cmd==33) assert(n==55 && p[0]==6);
        else {
            assert(i==saved/2 && cmd==saved%2);
            assert(n==(cmd?8192:9));
            for(U j=0;j<n;j++) assert(p[j]==Byte(i+j));
            ++saved;
        }
        return true;
    };
    auto control=[&](U op){
        U in[]={0x80040000,0x10300|op};
        h.receive(0x80000408,in,buf,save);
    };
    auto message=[&](U cmd,U id,std::vector<Byte> data){
        assert(h.next(out)==0x8000040c && out[1]==0x10308);
        assert(!h.next(out));
        control(8);
        assert(h.next(out)==0x8000040a && out[0]==0x80060103 && out[1]==(cmd|(id<<8)));
        std::vector<Byte> b={Byte(cmd|128),Byte(id),0,0,Byte(data.size()),Byte(data.size()>>8)};
        b.insert(b.end(),data.begin(),data.end());
        for(U pos=0;pos<b.size();) {
            U in[32]={};
            U n=std::min<U>(124,b.size()-pos);
            memcpy(in+1,b.data()+pos,n);
            pos+=n;
            in[0]=0x103|(n<<16)|(pos==b.size()?0x80000000:0);
            h.receive(0x80000404+n,in,buf,save);
        }
    };
    assert(h.next(out)==0x80000408 && out[1]==0x10306);
    control(0x86);
    Descriptors start=h;
    std::vector<Byte> list(55);
    list[0]=6;
    for (U i=0;i<6;i++) list[1+9*i]=2+i;
    message(33,0,list);
    for (U i=0;i<6;i++) for (U cmd=0;cmd<2;cmd++){
        std::vector<Byte> v(cmd?8192:9);
        for(U j=0;j<v.size();j++) v[j]=Byte(i+j);
        message(cmd,i+2,v);
    }
    assert(h.next(out)==0x80000408 && out[1]==0x10307);
    control(0x87);
    assert(h.stage==Descriptors::finished && h.stored==12 && saved==12 && !h.error);
    h=start; list[10]=list[1]; message(33,0,list); assert(h.error);
    h=start; message(33,0,{17}); assert(h.error);
    h=start; message(33,0,std::vector<Byte>(8193)); assert(h.error);
    h=start; h.stage=Descriptors::response;
    U bad[]={0x80060103,0xa1,5};
    h.receive(0x8000040a,bad,buf,save); assert(h.error);
    puts("PASS six devices, flow control, 12 descriptors, 8192-byte fragmentation, disconnect, invalid counts, duplicate IDs, overflow and invalid lengths");
}
