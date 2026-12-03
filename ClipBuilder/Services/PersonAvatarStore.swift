import AppKit
import CryptoKit
import Foundation

/// Person avatars on disk, so a face shows for a file that is not on this
/// Mac and travels to teammates through Asset Sync (the `avatars` kind).
///
/// Layout: `assets/avatars/<profile folder>/<person key>.jpg`. The profile
/// folder is the team profile's id when the profile is shared, so every
/// teammate reads the same folder; people keys are only unique per profile.
///
/// Each Mac crops a slightly different picture of the same person, so a file
/// is rewritten only when its source changed here: the source's signature is
/// kept in an extended attribute, which a downloaded file does not have.
nonisolated enum PersonAvatarStore {
    static let signatureAttribute = "com.mokotti-solutions.clipbuilder.avatar-source"
    /// Posted on the main queue after a Refresh brought avatars down.
    static let arrived = Notification.Name("PersonAvatarStore.arrived")
    static let maxDimension = 256

    static var directory: URL {
        ProfileStore.profilesDirectory.appendingPathComponent("assets/avatars", isDirectory: true)
    }

    /// The profile's folder under `avatars`: shared by a team, safe as a path part.
    /// A profile with no id is named by a readable slug plus a hash of its
    /// exact name, so "Fight Club" and "Fight-Club" never share faces.
    static func folder(profileID: UUID?, name: String) -> String {
        if let profileID { return profileID.uuidString.lowercased() }
        let exact = name.precomposedStringWithCanonicalMapping
        let slug = String(exact.lowercased().map { $0.isLetter || $0.isNumber ? $0 : "-" })
            .split(separator: "-").joined(separator: "-")
        let hash = SHA256.hash(data: Data(exact.utf8)).prefix(4).map { String(format: "%02x", $0) }.joined()
        return "local-" + (slug.isEmpty ? "profile" : slug) + "-" + hash
    }

    /// Nil for a key that cannot be one file name (people keys are letters,
    /// digits and dashes, so this is a guard, not a path taken).
    static func fileName(key: String) -> String? {
        // One spelling on every Mac and in Drive, whatever form the key arrived in.
        let key = key.precomposedStringWithCanonicalMapping
        guard !key.isEmpty, !key.hasPrefix("."), !key.contains("/"), !key.contains("\\"), !key.contains("\0") else { return nil }
        return key + ".jpg"
    }

    static func url(folder: String, key: String, directory: URL = directory) -> URL? {
        fileName(key: key).map { directory.appendingPathComponent(folder, isDirectory: true).appendingPathComponent($0) }
    }

    /// What the avatar is cropped from, as far as this Mac chose it.
    static func signature(avatarVideoID: Int64?, avatarTime: Double?, avatarBoxJSON: String?) -> String {
        guard let avatarVideoID, let avatarTime else { return "auto" }
        return "picked|\(avatarVideoID)|\(avatarTime)|\(avatarBoxJSON ?? "")"
    }

    enum Choice: Equatable { case disk, generate }

    /// Whether the saved picture stands or a new one is cropped.
    /// - stored: the saved file's signature; nil for a file that came from a teammate.
    /// - changedThisSession: the person was merged or reassigned since launch.
    static func choice(onDisk: Bool, stored: String?, signature: String, changedThisSession: Bool) -> Choice {
        guard onDisk else { return .generate }
        if changedThisSession { return .generate }
        // A teammate's picture stands until this Mac's user picks a frame.
        guard let stored else { return signature == "auto" ? .disk : .generate }
        return stored == signature ? .disk : .generate
    }

    struct Saved: Sendable {
        var data: Data
        var signature: String?
    }

    /// Off the main actor: a file read.
    @concurrent static func read(_ url: URL) async -> Saved? {
        guard let data = try? Data(contentsOf: url), !data.isEmpty else { return nil }
        return Saved(data: data, signature: storedSignature(url))
    }

    static func storedSignature(_ url: URL) -> String? {
        let size = getxattr(url.path, signatureAttribute, nil, 0, 0, 0)
        guard size > 0 else { return nil }
        var bytes = [UInt8](repeating: 0, count: size)
        guard getxattr(url.path, signatureAttribute, &bytes, size, 0, 0) == size else { return nil }
        return String(decoding: bytes, as: UTF8.self)
    }

    /// Scales, encodes and writes off the main actor. False when the image cannot be encoded.
    @concurrent static func save(_ image: CGImage, to url: URL, signature: String) async throws -> Bool {
        guard let data = jpeg(from: image) else { return false }
        try await write(data, to: url, signature: signature)
        return true
    }

    /// Atomic, so a Refresh never uploads half a picture.
    @concurrent static func write(_ jpeg: Data, to url: URL, signature: String) async throws {
        let folder = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // Picture and signature land together: the signature is set on a
        // scratch file that then takes the name, so no reader sees one without
        // the other and two writers cannot cross them. Not a .jpg, so a
        // Refresh in between does not list it.
        let scratch = folder.appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString).tmp")
        try jpeg.write(to: scratch)
        let bytes = Array(signature.utf8)
        _ = setxattr(scratch.path, signatureAttribute, bytes, bytes.count, 0, 0)
        guard rename(scratch.path, url.path) == 0 else {
            let code = errno
            try? FileManager.default.removeItem(at: scratch)
            throw CocoaError(.fileWriteUnknown, userInfo: [NSLocalizedDescriptionKey: String(cString: strerror(code))])
        }
    }

    /// The avatar as a small JPEG; the views draw it at 22 to 110 points.
    static func jpeg(from image: CGImage) -> Data? {
        let side = min(maxDimension, max(image.width, image.height))
        let scale = Double(side) / Double(max(image.width, image.height))
        let width = max(1, Int((Double(image.width) * scale).rounded())), height = max(1, Int((Double(image.height) * scale).rounded()))
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let scaled = context.makeImage() else { return nil }
        return NSBitmapImageRep(cgImage: scaled).representation(using: .jpeg, properties: [.compressionFactor: 0.85])
    }
}
