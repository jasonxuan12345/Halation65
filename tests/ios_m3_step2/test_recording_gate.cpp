#include "RecordingGateBridge.h"
#include <atomic>
#include <cstdio>
#include <cstdlib>
#include <thread>
#include <vector>
static void check(bool value) { if (!value) std::abort(); }
int main() {
    auto* g=H65RecordingGateCreate(); check(g);
    check(H65RecordingGateIDRGeneration(g)==1);
    check(H65RecordingGateForceIDR(g) && H65RecordingGateMayEncode(g));
    H65RecordingGateSimulatePending(g,8); check(!H65RecordingGateMayEncode(g));
    // Pressure/GPU-failure paths never acknowledge an IDR.
    check(H65RecordingGateForceIDR(g));
    H65RecordingGateSimulatePending(g,-1); check(H65RecordingGateMayEncode(g));
    for (int i=0;i<30;++i) check(H65RecordingGateReserveWriter(g));
    check(!H65RecordingGateReserveWriter(g) && H65RecordingGatePending(g)==30);
    check(!H65RecordingGateMayEncode(g));
    for (int i=0;i<25;++i) H65RecordingGateReleaseWriter(g);
    check(H65RecordingGateMayEncode(g));
    for (int i=0;i<5;++i) H65RecordingGateReleaseWriter(g);
    H65RecordingGateReceivedIDR(g); check(!H65RecordingGateForceIDR(g));
    H65RecordingGateRequestIDR(g); check(H65RecordingGateForceIDR(g));
    check(H65RecordingGateIDRGeneration(g)==2);
    H65RecordingGateRequestIDR(g); check(H65RecordingGateIDRGeneration(g)==3);
    H65RecordingGateReceivedIDR(g);
    check(H65RecordingGateReserveWriterBytes(g,6ULL*1024ULL*1024ULL));
    check(!H65RecordingGateReserveWriterBytes(g,1));
    H65RecordingGateReleaseWriterBytes(g,6ULL*1024ULL*1024ULL);
    check(!H65RecordingGateReserveWriterBytes(g,6ULL*1024ULL*1024ULL+1));
    for(int n=0;n<30;++n) check(H65RecordingGateReserveWriterBytes(g,1024));
    check(!H65RecordingGateReserveWriterBytes(g,1024));
    for(int n=0;n<30;++n) H65RecordingGateReleaseWriterBytes(g,1024);
    check(H65RecordingGatePending(g)==0);
    std::atomic<bool> valid{true};
    std::vector<std::thread> threads;
    for (int i=0;i<8;++i) threads.emplace_back([&] {
        for (int n=0;n<10000;++n) if(H65RecordingGateReserveWriter(g)) {
            if(H65RecordingGatePending(g)>30) valid.store(false);
            H65RecordingGateCount(g,4); H65RecordingGateReleaseWriter(g);
        }
    });
    for(auto& t:threads) t.join();
    check(valid.load() && H65RecordingGatePending(g)==0 && H65RecordingGateReadCount(g,4)>0);
    H65RecordingGateBlock(g); check(!H65RecordingGateMayEncode(g));
    H65RecordingGateDestroy(g);
    std::puts("PASS atomic admission, pending8, threshold6, capacity30, sticky IDR and 80000 concurrent writer leases");
}
