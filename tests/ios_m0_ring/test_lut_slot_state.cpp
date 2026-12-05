#ifdef NDEBUG
#undef NDEBUG
#endif
#include "../../ios/Bridge/LutSlotState.h"
#include <array>
#include <iostream>
#include <thread>
#include <vector>
#include <chrono>
#include <memory>

int main() {
    LutSlotState state;
    assert(state.acquireRead() == -1);
    int first = state.reserveWrite();
    state.publish(first);
    assert(state.acquireRead() == first);
    int second = state.reserveWrite();
    assert(second != first);
    state.publish(second);
    assert(state.acquireRead() == second);
    int third = state.reserveWrite();
    state.publish(third);
    assert(state.acquireRead() == third);
    assert(state.reserveWrite() == -1); // Three generations still owned by GPU.
    state.releaseRead(first);
    assert(state.reserveWrite() == first); // Only the completed slot can be recycled.
    state.cancelWrite();
    state.releaseRead(second);
    state.releaseRead(third);

    // Two command buffers may read one generation. Neither completion alone
    // permits recycling it, even after a newer generation is published.
    LutSlotState duplicates;
    const int held = duplicates.reserveWrite();
    duplicates.publish(held);
    assert(duplicates.acquireRead() == held);
    assert(duplicates.acquireRead() == held);
    const int newer = duplicates.reserveWrite();
    duplicates.publish(newer);
    assert(duplicates.acquireRead() == newer);
    const int newest = duplicates.reserveWrite();
    duplicates.publish(newest);
    assert(duplicates.acquireRead() == newest);
    duplicates.releaseRead(held);
    assert(duplicates.reserveWrite() == -1);
    duplicates.releaseRead(held);
    assert(duplicates.reserveWrite() == held);
    duplicates.cancelWrite();
    assert(duplicates.acquireRead() == newest); // Cancellation preserves latest.
    duplicates.releaseRead(newest);
    duplicates.releaseRead(newer); // Completions may arrive out of order.
    duplicates.releaseRead(newest);

    LutSlotState concurrent;
    // Same 287,496-byte payload as the 33^3 RGBA16F upload; test every byte.
    struct Payload { std::array<uint64_t, 35937> words; };
    static_assert(sizeof(Payload::words) == 287496);
    auto payload = std::make_unique<std::array<Payload, 3>>();
    std::atomic<bool> done{false};
    std::atomic<uint64_t> checks{0};
    std::atomic<uint64_t> observed{0};
    std::atomic<int> ready{0};
    std::vector<std::thread> readers;
    for (int r = 0; r < 3; ++r) {
        readers.emplace_back([&] {
            ready.fetch_add(1, std::memory_order_release);
            do {
                const int slot = concurrent.acquireRead();
                if (slot < 0) { std::this_thread::yield(); continue; }
                const uint64_t generation = (*payload)[slot].words[0];
                std::this_thread::yield(); // Simulate delayed GPU completion.
                for (uint64_t value : (*payload)[slot].words) assert(value == generation);
                ++checks;
                auto seen = observed.load(std::memory_order_acquire);
                while (seen < generation && !observed.compare_exchange_weak(
                    seen, generation, std::memory_order_acq_rel)) {}
                concurrent.releaseRead(slot);
            } while (!done.load(std::memory_order_acquire));
        });
    }
    while (ready.load(std::memory_order_acquire) != 3) std::this_thread::yield();
    const auto start = std::chrono::steady_clock::now();
    for (uint64_t generation = 1; generation <= 10000; ++generation) {
        int slot;
        while ((slot = concurrent.reserveWrite()) < 0) std::this_thread::yield();
        (*payload)[slot].words.fill(generation);
        concurrent.publish(slot);
        // Ensure every generation is checked, including on a VM that schedules
        // the producer for its entire time slice before starting any readers.
        while (observed.load(std::memory_order_acquire) < generation) std::this_thread::yield();
    }
    done.store(true, std::memory_order_release);
    for (auto& reader : readers) reader.join();
    assert(checks >= 10000);
    const auto seconds = std::chrono::duration<double>(std::chrono::steady_clock::now() - start).count();
    std::cout << "10,000 publications (287,496 bytes each), " << checks
              << " delayed-reader checks: PASS; elapsed " << seconds << " s\n"
              << "CPU ownership test only; not a Metal cadence/jitter signoff.\n";
}
