import Accelerate
import Foundation

/// Faster sound at the same pitch, along changing speeds. FFmpeg's `atempo`
/// starts counting again at every change and ended 0.2 s early after ten of
/// them; AVFoundation clicks where one speed meets the next. Here every slice
/// is placed from the reel's own clock, so an error never adds up, and slices
/// fade into each other, so nothing is cut.
nonisolated enum ReelSpeedSound {
    static let rate = 48000
    /// A slice of what is heard, and how far around its place the best match is looked for.
    static let slice = 720, reach = 480

    /// `input` is interleaved stereo at `rate`; so is the result.
    static func stretched(_ input: [Int16], pieces: [ReelSpeed.Piece]) throws -> [Int16] {
        let frames = input.count / 2
        let length = Int((ReelSpeed.seconds(pieces) * Double(rate)).rounded())
        guard frames > 0, length > 0 else { return [] }
        // Both channels move together, matched on their sum. Quiet around it saves asking for the ends.
        let pad = reach + slice * 2
        var mono = [Float](repeating: 0, count: frames + pad * 2 + slice)
        for index in 0..<frames { mono[pad + index] = Float(input[index * 2]) + Float(input[index * 2 + 1]) }
        var output = [Int16](repeating: 0, count: length * 2)
        var matches = [Float](repeating: 0, count: reach * 2 + 1)
        var from = 0
        func sample(_ frame: Int, _ channel: Int) -> Float { frame >= 0 && frame < frames ? Float(input[frame * 2 + channel]) : 0 }
        for start in stride(from: 0, to: length, by: slice) {
            if start.isMultiple(of: rate) { try Task.checkCancellation() }
            let place = min(frames, Int((ReelSpeed.unmap(Double(start) / Double(rate), pieces) * Double(rate)).rounded()))
            let going = from + slice
            let to = start == 0 ? 0 : best(near: place, like: min(frames, going), mono: mono, pad: pad, matches: &matches)
            for offset in 0..<min(slice, length - start) {
                let share = start == 0 ? 1 : Float(offset) / Float(slice)
                for channel in 0..<2 {
                    let value = sample(going + offset, channel) * (1 - share) + sample(to + offset, channel) * share
                    output[(start + offset) * 2 + channel] = Int16(max(-32768, min(32767, value.rounded())))
                }
            }
            from = to
        }
        return output
    }

    /// The slice near `place` that sounds most like what would come next at `like`.
    private static func best(near place: Int, like: Int, mono: [Float], pad: Int, matches: inout [Float]) -> Int {
        // Already where it belongs: played on untouched, as at normal speed.
        if abs(like - place) <= 1 { return like }
        let first = place - reach
        return mono.withUnsafeBufferPointer { samples in
            func at(_ frame: Int) -> UnsafePointer<Float> { samples.baseAddress! + max(0, min(samples.count - slice, frame + pad)) }
            // The range asked for is inside: `place` is at most the last frame, and the quiet after it is longer than `reach`.
            vDSP_conv(at(first), 1, at(like), 1, &matches, 1, vDSP_Length(matches.count), vDSP_Length(slice))
            var energy: Float = 0
            vDSP_svesq(at(first), 1, &energy, vDSP_Length(slice))
            var result = place, highest = -Float.infinity
            for index in matches.indices {
                // A match half the reach away has to be clearly better than one in place.
                let away = Float(abs(index - reach)) / Float(reach)
                let score = matches[index] / max(1, energy).squareRoot() - away * 1e-3
                if score > highest { highest = score; result = first + index }
                let leaving = at(first + index).pointee, coming = at(first + index)[slice]
                energy = max(0, energy + coming * coming - leaving * leaving)
            }
            return result
        }
    }
}
