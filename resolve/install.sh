#!/usr/bin/env bash
# Installs Cutter.py into the user's DaVinci Resolve Scripts folder.
set -euo pipefail
cd "$(dirname "$0")"

scripts_dir="$HOME/Library/Application Support/Blackmagic Design/DaVinci Resolve/Fusion/Scripts"
target_dir="$scripts_dir/Utility"
dest="$target_dir/Cutter.py"

if [[ "${1:-}" == "--uninstall" ]]; then
  rm -f "$dest"
  echo "Removed $dest"
  exit 0
fi

mkdir -p "$target_dir"
cp Cutter.py "$dest"
chmod 644 "$dest"

if ! command -v cutter >/dev/null 2>&1 && [[ -z "${CUTTER_PATH:-}" ]]; then
  echo "Warning: cutter is not on PATH. Install it or set CUTTER_PATH." >&2
fi

echo "Installed $dest"
echo "Restart DaVinci Resolve, then run Workspace > Scripts > Utility > Cutter."
