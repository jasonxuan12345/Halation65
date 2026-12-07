#pragma once
#include <atomic>
#include <cassert>
#include <cstdint>

// One producer, multiple in-flight GPU readers. All ownership lives in one CAS word.
// Low bits retain write/latest/read indices + published flag; bit 7 reserves writer.
// Bytes 1..3 count GPU readers. A latest slot is never a write candidate.
class LutSlotState {
    std::atomic<uint64_t> state_{(3u << 2)};
    static constexpr uint64_t writer = 1u << 7;
    static constexpr uint64_t refs(int slot) { return uint64_t{1} << (8 + slot * 8); }
public:
    static_assert(std::atomic<uint64_t>::is_always_lock_free);
    int reserveWrite() noexcept {
        auto state = state_.load(std::memory_order_acquire);
        for (;;) {
            assert(!(state & writer)); // Single producer; never reserve twice.
            int slot = -1;
            for (int i = 0; i < 3; ++i) {
                if (i != int((state >> 2) & 3) && !(state & (refs(i) * 255))) {
                    slot = i;
                    break;
                }
            }
            if (slot < 0) return -1;
            const auto next = (state & ~uint64_t{3}) | uint64_t(slot) | writer;
            if (state_.compare_exchange_weak(state, next, std::memory_order_acq_rel)) return slot;
        }
    }
    void publish(int slot) noexcept {
        auto state = state_.load(std::memory_order_acquire);
        for (;;) {
            assert((state & writer) && int(state & 3) == slot);
            const auto next = (state & ~(writer | uint64_t{12})) | (uint64_t(slot) << 2) | 64;
            if (state_.compare_exchange_weak(state, next, std::memory_order_acq_rel)) return;
        }
    }
    void cancelWrite() noexcept { state_.fetch_and(~writer, std::memory_order_release); }
    int acquireRead() noexcept {
        auto state = state_.load(std::memory_order_acquire);
        for (;;) {
            if (!(state & 64)) return -1;
            const int slot = int((state >> 2) & 3);
            assert((state & (refs(slot) * 255)) != refs(slot) * 255);
            const auto next = ((state + refs(slot)) & ~uint64_t{48}) | (uint64_t(slot) << 4);
            if (state_.compare_exchange_weak(state, next, std::memory_order_acq_rel)) return slot;
        }
    }
    void releaseRead(int slot) noexcept {
        const auto previous = state_.fetch_sub(refs(slot), std::memory_order_acq_rel);
        assert(previous & (refs(slot) * 255));
        (void)previous;
    }
};
