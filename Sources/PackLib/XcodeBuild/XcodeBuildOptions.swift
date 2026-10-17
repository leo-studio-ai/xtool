import Foundation
import XUtils
import XcodeProjects

/// The `xcodebuild` command line, as far as `xtool xcodebuild` supports it.
/// Options that would change the result but are not implemented are rejected, never ignored.
public struct XcodeBuildOptions: Sendable, Equatable {
    public enum Action: String, Sendable {
        case build
        case clean
    }

    public var actions: [Action] = []
    public var project: String?
    public var workspace: String?
    public var scheme: String?
    public var targets: [String] = []
    public var allTargets = false
    public var configuration: String?
    public var destinations: [String] = []
    public var derivedDataPath: String?
    public var xcconfig: String?
    public var sdk: String?
    public var arch: String?
    public var clonedSourcePackagesDirPath: String?
    public var jobs: Int?
    /// `KEY=VALUE` arguments, in order; a later value for the same key wins.
    public var overrides: [Override] = []
    public var showBuildSettings = false
    public var json = false
    public var list = false
    public var version = false
    public var quiet = false
    public var resolvePackageDependencies = false
    public var onlyUsePackageVersionsFromResolvedFile = false
    public var disableAutomaticPackageResolution = false
    /// SwiftPM CLI builds do not gate macros or plugins on fingerprints; accepted for compatibility.
    public var skipMacroValidation = false
    public var skipPackagePluginValidation = false

    public struct Override: Sendable, Equatable {
        public var key: String
        public var value: String
    }

    public init() {}

    public init(arguments: [String]) throws {
        var iterator = arguments.makeIterator()
        func value(for option: String) throws -> String {
            guard let value = iterator.next() else {
                throw StringError("xcodebuild: error: option '\(option)' requires an argument")
            }
            return value
        }
        while let argument = iterator.next() {
            if argument.hasPrefix("-") {
                try parseOption(argument) { try value(for: argument) }
            } else if let equals = argument.firstIndex(of: "="),
                      XcodeSettings.Assignment.isValidName(String(argument[..<equals])) {
                overrides.append(.init(key: String(argument[..<equals]), value: String(argument[argument.index(after: equals)...])))
            } else if let action = Action(rawValue: argument) {
                actions.append(action)
            } else {
                throw StringError("xcodebuild: error: Unknown build action '\(argument)'. "
                                  + "xtool xcodebuild supports: \(Self.supportedActions)")
            }
        }
        if project != nil && workspace != nil {
            throw StringError("xcodebuild: error: -project and -workspace cannot be combined")
        }
    }

    static let supportedActions = "build, clean"

    // swiftlint:disable:next cyclomatic_complexity
    private mutating func parseOption(_ option: String, value: () throws -> String) throws {
        switch option {
        case "-project": project = try value()
        case "-workspace": workspace = try value()
        case "-scheme": scheme = try value()
        case "-target": targets.append(try value())
        case "-alltargets": allTargets = true
        case "-configuration": configuration = try value()
        case "-destination": destinations.append(try value())
        case "-derivedDataPath": derivedDataPath = try value()
        case "-xcconfig": xcconfig = try value()
        case "-sdk": sdk = try value()
        case "-arch": arch = try value()
        case "-clonedSourcePackagesDirPath": clonedSourcePackagesDirPath = try value()
        case "-jobs":
            let text = try value()
            guard let count = Int(text), count > 0 else {
                throw StringError("xcodebuild: error: -jobs expects a positive number, got '\(text)'")
            }
            jobs = count
        case "-showBuildSettings": showBuildSettings = true
        case "-json": json = true
        case "-list": list = true
        case "-version": version = true
        case "-quiet": quiet = true
        case "-resolvePackageDependencies": resolvePackageDependencies = true
        case "-onlyUsePackageVersionsFromResolvedFile": onlyUsePackageVersionsFromResolvedFile = true
        case "-disableAutomaticPackageResolution": disableAutomaticPackageResolution = true
        case "-skipMacroValidation": skipMacroValidation = true
        case "-skipPackagePluginValidation": skipPackagePluginValidation = true
        // Output and provisioning switches that do not affect the products.
        case "-hideShellScriptEnvironment", "-allowProvisioningUpdates", "-allowProvisioningDeviceRegistration",
             "-parallelizeTargets", "-skipPackageSignatureValidation":
            break
        default:
            throw StringError("xcodebuild: error: option '\(option)' is not supported by xtool xcodebuild")
        }
    }

    /// The effective settings overrides: a later `KEY=VALUE` replaces an earlier one.
    public var overrideValues: [String: String] {
        overrides.reduce(into: [:]) { $0[$1.key] = $1.value }
    }
}

/// A `-destination` specifier such as `platform=macOS,arch=arm64` or `generic/platform=iOS Simulator`.
public struct XcodeBuildDestination: Sendable, Equatable {
    public enum Platform: String, Sendable {
        case macOS
        case iOS
        case iOSSimulator

        public var sdkName: String {
            switch self {
            case .macOS: "macosx"
            case .iOS: "iphoneos"
            case .iOSSimulator: "iphonesimulator"
            }
        }
    }

    public var platform: Platform
    public var architecture: String?
    public var isGeneric: Bool
    /// Simulator and device selectors (`name`, `id`, `OS`) are recorded but do not change what is built.
    public var selectors: [String: String]

    public init(platform: Platform, architecture: String? = nil, isGeneric: Bool = false, selectors: [String: String] = [:]) {
        self.platform = platform
        self.architecture = architecture
        self.isGeneric = isGeneric
        self.selectors = selectors
    }

    public init(_ specifier: String) throws {
        var fields: [String: String] = [:]
        for part in specifier.split(separator: ",") {
            let pair = part.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard pair.count == 2, !pair[0].isEmpty else {
                throw StringError("xcodebuild: error: Unable to parse destination specifier '\(specifier)'")
            }
            fields[pair[0]] = pair[1]
        }
        var generic = false
        if let platform = fields.removeValue(forKey: "generic/platform") {
            generic = true
            fields["platform"] = platform
        }
        let platform: Platform
        switch fields.removeValue(forKey: "platform") {
        case "macOS", "OS X": platform = .macOS
        case "iOS": platform = .iOS
        case "iOS Simulator": platform = .iOSSimulator
        case let other:
            throw StringError("xcodebuild: error: Unsupported destination platform '\(other ?? "")' in '\(specifier)'; "
                              + "xtool xcodebuild supports macOS, iOS and iOS Simulator")
        }
        let architecture = fields.removeValue(forKey: "arch")
        if let variant = fields.removeValue(forKey: "variant"), variant != "macos", variant != "macOS" {
            throw StringError("xcodebuild: error: Unsupported destination variant '\(variant)'")
        }
        self.init(platform: platform, architecture: architecture, isGeneric: generic, selectors: fields)
    }
}
