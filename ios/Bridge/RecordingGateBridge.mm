#include "RecordingGateBridge.h"
#include <atomic>
#include <new>
struct H65RecordingGate {
    std::atomic<bool> blocked{false}, forceIDR{true};
    std::atomic<uint32_t> pending{0};
    std::atomic<int32_t> simulated{-1};
    std::atomic<uint64_t> writerBytes{0};
    std::atomic<uint64_t> idrGeneration{1};
    std::atomic<uint64_t> counts[12]{};
};
static_assert(std::atomic<uint32_t>::is_always_lock_free && std::atomic<uint64_t>::is_always_lock_free &&
    std::atomic<bool>::is_always_lock_free, "Recording admission must be lock-free");
H65RecordingGate* H65RecordingGateCreate() { return new (std::nothrow) H65RecordingGate; }
void H65RecordingGateDestroy(H65RecordingGate* g) { delete g; }
void H65RecordingGateBlock(H65RecordingGate* g) { g->blocked.store(true, std::memory_order_release); }
uint32_t H65RecordingGatePending(const H65RecordingGate* g) {
    const auto simulated = g->simulated.load(std::memory_order_relaxed);
    const auto pending = g->pending.load(std::memory_order_acquire);
    return simulated >= 0 && static_cast<uint32_t>(simulated) > pending ? static_cast<uint32_t>(simulated) : pending;
}
bool H65RecordingGateMayEncode(const H65RecordingGate* g) {
    return !g->blocked.load(std::memory_order_acquire) && H65RecordingGatePending(g) < 6;
}
bool H65RecordingGateForceIDR(const H65RecordingGate* g) { return g->forceIDR.load(std::memory_order_acquire); }
uint64_t H65RecordingGateIDRGeneration(const H65RecordingGate* g) { return g->idrGeneration.load(std::memory_order_acquire); }
void H65RecordingGateReceivedIDR(H65RecordingGate* g) { g->forceIDR.store(false, std::memory_order_release); }
void H65RecordingGateRequestIDR(H65RecordingGate* g) {
    g->idrGeneration.fetch_add(1, std::memory_order_acq_rel);
    g->forceIDR.store(true, std::memory_order_release);
}
bool H65RecordingGateReserveWriterBytes(H65RecordingGate* g, uint64_t bytes) {
    constexpr uint64_t capacity=6ULL*1024ULL*1024ULL;
    auto current=g->writerBytes.load(std::memory_order_relaxed);
    while(bytes<=capacity && current<=capacity-bytes) {
        if(g->writerBytes.compare_exchange_weak(current,current+bytes,std::memory_order_acq_rel)) {
            if(H65RecordingGateReserveWriter(g)) return true;
            g->writerBytes.fetch_sub(bytes,std::memory_order_release); return false;
        }
    }
    return false;
}
void H65RecordingGateReleaseWriterBytes(H65RecordingGate* g, uint64_t bytes) {
    g->writerBytes.fetch_sub(bytes,std::memory_order_release); H65RecordingGateReleaseWriter(g);
}
bool H65RecordingGateReserveWriter(H65RecordingGate* g) {
    auto n = g->pending.load(std::memory_order_relaxed);
    while (n < 30) {
        if (g->pending.compare_exchange_weak(n, n+1, std::memory_order_acq_rel, std::memory_order_relaxed)) return true;
    }
    return false;
}
void H65RecordingGateReleaseWriter(H65RecordingGate* g) { g->pending.fetch_sub(1, std::memory_order_release); }
void H65RecordingGateSimulatePending(H65RecordingGate* g, int32_t v) { g->simulated.store(v, std::memory_order_relaxed); }
void H65RecordingGateCount(H65RecordingGate* g, uint32_t i) { if (i < 12) g->counts[i].fetch_add(1, std::memory_order_relaxed); }
uint64_t H65RecordingGateReadCount(const H65RecordingGate* g, uint32_t i) { return i < 12 ? g->counts[i].load(std::memory_order_relaxed) : 0; }
