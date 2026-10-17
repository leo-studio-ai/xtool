import Foundation
import ArgumentParser
import PackLib
import XcodeProjects
import XUtils

struct XcodeBuildCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "xcodebuild",
        abstract: "Build an Xcode project with xcodebuild's command line",
        discussion: """
        Accepts the xcodebuild arguments for building a project's schemes or targets, \
        querying its settings, and resolving its packages. Install scripts/xcodebuild first \
        in PATH to use xtool wherever xcodebuild is invoked.
        """
    )

    @Argument(parsing: .captureForPassthrough, help: "xcodebuild arguments")
    var arguments: [String] = []

    func run() async throws {
        // Keep this process's lines in order with the output of the tools it runs.
        setvbuf(stdout, nil, _IOLBF, 0)
        let options: XcodeBuildOptions
        do {
            options = try XcodeBuildOptions(arguments: arguments)
        } catch {
            FileHandle.standardError.write(Data("\(error)\n".utf8))
            throw ExitCode(64)
        }
        if options.version {
            print(Self.version())
            return
        }
        let workingDirectory = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
        if options.list {
            let project = try XcodeProjectDescription(
                contentsOf: XcodeBuildPlan.projectURL(options: options, workingDirectory: workingDirectory)
            )
            print(try Self.list(project, json: options.json))
            return
        }

        let plan = try await XcodeBuildPlan.make(.init(
            options: options, workingDirectory: workingDirectory, environment: ProcessInfo.processInfo.environment,
            defaultDerivedDataRoot: Self.defaultDerivedDataRoot
        ))
        if options.showBuildSettings {
            print(try Self.showBuildSettings(plan, options: options))
            return
        }

        let driver = XcodeBuildDriver(plan: plan, options: options)
        if options.resolvePackageDependencies {
            try await driver.resolvePackageDependencies()
            if options.actions.isEmpty { return }
        }
        for action in options.actions.isEmpty ? [.build] : options.actions {
            let name = action == .clean ? "CLEAN" : "BUILD"
            do {
                switch action {
                case .build: try await driver.build()
                case .clean: try driver.clean()
                }
            } catch {
                FileHandle.standardError.write(Data("\(error)\n".utf8))
                print("** \(name) FAILED **")
                throw ExitCode(65)
            }
            print("** \(name) SUCCEEDED **")
        }
    }

    /// Xcode's own location on macOS; the XDG cache directory elsewhere.
    static var defaultDerivedDataRoot: URL {
        let home = FileManager.default.homeDirectoryForCurrentUser
        #if os(macOS)
        return home.appendingPathComponent("Library/Developer/Xcode/DerivedData", isDirectory: true)
        #else
        let cache = ProcessInfo.processInfo.environment["XDG_CACHE_HOME"].map { URL(fileURLWithPath: $0) }
            ?? home.appendingPathComponent(".cache")
        return cache.appendingPathComponent("xtool/DerivedData", isDirectory: true)
        #endif
    }

    /// Reports the installed Xcode, which provides the SDKs, in xcodebuild's format.
    static func version() -> String {
        #if os(macOS)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/xcode-select")
        process.arguments = ["-p"]
        let pipe = Pipe()
        process.standardOutput = pipe
        if (try? process.run()) != nil {
            process.waitUntilExit()
            let developer = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let plist = URL(fileURLWithPath: developer).deletingLastPathComponent().appendingPathComponent("version.plist")
            if let data = try? Data(contentsOf: plist),
               let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
               let version = info["CFBundleShortVersionString"] as? String,
               let build = info["ProductBuildVersion"] as? String {
                return "Xcode \(version)\nBuild version \(build)"
            }
        }
        #endif
        return "xtool \(XTool.version)\nBuild version \(XTool.version)"
    }

    static func list(_ project: XcodeProjectDescription, json: Bool) throws -> String {
        let configurations = project.configurations.map(\.name)
        let schemes = project.schemes.map(\.name).sorted()
        let targets = project.targets.map(\.name)
        if json {
            let object: [String: Any] = ["project": [
                "configurations": configurations, "name": project.name, "schemes": schemes, "targets": targets,
            ]]
            let data = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys])
            return String(decoding: data, as: UTF8.self)
        }
        func section(_ title: String, _ items: [String]) -> String {
            "    \(title):\n" + items.map { "        \($0)\n" }.joined()
        }
        let fallback = project.defaultConfigurationName ?? configurations.first ?? ""
        return "Information about project \"\(project.name)\":\n"
            + section("Targets", targets) + "\n"
            + section("Build Configurations", configurations) + "\n"
            + "    If no build configuration is specified and -scheme is not passed then \"\(fallback)\" is used.\n\n"
            + section("Schemes", schemes)
    }

    /// Like xcodebuild, lists the targets the invocation names, not their implicit dependencies.
    static func showBuildSettings(_ plan: XcodeBuildPlan, options: XcodeBuildOptions) throws -> String {
        let named: [String]
        if let scheme = options.scheme {
            named = plan.project.schemes.first { $0.name == scheme }?.entries.filter(\.buildForRunning).map(\.targetName) ?? []
        } else if options.allTargets {
            named = plan.project.targets.map(\.name)
        } else if !options.targets.isEmpty {
            named = options.targets
        } else {
            named = plan.project.targets.prefix(1).map(\.name)
        }
        let targets = plan.targets.filter { named.contains($0.name) }
        if options.json {
            let object = targets.map { target -> [String: Any] in
                ["action": "build", "target": target.name, "buildSettings": target.settings.resolved()]
            }
            let data = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys])
            return String(decoding: data, as: UTF8.self)
        }
        return targets.map { target in
            "Build settings for action build and target \(target.name):\n"
                + target.settings.resolved().sorted { $0.key < $1.key }.map { "    \($0.key) = \($0.value)\n" }.joined()
        }.joined(separator: "\n")
    }
}
