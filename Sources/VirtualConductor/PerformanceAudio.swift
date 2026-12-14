import AVFoundation
import ConductorCore

/// All frame indices are in the decoded WAV's sample rate. Host seconds use mach time.
struct AudioSegment {
    let position: Double // performance seconds, includes preparation
    let end: Double
    let music: AVAudioPCMBuffer
    let clicks: AVAudioPCMBuffer
}
final class PreparedPerformance {
    let midi: MIDIFile
    let timing: PerformanceTiming
    var practice: PracticeTempo
    var manualTempo: (rate: Double, since: Double)?

    let source: AVAudioPCMBuffer
    let passages: [CompiledCadenza]
    let segments: [AudioSegment]
    var duration: Double { Double(source.frameLength) / source.format.sampleRate }
    var end: Double { timing.performanceTime(scoreSeconds: max(duration, midi.duration)) }
    init(midi: MIDIFile, source: AVAudioPCMBuffer, preparation: Int, passages: [CadenzaPassage], startMeasure: Int? = nil,
         tempoMarks: [PracticeTempoMark] = [], tempoBoundaries: Set<Double>? = nil, deletedTempos: Set<Double> = [],
         speedPercent: Int = 100, patternEdits: ConductingPatternEdits = .init()) throws {
        self.midi = midi; self.source = source
        let timing = try PerformanceTiming(midi: midi, preparatoryMeasures: preparation, startMeasure: startMeasure, patternEdits: patternEdits)
        self.timing = timing
        practice = try PracticeTempo(timing: timing, marks: tempoMarks, boundaries: tempoBoundaries ?? midi.practiceTempoBoundaries(score: nil),
                                     deleted: deletedTempos, speedPercent: speedPercent)
        let compiled = try compileCadenzas(passages, midi: midi, audioDuration: Double(source.frameLength) / source.format.sampleRate)
            .filter { $0.returnQuarter > timing.startQuarter }
        self.passages = compiled
        let end = timing.performanceTime(scoreSeconds: max(Double(source.frameLength) / source.format.sampleRate, midi.duration))
        let starts = [0.0] + compiled.map { timing.performanceTime(scoreSeconds: $0.returnSeconds) }
        let ends = compiled.map { max(timing.prepSeconds, timing.performanceTime(scoreSeconds: $0.startSeconds)) } + [end]
        segments = try zip(starts, ends).enumerated().map { index, bounds in
            let release = index < compiled.count ? Self.cadenzaReleaseEnd(compiled[index], timing: timing) : nil
            return try Self.makeSegment(source: source, timing: timing, position: bounds.0, end: bounds.1, ringOutUntil: release)
        }
    }
    func rebuilding(preparation: Int, passages: [CadenzaPassage], startMeasure: Int,
                    source replacement: AVAudioPCMBuffer? = nil, patternEdits: ConductingPatternEdits? = nil) throws -> PreparedPerformance {
        try PreparedPerformance(midi: midi, source: replacement ?? source, preparation: preparation, passages: passages,
                                startMeasure: startMeasure, tempoMarks: practice.marks, tempoBoundaries: practice.boundaries,
                                deletedTempos: practice.deleted, speedPercent: practice.speedPercent, patternEdits: patternEdits ?? timing.patternEdits)
    }

    func playbackRate(at position: Double, followingRate: Double = 1) -> Double {
        let fixed = practice.isFixed(atQuarter: practice.quarter(at: position))
        return PerformanceAudio.supportedRate(practice.sourceRate(at: position) * (fixed ? 1 : manualTempo?.rate ?? followingRate))
    }

    func nudgeTempo(by bpm: Double, at position: Double, currentRate: Double, time: Double) -> Double {
        let sourceBPM = midi.tempo(atQuarter: practice.quarter(at: position))
        let newRate = PerformanceAudio.supportedRate(currentRate + bpm / sourceBPM)
        manualTempo = (newRate / practice.sourceRate(at: position), time)
        return newRate
    }

    /// A cadenza may be placed in sounding audio: never play arbitrarily far into
    /// the skipped passage when no quiet gap can be found.
    static func cadenzaReleaseEnd(_ passage: CompiledCadenza, timing: PerformanceTiming) -> Double? {
        // Starting inside the cadenza goes straight from preparation to the wait.
        guard passage.startQuarter >= timing.startQuarter else { return nil }
        return timing.performanceTime(scoreSeconds: min(passage.returnSeconds, passage.startSeconds + 3))
    }
    static func load(_ url: URL, requireAccompaniment: Bool = false) throws -> AVAudioPCMBuffer {
        let file = try AVAudioFile(forReading: url)
        guard file.length > 0, file.length < Int64(UInt32.max), let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)) else { throw NativeError.message("The WAV is empty or too long.") }
        try file.read(into: buffer)
        guard let channels = buffer.floatChannelData else { throw NativeError.message("The WAV could not be decoded as PCM.") }
        if requireAccompaniment {
            let audible = (0..<Int(buffer.format.channelCount)).contains { channel in
                UnsafeBufferPointer(start: channels[channel], count: Int(buffer.frameLength)).contains { abs($0) > 1e-7 }
            }
            guard audible else { throw MusicalError("The accompaniment is silent. Check the other parts and their mixer settings in MuseScore.") }
        }
        return buffer
    }
    func playbackSegment(_ index: Int, from position: Double) throws -> AudioSegment {
        let original = segments[index]
        if position == original.position { return original }
        let release = index < passages.count ? Self.cadenzaReleaseEnd(passages[index], timing: timing) : nil
        return try Self.makeSegment(source: source, timing: timing, position: position, end: original.end,
                                    ringOutUntil: release, clicksFrom: original.position)
    }

    static func makeSegment(source: AVAudioPCMBuffer, timing: PerformanceTiming, position: Double, end: Double,
                            ringOutUntil: Double? = nil, clicksFrom: Double? = nil) throws -> AudioSegment {
        let rate = source.format.sampleRate
        // A single rounding function is used for boundaries and source offsets.
        let first = Int64((position * rate).rounded()), last = Int64((end * rate).rounded())
        let count = max(1, last - first)
        let prepFrame = Int64((timing.prepSeconds * rate).rounded())
        let sourceOrigin = prepFrame - Int64((timing.startSeconds * rate).rounded())
        let musicStart = max(Int64((timing.leadSeconds * rate).rounded()), sourceOrigin)
        var musicEnd = last
        if let limit = ringOutUntil, last >= prepFrame {
            // Continue the rendered release into a notated rest. Stop looking at the
            // first 50 ms of quiet, or the next orchestral entrance, whichever is first.
            let limitFrame = min(Int64((limit * rate).rounded()), sourceOrigin + Int64(source.frameLength))
            var quietFrames = 0
            while musicEnd < limitFrame {
                let offset = Int(musicEnd - sourceOrigin)
                let audible = (0..<Int(source.format.channelCount)).contains { abs(source.floatChannelData![$0][offset]) > 0.0001 }
                quietFrames = audible ? 0 : quietFrames + 1
                musicEnd += 1
                if quietFrames >= Int(rate * 0.05) { break }
            }
        }
        let musicCount = max(count, musicEnd - first)
        guard musicCount < Int64(UInt32.max), let music = AVAudioPCMBuffer(pcmFormat: source.format, frameCapacity: UInt32(musicCount)), let clickFormat = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1), let clicks = AVAudioPCMBuffer(pcmFormat: clickFormat, frameCapacity: UInt32(count)) else { throw NativeError.message("Could not prepare audio buffers.") }
        music.frameLength = UInt32(musicCount); clicks.frameLength = UInt32(count)
        for c in 0..<Int(source.format.channelCount) {
            let dest = music.floatChannelData![c]; dest.initialize(repeating: 0, count: Int(musicCount))
            // Sound the preceding measures during preparation. Only the upbeat
            // and any count-in before the score's beginning remain silent.
            let from = max(first, musicStart), to = min(musicEnd, sourceOrigin + Int64(source.frameLength))
            if to > from { dest.advanced(by: Int(from-first)).update(from: source.floatChannelData![c].advanced(by: Int(from-sourceOrigin)), count: Int(to-from)) }
        }
        // Smooth the end of a release even when the safety limit, rather than
        // silence, ended it. The logical cutoff and click buffer stay unchanged.
        if musicEnd > last {
            let fadeFrames = min(Int(rate * 0.01), Int(musicEnd - last))
            for c in 0..<Int(source.format.channelCount) {
                for i in 0..<fadeFrames {
                    music.floatChannelData![c][Int(musicCount) - fadeFrames + i] *= Float(fadeFrames - 1 - i) / Float(max(1, fadeFrames - 1))
                }
            }
        }
        let dest = clicks.floatChannelData![0]; dest.initialize(repeating: 0, count: Int(count))
        let firstAttack = Int(((clicksFrom ?? position) * rate).rounded())
        for click in timing.clicks {
            let attack = Int((click.time * rate).rounded())
            // Continue the original waveform on resume. A fresh cue only
            // sounds clicks whose attacks belong to the new passage.
            guard attack >= firstAttack else { continue }
            let offset = attack - Int(first)
            let firstSample = max(0, -offset)
            let endSample = min(Int(rate * 0.04), Int(last - first) - offset)
            guard firstSample < endSample else { continue }
            let pattern = timing.pattern(atQuarter: click.quarter)
            let secondary = (pattern == .threeTwo && click.beat == 3) || (pattern == .twoThree && click.beat == 2)
                || (pattern == .nine && click.beat.isMultiple(of: 3)) || (pattern == .sixQuarters && click.beat == 3)
            let frequency = click.beat == 0 ? 1000.0 : (secondary ? 875.0 : 750.0)
            for i in firstSample..<endSample {
                let t = Double(i)/rate
                let gain = t < 0.002 ? 0.0001 * pow(600, t/0.002) : 0.06 * pow(0.0001/0.06, min(1,(t-0.002)/0.033))
                dest[offset+i] = Float(sin(2 * .pi * frequency * t) * gain)
            }
        }
        return AudioSegment(position: position, end: end, music: music, clicks: clicks)
    }
    func sounding(_ values: [CompiledCadenza]) -> [CompiledCadenza] {
        let rate = source.format.sampleRate, window = max(1, Int((rate*0.01).rounded()))
        return values.filter { p in
            let start = max(0,Int(ceil(p.startSeconds*rate))), end = min(Int(source.frameLength),Int(ceil(p.returnSeconds*rate)))
            for c in 0..<Int(source.format.channelCount) {
                let data = source.floatChannelData![c]
                for first in stride(from:start,to:end,by:window) {
                    let last = min(end,first+window); var power = 0.0
                    for i in first..<last { power += Double(data[i])*Double(data[i]) }
                    if power/Double(last-first) >= 1e-6 { return true }
                }
            }
            return false
        }
    }
}

/// Control-side playback. Mixed-channel aggregates use a small realtime output
/// adapter; score, UI and transport decisions stay outside the render callback.
@MainActor final class PerformanceAudio {
    private(set) var engine = AVAudioEngine()
    private var music = AVAudioPlayerNode()
    private var clicks = AVAudioPlayerNode()
    private var auxiliary = AVAudioPlayerNode()
    private var performanceMixer = AVAudioMixerNode()
    private var timePitch = AVAudioUnitTimePitch()
    private var clockHost = 0.0
    private var clockPosition = 0.0
    private(set) var playbackRate = 1.0
    private(set) var device: AudioDevice?
    private(set) var audibleOrigin = 0.0
    private(set) var auxiliaryOrigin = 0.0
    var volume: Float = 0.7 { didSet { engine.mainMixerNode.outputVolume = volume } }
    var clicksEnabled = false { didSet { clicks.volume = clicksEnabled ? 1 : 0 } }
    var interrupted: (() -> Void)?
    private var notification: NSObjectProtocol?
    private var format: AVAudioFormat?
    private var configuration: UInt64 = 0
    private var hardwareOutput: HardwareOutput?
    var renderDelay: Double { hardwareOutput?.renderDelay ?? 0 }
    var boundOutputID: AudioDeviceID { hardwareOutput?.unit.deviceID ?? AudioDevices.boundID(engine.outputNode) }
    private var outputLatency: Double { hardwareOutput?.presentationLatency ?? engine.outputNode.presentationLatency }
    nonisolated static var hostSeconds: Double { AVAudioTime.seconds(forHostTime: mach_absolute_time()) }
    func configure(device: AudioDevice, format: AVAudioFormat) throws {
        shutdown()
        var configured = false
        defer { if !configured { shutdown() } }
        engine = AVAudioEngine(); music = AVAudioPlayerNode(); clicks = AVAudioPlayerNode(); auxiliary = AVAudioPlayerNode()
        performanceMixer = AVAudioMixerNode(); timePitch = AVAudioUnitTimePitch()
        if AudioDevices.needsSeparateOutputUnit(device.id) {
            hardwareOutput = try HardwareOutput(device: device)
            try hardwareOutput!.prepare(engine: engine)
        } else {
            try AudioDevices.bind(engine.outputNode, device: device.id)
        }
        engine.attach(music); engine.attach(clicks); engine.attach(auxiliary)
        engine.attach(performanceMixer); engine.attach(timePitch)
        try engine.connectNode(music, to: performanceMixer, format: format)
        try engine.connectNode(clicks, to: performanceMixer, format: AVAudioFormat(standardFormatWithSampleRate: format.sampleRate, channels: 1))
        try engine.connectNode(performanceMixer, to: timePitch, format: format)
        try engine.connectNode(timePitch, to: engine.mainMixerNode, format: format)
        try engine.connectNode(auxiliary, to: engine.mainMixerNode, format: AVAudioFormat(standardFormatWithSampleRate: format.sampleRate, channels: 1))
        self.device = device; self.format = format
        engine.mainMixerNode.outputVolume = volume; clicks.volume = clicksEnabled ? 1 : 0
        engine.prepare(); try engine.start(); try hardwareOutput?.start()
        guard boundOutputID == device.id else { throw NativeError.message("Output binding changed unexpectedly. Select an output again.") }
        let identity = configuration
        notification = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil) { [weak self] _ in Task { @MainActor in guard let self, self.configuration == identity else { return }; self.interrupted?() } }
        configured = true
    }
    var ready: Bool { engine.isRunning && device != nil && (hardwareOutput?.ready ?? (boundOutputID == device?.id)) }
    func play(_ segment: AudioSegment, immediate: Bool) throws {
        guard ready else { throw NativeError.message("Output interrupted. Select an output and supply a fresh cue.") }
        stop()
        hardwareOutput?.hold()
        // A fresh start/resume must not inherit time-stretch buffering from the
        // previous phrase. Adjacent appended buffers still remain continuous.
        var host = Self.hostSeconds + (immediate ? 0 : 0.2)
        let at = hardwareOutput == nil ? AVAudioTime(hostTime: AVAudioTime.hostTime(forSeconds: host)) : nil
        func schedule() throws {
            timePitch.reset()
            music.scheduleBuffer(segment.music, at: nil)
            clicks.scheduleBuffer(segment.clicks, at: nil)
            try music.playAudio(at: at)
            try clicks.playAudio(at: at)
        }
        var primed = 0.0
        do {
            try schedule()
            if immediate, playbackRate == 1, let hardwareOutput {
                if let silence = hardwareOutput.primeSilentStartup(engine: engine, latency: timePitch.latency) {
                    primed = silence
                } else {
                    // An effect or format converter produced sound inside its
                    // advertised latency. Restart to keep the complete attack.
                    music.stop(); clicks.stop()
                    try schedule()
                }
                host = Self.hostSeconds
            }
            hardwareOutput?.resume(at: host)
        } catch {
            stop()
            hardwareOutput?.resume(at: Self.hostSeconds)
            throw error
        }
        // presentationLatency includes downstream output latency; never add device latency again.
        clockHost = host + outputLatency + timePitch.latency - primed
        clockPosition = segment.position
        audibleOrigin = clockHost - segment.position
    }
    func position(host: Double = PerformanceAudio.hostSeconds) -> Double {
        clockPosition + max(0, host - clockHost) * playbackRate
    }
    nonisolated static func supportedRate(_ rate: Double) -> Double { min(32, max(1.0 / 32, rate)) }
    func setRate(_ rate: Double) {
        let now = Self.hostSeconds
        clockPosition = position(host: now); clockHost = max(now, clockHost)
        // The practice pace and the following adjustment multiply. Use the
        // time-pitch unit’s supported range for their combined source rate.
        playbackRate = Self.supportedRate(rate); timePitch.rate = Float(playbackRate)
    }
    /// Appending an already prepared adjacent buffer preserves continuous rendering.
    func append(_ segment: AudioSegment) {
        music.scheduleBuffer(segment.music, at: nil)
        clicks.scheduleBuffer(segment.clicks, at: nil)
    }
    func stop() {
        music.stop(); clicks.stop(); auxiliary.stop()
        hardwareOutput?.resume(at: Self.hostSeconds)
    }
    func shutdown() {
        configuration &+= 1
        if let notification { NotificationCenter.default.removeObserver(notification) }; notification = nil
        hardwareOutput?.stop(); hardwareOutput = nil
        stop(); engine.stop(); device = nil
    }
    func playTake(samples: [Float], sampleRate: Double) throws {
        guard ready, let target = format else { throw NativeError.message("Select an available output before playing the take.") }
        stop()
        // Resample off the audio callback; input/output rates and devices remain independent.
        let count = max(1, Int(Double(samples.count)*target.sampleRate/sampleRate))
        let mono = AVAudioFormat(standardFormatWithSampleRate: target.sampleRate, channels: 1)!
        let buffer = AVAudioPCMBuffer(pcmFormat: mono, frameCapacity: UInt32(count))!; buffer.frameLength = UInt32(count)
        for i in 0..<count {
            let x = Double(i)*sampleRate/target.sampleRate, a = min(samples.count-1,Int(x)), b = min(samples.count-1,a+1)
            buffer.floatChannelData![0][i] = samples[a] + Float(x-Double(a))*(samples[b]-samples[a])
        }
        auxiliary.scheduleBuffer(buffer, at: nil); try auxiliary.playAudio()
        auxiliaryOrigin = Self.hostSeconds + outputLatency
    }
    func testTone() throws {
        let rate = format?.sampleRate ?? 44100
        var samples = [Float](repeating: 0, count: Int(rate * 0.3))
        for i in samples.indices {
            let wave = sin(Double(i) / rate * 2 * Double.pi * 440)
            let envelope = min(1.0, Double(i) / 100) * min(1.0, Double(samples.count-i) / 300)
            samples[i] = Float(wave * 0.05 * envelope)
        }
        try playTake(samples: samples, sampleRate: rate)
    }
}
