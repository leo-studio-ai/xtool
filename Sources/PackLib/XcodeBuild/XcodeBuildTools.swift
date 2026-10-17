import AssetKit
import Foundation
import Dependencies
import XUtils
import Subprocess

/// The Apple-specific tools an `xcodebuild`-compatible build needs beyond the Swift toolchain.
///
/// On macOS the live value prefers Xcode's own tools when they are installed. Each tool is a
/// separate closure so that hosts without Xcode (Linux) can supply their own implementation of
/// exactly the tools they lack.
public struct XcodeBuildTools: Sendable {
    /// Compiles asset catalogs into `Assets.car` (plus `.icns` and loose icon files) in
    /// `request.outputDirectory`, returning the partial Info.plist (property list data) to merge into the product's.
    public var compileAssetCatalogs: @Sendable (_ request: AssetCatalogRequest) async throws -> Data

    /// Writes `Metadata.appintents` into `request.outputDirectory` when the product declares App Intents.
    public var extractAppIntentsMetadata: @Sendable (_ request: AppIntentsMetadataRequest) async throws -> Void

    /// Extra Swift compiler flags that make toolchain macro plugins available which the selected
    /// Swift toolchain lacks, such as `-load-plugin-executable <path>#PreviewsMacros` for `#Preview`.
    public var swiftPluginFlags: @Sendable (_ platform: XcodeBuildDestination.Platform) async throws -> [String]

    /// Creates `output` (a `.dSYM` bundle) from the debug information of `binary`.
    public var generateDSYM: @Sendable (_ binary: URL, _ output: URL) async throws -> Void

    /// Combines single-architecture Mach-O files into one universal file.
    public var createUniversalBinary: @Sendable (_ inputs: [URL], _ output: URL) async throws -> Void

    /// Describes the SDK the build compiles against, for `SDKROOT` and the Info.plist `DT*` keys.
    public var sdk: @Sendable (_ platform: XcodeBuildDestination.Platform) async throws -> SDKDescription

    public init(
        compileAssetCatalogs: @escaping @Sendable (AssetCatalogRequest) async throws -> Data,
        extractAppIntentsMetadata: @escaping @Sendable (AppIntentsMetadataRequest) async throws -> Void,
        swiftPluginFlags: @escaping @Sendable (XcodeBuildDestination.Platform) async throws -> [String],
        generateDSYM: @escaping @Sendable (URL, URL) async throws -> Void,
        createUniversalBinary: @escaping @Sendable ([URL], URL) async throws -> Void,
        sdk: @escaping @Sendable (XcodeBuildDestination.Platform) async throws -> SDKDescription
    ) {
        self.compileAssetCatalogs = compileAssetCatalogs
        self.extractAppIntentsMetadata = extractAppIntentsMetadata
        self.swiftPluginFlags = swiftPluginFlags
        self.generateDSYM = generateDSYM
        self.createUniversalBinary = createUniversalBinary
        self.sdk = sdk
    }
}

public struct AssetCatalogRequest: Sendable {
    /// Every `.xcassets` of one target; they compile into one `Assets.car`.
    public var catalogs: [URL]
    public var platform: XcodeBuildDestination.Platform
    public var deploymentTarget: String
    /// `ASSETCATALOG_COMPILER_APPICON_NAME`, when set.
    public var appIconName: String?
    /// `ASSETCATALOG_COMPILER_GLOBAL_ACCENT_COLOR_NAME`, when set.
    public var accentColorName: String?
    /// actool's `--target-device` values, from `TARGETED_DEVICE_FAMILY` (`mac`, `iphone`, `ipad`).
    public var targetDevices: [String]
    public var developmentRegion: String
    public var outputDirectory: URL

    public init(
        catalogs: [URL], platform: XcodeBuildDestination.Platform, deploymentTarget: String, appIconName: String?,
        accentColorName: String?, targetDevices: [String], developmentRegion: String, outputDirectory: URL
    ) {
        self.catalogs = catalogs
        self.platform = platform
        self.deploymentTarget = deploymentTarget
        self.appIconName = appIconName
        self.accentColorName = accentColorName
        self.targetDevices = targetDevices
        self.developmentRegion = developmentRegion
        self.outputDirectory = outputDirectory
    }
}

public struct AppIntentsMetadataRequest: Sendable {
    public var moduleName: String
    public var bundleIdentifier: String
    public var platform: XcodeBuildDestination.Platform
    public var deploymentTarget: String
    /// The versioned target triple, e.g. `arm64-apple-macos26.0`.
    public var targetTriple: String
    /// The linked product executable, or for a module's own metadata, one of its object files.
    public var binary: URL
    public var sourceFiles: [URL]
    /// `.swiftconstvalues` files emitted while compiling `sourceFiles` with `-emit-const-values`.
    public var constValueFiles: [URL]
    /// `extract.actionsdata` files of the modules the product links.
    public var dependencyMetadataFiles: [URL]
    /// The product's resources directory, or a module's `<module>.appintents`; receives `Metadata.appintents`.
    public var outputDirectory: URL
    /// Scratch space for intermediate files.
    public var temporaryDirectory: URL
    /// The linker's `-dependency_info` output for `binary`, which tells whether the product links AppIntents.
    public var linkerDependencyInfo: URL?

    public init(
        moduleName: String, bundleIdentifier: String, platform: XcodeBuildDestination.Platform, deploymentTarget: String,
        targetTriple: String, binary: URL, sourceFiles: [URL], constValueFiles: [URL], dependencyMetadataFiles: [URL],
        outputDirectory: URL, temporaryDirectory: URL, linkerDependencyInfo: URL? = nil
    ) {
        self.moduleName = moduleName
        self.bundleIdentifier = bundleIdentifier
        self.platform = platform
        self.deploymentTarget = deploymentTarget
        self.targetTriple = targetTriple
        self.binary = binary
        self.sourceFiles = sourceFiles
        self.constValueFiles = constValueFiles
        self.dependencyMetadataFiles = dependencyMetadataFiles
        self.outputDirectory = outputDirectory
        self.temporaryDirectory = temporaryDirectory
        self.linkerDependencyInfo = linkerDependencyInfo
    }
}

public struct SDKDescription: Sendable, Equatable {
    public var path: URL
    /// For example `26.5`.
    public var version: String
    /// The SDK's `ProductBuildVersion`, e.g. `25F70`; nil when unknown.
    public var build: String?
    /// The Xcode version as `DTXcode` spells it (`2660`) and its build, when built by an installed Xcode.
    public var xcodeVersion: String?
    public var xcodeBuild: String?
    /// The build host's OS build (`BuildMachineOSBuild`), on macOS hosts.
    public var hostOSBuild: String?

    public init(
        path: URL, version: String, build: String? = nil, xcodeVersion: String? = nil, xcodeBuild: String? = nil,
        hostOSBuild: String? = nil
    ) {
        self.path = path
        self.version = version
        self.build = build
        self.xcodeVersion = xcodeVersion
        self.xcodeBuild = xcodeBuild
        self.hostOSBuild = hostOSBuild
    }
}

extension XcodeBuildTools: DependencyKey {
    public static var liveValue: XcodeBuildTools {
        #if os(macOS)
        .xcode
        #else
        (try? DarwinSDK.current()).flatMap { $0 }.map(XcodeBuildTools.darwinSDK) ?? .unavailable
        #endif
    }

    public static let testValue = unavailable

    /// Compiles with AssetKit, which runs on any host. Only the app icon set the target names is compiled.
    public static func compileAssetCatalogsWithAssetKit(_ request: AssetCatalogRequest) async throws -> Data {
        let catalog = FileManager.default.temporaryDirectory
            .appendingPathComponent("xtool-assets-\(UUID().uuidString)/Assets.xcassets", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: catalog.deletingLastPathComponent()) }
        try mergeAssetCatalogs(request.catalogs, appIconName: request.appIconName, into: catalog)
        let compiler = XCAssetCompiler(
            platform: request.platform == .macOS ? .macOS : .iOS, deploymentTarget: request.deploymentTarget,
            targetDevices: Set(request.targetDevices.compactMap { ["iphone": .iphone, "ipad": .ipad][$0] })
        )
        let result = try await compiler.compile(catalog: catalog)
        try FileManager.default.createDirectory(at: request.outputDirectory, withIntermediateDirectories: true)
        try result.carData.writeIfChanged(to: request.outputDirectory.appendingPathComponent("Assets.car"))
        var info: [String: Any] = [:]
        // Like actool, the icon set ships only when the target names it.
        if let icon = result.appIconBundle, icon.primaryIconName == request.appIconName {
            for file in icon.looseFiles {
                try file.data.writeIfChanged(to: request.outputDirectory.appendingPathComponent(file.name))
            }
            info = icon.infoPlistAdditions
        }
        return try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
    }

    /// AssetKit takes one catalog. Like actool, this combines a target's catalogs into one namespace
    /// and leaves out the app icon sets the target does not name.
    static func mergeAssetCatalogs(_ catalogs: [URL], appIconName: String?, into destination: URL) throws {
        let manager = FileManager.default
        try manager.createDirectory(at: destination, withIntermediateDirectories: true)
        for catalog in catalogs {
            for name in try manager.contentsOfDirectory(atPath: catalog.path).sorted() {
                if name.hasSuffix(".appiconset"), name != "\(appIconName ?? "").appiconset" { continue }
                let target = destination.appendingPathComponent(name)
                if name == "Contents.json", manager.fileExists(atPath: target.path) { continue }
                guard !manager.fileExists(atPath: target.path) else {
                    throw StringError("xcodebuild: error: '\(name)' is in more than one asset catalog: "
                                      + catalogs.map(\.lastPathComponent).joined(separator: ", "))
                }
                try manager.copyItem(at: catalog.appendingPathComponent(name), to: target)
            }
        }
    }

    /// Every tool but asset catalog compilation (AssetKit) fails with a message naming it; hosts
    /// override the tools they provide.
    public static let unavailable = XcodeBuildTools(
        compileAssetCatalogs: { request in try await compileAssetCatalogsWithAssetKit(request) },
        extractAppIntentsMetadata: { _ in throw StringError("App Intents metadata extraction is not available on this host") },
        swiftPluginFlags: { _ in [] },
        generateDSYM: { _, _ in throw StringError("dsymutil is not available on this host") },
        createUniversalBinary: { _, _ in throw StringError("lipo is not available on this host") },
        sdk: { _ in throw StringError("No Apple SDK is available on this host") }
    )
}

extension DependencyValues {
    public var xcodeBuildTools: XcodeBuildTools {
        get { self[XcodeBuildTools.self] }
        set { self[XcodeBuildTools.self] = newValue }
    }
}

#if os(macOS)
extension XcodeBuildTools {
    /// Xcode's tools through `xcrun`, which honors `DEVELOPER_DIR`.
    static let xcode = XcodeBuildTools(
        compileAssetCatalogs: { request in
            guard (try? await xcrun(["-f", "actool"])) != nil else { return try await compileAssetCatalogsWithAssetKit(request) }
            let partial = request.outputDirectory.deletingLastPathComponent()
                .appendingPathComponent(".xtool-assetcatalog-\(UUID().uuidString).plist")
            defer { try? FileManager.default.removeItem(at: partial) }
            try FileManager.default.createDirectory(at: request.outputDirectory, withIntermediateDirectories: true)
            var arguments = request.catalogs.map(\.path) + [
                "--compile", request.outputDirectory.path,
                "--output-format", "human-readable-text", "--notices", "--warnings",
                "--output-partial-info-plist", partial.path,
            ]
            if let icon = request.appIconName { arguments += ["--app-icon", icon] }
            if let accent = request.accentColorName { arguments += ["--accent-color", accent] }
            if request.platform != .macOS { arguments += ["--compress-pngs"] }
            arguments += ["--enable-on-demand-resources", request.platform == .macOS ? "NO" : "YES",
                          "--development-region", request.developmentRegion]
            arguments += request.targetDevices.flatMap { ["--target-device", $0] }
            arguments += ["--minimum-deployment-target", request.deploymentTarget, "--platform", request.platform.sdkName]
            try await xcrun(["actool"] + arguments)
            return try Data(contentsOf: partial)
        },
        extractAppIntentsMetadata: { request in try await extractAppIntentsMetadataWithXcode(request) },
        swiftPluginFlags: { _ in [] },
        generateDSYM: { binary, output in try await xcrun(["dsymutil", binary.path, "-o", output.path]) },
        createUniversalBinary: { inputs, output in
            try await xcrun(["lipo", "-create"] + inputs.map(\.path) + ["-output", output.path])
        },
        sdk: { platform in try await xcodeSDK(platform) }
    )

    @discardableResult
    static func xcrun(_ arguments: [String]) async throws -> String {
        let result = try await Subprocess.run(
            .path("/usr/bin/xcrun"), arguments: .init(arguments), output: .string(limit: .max), error: .string(limit: .max)
        )
        guard result.terminationStatus.isSuccess else {
            throw StringError("xcrun \(arguments.first ?? "") failed: \(result.standardError)\(result.standardOutput)")
        }
        return result.standardOutput.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func xcodeSDK(_ platform: XcodeBuildDestination.Platform) async throws -> SDKDescription {
        let path = try await xcrun(["--sdk", platform.sdkName, "--show-sdk-path"])
        let version = try await xcrun(["--sdk", platform.sdkName, "--show-sdk-version"])
        let build = try? await xcrun(["--sdk", platform.sdkName, "--show-sdk-build-version"])
        let developer = try? await Subprocess.run(.path("/usr/bin/xcode-select"), arguments: ["-p"], output: .string(limit: .max))
        var xcodeVersion: String?
        var xcodeBuild: String?
        if let directory = developer?.standardOutput.trimmingCharacters(in: .whitespacesAndNewlines) {
            let plist = URL(fileURLWithPath: directory).deletingLastPathComponent().appendingPathComponent("version.plist")
            if let data = try? Data(contentsOf: plist),
               let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] {
                xcodeBuild = info["ProductBuildVersion"] as? String
                xcodeVersion = (info["CFBundleShortVersionString"] as? String).map(Self.dtXcode)
            }
        }
        let host = try? await Subprocess.run(.path("/usr/bin/sw_vers"), arguments: ["-buildVersion"], output: .string(limit: .max))
        return SDKDescription(
            path: URL(fileURLWithPath: path), version: version, build: build, xcodeVersion: xcodeVersion,
            xcodeBuild: xcodeBuild, hostOSBuild: host?.standardOutput.trimmingCharacters(in: .whitespacesAndNewlines)
        )
    }

    /// `26.6` becomes `2660`, `16.4.1` becomes `1641`.
    static func dtXcode(_ version: String) -> String {
        let parts = version.split(separator: ".").map(String.init) + ["0", "0"]
        return String(format: "%02d", Int(parts[0]) ?? 0) + parts[1] + parts[2]
    }

    private static func extractAppIntentsMetadataWithXcode(_ request: AppIntentsMetadataRequest) async throws {
        let manager = FileManager.default
        try manager.createDirectory(at: request.temporaryDirectory, withIntermediateDirectories: true)
        func list(_ name: String, _ urls: [URL]) throws -> String {
            let file = request.temporaryDirectory.appendingPathComponent(name)
            try Data((urls.map(\.path).joined(separator: "\n") + "\n").utf8).write(to: file)
            return file.path
        }
        let sdk = try await xcodeSDK(request.platform)
        let toolchain = try await xcrun(["-f", "swiftc"])
        let toolchainDirectory = URL(fileURLWithPath: toolchain).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
        let platformFamily = request.platform == .macOS ? "macOS" : "iOS"
        var arguments = [
            "appintentsmetadataprocessor",
            "--toolchain-dir", toolchainDirectory.path,
            "--module-name", request.moduleName,
            "--sdk-root", sdk.path.path,
            "--platform-family", platformFamily,
            "--deployment-target", request.deploymentTarget,
            "--bundle-identifier", request.bundleIdentifier,
            "--output", request.outputDirectory.path,
            "--target-triple", request.targetTriple,
            "--binary-file", request.binary.path,
            "--dependency-file",
            (request.linkerDependencyInfo ?? request.temporaryDirectory.appendingPathComponent("dependency_info.dat")).path,
            "--stringsdata-file", request.temporaryDirectory.appendingPathComponent("ExtractedAppShortcutsMetadata.stringsdata").path,
            "--source-file-list", try list("SwiftFileList", request.sourceFiles),
            "--metadata-file-list", try list("DependencyMetadataFileList", []),
            "--static-metadata-file-list", try list("DependencyStaticMetadataFileList", request.dependencyMetadataFiles),
            "--swift-const-vals-list", try list("SwiftConstValuesFileList", request.constValueFiles),
            "--compile-time-extraction", "--deployment-aware-processing", "--validate-assistant-intents",
            "--no-app-shortcuts-localization",
        ]
        if let build = sdk.xcodeBuild { arguments.insert(contentsOf: ["--xcode-version", build], at: 9) }
        // As Xcode does for a module's own metadata, which the processor otherwise skips.
        if request.binary.pathExtension == "o" { arguments.append("--force") }
        try await xcrun(arguments)
    }
}
#endif
