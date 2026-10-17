import Crypto
import Dependencies
import Foundation
import XcodeProjects
import XUtils

/// What an `xcodebuild` invocation builds: the project, its configuration and destination,
/// and every target with its evaluated build settings, in build order.
public struct XcodeBuildPlan: Sendable {
    public var project: XcodeProjectDescription
    public var configuration: String
    public var platform: XcodeBuildDestination.Platform
    public var architecture: String
    public var derivedData: URL
    public var sdk: SDKDescription
    /// Dependencies come before their dependents.
    public var targets: [Target]
    /// `-xcconfig` and command-line settings, which apply to package targets too.
    public var overrides: [XcodeSettings.Level] = []

    public struct Target: Sendable {
        public var description: XcodeProjectDescription.Target
        public var kind: ProductKind
        public var settings: XcodeSettings

        public var name: String { description.name }
    }

    /// The deployment target of the build: the highest one among its targets.
    public var deploymentTarget: String {
        targets.map { $0.settings.value(platform.deploymentTargetSettingName) }
            .filter { !$0.isEmpty }
            .max { $0.compare($1, options: .numeric) == .orderedAscending } ?? platform.defaultDeploymentTarget
    }

    /// `Debug` or `Release` for SwiftPM: whether Swift code of the main target compiles unoptimized.
    public var isDebug: Bool {
        guard let main = targets.last else { return true }
        let level = main.settings.value("SWIFT_OPTIMIZATION_LEVEL")
        return level.isEmpty ? configuration.localizedCaseInsensitiveContains("debug") : level == "-Onone"
    }

    public var builtProductsDirectory: URL {
        derivedData.appendingPathComponent("Build/Products/\(configuration)\(platform.effectivePlatformName)", isDirectory: true)
    }
}

extension XcodeBuildDestination.Platform {
    public var deploymentTargetSettingName: String {
        self == .macOS ? "MACOSX_DEPLOYMENT_TARGET" : "IPHONEOS_DEPLOYMENT_TARGET"
    }

    var defaultDeploymentTarget: String {
        self == .macOS ? "13.0" : "16.0"
    }

    public var effectivePlatformName: String {
        self == .macOS ? "" : "-\(sdkName)"
    }

    var displayName: String {
        switch self {
        case .macOS: "macOS"
        case .iOS: "iOS"
        case .iOSSimulator: "iOS Simulator"
        }
    }

    /// `CFBundleSupportedPlatforms`.
    var bundlePlatformName: String {
        switch self {
        case .macOS: "MacOSX"
        case .iOS: "iPhoneOS"
        case .iOSSimulator: "iPhoneSimulator"
        }
    }

    var tripleOS: String { self == .macOS ? "macos" : "ios" }
    var tripleSuffix: String { self == .iOSSimulator ? "-simulator" : "" }
}

/// The Xcode product types `xtool xcodebuild` builds.
public enum ProductKind: String, Sendable {
    case application = "com.apple.product-type.application"
    case appExtension = "com.apple.product-type.app-extension"
    case xpcService = "com.apple.product-type.xpc-service"
    case dynamicLibrary = "com.apple.product-type.library.dynamic"
    case tool = "com.apple.product-type.tool"
    case unitTestBundle = "com.apple.product-type.bundle.unit-test"
    case uiTestBundle = "com.apple.product-type.bundle.ui-testing"

    public init(productType: String, target: String) throws {
        guard let kind = Self(rawValue: productType) else {
            throw StringError("xcodebuild: error: Target '\(target)' has product type '\(productType)', "
                              + "which xtool xcodebuild does not support yet")
        }
        self = kind
    }

    /// Test bundles only build for the test action.
    public var isBuilt: Bool { self != .unitTestBundle && self != .uiTestBundle }

    public var isBundle: Bool { wrapperExtension != nil }

    var wrapperExtension: String? {
        switch self {
        case .application: "app"
        case .appExtension: "appex"
        case .xpcService: "xpc"
        case .unitTestBundle, .uiTestBundle: "xctest"
        case .dynamicLibrary, .tool: nil
        }
    }

    var packageType: String {
        switch self {
        case .application: "APPL"
        case .appExtension, .xpcService: "XPC!"
        case .unitTestBundle, .uiTestBundle: "BNDL"
        case .dynamicLibrary, .tool: ""
        }
    }
}

extension XcodeBuildPlan {
    public struct Inputs: Sendable {
        public var options: XcodeBuildOptions
        public var workingDirectory: URL
        public var environment: [String: String]
        /// The derived data directory when `-derivedDataPath` is absent.
        public var defaultDerivedDataRoot: URL

        public init(options: XcodeBuildOptions, workingDirectory: URL, environment: [String: String], defaultDerivedDataRoot: URL) {
            self.options = options
            self.workingDirectory = workingDirectory
            self.environment = environment
            self.defaultDerivedDataRoot = defaultDerivedDataRoot
        }
    }

    /// Locates the project named by `-project`/`-workspace`, or the only one in the working directory.
    public static func projectURL(options: XcodeBuildOptions, workingDirectory: URL) throws -> URL {
        if let project = options.project {
            return URL(fileURLWithPath: project, relativeTo: workingDirectory).standardizedFileURL
        }
        if let workspace = options.workspace {
            return try XcodeWorkspaceProject.singleProject(
                in: URL(fileURLWithPath: workspace, relativeTo: workingDirectory).standardizedFileURL
            )
        }
        let projects = try FileManager.default.contentsOfDirectory(atPath: workingDirectory.path)
            .filter { $0.hasSuffix(".xcodeproj") }.sorted()
        guard projects.count == 1 else {
            throw StringError(projects.isEmpty
                ? "xcodebuild: error: The directory \(workingDirectory.path) does not contain an Xcode project."
                : "xcodebuild: error: The directory \(workingDirectory.path) contains \(projects.count) projects; "
                    + "specify one with -project")
        }
        return workingDirectory.appendingPathComponent(projects[0])
    }

    /// The configuration `xcodebuild build` uses: `-configuration`, else the scheme's run
    /// configuration, else the project's default.
    static func configuration(
        options: XcodeBuildOptions, project: XcodeProjectDescription, scheme: XcodeProjectDescription.Scheme?
    ) throws -> String {
        let name = options.configuration ?? scheme?.launchConfiguration ?? project.defaultConfigurationName
            ?? project.configurations.first?.name
        guard let name, project.configurations.contains(where: { $0.name == name }) else {
            throw StringError("xcodebuild: error: The project '\(project.name)' does not contain a configuration named "
                              + "'\(name ?? "")'. Available: \(project.configurations.map(\.name).joined(separator: ", "))")
        }
        return name
    }

    /// The names of the targets to build, dependencies first.
    static func targetNames(options: XcodeBuildOptions, project: XcodeProjectDescription) throws -> [String] {
        var roots: [String]
        if let schemeName = options.scheme {
            guard let scheme = project.schemes.first(where: { $0.name == schemeName }) else {
                throw StringError("xcodebuild: error: The project named \"\(project.name)\" does not contain a scheme named "
                                  + "\"\(schemeName)\". Available: \(project.schemes.map(\.name).joined(separator: ", "))")
            }
            roots = scheme.entries.filter(\.buildForRunning).map(\.targetName)
        } else if options.allTargets {
            roots = project.targets.map(\.name)
        } else if !options.targets.isEmpty {
            roots = options.targets
        } else {
            roots = Array(project.targets.prefix(1).map(\.name))
        }
        var ordered: [String] = []
        var visiting: Set<String> = []
        func visit(_ name: String) throws {
            guard !ordered.contains(name) else { return }
            guard let target = project.targets.first(where: { $0.name == name }) else {
                throw StringError("xcodebuild: error: The project '\(project.name)' does not contain a target named '\(name)'.")
            }
            guard visiting.insert(name).inserted else {
                throw StringError("xcodebuild: error: Cycle in target dependencies involving '\(name)'")
            }
            for dependency in target.dependencies { try visit(dependency) }
            visiting.remove(name)
            ordered.append(name)
        }
        for root in roots { try visit(root) }
        return ordered
    }

    /// Reads the project and evaluates the settings of every target the invocation builds.
    public static func make(_ inputs: Inputs) async throws -> XcodeBuildPlan {
        @Dependency(\.xcodeBuildTools) var tools
        let options = inputs.options
        let project = try XcodeProjectDescription(
            contentsOf: projectURL(options: options, workingDirectory: inputs.workingDirectory)
        )
        let scheme = options.scheme.flatMap { name in project.schemes.first { $0.name == name } }
        let configuration = try configuration(options: options, project: project, scheme: scheme)
        let descriptions = try targetNames(options: options, project: project).compactMap { name in
            project.targets.first { $0.name == name }
        }
        let mainLevels = try descriptions.last.map {
            try projectLevels(project: project, target: $0, configuration: configuration)
        } ?? []
        let (platform, arch) = try platform(options: options, targetSDK: XcodeSettings(levels: mainLevels).value("SDKROOT"))
        let derivedData = canonical(options.derivedDataPath.map {
            URL(fileURLWithPath: $0, relativeTo: inputs.workingDirectory)
        } ?? inputs.defaultDerivedDataRoot.appendingPathComponent(derivedDataName(project: project.path), isDirectory: true))
        var plan = XcodeBuildPlan(
            project: project, configuration: configuration, platform: platform,
            architecture: arch ?? hostArchitecture, derivedData: derivedData,
            sdk: try await tools.sdk(platform), targets: []
        )
        plan.overrides = try options.xcconfig.map {
            [try XCConfig.level(contentsOf: URL(fileURLWithPath: $0, relativeTo: inputs.workingDirectory))]
        } ?? []
        plan.overrides.append(XcodeSettings.Level(name: "command line", values: options.overrideValues))
        for description in descriptions {
            let kind = try ProductKind(productType: description.productType, target: description.name)
            guard kind.isBuilt else { continue }
            var levels = [
                XcodeSettings.Level(name: "environment", values: inputs.environment),
                plan.defaults(target: description.name, kind: kind),
            ]
            levels += try projectLevels(project: project, target: description, configuration: configuration)
            levels.append(plan.sdkLevel)
            levels += plan.overrides
            plan.targets.append(Target(
                description: description, kind: kind,
                settings: XcodeSettings(levels: levels, conditionValues: [
                    "sdk": plan.sdkName, "arch": plan.architecture, "config": configuration,
                ])
            ))
        }
        return plan
    }

    /// The project and target levels, each preceded by its base configuration file.
    static func projectLevels(
        project: XcodeProjectDescription, target: XcodeProjectDescription.Target, configuration: String
    ) throws -> [XcodeSettings.Level] {
        var levels: [XcodeSettings.Level] = []
        for (owner, configurations) in [("project", project.configurations), ("target \(target.name)", target.configurations)] {
            guard let config = configurations.first(where: { $0.name == configuration }) else { continue }
            if let base = config.baseConfiguration { levels.append(try XCConfig.level(contentsOf: base)) }
            levels.append(XcodeSettings.Level(name: "\(owner) \(configuration)", values: config.settings.mapValues {
                switch $0 {
                case .string(let value): value
                case .array(let values): values.map(XcodeSettings.quoteWord).joined(separator: " ")
                }
            }))
        }
        return levels
    }

    /// `<ProjectName>-<hash>`, the directory name Xcode derives from the project path.
    static func derivedDataName(project: URL) -> String {
        let digest = Array(Insecure.MD5.hash(data: Data(project.standardizedFileURL.path.utf8)))
        func letters(_ bytes: ArraySlice<UInt8>) -> String {
            var number = bytes.reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
            var characters: [Character] = []
            for _ in 0..<14 {
                characters.append(Character(UnicodeScalar(UInt8(ascii: "a") + UInt8(number % 26))))
                number /= 26
            }
            return String(characters.reversed())
        }
        return project.deletingPathExtension().lastPathComponent + "-" + letters(digest[0..<8]) + letters(digest[8..<16])
    }

    static var hostArchitecture: String {
        #if arch(arm64)
        "arm64"
        #else
        "x86_64"
        #endif
    }

    /// `macosx26.5`, the value `[sdk=…]` conditions match.
    var sdkName: String { platform.sdkName + sdk.version }

    /// The resolved SDK, which replaces the platform name targets assign to `SDKROOT`.
    var sdkLevel: XcodeSettings.Level {
        XcodeSettings.Level(name: "sdk", values: [
            "SDKROOT": sdk.path.path,
            "SDK_DIR": sdk.path.path,
            "SDK_NAME": sdkName,
            "SDK_VERSION": sdk.version,
            "PLATFORM_NAME": platform.sdkName,
            "EFFECTIVE_PLATFORM_NAME": platform.effectivePlatformName,
            "ARCHS": architecture,
        ])
    }

    /// The path with symlinks resolved as far as it exists. The compilers resolve them as well, and a
    /// directory reached under two spellings (`/tmp` and `/private/tmp`) breaks their module caches.
    static func canonical(_ url: URL) -> URL {
        var base = url.standardizedFileURL
        var rest: [String] = []
        while base.path != "/" {
            if let resolved = realpath(base.path, nil) {
                defer { free(resolved) }
                return rest.reversed().reduce(URL(fileURLWithPath: String(cString: resolved), isDirectory: true)) {
                    $0.appendingPathComponent($1)
                }
            }
            rest.append(base.lastPathComponent)
            base.deleteLastPathComponent()
        }
        return url.standardizedFileURL
    }

    /// The settings Xcode's platform and product type specifications provide, for the keys the build uses.
    func defaults(target: String, kind: ProductKind) -> XcodeSettings.Level {
        let projectName = project.path.deletingPathExtension().lastPathComponent
        let products = derivedData.appendingPathComponent("Build/Products").path
        let intermediates = derivedData.appendingPathComponent("Build/Intermediates.noindex").path
        var values = [
            "ACTION": "build",
            "CONFIGURATION": configuration,
            "TARGET_NAME": target,
            "TARGETNAME": target,
            "PROJECT_NAME": projectName,
            "PROJECT": projectName,
            "PROJECT_DIR": project.projectDirectory.path,
            "SRCROOT": project.projectDirectory.path,
            "SOURCE_ROOT": project.projectDirectory.path,
            "PROJECT_FILE_PATH": project.path.path,
            "DEVELOPMENT_LANGUAGE": project.developmentRegion ?? "en",
            "SYMROOT": products,
            "BUILD_DIR": products,
            "BUILD_ROOT": products,
            "OBJROOT": intermediates,
            "TEMP_ROOT": intermediates,
            "CONFIGURATION_BUILD_DIR": "$(BUILD_DIR)/$(CONFIGURATION)$(EFFECTIVE_PLATFORM_NAME)",
            "BUILT_PRODUCTS_DIR": "$(CONFIGURATION_BUILD_DIR)",
            "TARGET_BUILD_DIR": "$(CONFIGURATION_BUILD_DIR)",
            "PROJECT_TEMP_DIR": "$(OBJROOT)/$(PROJECT_NAME).build",
            "CONFIGURATION_TEMP_DIR": "$(PROJECT_TEMP_DIR)/$(CONFIGURATION)$(EFFECTIVE_PLATFORM_NAME)",
            "TARGET_TEMP_DIR": "$(CONFIGURATION_TEMP_DIR)/$(TARGET_NAME).build",
            "TEMP_DIR": "$(TARGET_TEMP_DIR)",
            "DERIVED_FILE_DIR": "$(TARGET_TEMP_DIR)/DerivedSources",
            "DERIVED_FILES_DIR": "$(DERIVED_FILE_DIR)",
            "DERIVED_SOURCES_DIR": "$(DERIVED_FILE_DIR)",
            "PROJECT_DERIVED_FILE_DIR": "$(OBJROOT)/$(PROJECT_NAME).build/DerivedSources",
            "SHARED_DERIVED_FILE_DIR": "$(BUILT_PRODUCTS_DIR)/DerivedSources",
            "PLATFORM_DISPLAY_NAME": platform.displayName,
            "SUPPORTED_PLATFORMS": platform.sdkName,
            "SHALLOW_BUNDLE": platform == .macOS ? "NO" : "YES",
            "DEPLOYMENT_TARGET_SETTING_NAME": platform.deploymentTargetSettingName,
            platform.deploymentTargetSettingName: platform.defaultDeploymentTarget,
            "LLVM_TARGET_TRIPLE_VENDOR": "apple",
            "LLVM_TARGET_TRIPLE_SUFFIX": platform.tripleSuffix,
            "NATIVE_ARCH": Self.hostArchitecture,
            "CURRENT_ARCH": "undefined_arch",
            "CODE_SIGNING_ALLOWED": "YES",
            "DWARF_DSYM_FOLDER_PATH": "$(CONFIGURATION_BUILD_DIR)",
            "DWARF_DSYM_FILE_NAME": "$(FULL_PRODUCT_NAME).dSYM",
            "PRODUCT_NAME": "$(TARGET_NAME)",
            "PRODUCT_MODULE_NAME": "$(PRODUCT_NAME:c99extidentifier)",
            "PRODUCT_TYPE": kind.rawValue,
            "MACH_O_TYPE": kind == .dynamicLibrary ? "mh_dylib" : "mh_execute",
            "EXECUTABLE_PREFIX": "",
            "EXECUTABLE_SUFFIX": "",
            "EXECUTABLE_NAME": "$(EXECUTABLE_PREFIX)$(PRODUCT_NAME)$(EXECUTABLE_SUFFIX)",
        ]
        if platform != .macOS {
            values["TARGETED_DEVICE_FAMILY"] = "1"
        }
        values.merge(Self.constValueDefaults) { $1 }
        if let wrapperExtension = kind.wrapperExtension {
            values.merge(Self.bundleDefaults) { $1 }
            values["PRODUCT_BUNDLE_PACKAGE_TYPE"] = kind.packageType
            values["WRAPPER_EXTENSION"] = wrapperExtension
        } else {
            values["FULL_PRODUCT_NAME"] = "$(EXECUTABLE_NAME)"
            values["EXECUTABLE_PATH"] = "$(EXECUTABLE_NAME)"
        }
        switch kind {
        case .application:
            values["INSTALL_PATH"] = "/Applications"
        case .appExtension:
            values["LD_ENTRY_POINT"] = "_NSExtensionMain"
            values["APPLICATION_EXTENSION_API_ONLY"] = "YES"
            values["SKIP_INSTALL"] = "YES"
        case .xpcService:
            values["SKIP_INSTALL"] = "YES"
        case .dynamicLibrary:
            values["EXECUTABLE_EXTENSION"] = "dylib"
            values["EXECUTABLE_SUFFIX"] = ".$(EXECUTABLE_EXTENSION)"
            values["INSTALL_PATH"] = "/usr/local/lib"
            values["DYLIB_INSTALL_NAME_BASE"] = "$(INSTALL_PATH)"
            values["LD_DYLIB_INSTALL_NAME"] = "$(DYLIB_INSTALL_NAME_BASE:standardizepath)/$(EXECUTABLE_PATH)"
        case .tool:
            values["INSTALL_PATH"] = "/usr/local/bin"
        case .unitTestBundle, .uiTestBundle:
            break
        }
        return XcodeSettings.Level(name: "defaults", values: values)
    }

    /// Xcode emits the compile-time values of these protocols' conformances for App Intents metadata.
    private static let constValueDefaults = [
        "SWIFT_ENABLE_EMIT_CONST_VALUES": "YES",
        "SWIFT_EMIT_CONST_VALUE_PROTOCOLS": """
        AnyResolverProviding AppEntity AppEnum AppExtension AppIntent AppIntentsPackage AppShortcutProviding \
        AppShortcutsProvider AppUnionValue AppUnionValueCasesProviding DynamicOptionsProvider EntityQuery \
        ExtensionPointDefining IntentValueQuery Resolver TransientEntity _AssistantIntentsProvider \
        _GenerativeFunctionExtractable _IntentValueRepresentable
        """,
    ]

    /// The layout of `com.apple.package-type.wrapper` products; `SHALLOW_BUNDLE` selects iOS's flat layout.
    private static let bundleDefaults = [
        "WRAPPER_SUFFIX": ".$(WRAPPER_EXTENSION)",
        "WRAPPER_NAME": "$(PRODUCT_NAME)$(WRAPPER_SUFFIX)",
        "FULL_PRODUCT_NAME": "$(WRAPPER_NAME)",
        "CONTENTS_FOLDER_PATH": "$(CONTENTS_FOLDER_PATH_SHALLOW_BUNDLE_$(SHALLOW_BUNDLE))",
        "CONTENTS_FOLDER_PATH_SHALLOW_BUNDLE_NO": "$(WRAPPER_NAME)/Contents",
        "CONTENTS_FOLDER_PATH_SHALLOW_BUNDLE_YES": "$(WRAPPER_NAME)",
        "EXECUTABLE_FOLDER_PATH": "$(EXECUTABLE_FOLDER_PATH_SHALLOW_BUNDLE_$(SHALLOW_BUNDLE))",
        "EXECUTABLE_FOLDER_PATH_SHALLOW_BUNDLE_NO": "$(CONTENTS_FOLDER_PATH)/MacOS",
        "EXECUTABLE_FOLDER_PATH_SHALLOW_BUNDLE_YES": "$(CONTENTS_FOLDER_PATH)",
        "EXECUTABLE_PATH": "$(EXECUTABLE_FOLDER_PATH)/$(EXECUTABLE_NAME)",
        "UNLOCALIZED_RESOURCES_FOLDER_PATH": "$(UNLOCALIZED_RESOURCES_FOLDER_PATH_SHALLOW_BUNDLE_$(SHALLOW_BUNDLE))",
        "UNLOCALIZED_RESOURCES_FOLDER_PATH_SHALLOW_BUNDLE_NO": "$(CONTENTS_FOLDER_PATH)/Resources",
        "UNLOCALIZED_RESOURCES_FOLDER_PATH_SHALLOW_BUNDLE_YES": "$(CONTENTS_FOLDER_PATH)",
        "LOCALIZED_RESOURCES_FOLDER_PATH": "$(UNLOCALIZED_RESOURCES_FOLDER_PATH)/$(DEVELOPMENT_LANGUAGE).lproj",
        "INFOPLIST_PATH": "$(CONTENTS_FOLDER_PATH)/Info.plist",
        "PKGINFO_PATH": "$(CONTENTS_FOLDER_PATH)/PkgInfo",
        "FRAMEWORKS_FOLDER_PATH": "$(CONTENTS_FOLDER_PATH)/Frameworks",
        "PLUGINS_FOLDER_PATH": "$(CONTENTS_FOLDER_PATH)/PlugIns",
        "XPCSERVICES_FOLDER_PATH": "$(CONTENTS_FOLDER_PATH)/XPCServices",
        "SHARED_SUPPORT_FOLDER_PATH": "$(CONTENTS_FOLDER_PATH)/SharedSupport",
        "SHARED_FRAMEWORKS_FOLDER_PATH": "$(CONTENTS_FOLDER_PATH)/SharedFrameworks",
        "SCRIPTS_FOLDER_PATH": "$(UNLOCALIZED_RESOURCES_FOLDER_PATH)/Scripts",
        "JAVA_FOLDER_PATH": "$(UNLOCALIZED_RESOURCES_FOLDER_PATH)/Java",
        "DOCUMENTATION_FOLDER_PATH": "$(LOCALIZED_RESOURCES_FOLDER_PATH)/Documentation",
        "PUBLIC_HEADERS_FOLDER_PATH": "$(CONTENTS_FOLDER_PATH)/Headers",
    ]

    /// Resolves the platform: `-destination`, else `-sdk`, else the first target's `SDKROOT`.
    static func platform(options: XcodeBuildOptions, targetSDK: String) throws -> (XcodeBuildDestination.Platform, String?) {
        if let specifier = options.destinations.first {
            let destination = try XcodeBuildDestination(specifier)
            return (destination.platform, options.arch ?? destination.architecture)
        }
        let sdk = options.sdk ?? targetSDK
        let platform: XcodeBuildDestination.Platform
        if sdk.hasPrefix("macosx") {
            platform = .macOS
        } else if sdk.hasPrefix("iphonesimulator") {
            platform = .iOSSimulator
        } else if sdk.hasPrefix("iphoneos") {
            platform = .iOS
        } else {
            throw StringError("xcodebuild: error: SDK '\(sdk)' is not supported by xtool xcodebuild")
        }
        return (platform, options.arch)
    }
}

/// Workspaces are accepted when they contain exactly one project.
enum XcodeWorkspaceProject {
    static func singleProject(in workspace: URL) throws -> URL {
        let contents = workspace.appendingPathComponent("contents.xcworkspacedata")
        let text = try String(contentsOf: contents, encoding: .utf8)
        let locations = text.components(separatedBy: "location = \"").dropFirst().compactMap { $0.split(separator: "\"").first }
            .map(String.init)
            .filter { $0.hasSuffix(".xcodeproj") }
        guard locations.count == 1, let location = locations.first, let colon = location.firstIndex(of: ":") else {
            throw StringError("xcodebuild: error: xtool xcodebuild supports workspaces with exactly one project; "
                              + "\(workspace.lastPathComponent) references \(locations.count)")
        }
        let path = String(location[location.index(after: colon)...])
        let base = location.hasPrefix("absolute:") ? URL(fileURLWithPath: "/") : workspace.deletingLastPathComponent()
        return URL(fileURLWithPath: path, relativeTo: base).standardizedFileURL
    }
}
