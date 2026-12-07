import Foundation

// The callback publishes failure before returning to VT. Never dispatch a flag
// update behind the encode/flush call which is currently waiting for that callback.
// Source ownership ends immediately on successful output, avoiding a full-pool
// deadlock where six completed tickets keep all six IOSurfaces leased.
final class EncoderSubmissionLedger<Frame> {
    struct Ticket {
        let id: UInt64
        let generation: Int
        let attempt: Int
    }
    private struct Entry {
        let ticket: Ticket
        let frame: Frame
        var noOutput = false
    }
    private let lock = NSLock()
    private var entries: [UInt64: Entry] = [:]
    private var nextID: UInt64 = 0
    private var invalidGeneration = 0
    private var peak = 0
    let capacity: Int
    init(capacity: Int = 6) { self.capacity = capacity }

    func register(_ frame: Frame, generation: Int, attempt: Int) -> Ticket? {
        lock.lock(); defer { lock.unlock() }
        guard entries.count < capacity else { return nil }
        nextID += 1
        let ticket = Ticket(id: nextID, generation: generation, attempt: attempt)
        entries[ticket.id] = Entry(ticket: ticket, frame: frame)
        peak = max(peak, entries.count)
        return ticket
    }
    @discardableResult func finish(_ ticket: Ticket) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return entries.removeValue(forKey: ticket.id) != nil
    }
    func markInvalid(_ ticket: Ticket) {
        lock.lock(); defer { lock.unlock() }
        guard entries[ticket.id] != nil else { return }
        invalidGeneration = max(invalidGeneration, ticket.generation)
    }
    func markNoOutput(_ ticket: Ticket) {
        lock.lock(); defer { lock.unlock() }
        entries[ticket.id]?.noOutput = true
    }
    func hasNoOutput(generation: Int) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return entries.values.contains { $0.ticket.generation == generation && $0.noOutput }
    }
    func finishNoOutput(generation: Int) {
        lock.lock(); defer { lock.unlock() }
        let ids = entries.values.filter { $0.ticket.generation == generation && $0.noOutput }.map { $0.ticket.id }
        for id in ids { entries.removeValue(forKey: id) }
    }
    func markInvalid(generation: Int) {
        lock.lock(); defer { lock.unlock() }
        invalidGeneration = max(invalidGeneration, generation)
    }
    func isInvalid(generation: Int) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return invalidGeneration == generation
    }
    // Call after invalidating the old session. Callbacks for retired tickets
    // can no longer deliver a duplicate sample or invalidate a new generation.
    func takePending(generation: Int) -> [(Ticket, Frame)] {
        lock.lock(); defer { lock.unlock() }
        let pending = entries.values.filter { $0.ticket.generation == generation }
            .sorted { $0.ticket.id < $1.ticket.id }
        for entry in pending { entries.removeValue(forKey: entry.ticket.id) }
        return pending.map { ($0.ticket, $0.frame) }
    }
    func removeAll() {
        lock.lock(); defer { lock.unlock() }; entries.removeAll()
    }
    var count: Int {
        lock.lock(); defer { lock.unlock() }; return entries.count
    }
    var highWaterMark: Int {
        lock.lock(); defer { lock.unlock() }; return peak
    }
}
