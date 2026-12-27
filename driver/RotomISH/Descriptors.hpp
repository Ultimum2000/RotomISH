// SPDX-License-Identifier: GPL-2.0-only
#pragma once
// One connected HID client, one outstanding command. The caller supplies
// a heap buffer and copies each completed payload before the next fragment.
struct Descriptors {
    using U = unsigned;
    using Byte = unsigned char;
    static constexpr U capacity=8192+6, limit=16, complete=0x80000000U;
    enum Stage { connect, connecting, grant, request, response, disconnect, closing, finished };
    Stage stage=connect;
    U address=0, credits=0, used=0, count=0, index=0, command=33;
    U stored=0, errors=0, frames=0, last=0, status=0;
    Byte ids[limit]={};
    const char *error=nullptr;
    bool connected=false;
    void fail(const char *why) {
        error=why;
        stage=connected && stage!=closing ? disconnect : finished;
    }
    U next(U *out) {
        U pair=(address<<8)|0x10000;
        switch(stage) {
        case connect: case disconnect:
            out[0]=complete|0x40000;
            out[1]=pair|(stage==connect?6:7);
            stage=stage==connect?connecting:closing;
            return 0x80000408;
        case grant:
            out[0]=complete|0x80000; out[1]=pair|8; out[2]=0;
            stage=request; return 0x8000040c;
        case request:
            if (!credits) return 0;
            --credits;
            out[0]=complete|0x60100|address;
            out[1]=command|(U(ids[index])<<8); out[2]=0;
            stage=response; used=0;
            return 0x8000040a;
        default: return 0;
        }
    }
    template<class Sink>
    void receive(U door,const U *in,Byte *buf,Sink save) {
        U n=door&1023;
        ++frames;
        if (n>128 || !(door&complete)) return fail("Bad doorbell");
        U proto=(door>>10)&15;
        if (proto==3) {
            if (((door>>16)&15)==3) { connected=false; fail("Firmware reset"); }
            return;
        }
        if (proto!=1 || n<=4 || ((in[0]>>16)&511)!=n-4) return fail("Bad fragment length");
        U pair=in[0]&65535;
        if (!pair) {
            if (n<8 || !(in[0]&complete)) return fail("Short HBM");
            U msg=in[1];
            if (((msg>>8)&65535)!=(address|0x100)) return;
            U op=msg&255;
            if (op==8 && credits<255) ++credits;
            if (op==0x86 && stage==connecting) {
                if (msg>>24) return fail("Connection refused");
                connected=true; stage=grant;
            }
            if (op==0x87 && stage==closing) {
                if (msg>>24) error="Disconnect refused";
                connected=false; stage=finished;
            }
            return;
        }
        if (pair!=(address|0x100)) return;
        if (stage!=response) return fail("Unexpected HID data");
        n-=4;
        if (n>capacity-used) return fail("Descriptor too large");
        auto src=reinterpret_cast<const Byte *>(in+1);
        for (U i=0;i<n;i++) buf[used++]=src[i];
        if (!(in[0]&complete)) return;
        if (used<6) return fail("Short HID reply");
        last=buf[0]; status=buf[2];
        U size=buf[4]+256U*buf[5];
        const Byte *data=buf+6;
        if (size!=used-6) return fail("HID size mismatch");
        if (last!=(command|0x80) || (command!=33 && buf[1]!=ids[index]))
            return fail("Wrong HID reply");
        if (command==33) {
            if (status || !size || !data[0] || data[0]>limit || size<1+9U*data[0])
                return fail("Invalid device list");
            count=data[0];
            for (U i=0;i<count;i++) {
                auto id=data+1+9*i;
                if (id[1]||id[2]||id[3]) return fail("Wide device ID");
                for (U j=0;j<i;j++) if (ids[j]==id[0]) return fail("Duplicate device ID");
                ids[i]=id[0];
            }
            if (!save(command,0,data,size)) return fail("Device list storage");
            command=0;
        } else {
            if (!status && size && save(command,index,data,size)) ++stored;
            else ++errors;
            if (command==0) command=1;
            else { command=0; ++index; }
        }
        stage=index<count?grant:disconnect;
    }
};
