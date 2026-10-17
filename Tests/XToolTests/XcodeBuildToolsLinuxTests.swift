import Foundation
import Testing
@testable import PackLib

struct XcodeBuildToolsLinuxTests {
    @Test func describesDarwinSDKPlatforms() throws {
        let bundle = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            .appendingPathComponent("darwin.artifactbundle")
        defer { try? FileManager.default.removeItem(at: bundle.deletingLastPathComponent()) }
        let sdkPath = bundle.appendingPathComponent("Developer/Platforms/iPhoneSimulator.platform/Developer/SDKs/iPhoneSimulator.sdk")
        let coreServices = sdkPath.appendingPathComponent("System/Library/CoreServices")
        try FileManager.default.createDirectory(at: coreServices, withIntermediateDirectories: true)
        try Data(#"{"Version": "26.5", "CanonicalName": "iphonesimulator26.5"}"#.utf8)
            .write(to: sdkPath.appendingPathComponent("SDKSettings.json"))
        try PropertyListSerialization.data(fromPropertyList: ["ProductBuildVersion": "23F70"], format: .xml, options: 0)
            .write(to: coreServices.appendingPathComponent("SystemVersion.plist"))

        let description = try XcodeBuildTools.darwinSDKDescription(.iOSSimulator, bundle: bundle)

        #expect(description.path.standardizedFileURL.path == sdkPath.standardizedFileURL.path)
        #expect(description.version == "26.5")
        #expect(description.build == "23F70")
    }

    @Test func extractsAppIntentsMetadataInProcess() async throws {
        let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("AppIntentsMetadataTests/Fixtures")
        let output = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: output) }
        let tools = XcodeBuildTools.darwinSDK(try #require(DarwinSDK(bundle: URL(fileURLWithPath: "/darwin.artifactbundle"))))

        try await tools.extractAppIntentsMetadata(AppIntentsMetadataRequest(
            moduleName: "IntentsSample", bundleIdentifier: "dev.xtool.sample.intents", platform: .macOS,
            deploymentTarget: "26.0", targetTriple: "arm64-apple-macos26.0", binary: URL(fileURLWithPath: "/unused"),
            sourceFiles: [], constValueFiles: [fixtures.appendingPathComponent("app-with-package/App.swiftconstvalues")],
            dependencyMetadataFiles: [fixtures.appendingPathComponent("package/expected.actionsdata")],
            outputDirectory: output, temporaryDirectory: output.appendingPathComponent("tmp")
        ))

        let metadata = try JSONSerialization.jsonObject(
            with: Data(contentsOf: output.appendingPathComponent("Metadata.appintents/extract.actionsdata"))
        ) as? [String: Any]
        let actions = try #require(metadata?["actions"] as? [String: Any])
        #expect(actions.keys.sorted() == ["AskIntent", "LogMoodIntent", "OpenJournalIntent", "QuietFocusFilter"])
    }
}
