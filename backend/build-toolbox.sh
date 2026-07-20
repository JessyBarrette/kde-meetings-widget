#!/usr/bin/env bash
set -euo pipefail

# Builds the meetings-fetch helper (backend/meetings-fetch) inside a Fedora
# `toolbox` container, since immutable/atomic Fedora (Aurora, Silverblue,
# Kinoite, ...) has no writable place to `dnf install` the KF6/Akonadi
# -devel packages needed to compile it. Toolbox containers share $HOME and
# the session D-Bus socket with the host, so the resulting binary (run via
# `toolbox run`) talks to the host's real, already-running Akonadi server.

CONTAINER="kde-meetings"
REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SRC_DIR="$REPO_DIR/backend/meetings-fetch"

if ! command -v toolbox >/dev/null 2>&1; then
  echo "error: 'toolbox' not found. This project expects an rpm-ostree/atomic Fedora (Aurora, Kinoite, Silverblue)." >&2
  exit 1
fi

if ! toolbox list 2>/dev/null | grep -q "$CONTAINER"; then
  echo "==> Creating toolbox container '$CONTAINER'"
  toolbox create -y "$CONTAINER"
else
  echo "==> Reusing existing toolbox container '$CONTAINER'"
fi

BUILD_DEPS=(
  cmake extra-cmake-modules gcc-c++
  akonadi-server-devel akonadi-calendar-devel
  kf6-kcalendarcore-devel kf6-kconfig-devel kf6-ki18n-devel
  kf6-kcoreaddons-devel kf6-kdbusaddons-devel kf6-kwindowsystem-devel kf6-kiconthemes-devel
  qt6-qtbase-devel
)

if toolbox run --container "$CONTAINER" rpm -q "${BUILD_DEPS[@]}" >/dev/null 2>&1; then
  echo "==> Build dependencies already installed in '$CONTAINER'"
else
  echo "==> Installing build dependencies inside '$CONTAINER'"
  toolbox run --container "$CONTAINER" sudo dnf install -y "${BUILD_DEPS[@]}"
fi

echo "==> Building meetings-fetch"
BUILD_DIR="$SRC_DIR/build"
toolbox run --container "$CONTAINER" cmake -S "$SRC_DIR" -B "$BUILD_DIR" -DCMAKE_BUILD_TYPE=Release
toolbox run --container "$CONTAINER" cmake --build "$BUILD_DIR" -j"$(nproc)"

echo "==> Built: $BUILD_DIR/meetings-fetch (run via: toolbox run --container $CONTAINER $BUILD_DIR/meetings-fetch)"
