// SPDX-License-Identifier: GPL-2.0-only
#pragma once
#ifndef KERNEL
#include <cstdio>
#endif

// One fixed-size record per stream attempt. No allocation, raw payload logging,
// hardware access or flow-control decisions.
struct InputDiagnostics {
    using U=unsigned;
    struct Header {
        U command=256, device=256, status=256, bytes=0;
        void record(const unsigned char *p,U n) {
            command=p[0]; device=p[1]; status=p[2]; bytes=n;
        }
    };
    struct Sensor {
        U single=0, batched=0, ok=0, status255=0, otherStatus=0, shape255=0;
        U length=0, report=0, decode=0;
        U lastStatus=256, lastBytes=0, lastReport=256;
    } sensor[2];
    U fragments=0, messages=0, runningFragments=0, runningMessages=0;
    U otherPair=0, grants=0, runningGrants=0, truncated=0, unexpected=0;
    U batches=0, batchNonzero=0, batch255=0, malformed=0, nonInput=0, oversize=0;
    U otherSingle=0, otherBatched=0;
    Header lastRun, lastEnvelope, lastOther, lastUnexpected;

    template<class Sink>
    void publish(Sink emit,U partial) const {
        // Space for every field at the maximum unsigned width.
        char line[288];
        snprintf(line,sizeof(line),
            "fragments=%u messages=%u runFragments=%u runMessages=%u partialBytes=%u otherPair=%u grants=%u runGrants=%u truncated=%u unexpected=%u",
            fragments,messages,runningFragments,runningMessages,partial,otherPair,grants,runningGrants,truncated,unexpected);
        emit("InputTraffic",line);
        snprintf(line,sizeof(line),
            "batches=%u nonzero=%u status255=%u malformed=%u nonInput=%u oversize=%u otherSingle=%u otherBatched=%u",
            batches,batchNonzero,batch255,malformed,nonInput,oversize,otherSingle,otherBatched);
        emit("InputBatches",line);
        for (U i=0;i<2;++i) {
            const auto &s=sensor[i];
            snprintf(line,sizeof(line),
                "single=%u batched=%u accepted=%u status255=%u otherStatus=%u shape255=%u length=%u report=%u decode=%u lastStatus=%u lastBytes=%u lastReport=%u",
                s.single,s.batched,s.ok,s.status255,s.otherStatus,s.shape255,
                s.length,s.report,s.decode,s.lastStatus,s.lastBytes,s.lastReport);
            emit(i?"AccelInput":"LightInput",line);
        }
        auto header=[&](const char *name,const Header &h) {
            snprintf(line,sizeof(line),"command=%u device=%u status=%u bytes=%u",
                     h.command,h.device,h.status,h.bytes);
            emit(name,line);
        };
        header("InputLastRun",lastRun);
        header("InputLastBatch",lastEnvelope);
        header("InputLastOther",lastOther);
        header("InputLastUnexpected",lastUnexpected);
    }
};
