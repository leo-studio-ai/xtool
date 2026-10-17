import Foundation

/// App Intents metadata, produced as Xcode does: package modules first, then each product from its
/// own module's const values and the metadata of the package modules it links.
extension XcodeBuildDriver {
    /// Like Xcode, compiles every module with `-emit-const-values` so App Intents metadata can be extracted.
    func constValueFlags() throws -> [String] {
        let protocols = Set(plan.targets.filter { $0.settings.bool("SWIFT_ENABLE_EMIT_CONST_VALUES") }
            .flatMap { $0.settings.list("SWIFT_EMIT_CONST_VALUE_PROTOCOLS") })
        guard !protocols.isEmpty else { return [] }
        let file = intermediates.appendingPathComponent("const_extract_protocols.json")
        try JSONEncoder().encode(protocols.sorted()).writeIfChanged(to: file)
        return ["-emit-const-values", "-Xfrontend", "-const-gather-protocols-file", "-Xfrontend", file.path]
    }

    /// The module's `.swiftconstvalues` files, and whether any of them records a conformance.
    static func constValueFiles(in moduleDirectory: URL) -> (files: [URL], recorded: Bool) {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: moduleDirectory.path)) ?? []
        let files = names.filter { $0.hasSuffix(".swiftconstvalues") }.sorted().map(moduleDirectory.appendingPathComponent)
        let recorded = files.contains { file in
            guard let data = try? Data(contentsOf: file) else { return false }
            return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) != "[]"
        }
        return (files, recorded)
    }

    /// Extracts each package module's App Intents metadata, as Xcode does for package targets.
    /// - Returns: module name to its `extract.actionsdata`, for modules that declare any.
    func extractModuleAppIntents(_ modules: Set<String>, binDirectory: URL) async throws -> [String: URL] {
        let manager = FileManager.default
        var result: [String: URL] = [:]
        for module in modules.sorted() {
            let directory = binDirectory.appendingPathComponent("\(module).build")
            let (constValues, recorded) = Self.constValueFiles(in: directory)
            guard recorded else { continue }
            let output = intermediates.appendingPathComponent("AppIntents/\(module).appintents", isDirectory: true)
            let stamp = intermediates.appendingPathComponent("AppIntents/\(module).stamp")
            if !Self.isUpToDate(inputs: constValues.map(\.path), outputs: [stamp.path]) {
                try? manager.removeItem(at: output)
                let object = (try? manager.contentsOfDirectory(atPath: directory.path))?.sorted().first { $0.hasSuffix(".o") }
                try await tools.extractAppIntentsMetadata(AppIntentsMetadataRequest(
                    moduleName: module, bundleIdentifier: "\(module.lowercased()).\(module)", platform: plan.platform,
                    deploymentTarget: plan.deploymentTarget, targetTriple: appIntentsTriple(plan.deploymentTarget),
                    binary: directory.appendingPathComponent(object ?? "\(module).o"),
                    sourceFiles: Self.sourceFiles(in: directory), constValueFiles: constValues, dependencyMetadataFiles: [],
                    outputDirectory: output, temporaryDirectory: intermediates.appendingPathComponent("AppIntents/\(module).tmp")
                ))
                // Tools that find nothing to extract may not create the directory.
                try manager.createDirectory(at: stamp.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data().write(to: stamp)
            }
            let metadata = output.appendingPathComponent("Metadata.appintents/extract.actionsdata")
            if manager.fileExists(atPath: metadata.path) { result[module] = metadata }
        }
        return result
    }

    /// Writes the product's `Metadata.appintents` from its own module and the package modules it links.
    func extractAppIntents(
        _ target: XcodeBuildPackage.Target, binDirectory: URL, products: URL, moduleAppIntents: [String: URL]
    ) async throws {
        let settings = target.settings
        guard target.language == .swift, settings.bool("SWIFT_ENABLE_EMIT_CONST_VALUES") else { return }
        let module = binDirectory.appendingPathComponent("\(target.module).build")
        let (constValues, recorded) = Self.constValueFiles(in: module)
        let dependencies = linkedModules(target, binDirectory: binDirectory).sorted().compactMap { moduleAppIntents[$0] }
        let resources = products.appendingPathComponent(settings.value("UNLOCALIZED_RESOURCES_FOLDER_PATH"), isDirectory: true)
        let metadata = resources.appendingPathComponent("Metadata.appintents")
        let temporary = URL(fileURLWithPath: settings.value("TARGET_TEMP_DIR")).appendingPathComponent("AppIntents")
        let stamp = temporary.appendingPathComponent("stamp")
        let binary = binDirectory.appendingPathComponent(target.builtFileName)
        let inputs = (constValues + dependencies + [binary]).map(\.path)
        guard recorded || !dependencies.isEmpty else {
            try? FileManager.default.removeItem(at: metadata)
            return
        }
        if Self.isUpToDate(inputs: inputs, outputs: [stamp.path]) { return }
        try? FileManager.default.removeItem(at: metadata)
        let deploymentTarget = settings.value(plan.platform.deploymentTargetSettingName)
        try await tools.extractAppIntentsMetadata(AppIntentsMetadataRequest(
            moduleName: target.module, bundleIdentifier: settings.value("PRODUCT_BUNDLE_IDENTIFIER"), platform: plan.platform,
            deploymentTarget: deploymentTarget, targetTriple: appIntentsTriple(deploymentTarget), binary: binary,
            sourceFiles: target.sources, constValueFiles: constValues, dependencyMetadataFiles: dependencies,
            outputDirectory: resources, temporaryDirectory: temporary,
            linkerDependencyInfo: XcodeBuildPackage.linkerDependencyInfo(settings)
        ))
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
        try Data().write(to: stamp)
    }

    private func appIntentsTriple(_ deploymentTarget: String) -> String {
        "\(plan.architecture)-apple-\(plan.platform == .macOS ? "macos" : "ios")\(deploymentTarget)\(plan.platform.tripleSuffix)"
    }

    /// The sources SwiftPM lists for a module.
    static func sourceFiles(in moduleDirectory: URL) -> [URL] {
        guard let list = try? String(contentsOf: moduleDirectory.appendingPathComponent("sources"), encoding: .utf8) else { return [] }
        return list.split(whereSeparator: \.isNewline).map { URL(fileURLWithPath: String($0)) }
    }
}
