import Testing
@testable import Clip_Builder

struct KeychainFlagTests {
    @Test func aBareNoKeychainFlagCountsWhereverItIs() {
        #expect(KeychainAPI.bareFlag(in: ["-ClipBuilderNoKeychain"]))
        #expect(KeychainAPI.bareFlag(in: ["-ClipBuilderNoKeychain", "-ClipBuilderDataFolder", "/tmp/s"]))
        #expect(!KeychainAPI.bareFlag(in: ["-ClipBuilderNoKeychain", "NO"]))
        #expect(!KeychainAPI.bareFlag(in: ["-ClipBuilderDataFolder", "/tmp/s"]))
    }
}
