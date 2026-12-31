import AVFoundation
import Accelerate
import Foundation

/// "Keep room sound": what is left of a recording without its voices, played
/// under the dub. The Mac's own voice isolation finds the voice, and only the
/// frequencies it fills are turned down, moment by moment. Free, on this Mac.
nonisolated enum DubRoomSound {
    static let rate = 48_000.0

    /// The room of `media`'s sound, as long as that sound: a 48 kHz stereo file.
    @concurrent
    static func make(from media: URL, output: URL) async throws {
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("room-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let original = scratch.appendingPathComponent("original.caf"), voice = scratch.appendingPathComponent("voice.caf")
        let room = scratch.appendingPathComponent("room.caf")
        try await FFmpeg.run(["-y", "-i", media.path, "-map", "0:a:0", "-vn", "-ac", "2", "-ar", "48000", "-af", "aresample=async=1:first_pts=0",
                              "-c:a", "pcm_f32le", original.path],
                             timeout: 600, capture: .boundedStderrTail(), purpose: "room sound source")
        try isolateVoice(original, to: voice)
        try removeVoice(voice, from: original, to: room)
        let steady = scratch.appendingPathComponent("steady.caf")
        try holdDownBursts(in: room, to: steady)
        // Beside its place first: whoever plays it sees all of it or none.
        try Task.checkCancellation()
        let staged = output.deletingLastPathComponent().appendingPathComponent(UUID().uuidString + ".caf")
        defer { try? FileManager.default.removeItem(at: staged) }
        try FileManager.default.copyItem(at: steady, to: staged)
        guard rename(staged.path, output.path) == 0 else { throw ScriptError.invalid("The room sound could not be saved.") }
    }

    /// The same for a file that is played again and again, kept until the file changes.
    @concurrent
    static func kept(for media: URL, directory: URL = DubSynthesizer.cacheDirectory) async throws -> URL {
        let facts = try FileManager.default.attributesOfItem(atPath: media.path)
        let stamp = (facts[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let name = "room-" + DubTake.digest([media.path, "\((facts[.size] as? NSNumber)?.int64Value ?? 0)", "\(stamp)", "2"]) + ".caf"
        let output = directory.appendingPathComponent(name)
        if DubTakeStore.hasAudio(output) { return output }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try await make(from: media, output: output)
        return output
    }

    // MARK: The voice

    private static func isolateVoice(_ input: URL, to output: URL) throws {
        let file = try AVAudioFile(forReading: input), format = file.processingFormat
        let engine = AVAudioEngine(), player = AVAudioPlayerNode()
        let isolation = AVAudioUnitEffect(audioComponentDescription: AudioComponentDescription(
            componentType: kAudioUnitType_Effect, componentSubType: kAudioUnitSubType_AUSoundIsolation,
            componentManufacturer: kAudioUnitManufacturer_Apple, componentFlags: 0, componentFlagsMask: 0))
        let block: AVAudioFrameCount = 4096
        try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: block)
        engine.attach(player)
        engine.attach(isolation)
        engine.connect(player, to: isolation, format: format)
        engine.connect(isolation, to: engine.mainMixerNode, format: format)
        AudioUnitSetParameter(isolation.audioUnit, AudioUnitParameterID(kAUSoundIsolationParam_WetDryMixPercent), kAudioUnitScope_Global, 0, 100, 0)
        // The isolation lets the first moments of speech through: it hears
        // the beginning twice, and only the second time is kept.
        let leadIn = AVAudioFrameCount(min(AVAudioFramePosition(rate * 2), file.length))
        guard let lead = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: max(1, leadIn)) else {
            throw ScriptError.invalid("The room sound could not be made.")
        }
        try file.read(into: lead, frameCount: leadIn)
        file.framePosition = 0
        try engine.start()
        defer { engine.stop() }
        player.scheduleBuffer(lead)
        player.scheduleFile(file, at: nil)
        player.play()
        guard let buffer = AVAudioPCMBuffer(pcmFormat: engine.manualRenderingFormat, frameCapacity: block) else {
            throw ScriptError.invalid("The room sound could not be made.")
        }
        let written = try AVAudioFile(forWriting: output, settings: format.settings)
        // What comes out is late by the isolation's own delay: rendered on
        // for that long, and measured afterwards (`delay`).
        let total = AVAudioFramePosition(leadIn) + file.length + AVAudioFramePosition(longestDelay)
        var skipping = leadIn
        while engine.manualRenderingSampleTime < total {
            try Task.checkCancellation()
            let left = min(skipping > 0 ? skipping : block, block, AVAudioFrameCount(clamping: total - engine.manualRenderingSampleTime))
            guard try engine.renderOffline(left, to: buffer) == .success else {
                throw ScriptError.invalid("The room sound could not be made.")
            }
            if skipping > 0 { skipping -= min(skipping, buffer.frameLength) } else { try written.write(from: buffer) }
        }
    }

    static let longestDelay = 8192

    /// How many samples later `voice` says what `original` says: where the
    /// loudest three seconds of the voice fit the recording best. Without a
    /// voice there is nothing to line up, nor to remove.
    static func delay(of voice: AVAudioFile, in original: AVAudioFile) throws -> Int {
        let length = Int(min(AVAudioFramePosition(rate * 3), original.length))
        guard length > longestDelay else { return 0 }
        var loudest = (start: AVAudioFramePosition(0), channel: 0, level: Float(0))
        let end = original.length - AVAudioFramePosition(length)
        for start in stride(from: AVAudioFramePosition(0), through: end, by: length) + [end] {
            voice.framePosition = start
            for (channel, sound) in try read(voice, AVAudioFrameCount(length)).enumerated() {
                let level = vDSP.meanSquare(sound)
                if level > loudest.level { loudest = (start, channel, level) }
            }
        }
        guard loudest.level > 1e-9 else { return 0 }
        original.framePosition = loudest.start
        voice.framePosition = loudest.start
        let sound = try read(original, AVAudioFrameCount(length))[loudest.channel]
        let speech = try read(voice, AVAudioFrameCount(length + longestDelay))[loudest.channel]
        var fits = [Float](repeating: 0, count: longestDelay)
        vDSP_conv(speech, 1, sound, 1, &fits, 1, vDSP_Length(longestDelay), vDSP_Length(length))
        return fits.indices.max { abs(fits[$0]) < abs(fits[$1]) } ?? 0
    }

    // MARK: The room

    /// Block by block, so a long timeline is never in memory whole.
    static func removeVoice(_ voice: URL, from original: URL, to output: URL) throws {
        let source = try AVAudioFile(forReading: original), spoken = try AVAudioFile(forReading: voice)
        let format = source.processingFormat, channels = Int(format.channelCount)
        let result = try AVAudioFile(forWriting: output, settings: format.settings)
        // As loud as the whole recording: in a noisy one the voice's own
        // level leaves speech behind.
        let level = try loudness(source), voiceLevel = try loudness(spoken)
        let late = try delay(of: spoken, in: source)
        source.framePosition = 0
        spoken.framePosition = AVAudioFramePosition(late)
        // Never far above it: with hardly any speech, the faint traces the
        // isolation leaves would take the room away.
        let gain = voiceLevel > 1e-6 ? min(2, level / voiceLevel) : 0
        let filters = (0..<channels).map { _ in VoiceFilter(gain: gain) }
        var written: AVAudioFramePosition = 0
        while written < source.length {
            try Task.checkCancellation()
            let count = AVAudioFrameCount(VoiceFilter.hop * 256)
            let sound = try read(source, count), speech = try read(spoken, count)
            var made = zip(filters.indices, filters).map { index, filter in filter.process(sound[index], voice: speech[index]) }
            // The filter is late: its first samples are before the start.
            let skipped = written == 0 && filters[0].isAtStart ? min(made[0].count, VoiceFilter.size - VoiceFilter.hop) : 0
            filters.forEach { $0.isAtStart = false }
            made = made.map { Array($0.dropFirst(skipped).prefix(Int(source.length - written))) }
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(made[0].count)),
                  let data = buffer.floatChannelData else { throw ScriptError.invalid("The room sound could not be made.") }
            buffer.frameLength = AVAudioFrameCount(made[0].count)
            for (index, samples) in made.enumerated() { samples.withUnsafeBufferPointer { data[index].update(from: $0.baseAddress!, count: samples.count) } }
            try result.write(from: buffer)
            written += AVAudioFramePosition(made[0].count)
        }
    }

    // MARK: Bursts

    static let burstFrame = 960

    /// How much each moment is turned down so none is far above the room: a
    /// laugh, a breath or a word the isolation missed would be the first
    /// speaker's ghost under the dub.
    static func burstGains(_ levels: [Float]) -> [Float] {
        let usual = levels.sorted()[safe: levels.count * 3 / 4] ?? 0
        let most = max(usual * 3.16, 1e-4)
        let gains = levels.map { $0 > most ? most / $0 : 1 }
        // Down before it starts and up after it ends.
        return gains.indices.map { index in gains[max(0, index - 2)...min(gains.count - 1, index + 2)].min() ?? 1 }
    }

    static func holdDownBursts(in room: URL, to output: URL) throws {
        let file = try AVAudioFile(forReading: room), format = file.processingFormat
        var levels: [Float] = []
        while file.framePosition < file.length {
            try Task.checkCancellation()
            let sound = try read(file, AVAudioFrameCount(burstFrame))
            levels.append(sound.map { vDSP.rootMeanSquare($0) }.max() ?? 0)
        }
        let gains = burstGains(levels), result = try AVAudioFile(forWriting: output, settings: format.settings)
        file.framePosition = 0
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(burstFrame)) else {
            throw ScriptError.invalid("The room sound could not be made.")
        }
        for index in gains.indices {
            try file.read(into: buffer, frameCount: AVAudioFrameCount(burstFrame))
            guard let data = buffer.floatChannelData else { break }
            // From this moment's to the next one's without a step.
            let from = gains[index], to = gains[min(index + 1, gains.count - 1)]
            if from < 1 || to < 1 {
                for channel in 0..<Int(format.channelCount) {
                    for frame in 0..<Int(buffer.frameLength) {
                        data[channel][frame] *= from + (to - from) * Float(frame) / Float(burstFrame)
                    }
                }
            }
            try result.write(from: buffer)
        }
    }

    /// `count` frames of each channel, silence past the end.
    private static func read(_ file: AVAudioFile, _ count: AVAudioFrameCount) throws -> [[Float]] {
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: count) else {
            throw ScriptError.invalid("The room sound could not be made.")
        }
        if file.framePosition < file.length { try file.read(into: buffer, frameCount: count) }
        guard let data = buffer.floatChannelData else { throw ScriptError.invalid("The room sound could not be made.") }
        return (0..<Int(file.processingFormat.channelCount)).map {
            Array(UnsafeBufferPointer(start: data[$0], count: Int(buffer.frameLength)))
                + [Float](repeating: 0, count: Int(count - buffer.frameLength))
        }
    }

    private static func loudness(_ file: AVAudioFile) throws -> Float {
        var sum = 0.0, blocks = 0.0
        while file.framePosition < file.length {
            for channel in try read(file, 1 << 16) { sum += Double(vDSP.meanSquare(channel)); blocks += 1 }
        }
        return blocks > 0 ? Float((sum / blocks).squareRoot()) : 0
    }
}

/// One channel's voice turned down where it is heard, window by window.
nonisolated final class VoiceFilter {
    static let size = 2048, hop = 512
    var isAtStart = true
    private let gain: Float
    private let fft: vDSP.FFT<DSPSplitComplex>
    private let window: [Float]
    private var sound: [Float], voice: [Float], sum: [Float]

    init(gain: Float) {
        self.gain = gain
        fft = vDSP.FFT(log2n: 11, radix: .radix2, ofType: DSPSplitComplex.self)!
        window = (0..<Self.size).map { Float(0.5 - 0.5 * cos(2 * .pi * Double($0) / Double(Self.size))) }
        sound = [Float](repeating: 0, count: Self.size)
        voice = sound
        sum = sound
    }

    /// As many samples as given (whole hops), `size - hop` samples late.
    func process(_ samples: [Float], voice speech: [Float]) -> [Float] {
        var output: [Float] = []
        output.reserveCapacity(samples.count)
        for start in stride(from: 0, to: samples.count, by: Self.hop) {
            sound = Array(sound.dropFirst(Self.hop)) + samples[start..<start + Self.hop]
            voice = Array(voice.dropFirst(Self.hop)) + speech[start..<start + Self.hop]
            // Squared Hann windows at a quarter's step add up to 1.5.
            sum = vDSP.add(sum, vDSP.multiply(1 / 1.5, frame()))
            output += sum.prefix(Self.hop)
            sum = Array(sum.dropFirst(Self.hop)) + [Float](repeating: 0, count: Self.hop)
        }
        return output
    }

    private func frame() -> [Float] {
        let half = Self.size / 2
        var real = [Float](repeating: 0, count: half), imaginary = real, voiceReal = real, voiceImaginary = real
        var result = [Float](repeating: 0, count: Self.size)
        let windowed = vDSP.multiply(window, sound), spoken = vDSP.multiply(window, voice)
        real.withUnsafeMutableBufferPointer { r in imaginary.withUnsafeMutableBufferPointer { i in
            voiceReal.withUnsafeMutableBufferPointer { vr in voiceImaginary.withUnsafeMutableBufferPointer { vi in
                var picture = DSPSplitComplex(realp: r.baseAddress!, imagp: i.baseAddress!)
                var speech = DSPSplitComplex(realp: vr.baseAddress!, imagp: vi.baseAddress!)
                windowed.withUnsafeBytes { vDSP_ctoz($0.bindMemory(to: DSPComplex.self).baseAddress!, 2, &picture, 1, vDSP_Length(half)) }
                spoken.withUnsafeBytes { vDSP_ctoz($0.bindMemory(to: DSPComplex.self).baseAddress!, 2, &speech, 1, vDSP_Length(half)) }
                fft.forward(input: picture, output: &picture)
                fft.forward(input: speech, output: &speech)
                func kept(_ all: Float, _ voice: Float) -> Float { max(0, 1 - 1.5 * gain * voice / max(all, 1e-9)) }
                // The first bin holds two real ones: the lowest and the highest.
                r[0] *= kept(abs(r[0]), abs(vr[0]))
                i[0] *= kept(abs(i[0]), abs(vi[0]))
                for bin in 1..<half {
                    let keep = kept(hypot(r[bin], i[bin]), hypot(vr[bin], vi[bin]))
                    r[bin] *= keep
                    i[bin] *= keep
                }
                fft.inverse(input: picture, output: &picture)
                result.withUnsafeMutableBytes { vDSP_ztoc(&picture, 1, $0.bindMemory(to: DSPComplex.self).baseAddress!, 2, vDSP_Length(half)) }
            } }
        } }
        // Forward and back doubles, and scales by the size.
        return vDSP.multiply(1 / Float(2 * Self.size), vDSP.multiply(window, result))
    }
}
