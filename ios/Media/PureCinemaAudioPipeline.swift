import AVFoundation

// The capture delegate is native and owns the fixed SPSC queue. Swift timers,
// notifications, dictionaries and writer dispatch all run on this consumer.
final class PureCinemaAudioPipeline: @unchecked Sendable {
    let pool: AudioBlockPoolBox
    let tap: H65AudioCaptureTap
    private let queue = DispatchQueue(label: "com.halation65.audio.consume", qos: .userInitiated)
    private let control = DispatchQueue(label: "com.halation65.audio.health", qos: .userInitiated)
    private let stateLock = NSLock() // control/consumer only; NEVER capture callback
    private var timer: DispatchSourceTimer?
    private var watchdog: DispatchSourceTimer?
    private var observers: [NSObjectProtocol] = []
    private var failure: ((String) -> Void)?
    private var recordingPCM: ((CMSampleBuffer) -> Void)?
    private var reason: String?
    private var armed = false
    private var recordingGeneration: UInt64 = 0 // stateLock
    private var baselineInvalid: UInt64 = 0
    private var baselineOverflow: UInt64 = 0
    private var routeEvents = 0
    private var sourceSelection = "unconfigured"
    private let sessionLock = NSLock() // camera configuration / interruption recovery
    private var preparedFront: Bool? // sessionLock
    private let preferredChannels: Int
    private let sessionMode: AVAudioSession.Mode
    var onPCM: ((CMSampleBuffer) -> Void)? // assigned once before capture

    init(preferredChannels: Int = 1, sessionMode: AVAudioSession.Mode = .measurement) throws {
        self.preferredChannels = max(1, preferredChannels)
        self.sessionMode = sessionMode
        pool = try AudioBlockPoolBox()
        tap = H65AudioCaptureTap(limiter: pool.limiter, owner: Unmanaged.passRetained(pool).toOpaque(),
            factory: audioPoolFactory, releaseOwner: audioPoolReleaseOwner)
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now(), repeating: .milliseconds(10), leeway: .milliseconds(2))
        t.setEventHandler { [weak self] in self?.drain() }
        timer = t; t.resume()
        let health = DispatchSource.makeTimerSource(queue: control)
        health.schedule(deadline: .now() + .milliseconds(500), repeating: .milliseconds(500))
        health.setEventHandler { [weak self] in self?.checkHealth() }
        watchdog = health; health.resume()
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: nil) { [weak self] _ in
            guard let self else { return }
            self.control.asyncAfter(deadline: .now() + .milliseconds(50)) {
                self.stateLock.lock()
                self.routeEvents += 1
                self.stateLock.unlock()
                // Output-only A2DP transitions do not stop a built-in mic recording.
                if !AVAudioSession.sharedInstance().currentRoute.inputs.contains(where: { $0.portType == .builtInMic }) {
                    self.stopForFailure("builtInMicrophoneLost")
                }
            }
        })
        observers.append(center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: nil) { [weak self] n in
            guard let raw = (n.userInfo?[AVAudioSessionInterruptionTypeKey] as? NSNumber)?.uintValue,
                  let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
            let options = AVAudioSession.InterruptionOptions(rawValue:
                (n.userInfo?[AVAudioSessionInterruptionOptionKey] as? NSNumber)?.uintValue ?? 0)
            self?.control.async { [weak self] in
                guard let self else { return }
                switch type {
                case .began:
                    self.stopForFailure("interruptionBegan")
                case .ended:
                    self.sessionLock.lock()
                    let front = self.preparedFront
                    self.preparedFront = nil
                    self.sessionLock.unlock()
                    // A route can still look valid after deactivation. Clear
                    // the cache on every end; resume now only when permitted.
                    if options.contains(.shouldResume), let front {
                        do { try self.prepareSession(front: front) }
                        catch { NSLog("Audio interruption recovery failed: %@", String(describing: error)) }
                    }
                @unknown default: break
                }
            }
        })
        observers.append(center.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: nil) { [weak self] _ in
            self?.control.async { [weak self] in self?.stopForFailure("mediaServicesReset") }
        })
    }
    deinit {
        timer?.setEventHandler {}; timer?.cancel()
        watchdog?.setEventHandler {}; watchdog?.cancel()
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
    }
    // Deterministic teardown for the 50-cycle test: wait for any timer handler
    // which temporarily promoted weak self before checking live owner counts.
    func shutdownForValidation() {
        timer?.setEventHandler {}; timer?.cancel()
        watchdog?.setEventHandler {}; watchdog?.cancel()
        queue.sync { drain() }
        control.sync {}
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers.removeAll()
    }

    // Session mutations are serialized with interruption recovery.
    func prepareSession(front: Bool) throws {
        sessionLock.lock(); defer { sessionLock.unlock() }
        let session = AVAudioSession.sharedInstance()
        if preparedFront == front, session.mode == sessionMode,
           session.currentRoute.inputs.contains(where: { $0.portType == .builtInMic }) { return }
        try session.setCategory(.playAndRecord, mode: sessionMode, options: [.allowBluetoothA2DP, .defaultToSpeaker])
        try? session.setAllowHapticsAndSystemSoundsDuringRecording(true)
        try session.setPreferredSampleRate(48_000)
        try session.setPreferredIOBufferDuration(0.010)
        try session.setActive(true)
        guard let mic = session.availableInputs?.first(where: { $0.portType == .builtInMic }) else {
            throw NSError(domain: "M3.AudioRoute", code: 1)
        }
        try session.setPreferredInput(mic)
        let desired: AVAudioSession.Orientation = front ? .front : .back
        if let source = mic.dataSources?.first(where: { $0.orientation == desired }) {
            let wantStereo = preferredChannels > 1 && source.supportedPolarPatterns?.contains(.stereo) == true
            if wantStereo {
                if (try? source.setPreferredPolarPattern(.stereo)) == nil,
                   source.supportedPolarPatterns?.contains(.omnidirectional) == true {
                    try source.setPreferredPolarPattern(.omnidirectional)
                }
            } else if source.supportedPolarPatterns?.contains(.omnidirectional) == true {
                try source.setPreferredPolarPattern(.omnidirectional)
            }
            try mic.setPreferredDataSource(source)
            queue.sync { sourceSelection = source.dataSourceName }
        } else {
            // Preserve the device's explicit data-source identity in the report;
            // absence of a back/front selector cannot be reported as verified.
            queue.sync { sourceSelection = "orientationUnavailable:\(mic.selectedDataSource?.dataSourceName ?? "none")" }
        }
        let targetChannels = preferredChannels > 1
            ? min(preferredChannels, max(1, session.maximumInputNumberOfChannels))
            : 1
        try session.setPreferredInputNumberOfChannels(targetChannels)
        preparedFront = front
    }
    func outputSettings() -> [String: Any] {
        var asbd = AudioStreamBasicDescription()
        if tap.copyLatestASBD(&asbd) {
            return AudioCaptureTiming.aacSettings(rate: asbd.mSampleRate, channels: Int(asbd.mChannelsPerFrame))
        }
        let session = AVAudioSession.sharedInstance()
        return AudioCaptureTiming.aacSettings(rate: session.sampleRate > 0 ? session.sampleRate : 48_000,
            channels: session.inputNumberOfChannels)
    }
    func beginRecording(pad: Bool, onPCM: @escaping (CMSampleBuffer) -> Void, onFailure: @escaping (String) -> Void) {
        queue.sync {
            drain() // preview samples never leak into a new recording's lifetime
            recordingPCM = onPCM
            let stats = tap.statistics()
            stateLock.lock()
            recordingGeneration &+= 1
            reason = nil; failure = onFailure; armed = true
            baselineInvalid = stats["invalid"]?.uint64Value ?? 0
            baselineOverflow = stats["overflow"]?.uint64Value ?? 0
            tap.setPad(pad)
            tap.beginRecording(atUptimeNS: DispatchTime.now().uptimeNanoseconds)
            stateLock.unlock()
        }
    }
    // Caller first stops capture and crosses audioCaptureQueue's barrier.
    func endRecording() {
        queue.sync {
            drain(); recordingPCM = nil; tap.endRecording()
            stateLock.lock(); recordingGeneration &+= 1; armed = false; failure = nil; stateLock.unlock()
        }
    }
    func setSimulateStall(_ value: Bool) { tap.setSimulateStall(value) }
    func stopReason() -> String? { stateLock.lock(); defer { stateLock.unlock() }; return reason }
    private func drain() {
        for _ in 0..<32 {
            guard let sample = tap.copyNextSample() else { return }
            if let recordingPCM { recordingPCM(sample) } else { onPCM?(sample) }
        }
    }
    private func stopForFailure(_ text: String, expectedGeneration: UInt64? = nil) {
        stateLock.lock()
        if let expectedGeneration, expectedGeneration != recordingGeneration { stateLock.unlock(); return }
        guard armed, reason == nil else { stateLock.unlock(); return }
        reason = text; let callback = failure
        stateLock.unlock(); callback?(text)
    }
    private func checkHealth() {
        // Independent of PCM consumption/writer latency. A stalled consumer
        // cannot starve either the heartbeat or queue-overflow stop request.
        stateLock.lock()
        let active = armed, invalid = baselineInvalid, overflow = baselineOverflow
        let generation = recordingGeneration
        stateLock.unlock()
        guard active else { return }
        let stats = tap.statistics()
        if (stats["invalid"]?.uint64Value ?? 0) > invalid { stopForFailure("invalidPCM", expectedGeneration: generation) }
        if (stats["overflow"]?.uint64Value ?? 0) > overflow { stopForFailure("audioConsumerOverflow", expectedGeneration: generation) }
        if tap.heartbeatExpired(atUptimeNS: DispatchTime.now().uptimeNanoseconds) { stopForFailure("audioHeartbeat1.5s", expectedGeneration: generation) }
    }
    func audit() -> [String: String] {
        queue.sync {
            var result = tap.statistics().mapValues { $0.stringValue }
            let session = AVAudioSession.sharedInstance()
            result["category"] = session.category.rawValue; result["mode"] = session.mode.rawValue
            result["options"] = String(session.categoryOptions.rawValue)
            result["inputPorts"] = session.currentRoute.inputs.map { $0.portType.rawValue }.joined(separator: ",")
            result["outputPorts"] = session.currentRoute.outputs.map { $0.portType.rawValue }.joined(separator: ",")
            result["selectedDataSource"] = sourceSelection
            result["actualDataSource"] = session.currentRoute.inputs.first?.selectedDataSource?.dataSourceName ?? "none"
            result["actualDataSourceOrientation"] = session.currentRoute.inputs.first?.selectedDataSource?.orientation?.rawValue ?? "none"
            result["sessionSampleRate"] = String(session.sampleRate)
            result["sessionInputChannels"] = String(session.inputNumberOfChannels)
            stateLock.lock()
            result["routeEvents"] = String(routeEvents); result["stopReason"] = reason ?? "none"
            stateLock.unlock()
            var asbd = AudioStreamBasicDescription()
            if tap.copyLatestASBD(&asbd) {
                result["actualSampleRate"] = String(asbd.mSampleRate)
                result["actualChannels"] = String(asbd.mChannelsPerFrame)
                result["actualBits"] = String(asbd.mBitsPerChannel)
                result["actualFormatFlags"] = String(asbd.mFormatFlags)
            }
            let meter = H65AudioLimiterReadMeters(pool.limiter)
            result["peakDBFS"] = String(meter.peakDBFS); result["rmsDBFS"] = String(meter.rmsDBFS)
            return result
        }
    }
}
