FROM ubuntu:22.04

ARG DEBIAN_FRONTEND=noninteractive
ARG RUST_VERSION=1.75.0
ARG FLUTTER_VERSION=3.24.5
ARG BRIDGE_FLUTTER_VERSION=3.22.3
ARG VCPKG_COMMIT_ID=9e593bb18ea69cc5095e012465dcd675a822ed0d
ARG VCPKG_CMAKE_VERSION=4.3.0
ARG CARGO_EXPAND_VERSION=1.0.95
ARG FLUTTER_RUST_BRIDGE_VERSION=1.80.1

RUN apt-get update -y && \
    apt-get install -y --no-install-recommends \
        autoconf \
        automake \
        build-essential \
        ca-certificates \
        clang \
        curl \
        dpkg-dev \
        fakeroot \
        file \
        g++ \
        gcc \
        git \
        libasound2-dev \
        libayatana-appindicator3-dev \
        libclang-dev \
        libdrm-dev \
        libegl1-mesa-dev \
        libgles2-mesa-dev \
        libgstreamer-plugins-base1.0-dev \
        libgstreamer1.0-dev \
        libgtk-3-dev \
        libpulse-dev \
        libssl-dev \
        libtool \
        libva-dev \
        libxcb-randr0-dev \
        libxcb-shape0-dev \
        libxcb-xfixes0-dev \
        libxdo-dev \
        libxfixes-dev \
        llvm-dev \
        m4 \
        meson \
        nasm \
        ninja-build \
        pkg-config \
        python3 \
        python3-pip \
        unzip \
        wget \
        xz-utils \
        yasm \
        zip && \
    apt-get remove -y libopus-dev || true && \
    rm -rf /var/lib/apt/lists/*

# vcpkg 2026.07.29 SPDX scripts require CMake 4.3+.
RUN python3 -m pip install --no-cache-dir "cmake==${VCPKG_CMAKE_VERSION}"

# Pinned Rust 1.75.0 matching upstream flutter-build.yml.
RUN cd /tmp && \
    wget -q -O rust.tar.gz "https://static.rust-lang.org/dist/rust-${RUST_VERSION}-x86_64-unknown-linux-gnu.tar.gz" && \
    echo "473978b6f8ff216389f9e89315211c6b683cf95a966196e7914b46e8cf0d74f6  rust.tar.gz" | sha256sum -c - && \
    tar -xzf rust.tar.gz && \
    "rust-${RUST_VERSION}-x86_64-unknown-linux-gnu/install.sh" && \
    rm -rf /tmp/rust.tar.gz "/tmp/rust-${RUST_VERSION}-x86_64-unknown-linux-gnu"

ENV CARGO_HOME=/opt/cargo
ENV PATH="/opt/cargo/bin:/opt/flutter/bin:${PATH}"

RUN cargo install cargo-expand --version "${CARGO_EXPAND_VERSION}" --locked && \
    cargo install flutter_rust_bridge_codegen --version "${FLUTTER_RUST_BRIDGE_VERSION}" --features "uuid" --locked && \
    rm -rf /opt/cargo/registry/cache /opt/cargo/registry/src /tmp/cargo-install*

# Pinned vcpkg dependencies matching vcpkg.json.
WORKDIR /tmp/vcpkg-manifest
COPY vcpkg.json ./
COPY res/vcpkg ./res/vcpkg
COPY res/vcpkg-triplets ./res/vcpkg-triplets

ENV VCPKG_ROOT=/opt/vcpkg
ENV VCPKG_FORCE_SYSTEM_BINARIES=1
RUN --mount=type=cache,target=/root/.cache/vcpkg \
    git clone https://github.com/microsoft/vcpkg.git "${VCPKG_ROOT}" && \
    git -C "${VCPKG_ROOT}" checkout "${VCPKG_COMMIT_ID}" && \
    "${VCPKG_ROOT}/bootstrap-vcpkg.sh" -disableMetrics && \
    "${VCPKG_ROOT}/vcpkg" install --triplet x64-linux --x-install-root="${VCPKG_ROOT}/installed" && \
    rm -rf "${VCPKG_ROOT}/buildtrees" "${VCPKG_ROOT}/downloads" "${VCPKG_ROOT}/packages" /tmp/vcpkg-manifest

# Flutter 3.24.5 (desktop build) + Flutter 3.22.3 (bridge codegen matching bridge.yml).
COPY .github/patches/flutter_3.24.4_dropdown_menu_enableFilter.diff /tmp/
RUN git config --global --add safe.directory "*" && \
    cd /opt && \
    wget -q "https://storage.googleapis.com/flutter_infra_release/releases/stable/linux/flutter_linux_${FLUTTER_VERSION}-stable.tar.xz" && \
    echo "a7c82f551a9eae018e078f6bb186171e5a77920d35a3d75a61d9a593d0a9e4ae  flutter_linux_${FLUTTER_VERSION}-stable.tar.xz" | sha256sum -c - && \
    tar -xf "flutter_linux_${FLUTTER_VERSION}-stable.tar.xz" && \
    rm "flutter_linux_${FLUTTER_VERSION}-stable.tar.xz" && \
    git -C /opt/flutter apply /tmp/flutter_3.24.4_dropdown_menu_enableFilter.diff && \
    rm /tmp/flutter_3.24.4_dropdown_menu_enableFilter.diff && \
    /opt/flutter/bin/flutter config --no-analytics --enable-linux-desktop && \
    /opt/flutter/bin/flutter precache --linux --no-android --no-ios --no-web --no-fuchsia --no-macos --no-windows && \
    wget -q "https://storage.googleapis.com/flutter_infra_release/releases/stable/linux/flutter_linux_${BRIDGE_FLUTTER_VERSION}-stable.tar.xz" && \
    mkdir -p /opt/flutter-bridge-tmp && \
    tar -xf "flutter_linux_${BRIDGE_FLUTTER_VERSION}-stable.tar.xz" -C /opt/flutter-bridge-tmp && \
    mv /opt/flutter-bridge-tmp/flutter /opt/flutter-bridge && \
    rm -rf /opt/flutter-bridge-tmp "flutter_linux_${BRIDGE_FLUTTER_VERSION}-stable.tar.xz" && \
    /opt/flutter-bridge/bin/flutter config --no-analytics

WORKDIR /workspace
