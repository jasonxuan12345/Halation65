#ifdef NDEBUG
#undef NDEBUG
#endif
#include "../../ios/Bridge/LutSlotState.h"
#include <array>
#include <iostream>
#include <thread>
#include <vector>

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

    LutSlotState concurrent;
    std::array<std::array<uint64_t, 1024>, 3> payload{};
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
                const uint64_t generation = payload[slot][0];
                std::this_thread::yield(); // Simulate delayed GPU completion.
                for (uint64_t value : payload[slot]) assert(value == generation);
                ++checks;
                auto seen = observed.load(std::memory_order_acquire);
                while (seen < generation && !observed.compare_exchange_weak(
                    seen, generation, std::memory_order_acq_rel)) {}
                concurrent.releaseRead(slot);
            } while (!done.load(std::memory_order_acquire));
        });
    }
    while (ready.load(std::memory_order_acquire) != 3) std::this_thread::yield();
    for (uint64_t generation = 1; generation <= 10000; ++generation) {
        int slot;
        while ((slot = concurrent.reserveWrite()) < 0) std::this_thread::yield();
        payload[slot].fill(generation);
        concurrent.publish(slot);
        // Ensure every generation is checked, including on a VM that schedules
        // the producer for its entire time slice before starting any readers.
        while (observed.load(std::memory_order_acquire) < generation) std::this_thread::yield();
    }
    done.store(true, std::memory_order_release);
    for (auto& reader : readers) reader.join();
    assert(checks >= 10000);
    std::cout << "10,000 publications, " << checks << " delayed-reader checks: PASS\n";
}
