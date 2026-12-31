#!/bin/bash
# Compatibility entry point. The app owns upgrades, validation, backups and repair.
set -euo pipefail

root=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
app="${SO_TOOLS_APP:-$root/.build/SoTools/Build/Products/${CONFIGURATION:-Debug}/So Tools.app}"
if [[ ! -x "$app/Contents/MacOS/SoTools" ]]; then
  make -C "$root" build-app
fi
exec "$app/Contents/MacOS/SoTools" --repair-settings
