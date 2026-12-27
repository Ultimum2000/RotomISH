// SPDX-License-Identifier: GPL-2.0-only
#pragma once
// Ambient light for macOS. This header has no kernel dependencies, so tests/light.cpp runs it as is.

// Written on the stream's workloop, read on RotomLight's. Two separate 32-bit atomics: a reader may
// pair a newer value with the older count, which is still a real reading.
struct LightReading {
    unsigned millilux=0, count=0;
    void store(unsigned value) {
        __atomic_store_n(&millilux,value,__ATOMIC_RELAXED);
        __atomic_store_n(&count,count+1,__ATOMIC_RELEASE);
    }
    void load(unsigned &value,unsigned &n) const {
        n=__atomic_load_n(&count,__ATOMIC_ACQUIRE);
        value=__atomic_load_n(&millilux,__ATOMIC_RELAXED);
    }
};

struct LightPolicy {
    static constexpr unsigned period=200, ready=5;               // ms between looks, samples before publishing
    static constexpr unsigned long long heartbeat=1000000000ULL; // ns
    unsigned seen=0, sent=0;
    unsigned long long sentAt=0;
    bool any=false, fresh=false;
    // Event type 12 carries whole lux as a plain integer (checked in macOS 26.7.2), not 16.16 fixed point.
    static unsigned lux(unsigned millilux) {
        const unsigned v=millilux/1000+(millilux%1000>=500);
        return v>32767?32767:v;
    }
    // The larger of 2% and 0.5 lux, so sensor noise in bright light does not count as a change.
    static bool changed(unsigned from,unsigned to) {
        const unsigned gap=from>to?from-to:to-from, part=from/50;
        return gap>(part>500?part:500);
    }
    // True when an event should go out. Without a new sample it never is.
    bool step(unsigned long long now,unsigned count,unsigned millilux) {
        fresh=count!=seen;
        if (!fresh) return false;
        seen=count;
        if (any && !changed(sent,millilux) && now-sentAt<heartbeat) return false;
        any=true; sent=millilux; sentAt=now;
        return true;
    }
};
