// SPDX-License-Identifier: GPL-2.0-only
#pragma once
// G8 Tiger Lake, inline IPC only. No client connections or shared buffers.
// Protocol references in README. All lengths include the transport header.
struct Bus {
    using Word = unsigned;
    static constexpr Word busy = 0x80000000U;
    enum Phase { reset, waitReset, ack, ready, version, enumerate, bitmap,
                 properties, propertyReply, query, subscribe, status, done, failed };
    Phase phase = reset;
    Word resetId = 1, client = 0, clients = 0, hid = 0, mask[8] = {};
    Word lastDoor = 0, lastMsg = 0, tx = 0, rx = 0;
    bool subscribed = false;
    const char *error = nullptr;
    void fail(const char *reason) { error = reason; phase = failed; }
    void receive(Word door, const Word *data) {
        lastDoor = door;
        ++rx;
        unsigned len = door & 1023, protocol = (door >> 10) & 15;
        if (len > 128 || !(door & busy)) return fail("Invalid doorbell");
        if (protocol == 3) {
            unsigned cmd = (door >> 16) & 15;
            if (cmd == 2) return; // TX completion
            if (cmd != 3 && cmd != 4) return;
            if (len < 2) return fail("Short reset");
            if (cmd == 3 && (phase == reset || phase == waitReset)) {
                resetId = data[0] & 65535;
                phase = ack;
            } else if (cmd == 4 && phase == waitReset && (data[0]&65535)==resetId)
                phase = ready;
            else fail("Unexpected reset");
            return;
        }
        if (protocol != 1 || len < 8) return fail("Invalid IPC frame");
        Word header = data[0];
        if (!(header & busy) || ((header >> 16)&511) != len-4)
            return fail("Invalid ISHTP length or fragment");
        lastMsg = data[1];
        if ((header & 65535) == 13) {
            if (lastMsg == 1 && len >= 12) subscribed = true;
            return;
        }
        if (header & 65535) return; // other fixed clients
        Word cmd = lastMsg & 255;
        if (phase == version && cmd == 0x81 && len == 8) {
            if (!(lastMsg & 0xff00)) return fail("HBM 1.0 rejected");
            phase = enumerate;
        } else if (phase == bitmap && cmd == 0x84 && len == 40) {
            for (unsigned i=0;i<8;i++) mask[i]=data[2+i];
            phase = properties;
        } else if (phase == propertyReply && cmd == 0x85 && len >= 32) {
            if (((lastMsg>>8)&65535) != client) return fail("Bad client status or address");
            if (data[2]==0x33aecd58 && data[3]==0x4e54b679 &&
                data[4]==0x4da0d99b && data[5]==0x26c2f034) hid = client;
            ++clients;
            phase = properties;
        } else fail("Unexpected HBM reply");
    }
    // Called only with a free TX doorbell. Return zero if waiting.
    Word next(Word fw, Word *out) {
        switch (phase) {
        case reset: case ack: {
            bool reply = phase == ack;
            out[0]=resetId;
            phase = reply ? ready : waitReset;
            return reply ? 0x80040c04 : 0x80030c04;
        }
        case ready:
            if ((fw&3)!=3) return 0;
            out[0]=busy|0x40000; out[1]=0x01000001; phase=version;
            return 0x80000408;
        case enumerate:
            out[0]=busy|0x40000; out[1]=4; phase=bitmap;
            return 0x80000408;
        case properties:
            while (++client<256) {
                if (!(mask[client/32] & (1U<<(client%32)))) continue;
                out[0]=busy|0x40000; out[1]=5|(client<<8); phase=propertyReply;
                return 0x80000408;
            }
            if (!clients) { fail("Empty client list"); return 0; }
            phase=query;
            return 0;
        case query:
            out[0]=busy|0x8000d; out[1]=3; out[2]=0; phase=subscribe;
            return 0x8000040c;
        case subscribe:
            if (!subscribed) return 0;
            out[0]=busy|0x10000d; out[1]=2; out[2]=0; out[3]=3; out[4]=0;
            phase=status;
            return 0x80000414;
        case status: phase=done; return 0;
        default: return 0;
        }
    }
};
