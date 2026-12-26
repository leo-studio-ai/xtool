import Dependencies
import Foundation
import Testing
@testable import PackLib
import XcodeProjects

private func plan(_ arguments: [String], environment: [String: String] = [:]) async throws -> XcodeBuildPlan {
    let options = try XcodeBuildOptions(arguments: arguments + ["-derivedDataPath", "/dd"])
    var tools = XcodeBuildTools.unavailable
    tools.sdk = { platform in SDKDescription(path: URL(fileURLWithPath: "/sdks/\(platform.sdkName).sdk"), version: "26.5") }
    // Assigned whole: reading an unset dependency here crashes in IssueReporting's Swift Testing lookup.
    return try await withDependencies { [tools] in
        $0.xcodeBuildTools = tools
    } operation: {
        try await XcodeBuildPlan.make(.init(
            options: options, workingDirectory: xcodeProjectFixture, environment: environment,
            defaultDerivedDataRoot: URL(fileURLWithPath: "/unused")
        ))
    }
}

@Test func plansTheFixtureSchemeForMacOS() async throws {
    let plan = try await plan(["-scheme", "App", "CODE_SIGNING_ALLOWED=NO"], environment: ["HOME": "/home/me"])
    #expect(plan.configuration == "Debug")
    #expect(plan.platform == .macOS)
    #expect(plan.targets.map(\.name) == ["Service", "App"])
    #expect(plan.deploymentTarget == "15.0")
    #expect(plan.builtProductsDirectory.path == "/dd/Build/Products/Debug")

    let app = try #require(plan.targets.last).settings
    #expect(app.value("FULL_PRODUCT_NAME") == "My App.app")
    #expect(app.value("EXECUTABLE_PATH") == "My App.app/Contents/MacOS/My App")
    #expect(app.value("UNLOCALIZED_RESOURCES_FOLDER_PATH") == "My App.app/Contents/Resources")
    #expect(app.value("PRODUCT_MODULE_NAME") == "My_App")
    #expect(app.value("TARGET_BUILD_DIR") == "/dd/Build/Products/Debug")
    #expect(app.value("DERIVED_FILE_DIR") == "/dd/Build/Intermediates.noindex/Fixture.build/Debug/App.build/DerivedSources")
    #expect(app.value("SDKROOT") == "/sdks/macosx.sdk")
    #expect(app.value("SDK_NAME") == "macosx26.5")
    #expect(app.value("BASE_SETTING") == "base")
    #expect(app.value("SWIFT_ACTIVE_COMPILATION_CONDITIONS") == "DEBUG")
    #expect(app.value("CODE_SIGNING_ALLOWED") == "NO")
    #expect(app.value("HOME") == "/home/me")
    #expect(app.list("OTHER_LDFLAGS").last == "-lz")

    let service = try #require(plan.targets.first).settings
    #expect(service.value("FULL_PRODUCT_NAME") == "Service.xpc")
    #expect(service.value("EXECUTABLE_PATH") == "Service.xpc/Contents/MacOS/service-bin")
    #expect(service.value("PRODUCT_BUNDLE_PACKAGE_TYPE") == "XPC!")
}

@Test func plansShallowBundlesForTheSimulator() async throws {
    let plan = try await plan([
        "-scheme", "App", "-configuration", "Release", "-destination", "generic/platform=iOS Simulator",
    ])
    #expect(plan.platform == .iOSSimulator)
    #expect(plan.builtProductsDirectory.path == "/dd/Build/Products/Release-iphonesimulator")
    let app = try #require(plan.targets.last).settings
    #expect(app.value("EXECUTABLE_PATH") == "My App.app/My App")
    #expect(app.value("INFOPLIST_PATH") == "My App.app/Info.plist")
    #expect(app.value("TARGET_TEMP_DIR") == "/dd/Build/Intermediates.noindex/Fixture.build/Release-iphonesimulator/App.build")
    #expect(app.value("BASE_SETTING").isEmpty)
}

/// The expected name was computed with Xcode's algorithm and matches Xcode's DerivedData folders.
@Test func namesDerivedDataLikeXcode() {
    let project = URL(fileURLWithPath: "/tmp/Example/App.xcodeproj")
    #expect(XcodeBuildPlan.derivedDataName(project: project) == "App-cduuxphimmglbtdpizuzfsiiubsn")
}

@Test func namesDynamicLibraries() async throws {
    let plan = try await plan(["-target", "Service", "-sdk", "macosx"])
    #expect(plan.targets.map(\.name) == ["Service"])
    let settings = XcodeSettings(levels: [plan.defaults(target: "Preload", kind: .dynamicLibrary)])
    #expect(settings.value("EXECUTABLE_NAME") == "Preload.dylib")
    #expect(settings.value("FULL_PRODUCT_NAME") == "Preload.dylib")
    #expect(settings.value("LD_DYLIB_INSTALL_NAME") == "/usr/local/lib/Preload.dylib")
}

@Test func processesInfoPlistsLikeXcode() async throws {
    var plan = try await plan(["-scheme", "App"])
    plan.sdk = SDKDescription(path: URL(fileURLWithPath: "/sdk"), version: "26.5", build: "25F70",
                              xcodeVersion: "2660", xcodeBuild: "17F113", hostOSBuild: "25E253")
    let input = FileManager.default.temporaryDirectory.appendingPathComponent("xtool-info-\(UUID().uuidString).plist")
    defer { try? FileManager.default.removeItem(at: input) }
    try PropertyListSerialization.data(fromPropertyList: [
        "CFBundleExecutable": "$(EXECUTABLE_NAME)",
        "CFBundleIdentifier": "$(PRODUCT_BUNDLE_IDENTIFIER:rfc1034identifier)",
        "Nested": ["${PRODUCT_NAME}"],
    ], format: .xml, options: 0).write(to: input)
    let settings = try #require(plan.targets.last).settings.adding(.init(name: "test", values: [
        "INFOPLIST_FILE": input.path, "PRODUCT_BUNDLE_IDENTIFIER": "org.example.My App",
    ]))
    let data = try XcodeBuildInfoPlist.process(settings: settings, plan: plan, additions: ["CFBundleIconName": "AppIcon"])
    var format = PropertyListSerialization.PropertyListFormat.binary
    let info = try #require(try PropertyListSerialization.propertyList(from: data, format: &format) as? [String: Any])
    #expect(format == .xml)
    #expect(info["CFBundleExecutable"] as? String == "My App")
    #expect(info["CFBundleIdentifier"] as? String == "org.example.My-App")
    #expect(info["Nested"] as? [String] == ["My App"])
    #expect(info["CFBundleIconName"] as? String == "AppIcon")
    #expect(info["LSMinimumSystemVersion"] as? String == "15.0")
    #expect(info["DTSDKName"] as? String == "macosx26.5")
    #expect(info["DTXcode"] as? String == "2660")
    #expect(info["CFBundleSupportedPlatforms"] as? [String] == ["MacOSX"])

    let generated = try #require(plan.targets.last).settings.adding(.init(name: "test", values: [
        "GENERATE_INFOPLIST_FILE": "YES", "INFOPLIST_KEY_LSUIElement": "YES", "MARKETING_VERSION": "1.2",
    ]))
    let generatedInfo = try #require(try PropertyListSerialization.propertyList(
        from: XcodeBuildInfoPlist.process(settings: generated, plan: plan), format: nil
    ) as? [String: Any])
    #expect(generatedInfo["LSUIElement"] as? Bool == true)
    #expect(generatedInfo["CFBundleShortVersionString"] as? String == "1.2")
    #expect(generatedInfo["CFBundlePackageType"] as? String == "APPL")
}

@Test func translatesClangLinkerFlagsForTheSwiftDriver() {
    #expect(XcodeBuildPackage.driverLinkerFlags([
        "-framework", "Carbon", "-lstdc++", "-Wl,-dead_strip,-x", "-ObjC", "-weak_framework", "Foo", "-L/opt/lib",
        "-sectcreate", "__TEXT", "__info", "/tmp/a",
    ]) == [
        "-framework", "Carbon", "-lstdc++", "-Xlinker", "-dead_strip", "-Xlinker", "-x", "-Xlinker", "-ObjC",
        "-Xlinker", "-weak_framework", "-Xlinker", "Foo", "-L/opt/lib",
        "-Xlinker", "-sectcreate", "-Xlinker", "__TEXT", "-Xlinker", "__info", "-Xlinker", "/tmp/a",
    ])
}

@Test func generatesAPackageForTheFixture() async throws {
    let plan = try await plan(["-scheme", "App"])
    let targets = try XcodeBuildPackage.targets(plan: plan)
    #expect(targets.map(\.module) == ["Service", "My_App"])
    #expect(targets.map(\.language) == [.c, .swift])
    #expect(targets.allSatisfy { $0.hasMainFile })
    let manifest = XcodeBuildPackage(plan: plan, productPackages: ["Kit": "Kit"]).manifest(targets: targets)
    let root = xcodeProjectFixture.standardizedFileURL.path
    #expect(manifest.contains(".package(path: \"\(root)/Kit\")"))
    #expect(manifest.contains(".product(name: \"Kit\", package: \"Kit\")"))
    #expect(manifest.contains(".executable(name: \"My_App\", targets: [\"My_App\"])"))
    #expect(manifest.contains(".define(\"DEBUG\")"))
    #expect(manifest.contains(".swiftLanguageMode(.v6)"))
    #expect(manifest.contains("\"-lz\""))
    #expect(manifest.contains("platforms: [.macOS(\"15.0\")]"))
    let dependencyInfo = "/dd/Build/Intermediates.noindex/Fixture.build/Debug/App.build/My App_dependency_info.dat"
    #expect(manifest.contains("\"-dependency_info\", \"-Xlinker\", \"\(dependencyInfo)\""))
    var mixed = try #require(targets.last)
    mixed.cSources = [xcodeProjectFixture.appendingPathComponent("Sources/Helper.c")]
    let mixedManifest = XcodeBuildPackage(plan: plan, productPackages: [:]).manifest(targets: [mixed])
    #expect(mixedManifest.contains("name: \"My_App_C\""))
    #expect(mixedManifest.contains("dependencies: [\"My_App_C\"]"))
    #expect(XcodeBuildPackage.linkPath(for: URL(fileURLWithPath: "/a/b/c.swift"), projectDirectory: URL(fileURLWithPath: "/a/p"))
        == "__/b/c.swift")
}

@Test func findsModulesThatRecordConstValues() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("xtool-constvalues-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: directory) }
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    try Data("[]\n".utf8).write(to: directory.appendingPathComponent("a.swift.swiftconstvalues"))
    #expect(XcodeBuildDriver.constValueFiles(in: directory).recorded == false)
    try Data(#"[{"typeName": "Kit.Intent"}]"#.utf8).write(to: directory.appendingPathComponent("b.swift.swiftconstvalues"))
    let (files, recorded) = XcodeBuildDriver.constValueFiles(in: directory)
    #expect(recorded)
    #expect(files.map(\.lastPathComponent) == ["a.swift.swiftconstvalues", "b.swift.swiftconstvalues"])
}

@Test func readsPackageDeploymentTargetsFromSwiftPM() throws {
    let description = Data("""
    {"swiftCommands": {
      "C.Sharing.module": {"moduleName": "Sharing", "otherArguments": ["-target", "arm64-apple-macosx10.15", "-g"]},
      "C.Kit.module": {"moduleName": "Kit", "otherArguments": ["-target", "arm64-apple-ios16.0-simulator"]}
    }}
    """.utf8)
    #expect(try XcodeBuildDriver.deploymentTargets(description: description) == ["Sharing": "10.15", "Kit": "16.0"])
}

/// SwiftPM compiles each package for its declared minimum only while the triple carries no OS
/// version; a versioned `--triple` would apply the app's deployment target to every package.
@Test func leavesPackageDeploymentTargetsToSwiftPM() async throws {
    for destination in ["platform=macOS", "generic/platform=iOS Simulator"] {
        let arguments = ["-scheme", "App", "-destination", destination]
        let driver = XcodeBuildDriver(plan: try await plan(arguments), options: try XcodeBuildOptions(arguments: arguments))
        #expect(try TargetTriple(driver.triple).deploymentTarget == nil)
        let settings = try await BuildSettings(configuration: .debug, triple: driver.triple, buildSystem: .swiftPM)
        #expect(!settings.sdkOptions.contains("--triple"))
    }
}

@Test func canonicalizesPathsThroughSymlinks() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("xtool-canonical-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let real = root.appendingPathComponent("real")
    try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("link"), withDestinationURL: real)
    let resolved = try #require(realpath(root.path, nil))
    defer { free(resolved) }
    let canonical = XcodeBuildPlan.canonical(root.appendingPathComponent("link/missing/dd"))
    #expect(canonical.path == String(cString: resolved) + "/real/missing/dd")
}

@Test func readsLinkedModulesBelowTheBinDirectory() {
    let bin = URL(fileURLWithPath: "/repo/.build/xcode/scratch/arm64-apple-macosx/debug")
    let objects = """
    /repo/.build/xcode/scratch/arm64-apple-macosx/debug/Sharing.build/Shared.swift.o
    /repo/.build/xcode/scratch/arm64-apple-macosx/debug/Preload.build/__/src/preload.c.o
    /repo/.build/xcode/scratch/arm64-apple-macosx/debug/libghostty-fat.a
    """
    #expect(XcodeBuildDriver.modules(linking: objects, binDirectory: bin) == ["Sharing", "Preload"])
}

@Test func mergesAssetCatalogsLikeActool() throws {
    let manager = FileManager.default
    let root = manager.temporaryDirectory.appendingPathComponent("xtool-merge-\(UUID().uuidString)")
    defer { try? manager.removeItem(at: root) }
    for path in ["A.xcassets/AppIcon.appiconset", "A.xcassets/Accent.colorset", "B.xcassets/Prepared.appiconset"] {
        try manager.createDirectory(at: root.appendingPathComponent(path), withIntermediateDirectories: true)
    }
    for catalog in ["A", "B"] {
        try Data(catalog.utf8).write(to: root.appendingPathComponent("\(catalog).xcassets/Contents.json"))
    }
    let catalogs = [root.appendingPathComponent("A.xcassets"), root.appendingPathComponent("B.xcassets")]
    let merged = root.appendingPathComponent("Merged.xcassets")
    try XcodeBuildTools.mergeAssetCatalogs(catalogs, appIconName: "Prepared", into: merged)
    #expect(try manager.contentsOfDirectory(atPath: merged.path).sorted()
        == ["Accent.colorset", "Contents.json", "Prepared.appiconset"])
    #expect(try Data(contentsOf: merged.appendingPathComponent("Contents.json")) == Data("A".utf8))
    #expect(throws: (any Error).self) {
        try XcodeBuildTools.mergeAssetCatalogs(catalogs + [catalogs[0]], appIconName: nil, into: root.appendingPathComponent("Twice"))
    }
}

@Test func compilesAssetCatalogsWithAssetKit() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("xtool-assets-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let color = root.appendingPathComponent("Assets.xcassets/Accent.colorset")
    try FileManager.default.createDirectory(at: color, withIntermediateDirectories: true)
    try Data(#"{"info":{"author":"xcode","version":1}}"#.utf8)
        .write(to: root.appendingPathComponent("Assets.xcassets/Contents.json"))
    try Data(#"""
    {"colors":[{"color":{"color-space":"srgb","components":{"alpha":"1.000","blue":"0.5","green":"0.5","red":"0.5"}},
    "idiom":"universal"}],"info":{"author":"xcode","version":1}}
    """#.utf8).write(to: color.appendingPathComponent("Contents.json"))
    let output = root.appendingPathComponent("Resources")
    let partial = try await XcodeBuildTools.compileAssetCatalogsWithAssetKit(AssetCatalogRequest(
        catalogs: [root.appendingPathComponent("Assets.xcassets")], platform: .macOS, deploymentTarget: "15.0",
        appIconName: nil, accentColorName: nil, targetDevices: ["mac"], developmentRegion: "en", outputDirectory: output
    ))
    #expect(FileManager.default.fileExists(atPath: output.appendingPathComponent("Assets.car").path))
    let info = try #require(try PropertyListSerialization.propertyList(from: partial, format: nil) as? [String: Any])
    #expect(info.isEmpty)
}

@Test func compilesOnlyTargetedDevicesWithAssetKit() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("xtool-devices-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let icon = root.appendingPathComponent("Assets.xcassets/AppIcon.appiconset")
    try FileManager.default.createDirectory(at: icon, withIntermediateDirectories: true)
    try Data(#"{"info":{"author":"xcode","version":1}}"#.utf8)
        .write(to: root.appendingPathComponent("Assets.xcassets/Contents.json"))
    // Xcode's single-size icon, which keys iPhone and iPad renditions.
    try Data(#"""
    {"images":[{"filename":"icon.png","idiom":"universal","platform":"ios","size":"1024x1024"}],
    "info":{"author":"xcode","version":1}}
    """#.utf8).write(to: icon.appendingPathComponent("Contents.json"))
    let png = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg=="
    try #require(Data(base64Encoded: png)).write(to: icon.appendingPathComponent("icon.png"))

    func car(_ devices: [String]) async throws -> Data {
        let output = root.appendingPathComponent("Resources-\(devices.joined(separator: "-"))")
        _ = try await XcodeBuildTools.compileAssetCatalogsWithAssetKit(AssetCatalogRequest(
            catalogs: [root.appendingPathComponent("Assets.xcassets")], platform: .iOSSimulator, deploymentTarget: "17.0",
            appIconName: "AppIcon", accentColorName: nil, targetDevices: devices, developmentRegion: "en", outputDirectory: output
        ))
        return try Data(contentsOf: output.appendingPathComponent("Assets.car"))
    }
    let both = try await car(["iphone", "ipad"])
    let iphone = try await car(["iphone"])
    #expect(iphone.count < both.count)
    #expect(try await car(["ipad"]) != iphone)
}

@Test func compilationCachingAddsCacheFlagsOnlyWhenEnabled() async throws {
    let options = try XcodeBuildOptions(arguments: ["-scheme", "App", "-derivedDataPath", "/dd"])
    let off = try await plan(["-scheme", "App"])
    #expect(XcodeBuildDriver(plan: off, options: options).compilationCacheFlags().isEmpty)

    let on = try await plan(["-scheme", "App", "COMPILATION_CACHE_ENABLE_CACHING=YES", "MODULE_CACHE_DIR=/shared/modules"])
    let flags = XcodeBuildDriver(plan: on, options: options).compilationCacheFlags()
    #expect(Array(flags.prefix(4)) == ["-explicit-module-build", "-cache-compile-job", "-cas-path", "/dd/CompilationCache.noindex"])
    #expect(flags.contains("/dd/Build/Intermediates.noindex/xtool/Debug/scratch=/^build"))
    #expect(Array(flags.suffix(2)) == ["-module-cache-path", "/shared/modules"])
}

@Test func resolvedFileOptionsPinSwiftPM() async throws {
    let app = try await plan(["-scheme", "App"])
    let free = try XcodeBuildOptions(arguments: ["-scheme", "App"])
    #expect(XcodeBuildDriver(plan: app, options: free).resolutionFlags.isEmpty)
    let pinned = try XcodeBuildOptions(arguments: [
        "-scheme", "App", "-onlyUsePackageVersionsFromResolvedFile", "-disableAutomaticPackageResolution",
    ])
    #expect(XcodeBuildDriver(plan: app, options: pinned).resolutionFlags == ["--force-resolved-versions", "--disable-automatic-resolution"])
}
