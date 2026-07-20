#!/usr/bin/env bash
set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PLUGIN_ID="com.jessybarrette.plasma.meetings"

echo "==> Building the meetings-fetch backend (toolbox)"
"$REPO_DIR/backend/build-toolbox.sh"

echo "==> Preparing python environment (uv)"
UV_BIN="$(command -v uv)" || { echo "error: 'uv' not found on PATH; install it first (https://docs.astral.sh/uv/)" >&2; exit 1; }
"$UV_BIN" sync --project "$REPO_DIR"

STAGE_DIR="$(mktemp -d)"
trap 'rm -rf "$STAGE_DIR"' EXIT
cp -r "$REPO_DIR/package" "$STAGE_DIR/package"

echo "==> Wiring the plasmoid to this checkout: $REPO_DIR"
# Escape sed replacement metacharacters (\ & and the | delimiter) in the paths.
REPO_DIR_ESC="$(printf '%s' "$REPO_DIR" | sed 's/[\\&|]/\\&/g')"
UV_BIN_ESC="$(printf '%s' "$UV_BIN" | sed 's/[\\&|]/\\&/g')"
sed -i -e "s|@REPO_DIR@|$REPO_DIR_ESC|g" -e "s|@UV@|$UV_BIN_ESC|g" "$STAGE_DIR/package/contents/ui/main.qml"

echo "==> Installing the plasmoid"
if ! kpackagetool6 --type Plasma/Applet --upgrade "$STAGE_DIR/package" 2>/dev/null; then
  kpackagetool6 --type Plasma/Applet --remove "$PLUGIN_ID" >/dev/null 2>&1 || true
  kpackagetool6 --type Plasma/Applet --install "$STAGE_DIR/package"
fi

echo "==> Refreshing KDE service cache"
command -v kbuildsycoca6 >/dev/null 2>&1 && kbuildsycoca6 --noincremental >/dev/null 2>&1 || true

echo "==> Done. Right-click a panel -> Add Widgets... -> search 'Meetings' to add it."
