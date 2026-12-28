#!/usr/bin/env bash
# Fensterloser Test in Full HD an einer Wegwerfkopie des Spielstands; das Original wird nie geöffnet.
#
#   bash tools/check_renderer.sh <Spielstand> [weitere -Dpyridium.… Angaben]
#
# PYRIDIUM_TEST_SECONDS=90    Dauer ab Weltbeginn
# PYRIDIUM_TEST_PACK=x.zip    Ressourcenpaket
# PYRIDIUM_TEST_COMMANDS=x    Datei mit Zeilen "Sekunde Befehl"
# PYRIDIUM_TEST_CACHE=ordner  Feld-Cache behalten und wiederverwenden
# PYRIDIUM_TEST_DIR=ordner    Testordner samt Weltkopie behalten: derselbe Spielstand wird wieder betreten
# PYRIDIUM_TEST_SIZE=1920x1080
set -euo pipefail

if [[ $# -lt 1 ]]; then sed -n 2,12p "$0" >&2; exit 2; fi
project_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
source_world=$(realpath -- "$1"); shift
[[ -f "$source_world/level.dat" ]] || { echo "Kein level.dat in $source_world" >&2; exit 2; }

# GPU-Tests laufen nacheinander; die Sperre liegt im Haupt-Checkout und gilt auch aus Worktrees.
common_git=$(git -C "$project_dir" rev-parse --path-format=absolute --git-common-dir 2>/dev/null || true)
lock_root=${common_git:+$(dirname -- "$common_git")}
mkdir -p -- "${lock_root:-$project_dir}/build" "$project_dir/build"
exec 9>"${lock_root:-$project_dir}/build/gpu-test.lock"
flock 9

if [[ -n "${PYRIDIUM_TEST_DIR:-}" ]]; then
    mkdir -p -- "$PYRIDIUM_TEST_DIR" && test_dir=$(realpath -- "$PYRIDIUM_TEST_DIR")
else
    test_dir=$(mktemp -d "$project_dir/build/renderer-check.XXXXXX")
fi
mkdir -p -- "$test_dir/saves"
[[ -d "$test_dir/saves/RenderTest" ]] || cp -a -- "$source_world" "$test_dir/saves/RenderTest"
[[ -f "$project_dir/run/options.txt" ]] && cp -- "$project_dir/run/options.txt" "$test_dir/options.txt"
touch -- "$test_dir/options.txt"
sed -i -E 's/^(soundCategory_[a-z_]+:).*/\10.0/' "$test_dir/options.txt"
for cat in master music record weather block hostile neutral player ambient voice; do
    grep -q -- "^soundCategory_$cat:" "$test_dir/options.txt" || echo "soundCategory_$cat:0.0" >> "$test_dir/options.txt"
done
if [[ -n "${PYRIDIUM_TEST_PACK:-}" ]]; then
    mkdir -p -- "$test_dir/resourcepacks"
    cp -- "$PYRIDIUM_TEST_PACK" "$test_dir/resourcepacks/Test.zip"
    sed -i '/^resourcePacks:/d; /^incompatibleResourcePacks:/d' "$test_dir/options.txt"
    echo 'resourcePacks:["vanilla","file/Test.zip"]' >> "$test_dir/options.txt"
    echo 'incompatibleResourcePacks:["file/Test.zip"]' >> "$test_dir/options.txt"
fi
if [[ -n "${PYRIDIUM_TEST_CACHE:-}" ]]; then
    mkdir -p -- "$PYRIDIUM_TEST_CACHE"
    ln -sfn -- "$(realpath -- "$PYRIDIUM_TEST_CACHE")" "$test_dir/pyridium-cache"
fi
if [[ -n "${PYRIDIUM_TEST_BOBBY:-}" ]]; then
    mkdir -p -- "$PYRIDIUM_TEST_BOBBY"
    ln -s -- "$(realpath -- "$PYRIDIUM_TEST_BOBBY")" "$test_dir/.bobby"
    set -- "$@" -Dpyridium.testBobby=true
fi
jvm="-Dpyridium.headless=true -Dpyridium.autoQuit=${PYRIDIUM_TEST_SECONDS:-90} -Dpyridium.testTimeout=${PYRIDIUM_TEST_TIMEOUT:-300}"
jvm="$jvm -Dpyridium.shotDir=$test_dir/shots -Dpyridium.shotEvery=${PYRIDIUM_TEST_SHOT_EVERY:-15000}${*:+ $*}"
[[ -n "${PYRIDIUM_TEST_COMMANDS:-}" ]] && jvm="$jvm -Dpyridium.testCommands=$(realpath -- "$PYRIDIUM_TEST_COMMANDS")"
[[ "$jvm" == *testOpen* ]] && quick=
echo "Testordner: $test_dir"

cd -- "$project_dir"
SDL_VIDEODRIVER=dummy SDL_AUDIODRIVER=dummy ALSOFT_DRIVERS=null \
./gradlew :runClient -PgpuLockHeld=1 -PpydRunDir="$test_dir" ${quick--PquickWorld=RenderTest} \
    -PpydSize="${PYRIDIUM_TEST_SIZE:-1920x1080}" "-PpydJvm=$jvm" > "$test_dir/native.log" 2>&1 || true

test_log="$test_dir/logs/latest.log"
fail() { echo "FEHLER: $1 ($test_dir)" >&2; exit 1; }
[[ -f "$test_log" ]] || { tail -20 "$test_dir/native.log" >&2; fail "Spiel nicht gestartet"; }
grep -E 'Pyridium: Strahlen' "$test_log" | tail -4 || true
grep -qE 'Aufnahme .*Frame' "$test_log" || fail "keine Aufnahme"
if ls "$test_dir"/hs_err_* 2>/dev/null; then fail "Spiel abgestürzt"; fi
if grep -E 'Pyridium.*(fehlgeschlagen|abgeschaltet|Zeitlimit)|OutOfMemory' "$test_log" | head -5 | grep .; then fail "Fehler im Protokoll"; fi
echo "OK: $test_dir/shots"
