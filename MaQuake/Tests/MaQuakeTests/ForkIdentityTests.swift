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

    @Test("Shipped Info.plist names no update feed, so Sparkle stays off")
    func noUpstreamFeed() throws {
        let info = try sourceInfoPlist()
        #expect(info["SUFeedURL"] == nil)
        #expect(info["SUPublicEDKey"] == nil)
        #expect(!SparkleUpdater.isConfigured(info))
    }

    @Test("Sparkle starts only when a non-empty feed URL is present")
    func feedGating() {
        #expect(!SparkleUpdater.isConfigured(nil))
        #expect(!SparkleUpdater.isConfigured([:]))
        #expect(!SparkleUpdater.isConfigured(["SUFeedURL": ""]))
        #expect(!SparkleUpdater.isConfigured(["SUFeedURL": "   "]))
        #expect(!SparkleUpdater.isConfigured(["SUFeedURL": 42]))
        #expect(SparkleUpdater.isConfigured(["SUFeedURL": "https://example.com/appcast.xml"]))
    }
}

@Suite("Fork MCP token location")
struct ForkTokenDirectoryTests {
    @Test("The token folder is named after the bundle ID, not upstream's shared folder")
    func tokenDirectoryUsesBundleIdentifier() {
        let dir = MCPAuthToken.defaultDirectory(bundleIdentifier: MacuakeApp.forkBundleIdentifier)
        #expect(dir.lastPathComponent == "com.scottw.macuake")
        #expect(dir.deletingLastPathComponent().lastPathComponent == "Application Support")
        #expect(MCPAuthToken.defaultDirectory.lastPathComponent != "macuake")
    }
}
