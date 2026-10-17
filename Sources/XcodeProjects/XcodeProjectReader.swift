import Foundation
private import XcodeProj

/// A read-only, Sendable view of an `.xcodeproj` with exactly what an `xcodebuild`-compatible
/// build needs. Paths stay symbolic where Xcode resolves them through build settings.
public struct XcodeProjectDescription: Sendable {
    /// The `.xcodeproj` bundle.
    public var path: URL
    public var name: String
    /// `PROJECT_DIR` / `SRCROOT`: the project's directory plus `projectDirPath`.
    public var projectDirectory: URL
    public var configurations: [Configuration]
    public var defaultConfigurationName: String?
    public var developmentRegion: String?
    public var targets: [Target]
    public var packages: [PackageReference]
    public var schemes: [Scheme]

    public struct Configuration: Sendable {
        public var name: String
        public var settings: [String: SettingValue]
        public var baseConfiguration: URL?

        public init(name: String, settings: [String: SettingValue], baseConfiguration: URL? = nil) {
            self.name = name
            self.settings = settings
            self.baseConfiguration = baseConfiguration
        }
    }

    public enum SettingValue: Sendable, Hashable {
        case string(String)
        case array([String])
    }

    public struct Target: Sendable {
        public var name: String
        /// For example `com.apple.product-type.application`. Empty for aggregate targets.
        public var productType: String
        public var productName: String?
        public var configurations: [Configuration]
        public var buildPhases: [BuildPhase]
        /// Names of targets in this project that build first.
        public var dependencies: [String]
        public var packageProducts: [PackageProduct]

        public init(
            name: String, productType: String, productName: String? = nil, configurations: [Configuration],
            buildPhases: [BuildPhase] = [], dependencies: [String] = [], packageProducts: [PackageProduct] = []
        ) {
            self.name = name
            self.productType = productType
            self.productName = productName
            self.configurations = configurations
            self.buildPhases = buildPhases
            self.dependencies = dependencies
            self.packageProducts = packageProducts
        }
    }

    public struct PackageProduct: Sendable, Hashable {
        public var name: String
        /// The remote package's repository URL; `nil` for products of local packages.
        public var repositoryURL: String?

        public init(name: String, repositoryURL: String? = nil) {
            self.name = name
            self.repositoryURL = repositoryURL
        }
    }

    public enum PackageReference: Sendable, Hashable {
        case local(path: URL)
        case remote(url: String, requirement: Requirement)

        public enum Requirement: Sendable, Hashable {
            case upToNextMajor(String)
            case upToNextMinor(String)
            case range(from: String, to: String)
            case exact(String)
            case branch(String)
            case revision(String)
        }
    }

    public enum BuildPhase: Sendable {
        case sources([BuildFile])
        case resources([BuildFile])
        case frameworks([BuildFile])
        case headers([BuildFile])
        case copyFiles(CopyFiles)
        case shellScript(ShellScript)
    }

    public struct BuildFile: Sendable {
        public var reference: FileReference?
        /// The project target whose product `reference` names, such as an embedded extension.
        public var productTarget: String?
        /// Set for package products linked in a frameworks phase.
        public var packageProduct: PackageProduct?
        public var compilerFlags: String?
        public var attributes: [String]
        public var platformFilters: [String]

        public init(
            reference: FileReference?, productTarget: String? = nil, packageProduct: PackageProduct? = nil,
            compilerFlags: String? = nil, attributes: [String] = [], platformFilters: [String] = []
        ) {
            self.reference = reference
            self.productTarget = productTarget
            self.packageProduct = packageProduct
            self.compilerFlags = compilerFlags
            self.attributes = attributes
            self.platformFilters = platformFilters
        }
    }

    public struct FileReference: Sendable, Hashable {
        public var location: Location
        /// `explicitFileType` or `lastKnownFileType`.
        public var fileType: String?
        /// Localized variants of a variant group, as region and location.
        public var variants: [Variant]

        public init(location: Location, fileType: String? = nil, variants: [Variant] = []) {
            self.location = location
            self.fileType = fileType
            self.variants = variants
        }

        public struct Variant: Sendable, Hashable {
            public var region: String
            public var location: Location

            public init(region: String, location: Location) {
                self.region = region
                self.location = location
            }
        }

        public var name: String { variants.first.map { URL(fileURLWithPath: $0.location.path).lastPathComponent }
            ?? URL(fileURLWithPath: location.path).lastPathComponent }

        /// Folder references copy as a whole directory.
        public var isFolderReference: Bool { fileType == "folder" }
    }

    /// A path relative to an absolute directory or to a build setting such as `BUILT_PRODUCTS_DIR`.
    public enum Location: Sendable, Hashable {
        case absolute(String)
        case setting(String, path: String)

        public var path: String {
            switch self {
            case .absolute(let path), .setting(_, let path): path
            }
        }
    }

    public struct CopyFiles: Sendable {
        public var name: String?
        /// One of Xcode's `dstSubfolderSpec` values: `16` products directory, `13` plug-ins, ...
        public var destinationSpec: UInt
        public var destinationPath: String
        public var files: [BuildFile]
        public var deploymentPostprocessingOnly: Bool

        public init(
            name: String?, destinationSpec: UInt, destinationPath: String, files: [BuildFile],
            deploymentPostprocessingOnly: Bool = false
        ) {
            self.name = name
            self.destinationSpec = destinationSpec
            self.destinationPath = destinationPath
            self.files = files
            self.deploymentPostprocessingOnly = deploymentPostprocessingOnly
        }
    }

    public struct ShellScript: Sendable {
        public var name: String?
        public var shellPath: String
        public var script: String
        public var inputPaths: [String]
        public var outputPaths: [String]
        public var inputFileListPaths: [String]
        public var outputFileListPaths: [String]
        public var alwaysOutOfDate: Bool
        public var deploymentPostprocessingOnly: Bool

        public init(
            name: String?, shellPath: String = "/bin/sh", script: String, inputPaths: [String] = [],
            outputPaths: [String] = [], inputFileListPaths: [String] = [], outputFileListPaths: [String] = [],
            alwaysOutOfDate: Bool = false, deploymentPostprocessingOnly: Bool = false
        ) {
            self.name = name
            self.shellPath = shellPath
            self.script = script
            self.inputPaths = inputPaths
            self.outputPaths = outputPaths
            self.inputFileListPaths = inputFileListPaths
            self.outputFileListPaths = outputFileListPaths
            self.alwaysOutOfDate = alwaysOutOfDate
            self.deploymentPostprocessingOnly = deploymentPostprocessingOnly
        }
    }

    public struct Scheme: Sendable {
        public var name: String
        public var entries: [Entry]
        /// The configuration of the scheme's Run action, which `xcodebuild build` uses by default.
        public var launchConfiguration: String?

        public init(name: String, entries: [Entry], launchConfiguration: String? = nil) {
            self.name = name
            self.entries = entries
            self.launchConfiguration = launchConfiguration
        }

        public struct Entry: Sendable {
            public var targetName: String
            public var buildForRunning: Bool

            public init(targetName: String, buildForRunning: Bool) {
                self.targetName = targetName
                self.buildForRunning = buildForRunning
            }
        }
    }
}

extension XcodeProjectDescription {
    /// Reads a project bundle. Throws when the project cannot be parsed.
    public init(contentsOf url: URL) throws {
        let project = try XcodeProj(pathString: url.path)
        guard let root = project.pbxproj.rootObject else {
            throw ReaderError("Project has no root object: \(url.path)")
        }
        let projectDirectory = url.deletingLastPathComponent()
            .appendingPathComponent(root.projectDirPath, isDirectory: true).standardizedFileURL
        var products: [ObjectIdentifier: String] = [:]
        for target in root.targets {
            if let product = target.product { products[ObjectIdentifier(product)] = target.name }
        }
        let resolver = PathResolver(sourceRoot: projectDirectory.path, productTargets: products)

        self.path = url
        self.name = url.deletingPathExtension().lastPathComponent
        self.projectDirectory = projectDirectory
        self.developmentRegion = root.developmentRegion
        self.configurations = try Self.configurations(root.buildConfigurationList, resolver: resolver)
        self.defaultConfigurationName = root.buildConfigurationList?.defaultConfigurationName
        self.packages = root.localPackages.map {
            .local(path: projectDirectory.appendingPathComponent($0.relativePath).standardizedFileURL)
        }
            + root.remotePackages.compactMap { package in
                guard let url = package.repositoryURL, let requirement = package.versionRequirement else { return nil }
                return .remote(url: url, requirement: Self.requirement(requirement))
            }
        self.targets = try root.targets.map { try Self.target($0, resolver: resolver) }
        var schemes = project.sharedData?.schemes ?? []
        for user in project.userData {
            schemes += user.schemes.filter { scheme in !schemes.contains { $0.name == scheme.name } }
        }
        self.schemes = schemes.map { scheme in
            Scheme(
                name: scheme.name,
                entries: (scheme.buildAction?.buildActionEntries ?? []).map {
                    .init(targetName: $0.buildableReference.blueprintName, buildForRunning: $0.buildFor.contains(.running))
                },
                launchConfiguration: scheme.launchAction?.buildConfiguration
            )
        }
    }

    private static func requirement(_ requirement: XCRemoteSwiftPackageReference.VersionRequirement) -> PackageReference.Requirement {
        switch requirement {
        case .upToNextMajorVersion(let version): .upToNextMajor(version)
        case .upToNextMinorVersion(let version): .upToNextMinor(version)
        case .range(let from, let to): .range(from: from, to: to)
        case .exact(let version): .exact(version)
        case .branch(let branch): .branch(branch)
        case .revision(let revision): .revision(revision)
        }
    }

    private static func configurations(_ list: XCConfigurationList?, resolver: PathResolver) throws -> [Configuration] {
        try (list?.buildConfigurations ?? []).map { configuration in
            var base: URL?
            if let reference = configuration.baseConfiguration {
                if case .absolute(let path) = try resolver.location(of: reference) { base = URL(fileURLWithPath: path) }
            }
            return Configuration(
                name: configuration.name,
                settings: configuration.buildSettings.mapValues {
                    switch $0 {
                    case .string(let value): .string(value)
                    case .array(let values): .array(values)
                    }
                },
                baseConfiguration: base
            )
        }
    }

    private static func target(_ target: PBXTarget, resolver: PathResolver) throws -> Target {
        let phases: [BuildPhase] = try target.buildPhases.compactMap { phase in
            let files = try (phase.files ?? []).map { try buildFile($0, resolver: resolver) }
            switch phase {
            case let script as PBXShellScriptBuildPhase:
                return .shellScript(ShellScript(
                    name: script.name, shellPath: script.shellPath ?? "/bin/sh", script: script.shellScript ?? "",
                    inputPaths: script.inputPaths, outputPaths: script.outputPaths,
                    inputFileListPaths: script.inputFileListPaths ?? [],
                    outputFileListPaths: script.outputFileListPaths ?? [],
                    alwaysOutOfDate: script.alwaysOutOfDate,
                    deploymentPostprocessingOnly: script.runOnlyForDeploymentPostprocessing
                ))
            case let copy as PBXCopyFilesBuildPhase:
                return .copyFiles(CopyFiles(
                    name: copy.name, destinationSpec: copy.dstSubfolderSpec?.rawValue ?? 0,
                    destinationPath: copy.dstPath ?? "", files: files,
                    deploymentPostprocessingOnly: copy.runOnlyForDeploymentPostprocessing
                ))
            case is PBXSourcesBuildPhase: return .sources(files)
            case is PBXResourcesBuildPhase: return .resources(files)
            case is PBXFrameworksBuildPhase: return .frameworks(files)
            case is PBXHeadersBuildPhase: return .headers(files)
            default: return nil
            }
        }
        return Target(
            name: target.name,
            productType: target.productType?.rawValue ?? "",
            productName: target.productName,
            configurations: try configurations(target.buildConfigurationList, resolver: resolver),
            buildPhases: phases,
            dependencies: target.dependencies.compactMap { $0.target?.name ?? $0.name },
            packageProducts: (target.packageProductDependencies ?? []).map {
                PackageProduct(name: $0.productName, repositoryURL: $0.package?.repositoryURL)
            }
        )
    }

    private static func buildFile(_ file: PBXBuildFile, resolver: PathResolver) throws -> BuildFile {
        let settings = file.settings ?? [:]
        let attributes: [String]
        if case .array(let values)? = settings["ATTRIBUTES"] { attributes = values } else { attributes = [] }
        var compilerFlags: String?
        if case .string(let value)? = settings["COMPILER_FLAGS"] { compilerFlags = value }
        return BuildFile(
            reference: try file.file.map { try resolver.reference($0) },
            productTarget: file.file.flatMap { resolver.productTargets[ObjectIdentifier($0)] },
            packageProduct: file.product.map { PackageProduct(name: $0.productName, repositoryURL: $0.package?.repositoryURL) },
            compilerFlags: compilerFlags,
            attributes: attributes,
            platformFilters: file.platformFilters ?? file.platformFilter.map { [$0] } ?? []
        )
    }
}

public struct ReaderError: Error, CustomStringConvertible {
    public var description: String
    init(_ description: String) { self.description = description }
}

/// Resolves `<group>` paths through parent groups; other source trees stay symbolic.
private struct PathResolver {
    var sourceRoot: String
    /// Product file references by object, mapped to the target that builds them.
    var productTargets: [ObjectIdentifier: String]

    func reference(_ element: PBXFileElement) throws -> XcodeProjectDescription.FileReference {
        let type = (element as? PBXFileReference).flatMap { $0.explicitFileType ?? $0.lastKnownFileType }
        if let group = element as? PBXVariantGroup {
            let variants = try group.children.map { child in
                let path = child.path ?? child.name ?? ""
                let region = path.split(separator: "/").first.map { String($0).replacingOccurrences(of: ".lproj", with: "") }
                    ?? child.name ?? "Base"
                return XcodeProjectDescription.FileReference.Variant(region: region, location: try location(of: child))
            }
            let firstType = (group.children.first as? PBXFileReference).flatMap { $0.explicitFileType ?? $0.lastKnownFileType }
            return .init(location: try location(of: group), fileType: firstType, variants: variants)
        }
        return .init(location: try location(of: element), fileType: type)
    }

    func location(of element: PBXFileElement) throws -> XcodeProjectDescription.Location {
        let path = element.path ?? ""
        switch element.sourceTree {
        case .absolute: return .absolute(path)
        case .sourceRoot: return .absolute(join(sourceRoot, path))
        case .buildProductsDir: return .setting("BUILT_PRODUCTS_DIR", path: path)
        case .sdkRoot: return .setting("SDKROOT", path: path)
        case .developerDir: return .setting("DEVELOPER_DIR", path: path)
        case .custom(let name): return .setting(name, path: path)
        case .group, .some(.none), nil:
            guard let parent = element.parent else {
                return .absolute(try element.fullPath(sourceRoot: sourceRoot) ?? join(sourceRoot, path))
            }
            // A variant group's children are relative to the variant group's own parent.
            let base = try parent is PBXVariantGroup
                ? parent.parent.map(location(of:)) ?? .absolute(sourceRoot) : location(of: parent)
            switch base {
            case .absolute(let base): return .absolute(join(base, element is PBXVariantGroup ? element.name ?? "" : path))
            case .setting(let name, let base): return .setting(name, path: join(base, path))
            }
        }
    }

    private func join(_ base: String, _ path: String) -> String {
        if path.hasPrefix("/") { return path }
        if path.isEmpty { return base }
        return URL(fileURLWithPath: base, isDirectory: true).appendingPathComponent(path).standardizedFileURL.path
    }
}
