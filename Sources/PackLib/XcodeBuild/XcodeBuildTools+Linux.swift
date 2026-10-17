import Foundation
import AppIntentsMetadata
import Subprocess
import XUtils

extension XcodeBuildTools {
    /// Tools for hosts without Xcode, backed by xtool's Darwin SDK.
    ///
    /// `#Preview` needs no flags: the SDK installs OpenAppleMacros as each platform's
    /// `swift-plugin-server`. Asset catalogs compile through AssetKit.
    static func darwinSDK(_ sdk: DarwinSDK) -> XcodeBuildTools {
        let bundle = sdk.bundle
        return XcodeBuildTools(
            compileAssetCatalogs: compileAssetCatalogsWithAssetKit,
            extractAppIntentsMetadata: { request in
                try AppIntentsMetadata.process(
                    constValueFiles: request.constValueFiles,
                    staticMetadataFiles: request.dependencyMetadataFiles,
                    outputDirectory: request.outputDirectory
                )
            },
            swiftPluginFlags: { _ in [] },
            generateDSYM: { binary, output in
                let dsymutil = bundle.appendingPathComponent("toolset/bin/dsymutil")
                let result = try await Subprocess.run(
                    .path(FilePath(dsymutil.path)), arguments: [binary.path, "-o", output.path],
                    output: .string(limit: .max), error: .string(limit: .max)
                )
                guard result.terminationStatus.isSuccess else {
                    throw StringError("dsymutil failed: \(result.standardError ?? "")\(result.standardOutput ?? "")")
                }
            },
            createUniversalBinary: { inputs, output in try UniversalBinary.create(inputs: inputs, output: output) },
            sdk: { platform in try darwinSDKDescription(platform, bundle: bundle) }
        )
    }

    static func darwinSDKDescription(_ platform: XcodeBuildDestination.Platform, bundle: URL) throws -> SDKDescription {
        let name = switch platform {
        case .macOS: "MacOSX"
        case .iOS: "iPhoneOS"
        case .iOSSimulator: "iPhoneSimulator"
        }
        let path = bundle.appendingPathComponent("Developer/Platforms/\(name).platform/Developer/SDKs/\(name).sdk")
        let settings = try JSONSerialization.jsonObject(with: Data(contentsOf: path.appendingPathComponent("SDKSettings.json")))
        guard let version = (settings as? [String: Any])?["Version"] as? String else {
            throw StringError("No SDK version in \(path.path)/SDKSettings.json")
        }
        let systemVersion = path.appendingPathComponent("System/Library/CoreServices/SystemVersion.plist")
        let build = (try? Data(contentsOf: systemVersion))
            .flatMap { try? PropertyListSerialization.propertyList(from: $0, format: nil) as? [String: Any] }?["ProductBuildVersion"]
        return SDKDescription(path: path, version: version, build: build as? String)
    }
}
