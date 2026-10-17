import Foundation
import Testing
import AppIntentsMetadata

/// Golden tests against output of Xcode 26.6's (17F113) `appintentsmetadataprocessor`
/// for the sample project in `Fixtures/sample`. See `Fixtures/regenerate.sh`.
struct AppIntentsMetadataTests {
    static let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures")

    @Test(arguments: [
        // A SwiftPM library target holding the intents.
        ("package", [String]()),
        // An app without intents of its own, linking that library.
        ("app-with-package", ["package/expected.actionsdata"]),
        // An app target compiling the intents itself, plus more parameter and result types.
        ("app-direct", []),
    ])
    func matchesXcode(fixture: String, staticMetadata: [String]) throws {
        let directory = Self.fixtures.appendingPathComponent(fixture)
        let constValues = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "swiftconstvalues" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
            .map { try Data(contentsOf: $0) }

        let output = try AppIntentsMetadata.extract(
            constValues: constValues,
            staticMetadata: try staticMetadata.map { try Data(contentsOf: Self.fixtures.appendingPathComponent($0)) },
            toolsVersion: "17F113"
        )

        let expected = try Data(contentsOf: directory.appendingPathComponent("expected.actionsdata"))
        #expect(try canonical(#require(output)) == canonical(expected))
    }

    @Test func acceptsXcodeArguments() throws {
        let work = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: work) }
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        let constValuesList = work.appendingPathComponent("IntentKit.SwiftConstValuesFileList")
        try Self.fixtures.appendingPathComponent("package/Intents.swiftconstvalues").path
            .write(to: constValuesList, atomically: true, encoding: .utf8)
        let emptyList = work.appendingPathComponent("empty")
        try Data().write(to: emptyList)

        // Abbreviated from Xcode 26.6's invocation for the package fixture.
        let wrote = try AppIntentsMetadata.run(arguments: [
            "--toolchain-dir", "/unused", "--module-name", "IntentKit", "--sdk-root", "/unused",
            "--xcode-version", "17F113", "--platform-family", "macOS", "--deployment-target", "26.0",
            "--bundle-identifier", "kit.IntentKit", "--output", work.appendingPathComponent("IntentKit.appintents").path,
            "--target-triple", "arm64-apple-macos26.0", "--binary-file", "/unused",
            "--metadata-file-list", emptyList.path, "--static-metadata-file-list", emptyList.path,
            "--swift-const-vals-list", constValuesList.path,
            "--force", "--compile-time-extraction", "--deployment-aware-processing",
            "--validate-assistant-intents", "--no-app-shortcuts-localization",
        ])

        #expect(wrote)
        let metadata = work.appendingPathComponent("IntentKit.appintents/Metadata.appintents")
        let expected = try Data(contentsOf: Self.fixtures.appendingPathComponent("package/expected.actionsdata"))
        #expect(try canonical(Data(contentsOf: metadata.appendingPathComponent("extract.actionsdata"))) == canonical(expected))
        #expect(FileManager.default.fileExists(atPath: metadata.appendingPathComponent("version.json").path))
    }

    @Test func versionFileMatchesXcode() throws {
        let expected = try Data(contentsOf: Self.fixtures.appendingPathComponent("app-direct/expected-version.json"))
        #expect(AppIntentsMetadata.versionFile(toolsVersion: "17F113") == expected)
    }

    @Test func skipsModulesWithoutIntents() throws {
        #expect(try AppIntentsMetadata.extract(constValues: [Data("[]".utf8)], toolsVersion: "17F113") == nil)
    }

    @Test func rejectsUnsupportedConstructs() throws {
        let entity = """
        [{"typeName": "M.Item", "mangledTypeName": "1M4ItemV", "kind": "struct",
          "conformances": ["AppIntents.AppEntity"], "properties": []}]
        """
        #expect(throws: AppIntentsMetadata.Error.self) {
            try AppIntentsMetadata.extract(constValues: [Data(entity.utf8)], toolsVersion: "17F113")
        }
    }

    /// Sorted-key JSON with `resolvableInputTypes` sorted, since Xcode emits those
    /// from a set and their order changes from run to run.
    private func canonical(_ data: Data) throws -> String {
        func normalize(_ value: Any, key: String?) throws -> Any {
            switch value {
            case let dictionary as [String: Any]:
                return try dictionary.reduce(into: [String: Any]()) { $0[$1.key] = try normalize($1.value, key: $1.key) }
            case let array as [Any]:
                let elements = try array.map { try normalize($0, key: nil) }
                guard key == "resolvableInputTypes" else { return elements }
                return try elements.sorted { try serialize($0) < serialize($1) }
            default:
                return value
            }
        }
        func serialize(_ value: Any) throws -> String {
            let data = try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .fragmentsAllowed])
            return String(decoding: data, as: UTF8.self)
        }
        return try serialize(normalize(JSONSerialization.jsonObject(with: data), key: nil))
    }
}
