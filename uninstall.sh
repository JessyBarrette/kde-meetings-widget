#!/usr/bin/env bash
set -euo pipefail

PLUGIN_ID="com.jessybarrette.plasma.meetings"

echo "==> Removing the plasmoid"
kpackagetool6 --type Plasma/Applet --remove "$PLUGIN_ID" || true

echo "==> Done."
echo "    The 'kde-meetings' toolbox container was left in place;"
echo "    remove it yourself with: toolbox rm kde-meetings"
