#!/usr/bin/env bash
# Übernimmt den Renderer aus dem Pyrit-Verzeichnis: tools/sync_pyrit.sh [PFAD]
set -euo pipefail
here="$(cd -- "$(dirname -- "$0")/.." && pwd)"
from="${1:-$HOME/Schreibtisch/Pyrit}"
to="$here/native/renderer"
mkdir -p "$to/src" "$to/include"
cp -- "$from"/src/*.zig "$from"/src/*.S "$to/src/"
cp -- "$from/include/pyrit.h" "$to/include/"
cp -- "$from/demo/sky.zig" "$here/native/world/sky.zig"
cp -- "$from/src/vault.zig" "$here/pyridgen/native/vault.zig"
git -C "$from" describe --always --dirty > "$to/VERSION"
echo "Pyrit $(cat "$to/VERSION")"
