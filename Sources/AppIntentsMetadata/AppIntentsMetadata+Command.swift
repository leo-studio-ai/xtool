import Foundation

extension AppIntentsMetadata {
    /// Runs with the arguments Xcode passes to `appintentsmetadataprocessor`.
    ///
    /// Reads `--swift-const-vals-list` and `--static-metadata-file-list` and writes
    /// `<--output>/Metadata.appintents/{extract.actionsdata,version.json}`. Flags that
    /// only affect validation, localization or incremental builds are accepted and ignored.
    ///
    /// - Returns: whether metadata was written.
    @discardableResult
    public static func run(arguments: [String]) throws -> Bool {
        var values: [String: String] = [:]
        var iterator = arguments.makeIterator()
        while let argument = iterator.next() {
            guard argument.hasPrefix("--") else {
                throw Error("appintentsmetadataprocessor: unexpected argument '\(argument)'")
            }
            if Self.booleanFlags.contains(argument) { continue }
            guard let value = iterator.next() else {
                throw Error("appintentsmetadataprocessor: missing value for \(argument)")
            }
            values[argument] = value
        }
        func required(_ flag: String) throws -> String {
            guard let value = values[flag] else { throw Error("appintentsmetadataprocessor: missing \(flag)") }
            return value
        }
        func listedFiles(_ flag: String) throws -> [Data] {
            guard let list = values[flag] else { return [] }
            return try String(contentsOfFile: list, encoding: .utf8)
                .split(whereSeparator: \.isNewline)
                .map { try Data(contentsOf: URL(fileURLWithPath: String($0))) }
        }

        let toolsVersion = try required("--xcode-version")
        let output = URL(fileURLWithPath: try required("--output")).appendingPathComponent("Metadata.appintents")
        guard let metadata = try extract(
            constValues: try listedFiles("--swift-const-vals-list"),
            staticMetadata: try listedFiles("--static-metadata-file-list"),
            toolsVersion: toolsVersion
        ) else { return false }

        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        try metadata.write(to: output.appendingPathComponent("extract.actionsdata"), options: .atomic)
        try versionFile(toolsVersion: toolsVersion).write(to: output.appendingPathComponent("version.json"), options: .atomic)
        return true
    }

    private static let booleanFlags: Set<String> = [
        "--force",
        "--compile-time-extraction",
        "--deployment-aware-processing",
        "--validate-assistant-intents",
        "--no-app-shortcuts-localization",
    ]
}
