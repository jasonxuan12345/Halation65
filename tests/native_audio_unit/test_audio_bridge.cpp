#include "../../ios/Bridge/AudioLimiterBridge.h"
#include <atomic>
#include <cstdio>
#include <cstdlib>
#include <thread>
#include <vector>

static void check(bool ok) { if (!ok) { std::fputs("FAIL bridge/pool\n", stderr); std::exit(1); } }
int main() {
    check(H65AudioLimiterCreate(0, false) == nullptr);
    auto* limiter = H65AudioLimiterCreate(48000, false);
    check(limiter != nullptr);
    int32_t slots[H65AudioBlockCount];
    for (auto& slot : slots) { slot = H65AudioBlockAcquire(limiter); check(slot >= 0); }
    check(H65AudioBlockAcquire(limiter) == -1);
    H65AudioBlockReturn(limiter, slots[12]);
    check(H65AudioBlockAcquire(limiter) == slots[12]);
    auto* src = static_cast<float*>(H65AudioBlockData(limiter, slots[0]));
    auto* dst = static_cast<float*>(H65AudioBlockData(limiter, slots[1]));
    for (int n = 0; n < 256; ++n) src[n] = .125f;
    const void* sources[] = {src}; void* destinations[] = {dst};
    check(H65AudioLimiterProcess(limiter, sources, destinations, 256, 1, false, false));
    check(src[0] == .125f && dst[0] > .24f && dst[0] < .25f);
    // Release the owner before outstanding blocks. ASan catches any missing
    // slot strong reference; the last return is responsible for destruction.
    H65AudioLimiterRelease(limiter);
    for (auto slot : slots) {
        check(H65AudioBlockData(limiter, slot) != nullptr);
        H65AudioBlockReturn(limiter, slot);
    }
    limiter = H65AudioLimiterCreate(48000, true);
    std::atomic<uint32_t> inUse{0};
    std::atomic<bool> valid{true};
    std::vector<std::thread> workers;
    for (int t = 0; t < 8; ++t) workers.emplace_back([&] {
        for (int n = 0; n < 10000; ++n) {
            const auto slot = H65AudioBlockAcquire(limiter);
            if (slot < 0) continue;
            const auto bit = uint32_t{1} << static_cast<uint32_t>(slot);
            if ((inUse.fetch_or(bit) & bit) != 0) valid.store(false);
            static_cast<unsigned char*>(H65AudioBlockData(limiter, slot))[H65AudioBlockBytes-1] = 42;
            inUse.fetch_and(~bit);
            H65AudioBlockReturn(limiter, slot);
        }
    });
    for (auto& worker : workers) worker.join();
    check(valid.load() && inUse.load() == 0);
    for (auto& slot : slots) { slot = H65AudioBlockAcquire(limiter); check(slot >= 0); }
    check(H65AudioBlockAcquire(limiter) == -1);
    for (auto slot : slots) H65AudioBlockReturn(limiter, slot);
    H65AudioLimiterRelease(limiter);
    std::puts("PASS 32x32KiB exhaustion/reuse, PCM source ownership, deferred destruction, 80000 concurrent leases");
}
