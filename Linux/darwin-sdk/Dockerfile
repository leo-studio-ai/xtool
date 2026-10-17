# Swift on Linux plus xtool's Darwin SDK, for cross-compiling macOS and iOS code.
# Built by build.sh, whose context is the directory holding darwin.xtoolsdk.

ARG SWIFT_VERSION=6.4.0

FROM swift:${SWIFT_VERSION}-noble AS sdk

# Mirrors `xtool sdk install darwin.xtoolsdk`: the SDK uses the host toolchain's
# clang headers, since intrinsics differ between LLVM versions.
COPY darwin.xtoolsdk /root/.swiftpm/swift-sdks/darwin.artifactbundle
RUN resources="$(swift -print-target-info | sed -n 's/.*"runtimeResourcePath": "\(.*\)".*/\1/p')" \
    && cp -a "$resources/clang/include" \
        /root/.swiftpm/swift-sdks/darwin.artifactbundle/Developer/Toolchains/XcodeDefault.xctoolchain/usr/lib/swift/clang/include \
    && swift sdk list | grep -qx darwin

# The `dev` target adds what building and running xtool itself needs, like
# the root Dockerfile's build-xtool-base, on the same Swift as the SDK image.
FROM sdk AS dev

RUN apt-get update \
    && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
    ca-certificates build-essential git autoconf automake libtool-bin \
    libssl-dev pkg-config libxml2 curl libcurl4-openssl-dev zip unzip \
    liblzma-dev zlib1g-dev \
    && rm -rf /var/lib/apt/lists/*

ADD --keep-git-dir=true https://github.com/libimobiledevice/libplist.git#2.6.0 /src/libplist
ADD --keep-git-dir=true https://github.com/libimobiledevice/libimobiledevice-glue.git#1.3.1 /src/libimobiledevice-glue
ADD --keep-git-dir=true https://github.com/libimobiledevice/libusbmuxd.git#2.1.0 /src/libusbmuxd
ADD --keep-git-dir=true https://github.com/libimobiledevice/libtatsu.git#1.0.4 /src/libtatsu
ADD --keep-git-dir=true https://github.com/libimobiledevice/libimobiledevice.git#master /src/libimobiledevice

RUN for lib in libplist libimobiledevice-glue libusbmuxd libtatsu libimobiledevice; do \
        (cd "/src/$lib" && ./autogen.sh --prefix /usr --without-cython && make && make install) || exit 1; \
    done \
    && rm -rf /src
