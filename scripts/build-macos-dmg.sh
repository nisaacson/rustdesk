#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT_DIR="${REPO_ROOT}/dist"
MINI_HOST="${MINI_HOST:-mini}"
SIGN_IDENTITY="${MACOS_SIGN_IDENTITY:-}"
RUN_TESTS="${RUN_TESTS:-1}"

SNAPSHOT_ID="rustdesk-$(date +%Y%m%d-%H%M%S)"
REMOTE_BASE="rustdesk-builds"
REMOTE_DIR="${REMOTE_BASE}/${SNAPSHOT_ID}"

mkdir -p "${OUT_DIR}"

echo "==> Syncing clean source snapshot to ${MINI_HOST}:~/${REMOTE_DIR}"
ssh -o BatchMode=yes -o ConnectTimeout=10 "${MINI_HOST}" "mkdir -p ~/${REMOTE_DIR}"
rsync -az --delete \
    --exclude '.git' \
    --exclude 'target/' \
    --exclude 'dist/' \
    --exclude 'flutter/build/' \
    --exclude 'flutter/.dart_tool/' \
    --exclude 'third_party/libdrmtap/' \
    "${REPO_ROOT}/" "${MINI_HOST}:~/${REMOTE_DIR}/"

echo "==> Building macOS arm64 .app and .dmg on ${MINI_HOST}"
ssh -o BatchMode=yes "${MINI_HOST}" \
    "RUN_TESTS='${RUN_TESTS}' /bin/bash ~/${REMOTE_DIR}/scripts/macos-build-on-mini.sh \"\$HOME/${REMOTE_DIR}\" '${SIGN_IDENTITY}'"

echo "==> Pulling macOS .dmg artifact back to ${OUT_DIR}"
rsync -az "${MINI_HOST}:~/${REMOTE_DIR}/rustdesk-*-aarch64.dmg" "${OUT_DIR}/"

echo "==> Cleaning old snapshots on ${MINI_HOST} (keeping latest 2)"
ssh -o BatchMode=yes "${MINI_HOST}" \
    "ls -1dt ~/${REMOTE_BASE}/rustdesk-* 2>/dev/null | tail -n +3 | while IFS= read -r d; do rm -rf \"\$d\"; done"

ls -lh "${OUT_DIR}"/rustdesk-*-aarch64.dmg
