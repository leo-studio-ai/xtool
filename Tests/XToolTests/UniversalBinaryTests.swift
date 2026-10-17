import Foundation
import Testing
@testable import PackLib

/// Compares against Apple's `lipo -create`; see `Tests/Fixtures/lipo/regenerate.sh`.
struct UniversalBinaryTests {
    static let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("Fixtures/lipo")

    @Test(arguments: [
        (["a64", "x64"], "universal-arm64-x86_64"),
        (["x64", "a64", "a64e"], "universal-x86_64-arm64-arm64e"),
    ])
    func matchesLipo(inputs: [String], expected: String) throws {
        let output = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: output) }

        try UniversalBinary.create(inputs: inputs.map { Self.fixtures.appendingPathComponent($0) }, output: output)

        #expect(try Data(contentsOf: output) == Data(contentsOf: Self.fixtures.appendingPathComponent(expected)))
    }

    @Test func rejectsDuplicateArchitectures() {
        let thin = Self.fixtures.appendingPathComponent("a64")
        let output = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        #expect(throws: (any Error).self) {
            try UniversalBinary.create(inputs: [thin, thin], output: output)
        }
    }
}
