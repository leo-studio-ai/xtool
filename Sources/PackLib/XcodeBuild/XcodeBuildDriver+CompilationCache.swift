import Foundation

/// Xcode's compilation caching, applied to the Swift compiler: with `COMPILATION_CACHE_ENABLE_CACHING`,
/// each compile job is keyed on its content and replayed from the CAS when an identical job ran before,
/// in this build directory or any other that shares the CAS.
extension XcodeBuildDriver {
    func compilationCacheFlags() -> [String] {
        guard let main = plan.targets.last?.settings, main.bool("COMPILATION_CACHE_ENABLE_CACHING") else { return [] }
        let cas = main.value("COMPILATION_CACHE_CAS_PATH")
        var flags = [
            "-explicit-module-build", "-cache-compile-job",
            "-cas-path", cas.isEmpty ? plan.derivedData.appendingPathComponent("CompilationCache.noindex").path : cas,
        ]
        if main.bool("COMPILATION_CACHE_ENABLE_DIAGNOSTIC_REMARKS") { flags.append("-Rcache-compile-job") }
        // Keys spell paths under the build and source roots by a fixed alias, so a checkout at another
        // path can share entries. The build root comes first: it may lie inside the source root.
        for (root, alias) in [(scratchDirectory.path, "/^build"), (sourceRoot.path, "/^src")] {
            flags += [
                "-scanner-prefix-map", "\(root)=\(alias)",
                "-Xfrontend", "-cache-replay-prefix-map", "-Xfrontend", alias, "-Xfrontend", root,
            ]
        }
        // SwiftPM puts the module cache in each scratch directory, which keeps keys from matching across
        // build directories. A shared MODULE_CACHE_DIR avoids that.
        let moduleCache = main.value("MODULE_CACHE_DIR")
        if !moduleCache.isEmpty { flags += ["-module-cache-path", moduleCache] }
        return flags
    }

    /// The repository holding the project, else the project's directory.
    var sourceRoot: URL {
        let project = plan.project.path.deletingLastPathComponent()
        var directory = project
        while directory.path != "/" {
            if FileManager.default.fileExists(atPath: directory.appendingPathComponent(".git").path) { return directory }
            directory.deleteLastPathComponent()
        }
        return project
    }
}
