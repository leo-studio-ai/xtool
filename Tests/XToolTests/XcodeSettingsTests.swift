import Foundation
import Testing
import XcodeProjects

private func settings(_ levels: [String: String]..., conditions: [String: String] = [:]) -> XcodeSettings {
    XcodeSettings(
        levels: levels.enumerated().map { XcodeSettings.Level(name: "level \($0.offset)", values: $0.element) },
        conditionValues: conditions
    )
}

@Test func higherLevelsOverrideLowerOnes() {
    let stack = settings(["A": "default", "B": "base"], ["A": "project"], ["A": "target"])
    #expect(stack.value("A") == "target")
    #expect(stack.value("B") == "base")
    #expect(stack.value("UNDEFINED") == "")
}

@Test func inheritedReadsTheNextLowerLevel() {
    let stack = settings(
        ["FLAGS": "-a"],
        ["FLAGS": "$(inherited) -b"],
        ["OTHER": "x"],
        ["FLAGS": "$(inherited) -c"]
    )
    #expect(stack.value("FLAGS") == "-a -b -c")
    #expect(stack.list("FLAGS") == ["-a", "-b", "-c"])
    // The topmost assignment wins and `$(inherited)` at the bottom is empty.
    #expect(settings(["X": "$(inherited) y"]).value("X") == " y")
}

@Test func selfReferenceActsAsInherited() {
    let stack = settings(["LDFLAGS": "-lz"], ["LDFLAGS": "$(LDFLAGS) -lc++"])
    #expect(stack.value("LDFLAGS") == "-lz -lc++")
}

@Test func referencesUseTheFullStack() {
    let stack = settings(
        ["PRODUCT_NAME": "$(TARGET_NAME)", "EXECUTABLE_NAME": "$(EXECUTABLE_PREFIX)$(PRODUCT_NAME)$(EXECUTABLE_SUFFIX)"],
        ["TARGET_NAME": "Tool", "EXECUTABLE_PREFIX": "lib", "EXECUTABLE_SUFFIX": ".dylib"],
        ["PRODUCT_NAME": "leo_preload"]
    )
    #expect(stack.value("EXECUTABLE_NAME") == "libleo_preload.dylib")
    #expect(stack.expand("${PRODUCT_NAME}/$EXECUTABLE_PREFIX/$(NOPE)") == "leo_preload/lib/")
}

@Test func nestedReferencesExpandInside() {
    let stack = settings(["CONFIG": "Debug", "FLAGS_Debug": "-Onone", "FLAGS_Release": "-O"])
    #expect(stack.value("FLAGS_$(CONFIG)") == "")
    #expect(stack.expand("$(FLAGS_$(CONFIG))") == "-Onone")
}

@Test func modifiers() {
    let stack = settings([
        "NAME": "Leo Studio-Debug 2",
        "PATH_VALUE": "/tmp/a/../b/File.tar.gz",
        "EMPTY": "",
    ])
    #expect(stack.expand("$(NAME:c99extidentifier)") == "Leo_Studio_Debug_2")
    #expect(stack.expand("$(NAME:rfc1034identifier)") == "Leo-Studio-Debug-2")
    #expect(stack.expand("$(NAME:lower)") == "leo studio-debug 2")
    #expect(stack.expand("$(NAME:upper)") == "LEO STUDIO-DEBUG 2")
    #expect(stack.expand("$(PATH_VALUE:file)") == "File.tar.gz")
    #expect(stack.expand("$(PATH_VALUE:base)") == "File.tar")
    #expect(stack.expand("$(PATH_VALUE:suffix)") == ".gz")
    #expect(stack.expand("$(PATH_VALUE:dir)") == "/tmp/a/../b/")
    #expect(stack.expand("$(PATH_VALUE:standardizepath)") == "/tmp/b/File.tar.gz")
    #expect(stack.expand("$(EMPTY:default=fallback)") == "fallback")
    #expect(stack.expand("$(NAME:default=fallback)") == "Leo Studio-Debug 2")
    #expect(settings(["N": "2fast"]).expand("$(N:c99extidentifier)") == "_2fast")
}

@Test func conditionalAssignmentsMatchSDKArchAndConfig() throws {
    let level = XcodeSettings.Level(name: "project", assignments: [
        XcodeSettings.Assignment(key: "VALUE", value: "plain"),
        try #require(XcodeSettings.Assignment(rawKey: "VALUE[sdk=iphonesimulator*]", value: "simulator")),
        try #require(XcodeSettings.Assignment(rawKey: "VALUE[sdk=iphone*][arch=arm64]", value: "arm-device-or-sim")),
        try #require(XcodeSettings.Assignment(rawKey: "OTHER[config=Release]", value: "release")),
        try #require(XcodeSettings.Assignment(rawKey: "BOTH[sdk=macosx*,arch=x86_64]", value: "intel")),
    ])
    let mac = XcodeSettings(levels: [level], conditionValues: ["sdk": "macosx26.0", "arch": "arm64", "config": "Debug"])
    #expect(mac.value("VALUE") == "plain")
    #expect(mac.value("OTHER") == "")
    #expect(mac.value("BOTH") == "")
    let simulator = XcodeSettings(levels: [level], conditionValues: ["sdk": "iphonesimulator26.0", "arch": "x86_64"])
    #expect(simulator.value("VALUE") == "simulator")
    let armSimulator = XcodeSettings(levels: [level], conditionValues: ["sdk": "iphonesimulator26.0", "arch": "arm64"])
    #expect(armSimulator.value("VALUE") == "arm-device-or-sim")
    let intel = XcodeSettings(levels: [level], conditionValues: ["sdk": "macosx26.0", "arch": "x86_64", "config": "Release"])
    #expect(intel.value("BOTH") == "intel")
    #expect(intel.value("OTHER") == "release")
    #expect(XcodeSettings.Assignment(rawKey: "BAD[sdk]", value: "") == nil)
    #expect(XcodeSettings.Assignment(rawKey: "1BAD", value: "") == nil)
}

@Test func cyclesExpandToEmpty() {
    let stack = settings(["A": "$(B)", "B": "$(A)x"])
    #expect(stack.value("A").allSatisfy { $0 == "x" })
}

@Test func wordSplittingHonorsQuotes() {
    #expect(XcodeSettings.splitWords(#"  -framework Carbon "-I/a b" '-DX="y z"' a\ b "#)
        == ["-framework", "Carbon", "-I/a b", #"-DX="y z""#, "a b"])
    #expect(XcodeSettings.splitWords(#""""#) == [""])
    for word in ["plain", "with space", #"quote""#, #"back\slash"#] {
        #expect(XcodeSettings.splitWords(XcodeSettings.quoteWord(word)) == [word])
    }
}

@Test func xcconfigIncludesCommentsAndConditions() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    try """
    // Shared settings
    #include "base.xcconfig"
    #include? "missing.xcconfig"
    OTHER_LDFLAGS = $(inherited) -lz // trailing comment
    VALUE[sdk=macosx*] = mac
    """.write(to: directory.appendingPathComponent("main.xcconfig"), atomically: true, encoding: .utf8)
    try "OTHER_LDFLAGS = -lbase\nVALUE = any\n".write(
        to: directory.appendingPathComponent("base.xcconfig"), atomically: true, encoding: .utf8
    )
    let level = try XCConfig.level(contentsOf: directory.appendingPathComponent("main.xcconfig"))
    #expect(level.assignments.map(\.key) == ["OTHER_LDFLAGS", "VALUE", "OTHER_LDFLAGS", "VALUE"])
    let stack = XcodeSettings(
        levels: [.init(name: "target", values: ["OTHER_LDFLAGS": "-ltarget"]), level],
        conditionValues: ["sdk": "macosx26.0"]
    )
    #expect(stack.value("OTHER_LDFLAGS") == "-ltarget -lz")
    #expect(stack.value("VALUE") == "mac")

    try #"#include "main.xcconfig""#.write(to: directory.appendingPathComponent("loop.xcconfig"), atomically: true, encoding: .utf8)
    try #"#include "loop.xcconfig""#.write(to: directory.appendingPathComponent("base.xcconfig"), atomically: true, encoding: .utf8)
    #expect(throws: XCConfig.ParseError.self) {
        try XCConfig.level(contentsOf: directory.appendingPathComponent("main.xcconfig"))
    }
    #expect(throws: XCConfig.ParseError.self) { try XCConfig.assignments(in: "not an assignment") }
}
