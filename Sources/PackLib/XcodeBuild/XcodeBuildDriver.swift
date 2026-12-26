import Crypto
import Dependencies
import Foundation
import Subprocess
import XcodeProjects
import XUtils

/// Builds an Xcode project's targets with SwiftPM and assembles their products the way
/// `xcodebuild build` lays them out in the built products directory.
public struct XcodeBuildDriver: Sendable {
    public var plan: XcodeBuildPlan
    public var options: XcodeBuildOptions

    @Dependency(\.xcodeBuildTools) var tools

    public init(plan: XcodeBuildPlan, options: XcodeBuildOptions) {
        self.plan = plan
        self.options = options
    }

    /// `<derived data>/Build/Intermediates.noindex/xtool/<configuration><platform>`.
    var intermediates: URL {
        plan.derivedData.appendingPathComponent(
            "Build/Intermediates.noindex/xtool/\(plan.configuration)\(plan.platform.effectivePlatformName)", isDirectory: true
        )
    }

    var packageDirectory: URL { intermediates.appendingPathComponent("Package", isDirectory: true) }
    var scratchDirectory: URL { intermediates.appendingPathComponent("scratch", isDirectory: true) }

    /// Package checkouts live where Xcode keeps them: `-clonedSourcePackagesDirPath`, else
    /// `<derived data>/SourcePackages`, in the same layout.
    var sourcePackagesDirectory: URL {
        options.clonedSourcePackagesDirPath.map { XcodeBuildPlan.canonical(URL(fileURLWithPath: $0)) }
            ?? plan.derivedData.appendingPathComponent("SourcePackages", isDirectory: true)
    }

    /// Spelled as SwiftPM names its output directory.
    var triple: String {
        "\(plan.architecture)-apple-\(plan.platform == .macOS ? "macosx" : "ios")\(plan.platform.tripleSuffix)"
    }

    // MARK: - Actions

    public func resolvePackageDependencies() async throws {
        let settings = try await prepare()
        // Resolving straight into the checkouts directory leaves Xcode's layout there.
        try await swiftPM(settings, tool: "package", ["--scratch-path", sourcePackagesDirectory.path] + resolutionFlags + ["resolve"])
    }

    /// Xcode's package-resolution options in SwiftPM's spelling. Without `--force-resolved-versions`,
    /// SwiftPM treats the seeded `Package.resolved` as a hint and moves to newer releases.
    var resolutionFlags: [String] {
        var flags: [String] = []
        if options.onlyUsePackageVersionsFromResolvedFile { flags.append("--force-resolved-versions") }
        if options.disableAutomaticPackageResolution { flags.append("--disable-automatic-resolution") }
        return flags
    }

    public func build() async throws {
        let settings = try await prepare()
        let targets = try XcodeBuildPackage.targets(plan: plan)
        try linkSourcePackages()

        for target in targets {
            try prepareDirectories(target.settings)
            for script in shellScripts(target, beforeSources: true) { try await run(script, target: target) }
        }

        // Xcode's products find their libraries through LD_RUNPATH_SEARCH_PATHS only, not `@loader_path`.
        // Signing is the CODE_SIGNING_ALLOWED step's job, and other hosts have no codesign.
        var arguments = [
            "--scratch-path", scratchDirectory.path, "--disable-local-rpath", "--disable-get-task-allow-entitlement",
        ]
        if let jobs = options.jobs { arguments += ["--jobs", String(jobs)] }
        if options.quiet { arguments.append("--quiet") }
        arguments += resolutionFlags
        arguments += try await tools.swiftPluginFlags(plan.platform).flatMap { ["-Xswiftc", $0] }
        arguments += try constValueFlags().flatMap { ["-Xswiftc", $0] }
        arguments += compilationCacheFlags().flatMap { ["-Xswiftc", $0] }

        let binDirectory = scratchDirectory.appendingPathComponent("\(triple)/\(plan.isDebug ? "debug" : "release")")
        if plan.platform == .macOS {
            // SwiftPM's generated resource accessors look for bundles beside the app bundle on
            // macOS. The same overlay path is passed every time so that no-op builds stay no-ops.
            // Modules that an earlier, failed build compiled before their accessor's adaptation
            // existed recompile too.
            let overlay = try accessorOverlay(in: binDirectory)
            try Self.touch(overlay.changedSources)
            arguments += ["-Xswiftc", "-vfsoverlay", "-Xswiftc", overlay.url.path]
            try await swiftPM(settings, tool: "build", arguments)
            let final = try accessorOverlay(in: binDirectory)
            if !final.changedSources.isEmpty {
                try Self.touch(final.changedSources)
                try await swiftPM(settings, tool: "build", arguments)
            }
        } else {
            try await swiftPM(settings, tool: "build", arguments)
        }

        let packageModules = targets.reduce(into: Set<String>()) { $0.formUnion(linkedModules($1, binDirectory: binDirectory)) }
            .subtracting(targets.map(\.module))
        let intents = try await extractModuleAppIntents(packageModules, binDirectory: binDirectory)
        for target in targets {
            try await assemble(target, binDirectory: binDirectory, moduleAppIntents: intents)
        }
    }

    public func clean() throws {
        let manager = FileManager.default
        for url in [intermediates, plan.builtProductsDirectory] where manager.fileExists(atPath: url.path) {
            try manager.removeItem(at: url)
        }
    }

    // MARK: - Package

    /// Writes the package and returns the settings that build it.
    private func prepare() async throws -> BuildSettings {
        let manager = FileManager.default
        try manager.createDirectory(at: intermediates, withIntermediateDirectories: true)
        let settings = try await BuildSettings(
            configuration: plan.isDebug ? .debug : .release, triple: triple, buildSystem: .swiftPM,
            packagePath: packageDirectory.path
        )
        let package = XcodeBuildPackage(plan: plan, productPackages: try await productPackages(settings))
        try package.write(to: packageDirectory, targets: try XcodeBuildPackage.targets(plan: plan))

        // Seed the package with the project's pins. Copy only when the project's file changes:
        // SwiftPM rewrites its own copy, and replacing it on every build would re-resolve.
        let resolved = plan.project.path.appendingPathComponent("project.xcworkspace/xcshareddata/swiftpm/Package.resolved")
        let seen = intermediates.appendingPathComponent("project-Package.resolved")
        if let data = try? Data(contentsOf: resolved), (try? Data(contentsOf: seen)) != data {
            try data.write(to: packageDirectory.appendingPathComponent("Package.resolved"))
            try data.write(to: seen)
        }
        return settings
    }

    /// Product name to package identity. Remote products name their repository; local packages
    /// are asked for their products (cached by manifest contents).
    private func productPackages(_ settings: BuildSettings) async throws -> [String: String] {
        var result: [String: String] = [:]
        for target in plan.targets {
            for product in target.description.packageProducts {
                if let url = product.repositoryURL { result[product.name] = Self.identity(of: url) }
            }
        }
        for case .local(let path) in plan.project.packages {
            for product in try await localProducts(path, settings: settings) where result[product] == nil {
                result[product] = path.lastPathComponent
            }
        }
        return result
    }

    static func identity(of url: String) -> String {
        var name = url.split(separator: "/").last.map(String.init) ?? url
        if name.hasSuffix(".git") { name.removeLast(4) }
        return name
    }

    private func localProducts(_ package: URL, settings: BuildSettings) async throws -> [String] {
        let manifest = try Data(contentsOf: package.appendingPathComponent("Package.swift"))
        let key = SHA256.hash(data: manifest + Data(package.path.utf8)).map { String(format: "%02x", $0) }.joined()
        let cache = plan.derivedData.appendingPathComponent("Build/Intermediates.noindex/xtool/products/\(key).json")
        if let data = try? Data(contentsOf: cache), let products = try? JSONDecoder().decode([String].self, from: data) {
            return products
        }
        struct Dump: Decodable {
            struct Product: Decodable { var name: String }
            var products: [Product]
        }
        // A scratch path of our own keeps a `.build` directory out of the package, as with Xcode.
        let invocation = try await settings.withPackagePath(package.path).swiftPMInvocation(forTool: "package", arguments: [
            "--scratch-path", cache.deletingLastPathComponent().appendingPathComponent("scratch").path, "dump-package",
        ])
        let result = try await Subprocess.run(invocation, output: .data(limit: .max), error: .currentStandardError)
        guard result.terminationStatus.isSuccess else {
            throw StringError("xcodebuild: error: Could not read the package at \(package.path)")
        }
        let products = try JSONDecoder().decode(Dump.self, from: result.standardOutput).products.map(\.name)
        try FileManager.default.createDirectory(at: cache.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(products).write(to: cache)
        return products
    }

    /// Points the scratch directory's checkouts at the source packages directory.
    private func linkSourcePackages() throws {
        let manager = FileManager.default
        try manager.createDirectory(at: scratchDirectory, withIntermediateDirectories: true)
        for name in ["checkouts", "repositories", "artifacts"] {
            let shared = sourcePackagesDirectory.appendingPathComponent(name, isDirectory: true)
            let link = scratchDirectory.appendingPathComponent(name)
            try manager.createDirectory(at: shared, withIntermediateDirectories: true)
            guard (try? manager.destinationOfSymbolicLink(atPath: link.path)) != shared.path else { continue }
            if manager.fileExists(atPath: link.path) || (try? manager.destinationOfSymbolicLink(atPath: link.path)) != nil {
                try manager.removeItem(at: link)
            }
            try manager.createSymbolicLink(atPath: link.path, withDestinationPath: shared.path)
        }
        let state = scratchDirectory.appendingPathComponent("workspace-state.json")
        let sharedState = sourcePackagesDirectory.appendingPathComponent("workspace-state.json")
        if !manager.fileExists(atPath: state.path), manager.fileExists(atPath: sharedState.path) {
            try manager.copyItem(at: sharedState, to: state)
        }
    }

    private func swiftPM(_ settings: BuildSettings, tool: String, _ arguments: [String]) async throws {
        let invocation = try await settings.swiftPMInvocation(forTool: tool, arguments: arguments)
        let result = try await Subprocess.run(invocation, output: .currentStandardOutput, error: .currentStandardError)
        guard result.terminationStatus.isSuccess else {
            throw StringError("xcodebuild: error: swift \(tool) failed (\(result.terminationStatus))")
        }
    }

    private static func touch(_ sources: [URL]) throws {
        for source in sources {
            try FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: source.path)
        }
    }

    /// Covers every bundle in the build; bundles of C-family targets have no accessor to adapt.
    private func accessorOverlay(in binDirectory: URL) throws -> SwiftPMResourceAccessor.Overlay {
        let names = Set(((try? FileManager.default.contentsOfDirectory(atPath: binDirectory.path)) ?? [])
            .filter { $0.hasSuffix(".bundle") })
        return try SwiftPMResourceAccessor.overlay(bundleNames: names, in: binDirectory, output: intermediates, requireAll: false)
    }

    // MARK: - Assembly

    private func prepareDirectories(_ settings: XcodeSettings) throws {
        for key in ["TARGET_BUILD_DIR", "DERIVED_FILE_DIR"] {
            try FileManager.default.createDirectory(atPath: settings.value(key), withIntermediateDirectories: true)
        }
    }

    private func assemble(
        _ target: XcodeBuildPackage.Target, binDirectory: URL, moduleAppIntents: [String: URL]
    ) async throws {
        let settings = target.settings
        let products = URL(fileURLWithPath: settings.value("TARGET_BUILD_DIR"), isDirectory: true)
        let executable = products.appendingPathComponent(settings.value("EXECUTABLE_PATH"))
        try FileSync.copy(binDirectory.appendingPathComponent(target.builtFileName), to: executable)

        var plistAdditions: [String: Any] = [:]
        var pendingScripts = false
        for phase in target.plan.description.buildPhases {
            switch phase {
            case .sources:
                pendingScripts = true
            case .resources(let files):
                plistAdditions.merge(try await copyResources(files, target: target, products: products)) { $1 }
            case .copyFiles(let copy):
                try copyFiles(copy, settings: settings, products: products)
            case .shellScript(let script) where pendingScripts:
                // Earlier scripts ran before compilation; Info.plist must be in place for later ones.
                try writeBundleFiles(target, products: products, additions: plistAdditions)
                try await run(script, target: target)
            case .shellScript, .frameworks, .headers:
                break
            }
        }
        try writeBundleFiles(target, products: products, additions: plistAdditions)
        if target.plan.kind.isBundle {
            try copyPackageResources(target, binDirectory: binDirectory, products: products)
            try await extractAppIntents(target, binDirectory: binDirectory, products: products, moduleAppIntents: moduleAppIntents)
            if target.plan.kind == .application {
                try embedPackageLibraries(executable: executable, binDirectory: binDirectory,
                                          frameworks: products.appendingPathComponent(settings.value("FRAMEWORKS_FOLDER_PATH")))
            }
        }
        if settings.value("DEBUG_INFORMATION_FORMAT") == "dwarf-with-dsym" {
            let dsym = URL(fileURLWithPath: settings.value("DWARF_DSYM_FOLDER_PATH"))
                .appendingPathComponent(settings.value("DWARF_DSYM_FILE_NAME"))
            try await tools.generateDSYM(executable, dsym)
        }
        try await sign(target, products: products)
    }

    private func writeBundleFiles(_ target: XcodeBuildPackage.Target, products: URL, additions: [String: Any]) throws {
        let settings = target.settings
        guard target.plan.kind.isBundle else { return }
        let info = try XcodeBuildInfoPlist.process(settings: settings, plan: plan, additions: additions)
        let infoURL = products.appendingPathComponent(settings.value("INFOPLIST_PATH"))
        try FileManager.default.createDirectory(at: infoURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try info.writeIfChanged(to: infoURL)
        if target.plan.kind == .application {
            let type = settings.value("PRODUCT_BUNDLE_PACKAGE_TYPE")
            try Data(((type.isEmpty ? "APPL" : type) + "????").utf8)
                .writeIfChanged(to: products.appendingPathComponent(settings.value("PKGINFO_PATH")))
        }
    }

    /// Copies a Resources phase into the product and compiles its asset catalogs; returns the
    /// asset catalogs' Info.plist additions.
    private func copyResources(
        _ files: [XcodeProjectDescription.BuildFile], target: XcodeBuildPackage.Target, products: URL
    ) async throws -> [String: Any] {
        let settings = target.settings
        let resources = products.appendingPathComponent(settings.value("UNLOCALIZED_RESOURCES_FOLDER_PATH"), isDirectory: true)
        let excluded = settings.list("EXCLUDED_SOURCE_FILE_NAMES")
        let included = settings.list("INCLUDED_SOURCE_FILE_NAMES")
        func isExcluded(_ url: URL) -> Bool {
            let name = url.lastPathComponent
            return excluded.contains { XcodeSettings.glob($0, matches: name) }
                && !included.contains { XcodeSettings.glob($0, matches: name) }
        }
        var catalogs: [URL] = []
        for file in files {
            guard let reference = file.reference else { continue }
            if !reference.variants.isEmpty {
                for variant in reference.variants {
                    let source = XcodeBuildPackage.resolve(variant.location, settings: settings)
                    guard !isExcluded(source) else { continue }
                    try FileSync.copy(source, to: resources.appendingPathComponent("\(variant.region).lproj")
                        .appendingPathComponent(source.lastPathComponent))
                }
                continue
            }
            let source = XcodeBuildPackage.resolve(reference.location, settings: settings)
            guard !isExcluded(source) else { continue }
            switch source.pathExtension {
            case "xcassets":
                catalogs.append(source)
            case "storyboard", "xib", "xcstrings", "intentdefinition", "xcdatamodeld", "xcmappingmodel":
                FileHandle.standardError.write(Data(
                    "xcodebuild: warning: \(source.lastPathComponent) is not supported by xtool xcodebuild yet; skipped\n".utf8
                ))
            default:
                try FileSync.copy(source, to: resources.appendingPathComponent(source.lastPathComponent))
            }
        }
        guard !catalogs.isEmpty else { return [:] }
        return try await compileAssetCatalogs(catalogs, settings: settings, resources: resources)
    }

    private func compileAssetCatalogs(_ catalogs: [URL], settings: XcodeSettings, resources: URL) async throws -> [String: Any] {
        let appIcon = settings.value("ASSETCATALOG_COMPILER_APPICON_NAME")
        let accent = settings.value("ASSETCATALOG_COMPILER_GLOBAL_ACCENT_COLOR_NAME")
        let families = settings.list("TARGETED_DEVICE_FAMILY").flatMap { $0.split(separator: ",") }.compactMap { family -> String? in
            switch family.trimmingCharacters(in: .whitespaces) {
            case "1": "iphone"
            case "2": "ipad"
            default: nil
            }
        }
        let request = AssetCatalogRequest(
            catalogs: catalogs, platform: plan.platform, deploymentTarget: settings.value(plan.platform.deploymentTargetSettingName),
            appIconName: appIcon.isEmpty ? nil : appIcon, accentColorName: accent.isEmpty ? nil : accent,
            targetDevices: plan.platform == .macOS ? ["mac"] : families, developmentRegion: settings.value("DEVELOPMENT_LANGUAGE"),
            outputDirectory: resources
        )
        let partial = try await tools.compileAssetCatalogs(request)
        return (try? PropertyListSerialization.propertyList(from: partial, format: nil) as? [String: Any]) ?? [:]
    }

    /// Copy Files destinations (`dstSubfolderSpec`) as the settings that name them inside the product.
    private static let copyDestinations: [UInt: String] = [
        1: "CONTENTS_FOLDER_PATH", 6: "EXECUTABLE_FOLDER_PATH", 7: "UNLOCALIZED_RESOURCES_FOLDER_PATH",
        10: "FRAMEWORKS_FOLDER_PATH", 11: "SHARED_FRAMEWORKS_FOLDER_PATH", 12: "SHARED_SUPPORT_FOLDER_PATH",
        13: "PLUGINS_FOLDER_PATH", 15: "JAVA_FOLDER_PATH",
    ]

    private func copyFiles(_ copy: XcodeProjectDescription.CopyFiles, settings: XcodeSettings, products: URL) throws {
        guard !copy.deploymentPostprocessingOnly else { return }
        // 0 is an absolute path, 16 the built products directory.
        let folder = Self.copyDestinations[copy.destinationSpec].map(settings.value) ?? ""
        let base = copy.destinationSpec == 0 ? URL(fileURLWithPath: "/") : products.appendingPathComponent(folder, isDirectory: true)
        let destination = base.appendingPathComponent(settings.expand(copy.destinationPath), isDirectory: true)
        for file in copy.files {
            let source: URL
            if let name = file.productTarget {
                guard let product = plan.targets.first(where: { $0.name == name }) else { continue }
                source = URL(fileURLWithPath: product.settings.value("TARGET_BUILD_DIR"))
                    .appendingPathComponent(product.settings.value("FULL_PRODUCT_NAME"))
            } else if let reference = file.reference {
                source = XcodeBuildPackage.resolve(reference.location, settings: settings)
            } else {
                continue
            }
            try FileSync.copy(source, to: destination.appendingPathComponent(source.lastPathComponent))
        }
    }

    /// The resource bundles of the SwiftPM modules linked into the product.
    private func copyPackageResources(_ target: XcodeBuildPackage.Target, binDirectory: URL, products: URL) throws {
        let modules = linkedModules(target, binDirectory: binDirectory)
        let resources = products.appendingPathComponent(target.settings.value("UNLOCALIZED_RESOURCES_FOLDER_PATH"))
        let bundles = ((try? FileManager.default.contentsOfDirectory(atPath: binDirectory.path)) ?? [])
            .filter { $0.hasSuffix(".bundle") }
        guard !bundles.isEmpty else { return }
        let description = try? Data(contentsOf: binDirectory.appendingPathComponent("description.json"))
        let deploymentTargets = (description.flatMap { try? Self.deploymentTargets(description: $0) }) ?? [:]
        for module in modules.sorted() {
            let accessor = binDirectory.appendingPathComponent("\(module).build/DerivedSources/resource_bundle_accessor.swift")
            guard let source = try? String(contentsOf: accessor, encoding: .utf8) else { continue }
            for bundle in bundles where source.contains(String(reflecting: bundle)) {
                try copyPackageBundle(binDirectory.appendingPathComponent(bundle), module: module,
                                      deploymentTargets: deploymentTargets, to: resources.appendingPathComponent(bundle))
            }
        }
    }

    /// Each Swift module's deployment target, from the `-target` SwiftPM compiles it with (`description.json`).
    static func deploymentTargets(description: Data) throws -> [String: String] {
        struct Description: Decodable {
            struct Command: Decodable {
                var moduleName: String
                var otherArguments: [String]
            }
            var swiftCommands: [String: Command]
        }
        var result: [String: String] = [:]
        for command in try JSONDecoder().decode(Description.self, from: description).swiftCommands.values {
            let arguments = command.otherArguments
            guard let index = arguments.firstIndex(of: "-target"), index + 1 < arguments.count else { continue }
            let os = arguments[index + 1].split(separator: "-").dropFirst(2).first ?? ""
            result[command.moduleName] = String(os.drop { $0.isLetter })
        }
        return result
    }

    /// The SwiftPM modules whose objects SwiftPM links into the product.
    func linkedModules(_ target: XcodeBuildPackage.Target, binDirectory: URL) -> Set<String> {
        let list = binDirectory.appendingPathComponent("\(target.productName).product/Objects.LinkFileList")
        guard let objects = try? String(contentsOf: list, encoding: .utf8) else { return [] }
        return Self.modules(linking: objects, binDirectory: binDirectory)
    }

    /// The modules of a link file list: the `<module>.build` directory under the bin directory
    /// holding each object. Paths above the bin directory may contain `.build` directories too.
    static func modules(linking objects: String, binDirectory: URL) -> Set<String> {
        let prefix = binDirectory.path + "/"
        return Set(objects.split(whereSeparator: \.isNewline).compactMap { line in
            guard line.hasPrefix(prefix), let directory = line.dropFirst(prefix.count).split(separator: "/").first,
                  directory.hasSuffix(".build") else { return nil }
            return String(directory.dropLast(".build".count))
        })
    }

    /// SwiftPM writes resource bundles as plain directories; Xcode gives them a bundle layout and Info.plist.
    private func copyPackageBundle(
        _ source: URL, module: String, deploymentTargets: [String: String], to destination: URL
    ) throws {
        let name = source.deletingPathExtension().lastPathComponent
        let package = name.hasSuffix("_\(module)") ? String(name.dropLast(module.count + 1)) : name
        let contents = plan.platform == .macOS ? destination.appendingPathComponent("Contents") : destination
        try FileSync.copy(source, to: plan.platform == .macOS ? contents.appendingPathComponent("Resources") : contents)
        // Like Xcode, the bundle carries its package's deployment target and the overriding settings.
        let settings = XcodeSettings(levels: [.init(name: "bundle", values: [
            plan.platform.deploymentTargetSettingName: deploymentTargets[module] ?? plan.deploymentTarget,
            "TARGETED_DEVICE_FAMILY": "1,2",
        ])] + plan.overrides)
        var info = XcodeBuildInfoPlist.xcodeKeys(settings: settings, plan: plan)
        info.merge([
            "CFBundleDevelopmentRegion": plan.project.developmentRegion ?? "en",
            "CFBundleIdentifier": "\(package.lowercased()).\(module).resources",
            "CFBundleInfoDictionaryVersion": "6.0",
            "CFBundleName": name,
            "CFBundlePackageType": "BNDL",
        ]) { $1 }
        for (key, setting) in [("CFBundleShortVersionString", "MARKETING_VERSION"), ("CFBundleVersion", "CURRENT_PROJECT_VERSION")]
        where !settings.value(setting).isEmpty {
            info[key] = settings.value(setting)
        }
        try PropertyListSerialization.data(fromPropertyList: info, format: plan.platform == .macOS ? .xml : .binary, options: 0)
            .writeIfChanged(to: contents.appendingPathComponent("Info.plist"))
    }

    /// Embeds the dynamic frameworks and libraries from packages that the executable loads through `@rpath`.
    private func embedPackageLibraries(executable: URL, binDirectory: URL, frameworks: URL) throws {
        let slices = try MachOBinary.inspect([UInt8](try Data(contentsOf: executable)))
        let paths = Set(slices.flatMap(\.dependencies).map(\.path).filter { $0.hasPrefix("@rpath/") })
        for path in paths.sorted() {
            let first = path.dropFirst("@rpath/".count).split(separator: "/").first.map(String.init) ?? ""
            let source = binDirectory.appendingPathComponent(first)
            guard FileManager.default.fileExists(atPath: source.path) else { continue }
            try FileSync.copy(source, to: frameworks.appendingPathComponent(first))
        }
    }

    // MARK: - Scripts

    private func shellScripts(_ target: XcodeBuildPackage.Target, beforeSources: Bool) -> [XcodeProjectDescription.ShellScript] {
        var scripts: [XcodeProjectDescription.ShellScript] = []
        for phase in target.plan.description.buildPhases {
            switch phase {
            case .sources: return beforeSources ? scripts : []
            case .shellScript(let script): scripts.append(script)
            default: break
            }
        }
        return beforeSources ? [] : scripts
    }

    private func run(_ script: XcodeProjectDescription.ShellScript, target: XcodeBuildPackage.Target) async throws {
        guard !script.deploymentPostprocessingOnly || target.settings.bool("DEPLOYMENT_POSTPROCESSING") else { return }
        let settings = target.settings
        let inputs = script.inputPaths.map(settings.expand)
        let outputs = script.outputPaths.map(settings.expand)
        if !script.alwaysOutOfDate, !outputs.isEmpty, Self.isUpToDate(inputs: inputs, outputs: outputs) { return }

        let name = script.name ?? "Run Script"
        var environment = settings.resolved()
        environment["SCRIPT_INPUT_FILE_COUNT"] = String(inputs.count)
        environment["SCRIPT_OUTPUT_FILE_COUNT"] = String(outputs.count)
        for (index, path) in inputs.enumerated() { environment["SCRIPT_INPUT_FILE_\(index)"] = path }
        for (index, path) in outputs.enumerated() { environment["SCRIPT_OUTPUT_FILE_\(index)"] = path }
        let inputLists = script.inputFileListPaths.map(settings.expand)
        let outputLists = script.outputFileListPaths.map(settings.expand)
        environment["SCRIPT_INPUT_FILE_LIST_COUNT"] = String(inputLists.count)
        environment["SCRIPT_OUTPUT_FILE_LIST_COUNT"] = String(outputLists.count)
        for (index, path) in inputLists.enumerated() { environment["SCRIPT_INPUT_FILE_LIST_\(index)"] = path }
        for (index, path) in outputLists.enumerated() { environment["SCRIPT_OUTPUT_FILE_LIST_\(index)"] = path }

        let temp = URL(fileURLWithPath: settings.value("TARGET_TEMP_DIR"), isDirectory: true)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        let digest = SHA256.hash(data: Data((name + script.script).utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
        let file = temp.appendingPathComponent("Script-\(digest).sh")
        try Data(script.script.utf8).writeIfChanged(to: file)
        // Unbuffered, so the line precedes the script's own output.
        FileHandle.standardOutput.write(Data("PhaseScriptExecution \(name) (in target '\(target.plan.name)')\n".utf8))
        let updates = Dictionary(uniqueKeysWithValues: environment.compactMap { key, value in
            Environment.Key(rawValue: key).map { ($0, Optional(value)) }
        })
        let result = try await Subprocess.run(
            .path(FilePath(script.shellPath)), arguments: [file.path],
            environment: .inherit.updating(updates),
            workingDirectory: FilePath(settings.value("SRCROOT")),
            output: .currentStandardOutput, error: .currentStandardError
        )
        guard result.terminationStatus.isSuccess else {
            throw StringError("xcodebuild: error: Command PhaseScriptExecution failed with a nonzero exit code "
                              + "(script '\(name)' in target '\(target.plan.name)')")
        }
    }

    static func isUpToDate(inputs: [String], outputs: [String]) -> Bool {
        func date(_ path: String) -> Date? {
            (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date
        }
        let outputDates = outputs.map(date)
        guard outputDates.allSatisfy({ $0 != nil }), let oldest = outputDates.compactMap({ $0 }).min() else { return false }
        return inputs.allSatisfy { input in date(input).map { $0 <= oldest } ?? false }
    }

    // MARK: - Signing

    private func sign(_ target: XcodeBuildPackage.Target, products: URL) async throws {
        let settings = target.settings
        guard settings.bool("CODE_SIGNING_ALLOWED") else { return }
        let identity = settings.value("CODE_SIGN_IDENTITY")
        guard identity.isEmpty || identity == "-" || identity.hasPrefix("Sign to Run Locally") else {
            FileHandle.standardError.write(Data(
                "xcodebuild: warning: xtool xcodebuild only signs ad hoc; '\(identity)' was not applied to \(target.plan.name)\n".utf8
            ))
            return
        }
        #if os(macOS)
        let path = products.appendingPathComponent(settings.value(target.plan.kind.isBundle ? "WRAPPER_NAME" : "EXECUTABLE_PATH"))
        let result = try await Subprocess.run(
            .path("/usr/bin/codesign"), arguments: ["--force", "--sign", "-", "--timestamp=none", path.path],
            output: .currentStandardOutput, error: .currentStandardError
        )
        guard result.terminationStatus.isSuccess else {
            throw StringError("xcodebuild: error: codesign failed for \(path.path)")
        }
        #endif
    }
}

/// Copies files and directories into products, skipping files that are already identical.
enum FileSync {
    static func copy(_ source: URL, to destination: URL) throws {
        let manager = FileManager.default
        var isDirectory: ObjCBool = false
        guard manager.fileExists(atPath: source.path, isDirectory: &isDirectory) else {
            throw StringError("xcodebuild: error: Build input file cannot be found: '\(source.path)'")
        }
        try manager.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        // Relative links, such as a framework's `Versions/Current`, stay links; absolute ones are followed.
        if let link = try? manager.destinationOfSymbolicLink(atPath: source.path), !link.hasPrefix("/") {
            if (try? manager.destinationOfSymbolicLink(atPath: destination.path)) != link {
                try? manager.removeItem(at: destination)
                try manager.createSymbolicLink(atPath: destination.path, withDestinationPath: link)
            }
            return
        }
        if isDirectory.boolValue {
            var destinationIsDirectory: ObjCBool = false
            if manager.fileExists(atPath: destination.path, isDirectory: &destinationIsDirectory), !destinationIsDirectory.boolValue {
                try manager.removeItem(at: destination)
            }
            try manager.createDirectory(at: destination, withIntermediateDirectories: true)
            let entries = try manager.contentsOfDirectory(atPath: source.path)
            for stale in Set(try manager.contentsOfDirectory(atPath: destination.path)).subtracting(entries) {
                try manager.removeItem(at: destination.appendingPathComponent(stale))
            }
            for entry in entries {
                try copy(source.appendingPathComponent(entry), to: destination.appendingPathComponent(entry))
            }
            return
        }
        let keys: [FileAttributeKey] = [.size, .modificationDate]
        if let current = try? manager.attributesOfItem(atPath: destination.path),
           let original = try? manager.attributesOfItem(atPath: source.path),
           keys.allSatisfy({ (current[$0] as? NSObject) == (original[$0] as? NSObject) }) {
            return
        }
        if manager.fileExists(atPath: destination.path) || (try? manager.destinationOfSymbolicLink(atPath: destination.path)) != nil {
            try manager.removeItem(at: destination)
        }
        try manager.copyItem(at: source, to: destination)
        if let date = try manager.attributesOfItem(atPath: source.path)[.modificationDate] {
            try manager.setAttributes([.modificationDate: date], ofItemAtPath: destination.path)
        }
    }
}
