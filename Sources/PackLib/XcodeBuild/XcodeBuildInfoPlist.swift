import Foundation
import XcodeProjects
import XUtils

/// Produces a product's Info.plist the way Xcode's `ProcessInfoPlistFile` does.
enum XcodeBuildInfoPlist {
    /// - Parameters:
    ///   - additions: keys from compiled asset catalogs (icon names), merged before Xcode's own keys.
    /// - Returns: the plist data in the format Xcode writes for the platform.
    static func process(settings: XcodeSettings, plan: XcodeBuildPlan, additions: [String: Any] = [:]) throws -> Data {
        var format = PropertyListSerialization.PropertyListFormat.xml
        var info: [String: Any] = [:]
        let file = settings.value("INFOPLIST_FILE")
        if !file.isEmpty {
            let url = URL(fileURLWithPath: file, relativeTo: URL(fileURLWithPath: settings.value("SRCROOT"), isDirectory: true))
            let data: Data
            do {
                data = try Data(contentsOf: url)
            } catch {
                throw StringError("xcodebuild: error: Build input file cannot be found: '\(url.path)'")
            }
            guard let input = try PropertyListSerialization.propertyList(from: data, format: &format) as? [String: Any] else {
                throw StringError("xcodebuild: error: \(url.path) is not a dictionary property list")
            }
            info = input
        }
        if settings.bool("GENERATE_INFOPLIST_FILE") {
            info = generated(settings: settings).merging(info) { _, file in file }
        }
        info = expand(info, settings: settings) as? [String: Any] ?? info
        info.merge(additions) { _, addition in addition }
        info.merge(xcodeKeys(settings: settings, plan: plan)) { _, xcode in xcode }

        switch settings.value("INFOPLIST_OUTPUT_FORMAT") {
        case "xml": format = .xml
        case "binary": format = .binary
        default: if plan.platform != .macOS { format = .binary }
        }
        return try PropertyListSerialization.data(fromPropertyList: info, format: format, options: 0)
    }

    /// `GENERATE_INFOPLIST_FILE`: the standard keys plus every `INFOPLIST_KEY_<key>` setting.
    static func generated(settings: XcodeSettings) -> [String: Any] {
        var info: [String: Any] = [
            "CFBundleDevelopmentRegion": "$(DEVELOPMENT_LANGUAGE)",
            "CFBundleExecutable": "$(EXECUTABLE_NAME)",
            "CFBundleIdentifier": "$(PRODUCT_BUNDLE_IDENTIFIER)",
            "CFBundleInfoDictionaryVersion": "6.0",
            "CFBundleName": "$(PRODUCT_NAME)",
            "CFBundlePackageType": "$(PRODUCT_BUNDLE_PACKAGE_TYPE)",
            "CFBundleShortVersionString": "$(MARKETING_VERSION)",
            "CFBundleVersion": "$(CURRENT_PROJECT_VERSION)",
        ]
        for key in settings.keys where key.hasPrefix("INFOPLIST_KEY_") {
            let name = String(key.dropFirst("INFOPLIST_KEY_".count))
            let value = settings.value(key)
            switch value {
            case "YES": info[name] = true
            case "NO": info[name] = false
            default: info[name] = value
            }
        }
        return info
    }

    /// Xcode expands build settings in every string of the plist, keys excluded.
    static func expand(_ value: Any, settings: XcodeSettings) -> Any {
        switch value {
        case let string as String: settings.expand(string)
        case let array as [Any]: array.map { expand($0, settings: settings) }
        case let dictionary as [String: Any]: dictionary.mapValues { expand($0, settings: settings) }
        default: value
        }
    }

    /// The keys Xcode adds to every product's Info.plist.
    static func xcodeKeys(settings: XcodeSettings, plan: XcodeBuildPlan) -> [String: Any] {
        let sdk = plan.sdk
        var keys: [String: Any] = [
            "CFBundleSupportedPlatforms": [plan.platform.bundlePlatformName],
            "DTCompiler": "com.apple.compilers.llvm.clang.1_0",
            "DTPlatformName": plan.platform.sdkName,
            "DTPlatformVersion": sdk.version,
            "DTSDKName": plan.sdkName,
        ]
        keys["BuildMachineOSBuild"] = sdk.hostOSBuild
        keys["DTPlatformBuild"] = sdk.build
        keys["DTSDKBuild"] = sdk.build
        keys["DTXcode"] = sdk.xcodeVersion
        keys["DTXcodeBuild"] = sdk.xcodeBuild
        let deploymentTarget = settings.value(plan.platform.deploymentTargetSettingName)
        if plan.platform == .macOS {
            keys["LSMinimumSystemVersion"] = deploymentTarget
        } else {
            keys["MinimumOSVersion"] = deploymentTarget
            let families = settings.value("TARGETED_DEVICE_FAMILY").split(separator: ",")
                .compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
            if !families.isEmpty { keys["UIDeviceFamily"] = families }
        }
        return keys
    }
}
