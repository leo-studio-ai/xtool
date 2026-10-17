import Foundation
import XcodeProjects
import XUtils

/// The SwiftPM package that compiles an Xcode project's targets.
///
/// Each Xcode target becomes a target named after its `PRODUCT_MODULE_NAME`, whose sources
/// are links to the files of the target's Sources phase. An executable product links a stub
/// executable target that depends on it and carries the linker settings, so that `@main`
/// keeps working without SwiftPM's renamed entry point. A `main.swift` target is itself the
/// executable target. Dynamic libraries become dynamic library products. SwiftPM targets have
/// one language, so the C-family sources of a mixed target form a `<module>_C` target beside it.
struct XcodeBuildPackage {
    var plan: XcodeBuildPlan
    /// The package identity that vends each product the targets depend on.
    var productPackages: [String: String]

    enum Language { case swift, c }

    struct Target {
        var plan: XcodeBuildPlan.Target
        var module: String
        var language: Language
        var sources: [URL]
        /// The C-family sources of a target that also has Swift sources.
        var cSources: [URL] = []
        var hasMain: Bool

        var settings: XcodeSettings { plan.settings }
        /// The SwiftPM product whose binary becomes the Xcode product's executable.
        var productName: String { plan.kind == .dynamicLibrary ? module : (hasMainFile ? module : "\(module)_XToolExecutable") }
        /// SwiftPM makes a target with a `main` source file an executable target.
        var hasMainFile: Bool { sources.contains { $0.deletingPathExtension().lastPathComponent == "main" } }
        /// The file SwiftPM writes for `productName`.
        var builtFileName: String { plan.kind == .dynamicLibrary ? "lib\(module).dylib" : productName }
        var cModule: String? { cSources.isEmpty ? nil : "\(module)_C" }
    }

    static let sourceExtensions: [String: Language] = [
        "swift": .swift, "c": .c, "m": .c, "mm": .c, "cc": .c, "cpp": .c, "cxx": .c, "s": .c,
    ]

    static func targets(plan: XcodeBuildPlan) throws -> [Target] {
        try plan.targets.map { target in
            let settings = target.settings
            var sources: [URL] = []
            for case .sources(let files) in target.description.buildPhases {
                for file in files {
                    guard let reference = file.reference, file.platformFilters.isEmpty || file.platformFilters.contains(
                        plan.platform == .macOS ? "macos" : "ios"
                    ) else { continue }
                    let url = resolve(reference.location, settings: settings)
                    if sourceExtensions[url.pathExtension.lowercased()] != nil { sources.append(url) }
                }
            }
            let swiftSources = sources.filter { sourceExtensions[$0.pathExtension.lowercased()] == .swift }
            let cSources = sources.filter { sourceExtensions[$0.pathExtension.lowercased()] == .c }
            let language: Language = swiftSources.isEmpty && !cSources.isEmpty ? .c : .swift
            // ponytail: a textual scan for an entry point; a parser would be exact.
            let hasMain = swiftSources.contains { url in
                url.lastPathComponent == "main.swift"
                    || (try? String(contentsOf: url, encoding: .utf8))?.contains("@main") == true
            } || cSources.contains { url in
                (try? String(contentsOf: url, encoding: .utf8))?.contains(" main(") == true
            }
            let mixed = language == .swift && !cSources.isEmpty
            return Target(plan: target, module: settings.value("PRODUCT_MODULE_NAME"), language: language,
                          sources: mixed ? swiftSources : sources, cSources: mixed ? cSources : [], hasMain: hasMain)
        }
    }

    static func resolve(_ location: XcodeProjectDescription.Location, settings: XcodeSettings) -> URL {
        switch location {
        case .absolute(let path): URL(fileURLWithPath: path)
        case .setting(let name, let path):
            URL(fileURLWithPath: settings.value(name), isDirectory: true).appendingPathComponent(path)
        }
    }

    /// Where a source of the project appears inside the package: its path relative to the
    /// project directory, with `..` spelled `__` so that sources outside it stay distinct.
    static func linkPath(for source: URL, projectDirectory: URL) -> String {
        let base = projectDirectory.standardizedFileURL.pathComponents
        let components = source.standardizedFileURL.pathComponents
        let shared = zip(base, components).prefix { $0 == $1 }.count
        return (Array(repeating: "__", count: base.count - shared) + components.dropFirst(shared)).joined(separator: "/")
    }

    // MARK: - Manifest

    func manifest(targets: [Target]) -> String {
        let dependencies = plan.project.packages.map(Self.dependencyCode)
        var products: [String] = []
        var packageTargets: [String] = []
        for target in targets {
            var packageDependencies = target.plan.description.packageProducts.compactMap { product in
                productPackages[product.name].map { ".product(name: \(product.name.literal), package: \($0.literal))" }
            }
            if let cModule = target.cModule {
                packageDependencies.append(cModule.literal)
                packageTargets.append("""
                .target(
                    name: \(cModule.literal),
                    path: \("Sources/\(cModule)".literal),
                    cSettings: [\(cSettings(target, sources: target.cSources).joined(separator: ", "))]
                )
                """)
            }
            let linker = "linkerSettings: [.unsafeFlags(\(linkerFlags(target).literal))]"
            if target.plan.kind == .dynamicLibrary {
                products.append(".library(name: \(target.module.literal), type: .dynamic, targets: [\(target.module.literal)])")
                packageTargets.append(targetCode(target, kind: "target", dependencies: packageDependencies, extra: [linker]))
            } else if target.hasMainFile {
                products.append(".executable(name: \(target.module.literal), targets: [\(target.module.literal)])")
                packageTargets.append(targetCode(target, kind: "executableTarget", dependencies: packageDependencies,
                                                 extra: [linker]))
            } else {
                products.append(".executable(name: \(target.productName.literal), targets: [\(target.productName.literal)])")
                packageTargets.append(targetCode(target, kind: "target", dependencies: packageDependencies, extra: []))
                packageTargets.append("""
                .executableTarget(
                    name: \(target.productName.literal),
                    dependencies: [\(target.module.literal)],
                    path: \("Stubs/\(target.module)".literal),
                    \(linker)
                )
                """)
            }
        }
        let platform = plan.platform == .macOS ? "macOS" : "iOS"
        return """
        // swift-tools-version: 6.2
        // Generated by xtool xcodebuild from \(plan.project.path.lastPathComponent). Do not edit.
        import PackageDescription

        let package = Package(
            name: \(plan.project.name.literal),
            platforms: [.\(platform)(\(plan.deploymentTarget.literal))],
            products: [
        \(products.map { "        " + $0 }.joined(separator: ",\n"))
            ],
            dependencies: [
        \(dependencies.map { "        " + $0 }.joined(separator: ",\n"))
            ],
            targets: [
        \(packageTargets.joined(separator: ",\n").indented(8))
            ]
        )

        """
    }

    private static func dependencyCode(_ package: XcodeProjectDescription.PackageReference) -> String {
        switch package {
        case .local(let path):
            return ".package(path: \(path.path.literal))"
        case .remote(let url, let requirement):
            let requirementCode = switch requirement {
            case .upToNextMajor(let version): "from: \(version.literal)"
            case .upToNextMinor(let version): ".upToNextMinor(from: \(version.literal))"
            case .range(let from, let to): "\(from.literal)..<\(to.literal)"
            case .exact(let version): "exact: \(version.literal)"
            case .branch(let branch): "branch: \(branch.literal)"
            case .revision(let revision): "revision: \(revision.literal)"
            }
            return ".package(url: \(url.literal), \(requirementCode))"
        }
    }

    private func targetCode(_ target: Target, kind: String, dependencies: [String], extra: [String]) -> String {
        var arguments = [
            "name: \(target.module.literal)",
            "dependencies: [\(dependencies.joined(separator: ", "))]",
            "path: \("Sources/\(target.module)".literal)",
        ]
        switch target.language {
        case .swift: arguments.append("swiftSettings: [\(swiftSettings(target).joined(separator: ", "))]")
        case .c: arguments.append("cSettings: [\(cSettings(target, sources: target.sources).joined(separator: ", "))]")
        }
        arguments += extra
        return ".\(kind)(\n" + arguments.joined(separator: ",\n").indented(4) + "\n)"
    }

    func swiftSettings(_ target: Target) -> [String] {
        let settings = target.settings
        var result = settings.list("SWIFT_ACTIVE_COMPILATION_CONDITIONS").map { ".define(\($0.literal))" }
        let version = settings.value("SWIFT_LANGUAGE_VERSION").isEmpty
            ? settings.value("SWIFT_VERSION") : settings.value("SWIFT_LANGUAGE_VERSION")
        switch version.split(separator: ".").prefix(2).joined(separator: ".") {
        case "6", "6.0": result.append(".swiftLanguageMode(.v6)")
        case "5", "5.0": result.append(".swiftLanguageMode(.v5)")
        case "4.2": result.append(".swiftLanguageMode(.v4_2)")
        case "4", "4.0": result.append(".swiftLanguageMode(.v4)")
        default: break
        }
        var features = settings.keys.filter { $0.hasPrefix("SWIFT_UPCOMING_FEATURE_") && settings.bool($0) }
            .map { String($0.dropFirst("SWIFT_UPCOMING_FEATURE_".count)) }
        if settings.bool("SWIFT_APPROACHABLE_CONCURRENCY") {
            features += ["InferIsolatedConformances", "NonisolatedNonsendingByDefault"]
        }
        result += Set(features).sorted().map { ".enableUpcomingFeature(\(Self.upcomingFeatureName($0).literal))" }
        if settings.value("SWIFT_DEFAULT_ACTOR_ISOLATION") == "MainActor" {
            result.append(".defaultIsolation(MainActor.self)")
        }
        var flags = settings.list("OTHER_SWIFT_FLAGS")
        switch settings.value("SWIFT_STRICT_CONCURRENCY") {
        case "targeted", "complete": flags.append("-strict-concurrency=\(settings.value("SWIFT_STRICT_CONCURRENCY"))")
        default: break
        }
        if settings.bool("APPLICATION_EXTENSION_API_ONLY") { flags.append("-application-extension") }
        flags += clangImporterFlags(target).flatMap { ["-Xcc", $0] }
        if !flags.isEmpty { result.append(".unsafeFlags(\(flags.literal))") }
        return result
    }

    /// Xcode spells a few upcoming features differently in build settings than the compiler does.
    static func upcomingFeatureName(_ setting: String) -> String {
        let known = [
            "CONCISE_MAGIC_FILE": "ConciseMagicFile", "FORWARD_TRAILING_CLOSURES": "ForwardTrailingClosures",
            "BARE_SLASH_REGEX_LITERALS": "BareSlashRegexLiterals", "EXISTENTIAL_ANY": "ExistentialAny",
            "IMPLICIT_OPEN_EXISTENTIALS": "ImplicitOpenExistentials",
            "DISABLE_OUTWARD_ACTOR_ISOLATION": "DisableOutwardActorInference",
            "IMPORT_OBJC_FORWARD_DECLS": "ImportObjcForwardDeclarations", "INFER_SENDABLE_FROM_CAPTURES": "InferSendableFromCaptures",
            "GLOBAL_CONCURRENCY": "GlobalConcurrency", "ISOLATED_DEFAULT_VALUES": "IsolatedDefaultValues",
            "REGION_BASED_ISOLATION": "RegionBasedIsolation", "DYNAMIC_ACTOR_ISOLATION": "DynamicActorIsolation",
            "GLOBAL_ACTOR_ISOLATED_TYPES_USABILITY": "GlobalActorIsolatedTypesUsability",
            "INFER_ISOLATED_CONFORMANCES": "InferIsolatedConformances", "NONISOLATED_NONSENDING_BY_DEFAULT":
                "NonisolatedNonsendingByDefault", "MEMBER_IMPORT_VISIBILITY": "MemberImportVisibility",
            "INTERNAL_IMPORTS_BY_DEFAULT": "InternalImportsByDefault",
        ]
        return known[setting] ?? setting
    }

    func cSettings(_ target: Target, sources: [URL]) -> [String] {
        let settings = target.settings
        var result = settings.list("GCC_PREPROCESSOR_DEFINITIONS").map { definition in
            let parts = definition.split(separator: "=", maxSplits: 1).map(String.init)
            return parts.count == 2 ? ".define(\(parts[0].literal), to: \(parts[1].literal))" : ".define(\(definition.literal))"
        }
        var flags = settings.list("OTHER_CFLAGS")
        flags += (settings.list("HEADER_SEARCH_PATHS") + settings.list("USER_HEADER_SEARCH_PATHS")).map { "-I\($0)" }
        // Sources are links; quoted includes still resolve next to the original files.
        flags += Set(sources.map { $0.deletingLastPathComponent().path }).sorted().map { "-I\($0)" }
        if settings.bool("GCC_SYMBOLS_PRIVATE_EXTERN") { flags.append("-fvisibility=hidden") }
        if case let standard = settings.value("GCC_C_LANGUAGE_STANDARD"), !standard.isEmpty, standard != "compiler-default" {
            flags.append("-std=\(standard)")
        }
        if settings.bool("CLANG_ENABLE_OBJC_ARC") { flags.append("-fobjc-arc") }
        if settings.bool("APPLICATION_EXTENSION_API_ONLY") { flags.append("-fapplication-extension") }
        if !flags.isEmpty { result.append(".unsafeFlags(\(flags.literal))") }
        return result
    }

    /// Preprocessor definitions and header search paths reach Swift's Clang importer too.
    private func clangImporterFlags(_ target: Target) -> [String] {
        let settings = target.settings
        return settings.list("GCC_PREPROCESSOR_DEFINITIONS").map { "-D\($0)" }
            + settings.list("HEADER_SEARCH_PATHS").map { "-I\($0)" }
    }

    /// Flags for the Swift driver, which links SwiftPM products.
    func linkerFlags(_ target: Target) -> [String] {
        let settings = target.settings
        var flags = Self.driverLinkerFlags(settings.list("OTHER_LDFLAGS"))
        for case .frameworks(let files) in target.plan.description.buildPhases {
            for file in files {
                guard let reference = file.reference, case .setting("SDKROOT", let path) = reference.location else { continue }
                let name = URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
                switch URL(fileURLWithPath: path).pathExtension {
                case "framework":
                    flags += file.attributes.contains("Weak")
                        ? ["-Xlinker", "-weak_framework", "-Xlinker", name] : ["-framework", name]
                case "tbd", "dylib":
                    flags.append("-l" + name.dropFirst(name.hasPrefix("lib") ? 3 : 0))
                default: break
                }
            }
        }
        flags += settings.list("LD_RUNPATH_SEARCH_PATHS").flatMap { ["-Xlinker", "-rpath", "-Xlinker", $0] }
        if settings.bool("APPLICATION_EXTENSION_API_ONLY") { flags += ["-Xlinker", "-application_extension"] }
        let entryPoint = settings.value("LD_ENTRY_POINT")
        if !entryPoint.isEmpty && !target.hasMain {
            flags += ["-framework", "Foundation", "-Xlinker", "-e", "-Xlinker", entryPoint]
        }
        if target.plan.kind == .dynamicLibrary {
            flags += ["-Xlinker", "-install_name", "-Xlinker", settings.value("LD_DYLIB_INSTALL_NAME")]
        }
        flags += ["-Xlinker", "-dependency_info", "-Xlinker", Self.linkerDependencyInfo(settings).path]
        return flags
    }

    /// The linker's record of its inputs; App Intents extraction reads it to see whether AppIntents is linked.
    static func linkerDependencyInfo(_ settings: XcodeSettings) -> URL {
        URL(fileURLWithPath: settings.value("TARGET_TEMP_DIR"))
            .appendingPathComponent("\(settings.value("PRODUCT_NAME"))_dependency_info.dat")
    }

    /// `OTHER_LDFLAGS` are written for clang; the Swift driver only understands a few of them directly.
    static func driverLinkerFlags(_ flags: [String]) -> [String] {
        let linkerArgumentCounts = [
            "-weak_framework": 1, "-reexport_framework": 1, "-weak_library": 1, "-e": 1, "-rpath": 1,
            "-install_name": 1, "-exported_symbols_list": 1, "-unexported_symbols_list": 1, "-sectcreate": 3,
            "-alias": 2, "-u": 1, "-force_load": 1, "-filelist": 1, "-order_file": 1, "-undefined": 1,
            "-current_version": 1, "-compatibility_version": 1, "-umbrella": 1,
        ]
        var result: [String] = []
        var index = 0
        while index < flags.count {
            let flag = flags[index]
            index += 1
            if flag == "-framework" || flag == "-Xlinker" {
                result.append(flag)
                if index < flags.count { result.append(flags[index]); index += 1 }
            } else if flag.hasPrefix("-Wl,") {
                result += flag.dropFirst(4).split(separator: ",").flatMap { ["-Xlinker", String($0)] }
            } else if flag.hasPrefix("-l") || flag.hasPrefix("-L") || flag.hasPrefix("-F") || !flag.hasPrefix("-") {
                result.append(flag)
            } else {
                result += ["-Xlinker", flag]
                for _ in 0..<(linkerArgumentCounts[flag] ?? 0) where index < flags.count {
                    result += ["-Xlinker", flags[index]]
                    index += 1
                }
            }
        }
        return result
    }

    // MARK: - Writing

    /// Writes the manifest and source links, touching only files whose contents change.
    func write(to directory: URL, targets: [Target]) throws {
        let manager = FileManager.default
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data(manifest(targets: targets).utf8).writeIfChanged(to: directory.appendingPathComponent("Package.swift"))
        for (folder, entries) in [
            ("Sources", targets.flatMap { [$0.module] + ($0.cModule.map { [$0] } ?? []) }),
            ("Stubs", targets.filter { !$0.hasMainFile && $0.plan.kind != .dynamicLibrary }.map(\.module)),
        ] {
            let root = directory.appendingPathComponent(folder, isDirectory: true)
            let stale = Set((try? manager.contentsOfDirectory(atPath: root.path)) ?? []).subtracting(entries)
            for name in stale { try manager.removeItem(at: root.appendingPathComponent(name)) }
        }
        for target in targets {
            let root = directory.appendingPathComponent("Sources/\(target.module)", isDirectory: true)
            var wanted: [String: URL] = [:]
            for source in target.sources {
                wanted[Self.linkPath(for: source, projectDirectory: plan.project.projectDirectory)] = source
            }
            try syncLinks(in: root, to: wanted)
            if let cModule = target.cModule {
                let links = Dictionary(uniqueKeysWithValues: target.cSources.map {
                    (Self.linkPath(for: $0, projectDirectory: plan.project.projectDirectory), $0)
                })
                try syncLinks(in: directory.appendingPathComponent("Sources/\(cModule)", isDirectory: true), to: links)
            }
            // SwiftPM rejects a C-family library target without a public headers directory.
            for module in [target.language == .c && !target.hasMainFile ? target.module : nil, target.cModule].compactMap({ $0 }) {
                try manager.createDirectory(at: directory.appendingPathComponent("Sources/\(module)/include"),
                                            withIntermediateDirectories: true)
            }
            if !target.hasMainFile && target.plan.kind != .dynamicLibrary {
                let stub = directory.appendingPathComponent("Stubs/\(target.module)", isDirectory: true)
                try manager.createDirectory(at: stub, withIntermediateDirectories: true)
                try Data().writeIfChanged(to: stub.appendingPathComponent("stub.c"))
            }
        }
    }

    private func syncLinks(in root: URL, to wanted: [String: URL]) throws {
        let manager = FileManager.default
        try manager.createDirectory(at: root, withIntermediateDirectories: true)
        if let enumerator = manager.enumerator(atPath: root.path) {
            for case let path as String in enumerator {
                let url = root.appendingPathComponent(path)
                guard let destination = try? manager.destinationOfSymbolicLink(atPath: url.path) else { continue }
                if wanted[path]?.path != destination { try manager.removeItem(at: url) }
            }
        }
        for (path, source) in wanted {
            let link = root.appendingPathComponent(path)
            guard (try? manager.destinationOfSymbolicLink(atPath: link.path)) != source.path else { continue }
            try manager.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
            try manager.createSymbolicLink(atPath: link.path, withDestinationPath: source.path)
        }
    }
}

extension String {
    fileprivate var literal: String { String(reflecting: self) }

    fileprivate func indented(_ count: Int) -> String {
        split(separator: "\n", omittingEmptySubsequences: false)
            .map { $0.isEmpty ? "" : String(repeating: " ", count: count) + $0 }.joined(separator: "\n")
    }
}

extension Array where Element == String {
    fileprivate var literal: String { "[" + map(\.literal).joined(separator: ", ") + "]" }
}
