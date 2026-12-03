import Foundation
import Testing
@testable import Clip_Builder

@Suite("Person avatars on disk")
struct PersonAvatarStoreTests {
    @Test("a shared profile's folder is its team id; a local one is named after the profile")
    func folders() {
        let id = UUID(uuidString: "0A1B2C3D-0000-4000-8000-000000000001")!
        #expect(PersonAvatarStore.folder(profileID: id, name: "Fight Club") == "0a1b2c3d-0000-4000-8000-000000000001")
        let local = PersonAvatarStore.folder(profileID: nil, name: "Fight Club / BR")
        #expect(local.hasPrefix("local-fight-club-br-") && local.count == "local-fight-club-br-".count + 8)
        #expect(local == PersonAvatarStore.folder(profileID: nil, name: "Fight Club / BR"))
        #expect(PersonAvatarStore.folder(profileID: nil, name: "///").hasPrefix("local-profile-"))
        // Names that read alike stay apart.
        #expect(PersonAvatarStore.folder(profileID: nil, name: "Fight Club") != PersonAvatarStore.folder(profileID: nil, name: "Fight-Club"))
        #expect(PersonAvatarStore.folder(profileID: nil, name: "///") != PersonAvatarStore.folder(profileID: nil, name: "!!!"))
    }

    @Test("a key is one file name, never a path")
    func fileNames() {
        #expect(PersonAvatarStore.fileName(key: "jan-blachowicz") == "jan-blachowicz.jpg")
        #expect(PersonAvatarStore.fileName(key: "../x") == nil)
        #expect(PersonAvatarStore.fileName(key: ".hidden") == nil)
        #expect(PersonAvatarStore.fileName(key: "") == nil)
        // Decomposed and precomposed spellings of one key are one file.
        #expect(PersonAvatarStore.fileName(key: "jose\u{301}") == PersonAvatarStore.fileName(key: "jos\u{e9}"))
    }

    @Test("a saved picture stands until its source changes here")
    func choices() {
        let auto = PersonAvatarStore.signature(avatarVideoID: nil, avatarTime: nil, avatarBoxJSON: nil)
        let picked = PersonAvatarStore.signature(avatarVideoID: 4, avatarTime: 12.5, avatarBoxJSON: nil)
        #expect(PersonAvatarStore.choice(onDisk: false, stored: nil, signature: auto, changedThisSession: false) == .generate)
        #expect(PersonAvatarStore.choice(onDisk: true, stored: auto, signature: auto, changedThisSession: false) == .disk)
        #expect(PersonAvatarStore.choice(onDisk: true, stored: nil, signature: auto, changedThisSession: false) == .disk,
                "a teammate's picture is not cropped again: every Mac crops different bytes")
        #expect(PersonAvatarStore.choice(onDisk: true, stored: nil, signature: picked, changedThisSession: false) == .generate,
                "a frame picked here wins over a downloaded picture")
        #expect(PersonAvatarStore.choice(onDisk: true, stored: auto, signature: picked, changedThisSession: false) == .generate)
        #expect(PersonAvatarStore.choice(onDisk: true, stored: auto, signature: auto, changedThisSession: true) == .generate,
                "a merge or reassignment can change whose face it is")
    }

    @Test("the source signature rides on the file and a plain copy has none")
    func roundTrip() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("avatars-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = try #require(PersonAvatarStore.url(folder: "team", key: "ana", directory: directory))
        try await PersonAvatarStore.write(Data([1, 2, 3]), to: url, signature: "auto")
        let saved = try #require(await PersonAvatarStore.read(url))
        #expect(saved.data == Data([1, 2, 3]) && saved.signature == "auto")
        let copy = directory.appendingPathComponent("team/downloaded.jpg")
        try Data([9]).write(to: copy)
        #expect(await PersonAvatarStore.read(copy)?.signature == nil)
        #expect(await PersonAvatarStore.read(directory.appendingPathComponent("team/missing.jpg")) == nil)
    }
}

@Suite("Avatars in Asset Sync")
struct AvatarAssetSyncTests {
    @Test("only this profile's avatar folder is planned, and none without a profile folder")
    func planner() {
        let mine = "avatars/team-a/ana.jpg", theirs = "avatars/team-b/bo.jpg"
        let local: [String: AssetSyncEntry] = ["avatars": .init(isFolder: true), "avatars/team-a": .init(isFolder: true),
                                               "avatars/team-b": .init(isFolder: true),
                                               mine: .init(size: 3), theirs: .init(size: 3)]
        let planned = AssetSyncPlanner.plan(local: local, remote: [:], avatarFolder: "team-a").actions
        #expect(planned.contains { $0.path == mine && $0.operation == .upload })
        #expect(!planned.contains { $0.path.hasPrefix("avatars/team-b") }, "another profile's faces stay out of this Drive folder")
        let remote = AssetSyncPlanner.plan(local: [:], remote: local, avatarFolder: "team-a").actions
        #expect(remote.contains { $0.path == mine && $0.operation == .download })
        #expect(!remote.contains { $0.path.hasPrefix("avatars/team-b") })
        #expect(!AssetSyncPlanner.plan(local: local, remote: local).actions.contains { $0.path.hasPrefix("avatars") })
    }

    @Test("avatars are pictures, not layouts")
    func kind() {
        #expect(AssetSyncKind.accepts("avatars/team-a/ana.jpg", isFolder: false))
        #expect(!AssetSyncKind.accepts("avatars/team-a/ana.json", isFolder: false))
        #expect(AssetSyncRoots()[.avatars] == PersonAvatarStore.directory)
        #expect(AssetSyncRoots()[.screenCrops] != AssetSyncRoots()[.avatars])
    }
}
