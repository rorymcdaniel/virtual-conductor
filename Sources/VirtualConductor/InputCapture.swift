import AVFoundation
import Synchronization

/// One producer (audio tap), one control consumer after stopping the engine.
/// Preallocated storage and atomics keep allocation and locks out of the tap.
final class CaptureStorage: @unchecked Sendable {
    let samples: UnsafeMutablePointer<Float>
    let capacity: Int
    let count = Atomic<Int>(0)
    let receivedFrames = Atomic<Int>(0)
    let recording = Atomic<Bool>(false)
    let peak = Atomic<Float>(0)
    let receiving = Atomic<Bool>(false)
    let stream: LiveSampleBuffer?
    // Only the live input callback accesses this. Keep the same input while levels are comparable.
    private var liveChannel = 0
    init(rate: Double, streaming: Bool = false) {
        stream = streaming ? LiveSampleBuffer(rate: rate) : nil
        capacity = streaming ? 1 : Int(rate * 120)
        samples = .allocate(capacity:capacity); samples.initialize(repeating:0,count:capacity)
    }
    deinit { samples.deallocate() }
    // The sink receives planar Float32 at the input hardware rate. Keep all
    // allocation and pitch analysis on the consumer side of the ring.
    func receiveLive(_ buffers: UnsafeMutableAudioBufferListPointer, frames: Int,
                     timestamp: AudioTimeStamp, rate: Double) {
        guard let stream, frames > 0, !buffers.isEmpty else { return }
        var strongest: Float = 0, current: Float = 0
        if !buffers.indices.contains(liveChannel) { liveChannel = 0 }
        var candidate = liveChannel
        for c in buffers.indices {
            let buffer = buffers[c]
            guard buffer.mNumberChannels == 1,
                  Int(buffer.mDataByteSize) >= frames * MemoryLayout<Float>.stride,
                  let data = buffer.mData?.assumingMemoryBound(to: Float.self) else { return }
            if buffers.count > 1 {
                var energy: Float = 0
                for i in 0..<frames { energy += data[i] * data[i] }
                if c == liveChannel { current = energy }
                if energy > strongest { strongest = energy; candidate = c }
            }
        }
        if strongest > current * 2 { liveChannel = candidate }
        let channel = buffers[liveChannel].mData!.assumingMemoryBound(to: Float.self)
        let start = timestamp.mFlags.contains(.hostTimeValid)
            ? AVAudioTime.seconds(forHostTime: timestamp.mHostTime)
            : PerformanceAudio.hostSeconds - Double(frames) / rate
        let sampleTime = timestamp.mFlags.contains(.sampleTimeValid) ? Int64(timestamp.mSampleTime) : nil
        var maximum: Float = 0
        stream.write(count: frames, start: start, sampleTime: sampleTime) { i in
            maximum = max(maximum, abs(channel[i]))
            return channel[i]
        }
        peak.store(maximum, ordering: .relaxed)
        receivedFrames.wrappingAdd(frames, ordering: .releasing)
    }

    func receive(_ buffer: AVReadOnlyAudioPCMBuffer, time: AVAudioTime) {
        receiving.store(true,ordering:.releasing)
        defer { receiving.store(false,ordering:.releasing) }
        guard buffer.format.commonFormat == .pcmFormatFloat32 else { return }
        receivedFrames.store(receivedFrames.load(ordering:.relaxed) + Int(buffer.frameLength),ordering:.releasing)
        let size = Int(buffer.frameLength), channelCount = Int(buffer.format.channelCount)
        guard size > 0, channelCount > 0 else { return }
        var maximum: Float = 0
        let capturing = recording.load(ordering:.acquiring)
        var offset = count.load(ordering:.relaxed)
        for i in 0..<size {
            var value: Float = 0
            for c in 0..<channelCount {
                if case .float(let channel) = buffer.channelData(c) { value += channel[i * buffer.stride] }
            }
            value /= Float(channelCount); maximum = max(maximum,abs(value))
            if capturing && offset < capacity { samples[offset] = value; offset += 1 }
        }
        if capturing { count.store(offset,ordering:.releasing) }
        peak.store(maximum,ordering:.relaxed)
    }
}
@MainActor final class InputCapture {
    private var engine: AVAudioEngine?
    private(set) var storage: CaptureStorage?
    private(set) var sampleRate: Double = 0
    private var observer: NSObjectProtocol?
    private var configuration: UInt64 = 0
    private var settling: UInt64?
    var interrupted: (() -> Void)?

    func startStreaming(device: UInt32) async throws {
        try enable(device: device, streaming: true)
        let identity = configuration
        settling = identity
        defer { if settling == identity { settling = nil } }
        guard let engine, let storage else { throw NativeError.message("Microphone unavailable.") }
        var previousFrames = storage.receivedFrames.load(ordering: .acquiring)
        var healthyIntervals = 0
        for _ in 0..<12 {
            try await Task.sleep(for: .milliseconds(100))
            guard configuration == identity else { throw CancellationError() }
            guard AudioDevices.boundID(engine.inputNode) == device else { break }
            if !engine.isRunning {
                // Core Audio can stop the input unit while finishing its initial
                // device binding. Restart only this same route, before the upbeat.
                healthyIntervals = 0
                try engine.start()
            } else {
                let frames = storage.receivedFrames.load(ordering: .acquiring)
                healthyIntervals = frames > previousFrames ? healthyIntervals + 1 : 0
                previousFrames = frames
                if healthyIntervals >= 2 {
                    _ = storage.stream?.drain()
                    return
                }
            }
        }
        throw NativeError.message("The selected microphone did not start delivering audio. Check the input in Live following and try again.")
    }
    func enable(device: UInt32, streaming: Bool = false) throws {
        release()
        let engine = AVAudioEngine()
        try AudioDevices.bind(engine.inputNode, device:device)
        let format = engine.inputNode.outputFormat(forBus:0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw NativeError.message("The selected device has no usable input.") }
        let storage = CaptureStorage(rate:format.sampleRate, streaming: streaming)
        if streaming {
            let rate = format.sampleRate
            guard let planar = AVAudioFormat(standardFormatWithSampleRate: rate, channels: format.channelCount) else {
                throw NativeError.message("Could not prepare the live microphone format.")
            }
            // AVAudioNode taps batch at least 100 ms, even with a 256-frame
            // request. A sink receives each hardware render block as it arrives.
            let sink = AVAudioSinkNode { timestamp, frames, data in
                storage.receiveLive(UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: data)),
                                    frames: Int(frames), timestamp: timestamp.pointee, rate: rate)
                return noErr
            }
            engine.attach(sink)
            try engine.connectNode(engine.inputNode, to: sink, format: planar)
        } else {
            try engine.inputNode.installAudioTap(onBus: 0, bufferSize: 1024, format: format) { buffer, time in
                storage.receive(buffer, time: time)
            }
        }
        // No connection from the microphone to the output mixer: no monitoring.
        engine.prepare()
        do {
            try engine.start()
            guard AudioDevices.boundID(engine.inputNode) == device else {
                throw NativeError.message("Input device changed unexpectedly.")
            }
        } catch {
            engine.stop()
            if !streaming { engine.inputNode.removeTap(onBus: 0) }
            throw error
        }
        self.engine = engine; self.storage = storage; sampleRate = format.sampleRate
        let identity = configuration
        observer = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.configuration == identity, self.settling != identity, let engine = self.engine else { return }
                // USB input binding can post this notification immediately after a
                // successful start. Verify the route and tap before pausing playback.
                guard engine.isRunning, AudioDevices.boundID(engine.inputNode) == device,
                      engine.inputNode.outputFormat(forBus: 0).isEqual(format) else {
                    self.interrupted?()
                    return
                }
                let frames = storage.receivedFrames.load(ordering: .acquiring)
                do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
                guard self.configuration == identity else { return }
                if storage.receivedFrames.load(ordering: .acquiring) == frames { self.interrupted?() }
            }
        }
    }
    var ready: Bool { engine?.isRunning == true }
    func start() throws {
        guard ready, let storage else { throw NativeError.message("Enable the input first.") }
        storage.count.store(0,ordering:.releasing)
        storage.recording.store(true,ordering:.releasing)
    }
    func finish() -> (CaptureStorage,Double)? {
        guard let storage else { return nil }
        // Stop before consuming storage; a tap already in flight may finish its final block.
        engine?.stop()
        storage.recording.store(false,ordering:.releasing)
        let result = (storage,sampleRate)
        release(); return result
    }
    func release() {
        configuration &+= 1
        if let observer { NotificationCenter.default.removeObserver(observer) }; observer = nil
        if let engine {
            engine.stop()
            if storage?.stream == nil { engine.inputNode.removeTap(onBus: 0) }
        }
        engine = nil; storage = nil
    }
}
