#!/bin/bash
# Compatibility entry point. The app owns upgrades, validation, backups and repair.
set -euo pipefail

root=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
app="${SO_TOOLS_APP:-}"
if [[ -z "$app" ]]; then
  app="$HOME/Applications/So Tools.app"
  if [[ ! -x "$app/Contents/MacOS/SoTools" ]]; then
    app="$root/.build/dist/So Tools.app"
    if [[ ! -x "$app/Contents/MacOS/SoTools" ]]; then
      make -C "$root" build
    fi
  fi
fi
exec "$app/Contents/MacOS/SoTools" --repair-settings
