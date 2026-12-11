#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
IMAGE_NAME="${RUSTDESK_LINUX_BUILDER_IMAGE:-rustdesk-linux-builder:local}"
OUT_DIR="${REPO_ROOT}/dist"
RUN_TESTS="${RUN_TESTS:-1}"

mkdir -p "${OUT_DIR}"

echo "==> Building Docker image ${IMAGE_NAME}"
docker build -f "${REPO_ROOT}/scripts/linux-builder.Dockerfile" -t "${IMAGE_NAME}" "${REPO_ROOT}"

echo "==> Running RustDesk Linux .deb build in Docker"
docker run --rm \
    -v "${REPO_ROOT}:/src:ro" \
    -v "${OUT_DIR}:/out" \
    -v rustdesk-linux-cargo-registry:/opt/cargo/registry \
    -v rustdesk-linux-cargo-git:/opt/cargo/git \
    -v rustdesk-linux-pub-cache:/root/.pub-cache \
    -e "RUN_TESTS=${RUN_TESTS}" \
    -e "HOST_UID=$(id -u)" \
    -e "HOST_GID=$(id -g)" \
    "${IMAGE_NAME}" \
    bash -euo pipefail -c '
        git config --global --add safe.directory "*"
        rm -rf /workspace/* /workspace/.[!.]* /workspace/..?* 2>/dev/null || true
        cp -a /src/. /workspace/
        rm -rf /workspace/.git /workspace/target /workspace/dist /workspace/flutter/build
        cd /workspace
        git init -q

        echo "==> Generating flutter_rust_bridge bindings (Flutter 3.22.3)"
        cp flutter/pubspec.yaml flutter/pubspec.yaml.orig
        cp flutter/pubspec.lock flutter/pubspec.lock.orig
        sed -i -e "s/extended_text: 14.0.0/extended_text: 13.0.0/g" flutter/pubspec.yaml
        git apply .github/patches/flutter_3.22_bridge_pubspec.lock.diff
        (cd flutter && PATH="/opt/flutter-bridge/bin:${PATH}" flutter pub get --enforce-lockfile)
        PATH="/opt/flutter-bridge/bin:${PATH}" flutter_rust_bridge_codegen \
            --rust-input ./src/flutter_ffi.rs \
            --dart-output ./flutter/lib/generated_bridge.dart \
            --c-output ./flutter/macos/Runner/bridge_generated.h
        cp ./flutter/macos/Runner/bridge_generated.h ./flutter/ios/Runner/bridge_generated.h
        mv flutter/pubspec.yaml.orig flutter/pubspec.yaml
        mv flutter/pubspec.lock.orig flutter/pubspec.lock

        if [[ "${RUN_TESTS}" == "1" ]]; then
            echo "==> Running headless CM Rust unit tests"
            cargo test --locked --lib ui_cm_interface --features hwcodec,flutter,unix-file-copy-paste,drm,drm-wake
        fi

        echo "==> Building libdrmtap"
        python3 - <<PY
import importlib.util, sys
spec = importlib.util.spec_from_file_location("b", "build.py")
b = importlib.util.module_from_spec(spec)
sys.argv = ["build.py"]
spec.loader.exec_module(b)
print("built:", b.build_libdrmtap_so())
PY
        export DRMTAP_PREBUILT_DIR=/workspace/third_party/libdrmtap/build-pkg

        echo "==> Building release librustdesk.so"
        sed -i "s/\[\"cdylib\", \"staticlib\", \"rlib\"\]/\[\"cdylib\"\]/g" Cargo.toml
        cargo build --locked --lib --features hwcodec,flutter,unix-file-copy-paste,drm,drm-wake --release

        echo "==> Building Flutter Linux release and packaging .deb"
        (cd flutter && flutter pub get --enforce-lockfile)
        export CARGO_INCREMENTAL=0
        export DEB_ARCH=amd64
        python3 ./build.py --flutter --skip-cargo

        shopt -s nullglob
        debs=(rustdesk-*.deb)
        if [[ "${#debs[@]}" -ne 1 ]]; then
            echo "Expected one rustdesk-*.deb, found: ${debs[*]-none}" >&2
            exit 1
        fi
        deb="${debs[0]}"
        out_deb="/out/${deb%%.deb}-x86_64.deb"
        cp "${deb}" "${out_deb}"
        chown "${HOST_UID}:${HOST_GID}" "${out_deb}"

        echo "==> Verifying .deb contents"
        contents="$(dpkg -c "${out_deb}")"
        if [[ ! "${contents}" =~ usr/lib/rustdesk/libdrmtap\.so\.0\.[0-9]+\.[0-9]+ ]]; then
            echo "${out_deb} is missing versioned libdrmtap.so.0.x.y" >&2
            exit 1
        fi
        rm -rf /tmp/deb && dpkg-deb -R "${out_deb}" /tmp/deb
        if ! grep -qF /usr/lib/rustdesk/libdrmtap.so.0 /tmp/deb/usr/share/rustdesk/lib/librustdesk.so; then
            echo "${out_deb} librustdesk.so missing drm feature reference" >&2
            exit 1
        fi
        echo "==> Built Linux package: ${out_deb}"
    '
