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
    std::vector<std::thread> readers;
    for (int r = 0; r < 3; ++r) {
        readers.emplace_back([&] {
            do {
                const int slot = concurrent.acquireRead();
                if (slot < 0) { std::this_thread::yield(); continue; }
                const uint64_t generation = payload[slot][0];
                std::this_thread::yield(); // Simulate delayed GPU completion.
                for (uint64_t value : payload[slot]) assert(value == generation);
                ++checks;
                concurrent.releaseRead(slot);
            } while (!done.load(std::memory_order_acquire));
        });
    }
    for (uint64_t generation = 1; generation <= 10000; ++generation) {
        int slot;
        while ((slot = concurrent.reserveWrite()) < 0) std::this_thread::yield();
        payload[slot].fill(generation);
        concurrent.publish(slot);
    }
    done.store(true, std::memory_order_release);
    for (auto& reader : readers) reader.join();
    assert(checks > 0);
    std::cout << "10,000 publications, " << checks << " delayed-reader checks: PASS\n";
}
