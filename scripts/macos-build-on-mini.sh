#!/usr/bin/env bash
set -euo pipefail

SNAPSHOT_DIR="${1:?usage: macos-build-on-mini.sh <snapshot-dir> [sign-identity]}"
SIGN_IDENTITY="${2:-}"
RUN_TESTS="${RUN_TESTS:-1}"

TOOLCHAIN_DIR="${HOME}/rustdesk-toolchain"
VCPKG_COMMIT_ID="9e593bb18ea69cc5095e012465dcd675a822ed0d"
FLUTTER_VERSION="3.44.9"
MAC_RUST_VERSION="1.81"
CARGO_EXPAND_VERSION="1.0.95"
FLUTTER_RUST_BRIDGE_VERSION="1.80.1"
NASM_VERSION="2.16.03"
NASM_SHA256="0d29bcd8a5fc617333f4549c7c1f93d1866a4a0915c40359e0a8585bb1a5aa75"

export PATH="/opt/homebrew/bin:/usr/local/bin:${HOME}/.cargo/bin:${TOOLCHAIN_DIR}/bin:${PATH}"
export HOMEBREW_NO_AUTO_UPDATE=1
mkdir -p "${TOOLCHAIN_DIR}/bin" "${TOOLCHAIN_DIR}/target"

echo "==> Checking Homebrew build tools on mini"
for formula in llvm create-dmg gnu-sed cmake ninja cocoapods pkg-config; do
    if ! brew list --formula "${formula}" >/dev/null 2>&1; then
        brew install "${formula}"
    fi
done
export PATH="$(brew --prefix gnu-sed)/libexec/gnubin:$(brew --prefix llvm)/bin:${PATH}"
export LIBCLANG_PATH="$(brew --prefix llvm)/lib"

if [[ ! -x "${TOOLCHAIN_DIR}/bin/nasm" ]]; then
    echo "==> Installing pinned NASM ${NASM_VERSION} (aom requires NASM 2.x)"
    tmp_nasm="$(mktemp -d)"
    curl -fsSL "https://www.nasm.us/pub/nasm/releasebuilds/${NASM_VERSION}/macosx/nasm-${NASM_VERSION}-macosx.zip" -o "${tmp_nasm}/nasm.zip"
    echo "${NASM_SHA256}  ${tmp_nasm}/nasm.zip" | shasum -a 256 -c -
    unzip -q "${tmp_nasm}/nasm.zip" -d "${tmp_nasm}"
    cp "${tmp_nasm}/nasm-${NASM_VERSION}/nasm" "${TOOLCHAIN_DIR}/bin/nasm"
    chmod +x "${TOOLCHAIN_DIR}/bin/nasm"
    rm -rf "${tmp_nasm}"
fi

echo "==> Ensuring Rust ${MAC_RUST_VERSION} toolchain + bridge codegen"
if ! rustup toolchain list | grep -q "^${MAC_RUST_VERSION}"; then
    rustup toolchain install "${MAC_RUST_VERSION}" --component rustfmt --target aarch64-apple-darwin
fi
export RUSTUP_TOOLCHAIN="${MAC_RUST_VERSION}"

if ! command -v cargo-expand >/dev/null 2>&1 || [[ "$(cargo expand --version 2>/dev/null || true)" != *"${CARGO_EXPAND_VERSION}"* ]]; then
    cargo install cargo-expand --version "${CARGO_EXPAND_VERSION}" --locked
fi
if ! command -v flutter_rust_bridge_codegen >/dev/null 2>&1 || [[ "$(flutter_rust_bridge_codegen --version 2>/dev/null || true)" != *"${FLUTTER_RUST_BRIDGE_VERSION}"* ]]; then
    cargo install flutter_rust_bridge_codegen --version "${FLUTTER_RUST_BRIDGE_VERSION}" --features "uuid" --locked
fi

FLUTTER_ROOT="${TOOLCHAIN_DIR}/flutter-${FLUTTER_VERSION}"
if [[ ! -x "${FLUTTER_ROOT}/bin/flutter" ]]; then
    echo "==> Installing Flutter ${FLUTTER_VERSION} (arm64 macOS)"
    tmp_fl="$(mktemp -d)"
    curl -fsSL "https://storage.googleapis.com/flutter_infra_release/releases/stable/macos/flutter_macos_arm64_${FLUTTER_VERSION}-stable.zip" -o "${tmp_fl}/flutter.zip"
    unzip -q "${tmp_fl}/flutter.zip" -d "${tmp_fl}"
    mv "${tmp_fl}/flutter" "${FLUTTER_ROOT}"
    rm -rf "${tmp_fl}"
fi
export PATH="${FLUTTER_ROOT}/bin:${PATH}"

flutter config --no-analytics --enable-macos-desktop --no-enable-swift-package-manager
# Workaround for https://github.com/flutter/flutter/issues/133533 (matching CI).
if grep -q '^[^/]*_setFramesEnabledState(false);' "${FLUTTER_ROOT}/packages/flutter/lib/src/scheduler/binding.dart"; then
    sed -i -e 's/_setFramesEnabledState(false);/\/\/_setFramesEnabledState(false);/g' \
        "${FLUTTER_ROOT}/packages/flutter/lib/src/scheduler/binding.dart"
fi

export VCPKG_ROOT="${TOOLCHAIN_DIR}/vcpkg"
if [[ ! -d "${VCPKG_ROOT}/.git" ]]; then
    echo "==> Cloning vcpkg (${VCPKG_COMMIT_ID})"
    git clone https://github.com/microsoft/vcpkg.git "${VCPKG_ROOT}"
fi
if [[ "$(git -C "${VCPKG_ROOT}" rev-parse HEAD)" != "${VCPKG_COMMIT_ID}" ]]; then
    git -C "${VCPKG_ROOT}" fetch --all --tags
    git -C "${VCPKG_ROOT}" checkout "${VCPKG_COMMIT_ID}"
fi
if [[ ! -x "${VCPKG_ROOT}/vcpkg" ]]; then
    "${VCPKG_ROOT}/bootstrap-vcpkg.sh" -disableMetrics
fi

cd "${SNAPSHOT_DIR}"
rm -rf .git
git init -q
ln -sfn "${TOOLCHAIN_DIR}/target" "${SNAPSHOT_DIR}/target"

echo "==> Installing vcpkg dependencies for arm64-osx"
"${VCPKG_ROOT}/vcpkg" install --triplet arm64-osx --x-install-root="${VCPKG_ROOT}/installed"

echo "==> Applying Flutter 3.44 source patches in snapshot"
bash .github/patches/apply_flutter_3.44_source_patches.sh

echo "==> Running flutter pub get and generating flutter_rust_bridge bindings"
(cd flutter && flutter pub get --enforce-lockfile)
flutter_rust_bridge_codegen \
    --rust-input ./src/flutter_ffi.rs \
    --dart-output ./flutter/lib/generated_bridge.dart \
    --c-output ./flutter/macos/Runner/bridge_generated.h
cp ./flutter/macos/Runner/bridge_generated.h ./flutter/ios/Runner/bridge_generated.h

echo "==> Setting MACOSX_DEPLOYMENT_TARGET=12.3 for Apple Silicon build"
MIN_MACOS_VERSION="12.3"
sed -i -e "s/MACOSX_DEPLOYMENT_TARGET\=[0-9]*.[0-9]*/MACOSX_DEPLOYMENT_TARGET=${MIN_MACOS_VERSION}/" build.py
sed -i -e "s/platform :osx, '.*'/platform :osx, '${MIN_MACOS_VERSION}'/" flutter/macos/Podfile
sed -i -e "s/osx_minimum_system_version = \"[0-9]*.[0-9]*\"/osx_minimum_system_version = \"${MIN_MACOS_VERSION}\"/" Cargo.toml
sed -i -e "s/MACOSX_DEPLOYMENT_TARGET = [0-9]*.[0-9]*;/MACOSX_DEPLOYMENT_TARGET = ${MIN_MACOS_VERSION};/" flutter/macos/Runner.xcodeproj/project.pbxproj
python3 - <<PY
from pathlib import Path
p = Path("flutter/macos/Podfile")
text = p.read_text()
needle = "    flutter_additional_macos_build_settings(target)\n"
patch = (
    needle
    + "    target.build_configurations.each do |config|\n"
    + "      config.build_settings['MACOSX_DEPLOYMENT_TARGET'] = '${MIN_MACOS_VERSION}'\n"
    + "    end\n"
)
assert needle in text, "Podfile post_install anchor not found"
p.write_text(text.replace(needle, patch, 1))
PY
export MACOSX_DEPLOYMENT_TARGET="${MIN_MACOS_VERSION}"

echo "==> Building RustDesk macOS release bundle"
python3 ./build.py --flutter --hwcodec --unix-file-copy-paste --screencapturekit

if [[ "${RUN_TESTS}" == "1" ]]; then
    echo "==> Running headless CM Rust unit tests on macOS"
    FEATURES="$(python3 ./build.py --flutter --hwcodec --unix-file-copy-paste --screencapturekit --print-features)"
    cargo test --locked --release --lib ui_cm_interface --features "${FEATURES}"
fi

APP_PATH="./flutter/build/macos/Build/Products/Release/RustDesk.app"
VERSION="$(python3 -c 'import re; print(re.search(r"^version\s*=\s*\"([^\"]+)\"", open("Cargo.toml").read(), re.M).group(1))')"
DMG_PATH="./rustdesk-${VERSION}-aarch64.dmg"

if [[ -z "${SIGN_IDENTITY}" ]]; then
    SIGN_IDENTITY="$(security find-identity -v -p codesigning | grep -v REVOKED | grep 'Apple Development: Noah Isaacson' | head -n 1 | awk '{print $2}' || true)"
fi
if [[ -z "${SIGN_IDENTITY}" ]]; then
    SIGN_IDENTITY="-"
fi

echo "==> Signing ${APP_PATH} and packaging ${DMG_PATH} via Aqua session (identity ${SIGN_IDENTITY})"
python3 "${SNAPSHOT_DIR}/scripts/macos-sign-on-mini.py" \
    "${SNAPSHOT_DIR}" \
    "${APP_PATH}" \
    "${DMG_PATH}" \
    "${SIGN_IDENTITY}"

echo "==> Built macOS artifacts:"
ls -lh "${DMG_PATH}"
echo "MACOS_DMG=${DMG_PATH}"
