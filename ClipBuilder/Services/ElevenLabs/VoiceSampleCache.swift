import CryptoKit
import Foundation

/// ElevenLabs' own recordings of its voices: free to hear, unlike a phrase
/// said for the first time.
nonisolated enum VoiceSampleCache {
    /// The free sample of a voice, by its picker identifier; nil for a Mac
    /// voice or one without a sample.
    static func sample(of identifier: String, in voices: [ElevenLabsVoice]) -> URL? {
        guard let id = ElevenLabsVoices.voiceID(identifier),
              let url = voices.first(where: { $0.voiceID == id })?.previewURL.flatMap(URL.init(string:)),
              url.scheme == "https" else { return nil }
        return url
    }

    /// Kept in the caches folder by its link, so a replay does not download
    /// it again.
    @concurrent
    static func download(_ url: URL) async throws -> URL {
        let folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ElevenLabsVoiceSamples", isDirectory: true)
        let name = SHA256.hash(data: Data(url.absoluteString.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
        let named = folder.appendingPathComponent("\(name).\(url.pathExtension.isEmpty ? "mp3" : url.pathExtension)")
        if FileManager.default.fileExists(atPath: named.path) { return named }
        let (file, response) = try await URLSession.shared.download(from: url)
        guard let status = (response as? HTTPURLResponse)?.statusCode, status == 200 else {
            try? FileManager.default.removeItem(at: file)
            throw URLError(.badServerResponse)
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? FileManager.default.removeItem(at: named)
        try FileManager.default.moveItem(at: file, to: named)
        return named
    }
}
