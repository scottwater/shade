import Testing
import Foundation
@testable import Macuake

/// The Info.plist the app bundle is built from (scripts/build-install.sh copies it).
private func sourceInfoPlist() throws -> [String: Any] {
    let url = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()  // MaQuakeTests
        .deletingLastPathComponent()  // Tests
        .deletingLastPathComponent()  // MaQuake
        .appendingPathComponent("Resources/Info.plist")
    let data = try Data(contentsOf: url)
    let plist = try PropertyListSerialization.propertyList(from: data, format: nil)
    return try #require(plist as? [String: Any])
}

@Suite("Fork identity")
struct ForkIdentityTests {
    @Test("Info.plist bundle ID matches the single-instance fallback")
    func bundleIdentifierMatchesCode() throws {
        let info = try sourceInfoPlist()
        #expect(info["CFBundleIdentifier"] as? String == MacuakeApp.forkBundleIdentifier)
        #expect(MacuakeApp.forkBundleIdentifier == "com.scottw.macuake")
    }
}
