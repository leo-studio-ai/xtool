# Swift on Linux plus xtool's Darwin SDK, for cross-compiling macOS and iOS code.
# Built by build.sh, whose context is the directory holding darwin.xtoolsdk.

ARG SWIFT_VERSION=6.4.0

FROM swift:${SWIFT_VERSION}-noble

# Mirrors `xtool sdk install darwin.xtoolsdk`: the SDK uses the host toolchain's
# clang headers, since intrinsics differ between LLVM versions.
COPY darwin.xtoolsdk /root/.swiftpm/swift-sdks/darwin.artifactbundle
RUN resources="$(swift -print-target-info | sed -n 's/.*"runtimeResourcePath": "\(.*\)".*/\1/p')" \
    && cp -a "$resources/clang/include" \
        /root/.swiftpm/swift-sdks/darwin.artifactbundle/Developer/Toolchains/XcodeDefault.xctoolchain/usr/lib/swift/clang/include \
    && swift sdk list | grep -qx darwin
