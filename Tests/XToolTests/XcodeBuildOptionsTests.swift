import Testing
@testable import PackLib

@Test func parsesAPinnedPluginInvocation() throws {
    let options = try XcodeBuildOptions(arguments: [
        "-clonedSourcePackagesDirPath", "/cache/pkgs",
        "-project", "/repo/App.xcodeproj", "-scheme", "App", "-configuration", "Beta-Debug",
        "-destination", "platform=macOS,arch=arm64", "-derivedDataPath", "/dd",
        "-xcconfig", "/prepared.xcconfig", "-skipMacroValidation", "-skipPackagePluginValidation",
        "-onlyUsePackageVersionsFromResolvedFile", "build",
        "CODE_SIGN_IDENTITY=", "CODE_SIGNING_REQUIRED=NO", "OTHER_SWIFT_FLAGS=$(inherited) -DX", "CODE_SIGNING_REQUIRED=YES",
    ])
    #expect(options.project == "/repo/App.xcodeproj")
    #expect(options.scheme == "App")
    #expect(options.configuration == "Beta-Debug")
    #expect(options.destinations == ["platform=macOS,arch=arm64"])
    #expect(options.derivedDataPath == "/dd")
    #expect(options.xcconfig == "/prepared.xcconfig")
    #expect(options.clonedSourcePackagesDirPath == "/cache/pkgs")
    #expect(options.actions == [.build])
    #expect(options.onlyUsePackageVersionsFromResolvedFile && options.skipMacroValidation && options.skipPackagePluginValidation)
    #expect(options.overrideValues == [
        "CODE_SIGN_IDENTITY": "", "CODE_SIGNING_REQUIRED": "YES", "OTHER_SWIFT_FLAGS": "$(inherited) -DX",
    ])
}

@Test func parsesQueries() throws {
    let settings = try XcodeBuildOptions(arguments: ["-showBuildSettings", "-json", "-project", "A.xcodeproj", "-scheme", "S"])
    #expect(settings.showBuildSettings && settings.json && settings.actions.isEmpty)
    #expect(try XcodeBuildOptions(arguments: ["-list"]).list)
    #expect(try XcodeBuildOptions(arguments: ["-version"]).version)
    let resolve = try XcodeBuildOptions(arguments: ["-resolvePackageDependencies", "-project", "A.xcodeproj"])
    #expect(resolve.resolvePackageDependencies)
}

@Test(arguments: [
    (["-enableCodeCoverage", "YES"], "is not supported"),
    (["test"], "Unknown build action 'test'"),
    (["archive"], "Unknown build action"),
    (["-project"], "requires an argument"),
    (["-jobs", "zero"], "positive number"),
    (["-project", "a.xcodeproj", "-workspace", "b.xcworkspace"], "cannot be combined"),
])
func rejectsUnsupportedArguments(arguments: [String], message: String) {
    #expect {
        try XcodeBuildOptions(arguments: arguments)
    } throws: { error in
        "\(error)".contains(message)
    }
}

@Test func parsesDestinations() throws {
    #expect(try XcodeBuildDestination("platform=macOS,arch=arm64") == .init(platform: .macOS, architecture: "arm64"))
    #expect(try XcodeBuildDestination("platform=macOS") == .init(platform: .macOS))
    #expect(try XcodeBuildDestination("generic/platform=iOS Simulator") == .init(platform: .iOSSimulator, isGeneric: true))
    #expect(try XcodeBuildDestination("generic/platform=iOS") == .init(platform: .iOS, isGeneric: true))
    #expect(try XcodeBuildDestination("platform=iOS Simulator,name=iPhone 17,OS=26.0")
        == .init(platform: .iOSSimulator, selectors: ["name": "iPhone 17", "OS": "26.0"]))
    #expect(throws: (any Error).self) { try XcodeBuildDestination("platform=tvOS") }
    #expect(throws: (any Error).self) { try XcodeBuildDestination("platform=macOS,variant=Mac Catalyst") }
    #expect(throws: (any Error).self) { try XcodeBuildDestination("macOS") }
}
