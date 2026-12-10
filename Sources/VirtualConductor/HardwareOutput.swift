import AVFoundation
import CoreAudio
import Synchronization

/// Player sample clocks change with time stretching. Gate the hardware render
/// instead, so a future start keeps its wall-clock delay at every playback rate.
final class OutputRenderStart: Sendable {
    let failed = Atomic<Bool>(false)
    let host = Atomic<UInt64>(0)
    let deferredFrames = Atomic<Int>(0)
    let rendering = Atomic<Bool>(false)
}

/// Drives the existing playback graph through a HAL output unit, bypassing
/// AVAudioEngine's mixed-channel aggregate format-discovery loop. This never
/// changes system defaults, aggregate membership, or device sample rates.
@MainActor final class HardwareOutput {
    let unit: AUAudioUnit
    let format: AVAudioFormat
    private let renderStart = OutputRenderStart()
    private var silence: AVAudioPCMBuffer?
    private var startupBuffer: AVAudioPCMBuffer?
    private let deviceID: AudioDeviceID
    private let subdevices: [AudioObjectID]

    init(device: AudioDevice) throws {
        deviceID = device.id
        let rate = AudioDevices.nominalSampleRate(device.id)
        guard rate.isFinite, (8000...384000).contains(rate),
              let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2) else {
            throw NativeError.message("The selected output has no usable audio format.")
        }
        self.format = format
        subdevices = AudioDevices.objectIDs(device.id, selector: kAudioAggregateDevicePropertyActiveSubDeviceList)
        unit = try AUAudioUnit(componentDescription: AudioComponentDescription(componentType: kAudioUnitType_Output,
            componentSubType: kAudioUnitSubType_HALOutput, componentManufacturer: kAudioUnitManufacturer_Apple,
            componentFlags: 0, componentFlagsMask: 0))
        try unit.setDeviceID(device.id)
        try unit.inputBusses[0].setFormat(format)
        unit.maximumFramesToRender = 4096
    }

    func prepare(engine: AVAudioEngine) throws {
        try engine.enableManualRenderingMode(.realtime, format: format, maximumFrameCount: unit.maximumFramesToRender)
        let render = engine.manualRenderingBlock, start = renderStart
        startupBuffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 512)
        let silence = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: unit.maximumFramesToRender)!
        silence.frameLength = silence.frameCapacity
        for channel in 0..<Int(format.channelCount) {
            silence.floatChannelData![channel].initialize(repeating: 0, count: Int(silence.frameLength))
        }
        self.silence = silence
        let silentBuffers = UnsafeMutableAudioBufferListPointer(silence.mutableAudioBufferList)
        unit.outputProvider = { _, timestamp, frames, _, buffers in
            func clear() {
                let output = UnsafeMutableAudioBufferListPointer(buffers)
                for i in output.indices {
                    let bytes = Int(frames) * MemoryLayout<Float>.size
                    if output[i].mData == nil { output[i].mData = silentBuffers[i].mData }
                    if let data = output[i].mData { memset(data, 0, bytes) }
                    output[i].mDataByteSize = UInt32(bytes)
                }
            }
            guard timestamp.pointee.mHostTime >= start.host.load(ordering: .acquiring) else {
                clear(); return noErr
            }
            guard !start.rendering.exchange(true, ordering: .acquiring) else { clear(); return noErr }
            defer { start.rendering.store(false, ordering: .releasing) }
            guard timestamp.pointee.mHostTime >= start.host.load(ordering: .acquiring) else {
                clear(); return noErr
            }
            var error: OSStatus = 0
            let result = render(frames, buffers, &error)
            if result != .success {
                clear()
                if result == .cannotDoInCurrentContext { start.deferredFrames.wrappingAdd(Int(frames), ordering: .relaxed) }
                if result == .error { start.failed.store(true, ordering: .releasing) }
            }
            return noErr
        }
        try unit.allocateRenderResources()
    }

    func start() throws { try unit.startHardware() }
    func hold() { renderStart.host.store(UInt64.max, ordering: .releasing) }
    /// The hardware is held while the players are scheduled. Render only the
    /// processor's initial silence now so a confirmed cue needn't wait for
    /// those same silent frames to play at the device's real-time rate.
    /// A nil result requests a fresh normal start to preserve every sample.
    func primeSilentStartup(engine: AVAudioEngine, latency: Double) -> Double? {
        guard let buffer = startupBuffer else { return 0 }
        // A callback may already be finishing a render when hold() closes
        // the gate. Only the control thread waits, and only for a short cue.
        let deadline = ContinuousClock.now + .milliseconds(3)
        while renderStart.rendering.exchange(true, ordering: .acquiring) {
            guard ContinuousClock.now < deadline else { return 0 }
            Thread.sleep(forTimeInterval: 0.0002)
        }
        defer { renderStart.rendering.store(false, ordering: .releasing) }
        return Self.primeSilentStartup(engine: engine, buffer: buffer, latency: latency)
    }

    static func primeSilentStartup(engine: AVAudioEngine, buffer: AVAudioPCMBuffer, latency: Double) -> Double? {
        // Leave one small block of headroom for the sample-rate converter.
        let rate = buffer.format.sampleRate
        guard latency.isFinite, latency > 0, latency < 0.25 else { return 0 }
        let frames = max(0, Int(latency * rate) - Int(buffer.frameCapacity))
        var rendered = 0
        let render = engine.manualRenderingBlock
        while rendered < frames {
            let count = min(frames - rendered, Int(buffer.frameCapacity))
            buffer.frameLength = AVAudioFrameCount(count)
            var error: OSStatus = 0
            guard render(buffer.frameLength, buffer.mutableAudioBufferList, &error) == .success else { return nil }
            for channel in 0..<Int(buffer.format.channelCount) {
                let samples = UnsafeBufferPointer(start: buffer.floatChannelData![channel], count: count)
                if samples.contains(where: { $0 != 0 }) { return nil }
            }
            rendered += count
        }
        return Double(rendered) / rate
    }

    func resume(at host: Double) { renderStart.host.store(AVAudioTime.hostTime(forSeconds: host), ordering: .releasing) }
    func stop() {
        unit.stopHardware(); unit.outputProvider = nil
        if unit.renderResourcesAllocated { unit.deallocateRenderResources() }
        silence = nil
    }
    var ready: Bool {
        unit.isRunning && unit.deviceID == deviceID && !renderStart.failed.load(ordering: .acquiring) &&
        AudioDevices.nominalSampleRate(deviceID) == format.sampleRate &&
        AudioDevices.objectIDs(deviceID, selector: kAudioAggregateDevicePropertyActiveSubDeviceList) == subdevices
    }
    var presentationLatency: Double { AudioDevices.outputPresentationLatency(deviceID, sampleRate: format.sampleRate) }
    var renderDelay: Double { Double(renderStart.deferredFrames.load(ordering: .relaxed)) / format.sampleRate }
}
