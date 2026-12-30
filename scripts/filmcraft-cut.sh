#!/usr/bin/env bash
# filmcraft-cut - send a silence-cut sequence to a running FilmCraft app.
#
# Usage: filmcraft-cut <video> [cutter options...]
#
# Starts FilmCraft with a control channel when it is not running, then runs:
#   cutter <video> --filmcraft-bridge 127.0.0.1:<port> [options...]
#
# Environment:
#   FILMCRAFT_CONTROL_PORT   control port (default 9876)
#   FILMCRAFT_CONTROL_TOKEN  shared token; generated when this script starts the app
#   FILMCRAFT_APP            path to the FilmCraft binary
#   FILMCRAFT_DATA_DIR       optional --data-dir for FilmCraft (useful for testing)
set -euo pipefail

if [[ $# -lt 1 ]]; then
  echo "usage: filmcraft-cut <video> [cutter options...]" >&2
  exit 2
fi

input="$1"
shift

port="${FILMCRAFT_CONTROL_PORT:-9876}"
app="${FILMCRAFT_APP:-/Applications/FilmCraft.app/Contents/MacOS/FilmCraft}"

if [[ ! -x "$app" ]]; then
  echo "filmcraft-cut: FilmCraft not found at $app" >&2
  exit 1
fi

listening() {
  nc -z 127.0.0.1 "$port" 2>/dev/null
}

if pgrep -xq FilmCraft; then
  if ! listening; then
    echo "filmcraft-cut: FilmCraft is running without a control channel on port $port." >&2
    echo "Quit FilmCraft and rerun, or start it with: $app --control $port" >&2
    exit 1
  fi
else
  if [[ -z "${FILMCRAFT_CONTROL_TOKEN:-}" ]]; then
    FILMCRAFT_CONTROL_TOKEN="$(openssl rand -hex 32)"
  fi
  export FILMCRAFT_CONTROL_TOKEN

  app_args=(--control "$port")
  if [[ -n "${FILMCRAFT_DATA_DIR:-}" ]]; then
    app_args+=(--data-dir "$FILMCRAFT_DATA_DIR")
  fi

  "$app" "${app_args[@]}" >/tmp/filmcraft-cut.log 2>&1 &

  for _ in $(seq 1 100); do
    listening && break
    sleep 0.2
  done
  if ! listening; then
    echo "filmcraft-cut: FilmCraft did not open the control channel; see /tmp/filmcraft-cut.log" >&2
    exit 1
  fi
fi

exec cutter "$input" --filmcraft-bridge "127.0.0.1:$port" "$@"
