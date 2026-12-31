import AVFoundation
import Foundation

/// The dub over the rough cut, without rendering: the rough cut's picture and
/// sound, and the voices on tracks of their own. Which of the two is heard is
/// the item's mix, so switching does not load anything again.
nonisolated enum NanoDubSound {
    struct Tracks: Sendable {
        var original: [CMPersistentTrackID] = []
        var dub: [CMPersistentTrackID] = []
        /// The picture's room: heard with the dub.
        var room: [CMPersistentTrackID] = []
    }

    /// Which track each line goes on: people who talk at once need one each.
    static func tracks(_ lines: [DubLine]) -> [Int] {
        var ends: [Double] = []
        return lines.map { line in
            let end = line.start + line.duration
            if let free = ends.firstIndex(where: { $0 <= line.start + 1e-6 }) { ends[free] = end; return free }
            ends.append(end)
            return ends.count - 1
        }
    }

    /// `picture` nil plays the voices alone. `pieces`: how fast each part of
    /// it all plays, in the seconds of the picture and the lines.
    @concurrent
    static func item(picture: URL?, lines: [DubLine], keepsRoom: Bool = false, pieces: [ReelSpeed.Piece] = [],
                     directory: URL = DubSynthesizer.cacheDirectory) async throws -> sending (item: AVPlayerItem, tracks: Tracks) {
        let composition = AVMutableComposition()
        var tracks = Tracks()
        if let picture {
            let asset = AVURLAsset(url: picture)
            let whole = CMTimeRange(start: .zero, duration: try await asset.load(.duration))
            for type in [AVMediaType.video, .audio] {
                guard let source = try await asset.loadTracks(withMediaType: type).first else {
                    guard type == .audio else { throw ScriptError.invalid("The rough cut has no picture.") }
                    continue
                }
                guard let track = composition.addMutableTrack(withMediaType: type, preferredTrackID: kCMPersistentTrackID_Invalid) else { continue }
                let range = try await source.load(.timeRange).intersection(whole)
                try track.insertTimeRange(range, of: source, at: range.start)
                if type == .video { track.preferredTransform = try await source.load(.preferredTransform) }
                else { tracks.original.append(track.trackID) }
            }
        }
        if keepsRoom, let picture, !tracks.original.isEmpty {
            do {
                let asset = AVURLAsset(url: try await DubRoomSound.kept(for: picture, directory: directory))
                if let source = try await asset.loadTracks(withMediaType: .audio).first,
                   let track = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) {
                    try track.insertTimeRange(try await source.load(.timeRange), of: source, at: .zero)
                    tracks.room.append(track.trackID)
                }
            } catch {
                try Task.checkCancellation()
                // The voices are worth hearing without it.
                ErrorLog.record("Dub", "The room sound could not be played: \(error.localizedDescription)")
            }
        }
        let lines = lines.sorted { $0.start < $1.start }
        var voices: [AVMutableCompositionTrack] = []
        for (line, place) in zip(lines, Self.tracks(lines)) {
            try Task.checkCancellation()
            guard let name = line.audio, name == URL(fileURLWithPath: name).lastPathComponent else { continue }
            let asset = AVURLAsset(url: directory.appendingPathComponent(name))
            guard let source = try await asset.loadTracks(withMediaType: .audio).first else { continue }
            while voices.count <= place {
                guard let track = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else {
                    throw ScriptError.invalid("The voices could not be played.")
                }
                voices.append(track)
                tracks.dub.append(track.trackID)
            }
            // An empty track has no valid end to compare with.
            let track = voices[place], end = track.segments.isEmpty ? .zero : track.timeRange.end
            let start = max(CMTime(seconds: line.start, preferredTimescale: 48000), end)
            let duration = try await asset.load(.duration)
            // An insert at a time past the track's end leaves the gap empty.
            try track.insertTimeRange(CMTimeRange(start: .zero, duration: duration), of: source, at: start)
            if line.stretch > 1 {
                track.scaleTimeRange(CMTimeRange(start: start, duration: duration),
                                     toDuration: CMTime(seconds: duration.seconds / line.stretch, preferredTimescale: 48000))
            }
        }
        try Task.checkCancellation()
        // Last first: what comes before keeps its times.
        let whole = CMTimeRange(start: .zero, duration: composition.duration)
        for piece in pieces.reversed() where piece.speed > 1.001 {
            let range = CMTimeRange(start: CMTime(seconds: piece.start, preferredTimescale: 48000),
                                    end: CMTime(seconds: piece.end, preferredTimescale: 48000)).intersection(whole)
            guard range.duration > .zero else { continue }
            composition.scaleTimeRange(range, toDuration: CMTime(seconds: range.duration.seconds / piece.speed, preferredTimescale: 48000))
        }
        let item = AVPlayerItem(asset: composition)
        // Over a long scaled stretch the time domain one wanders 0.3 s from the picture.
        item.audioTimePitchAlgorithm = pieces.isEmpty ? .timeDomain : .spectral
        return (item, tracks)
    }

    static func mix(_ tracks: Tracks, hearsDub: Bool) -> AVAudioMix {
        let mix = AVMutableAudioMix()
        mix.inputParameters = (tracks.original.map { ($0, Float(hearsDub ? 0 : 1)) } + (tracks.dub + tracks.room).map { ($0, Float(hearsDub ? 1 : 0)) }).map { id, volume in
            let parameters = AVMutableAudioMixInputParameters()
            parameters.trackID = id
            parameters.setVolume(volume, at: .zero)
            return parameters
        }
        return mix
    }
}
