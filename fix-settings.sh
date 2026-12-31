#!/bin/bash
# Compatibility entry point. The app owns upgrades, validation, backups and repair.
set -euo pipefail

root=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
app="${SO_TOOLS_APP:-$root/.build/CCTools/Build/Products/${CONFIGURATION:-Debug}/CCTools.app}"
if [[ ! -x "$app/Contents/MacOS/CCTools" ]]; then
  make -C "$root" build-app
fi
exec "$app/Contents/MacOS/CCTools" --repair-settings
