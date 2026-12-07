import CoreMedia

// Consumer/writer queue only. All packets waiting for first IDR live here;
// no second unbounded DispatchQueue of retained PCM packets is allowed.
struct AudioPrerollQueue {
    static let byteLimit = 98_304
    private var samples: [CMSampleBuffer] = []
    private(set) var bytes = 0
    private(set) var peakBytes = 0
    private(set) var evictedPackets = 0
    mutating func append(_ sample: CMSampleBuffer) {
        let size = CMSampleBufferGetTotalSampleSize(sample)
        guard size > 0, size < Self.byteLimit else { evictedPackets += 1; return }
        while bytes + size >= Self.byteLimit, !samples.isEmpty {
            bytes -= CMSampleBufferGetTotalSampleSize(samples.removeFirst()); evictedPackets += 1
        }
        samples.append(sample); bytes += size; peakBytes = max(peakBytes, bytes)
    }
    mutating func takeAll() -> [CMSampleBuffer] {
        let result = samples; samples = []; bytes = 0; return result
    }
}
