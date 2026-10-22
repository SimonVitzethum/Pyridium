#!/usr/bin/env bash
# Fidelity run: generate a region on a fresh copy of a save and dump all block states (see ChunkCompare).
# Usage: tools/cmp_run.sh <gpu|vanilla> <out.bin> [save] ; env: CMP_AT (0,0) CMP_R (8) CMP_EXTRA_JVM
set -euo pipefail
# build.zig needs Zig 0.16 (the system Zig may be newer): use a local copy under build/scratch/zig16 when present
_z16=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)/build/scratch/zig16/usr/bin; zig_arg=(); [[ -x $_z16/zig ]] && zig_arg=("-PzigExe=$_z16/zig")
mode=$1; out=$(realpath -m "$2")
project_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd); cd "$project_dir"
# GPU runs are serialised across worktrees: the lock lives in the main checkout (like tools/check_renderer.sh)
common_git=$(git -C "$project_dir" rev-parse --path-format=absolute --git-common-dir 2>/dev/null || true)
lock_root=${common_git:+$(dirname -- "$common_git")}
mkdir -p -- "${lock_root:-$project_dir}/build" "$project_dir/build"
save=$(realpath -- "${3:-${lock_root:-$project_dir}/run/saves/Pyridium Test}")   # default: the main checkout's test save
exec 9>"${lock_root:-$project_dir}/build/gpu-test.lock"; flock 9
test_dir=$(mktemp -d "$project_dir/build/cmp-run.XXXXXX"); mkdir -p "$test_dir/saves"
cp -a -- "$save" "$test_dir/saves/RenderTest"
rm -rf "$test_dir"/saves/RenderTest/dimensions/minecraft/*/{region,entities,poi}
if [[ -n "${CMP_DATAPACK:-}" ]]; then   # datapack zip(s), comma separated: copied into the disposable save and enabled in level.dat
  mkdir -p "$test_dir/saves/RenderTest/datapacks"
  IFS=, read -ra packs <<< "$CMP_DATAPACK"
  for pk in "${packs[@]}"; do cp -- "$pk" "$test_dir/saves/RenderTest/datapacks/"; python3 -I "$project_dir/tools/nbt_enable_pack.py" "$test_dir/saves/RenderTest" "$(basename "$pk")"; done
fi
touch "$test_dir/options.txt"
for cat in master music record weather block hostile neutral player ambient voice; do echo "soundCategory_$cat:0.0" >> "$test_dir/options.txt"; done
echo "renderDistance:2" >> "$test_dir/options.txt"
dump_arg="-Dpyridium.cmpDump=$out"; [[ $out == */none ]] && dump_arg=""
gpu=true; [[ $mode == vanilla ]] && gpu=false
fullgpu=$gpu
jvm="-Dpyridium.headless=true -Dpyridium.noPrefetch=true -Dpyridium.skipWorldRender=true -Dpyridium.viewChunks=4 -Dpyridium.gpuWorldgen=$gpu -Dpyridium.fullGpu=$fullgpu $dump_arg -Dpyridium.cmpAt=${CMP_AT:-0,0} -Dpyridium.cmpR=${CMP_R:-8} -Dpyridium.autoQuit=3000 -Dpyridium.testTimeout=1500 -Dpyridium.testAutoConfirm=true ${CMP_EXTRA_JVM:-}"
jvm=$(echo $jvm)   # squeeze blanks: Gradle splits pydJvm on single spaces
SDL_VIDEODRIVER=dummy SDL_AUDIODRIVER=dummy ALSOFT_DRIVERS=null \
./gradlew runClient "${zig_arg[@]}" -Pcubin=120 -PgpuLockHeld=1 -PpydRunDir="$test_dir" -PquickWorld=RenderTest -PpydSize=640x360 "-PpydJvm=$jvm" > "$test_dir/run.log" 2>&1 || true
grep -a "pyridium/cmp\|pyridium/carver\|GPU-Vollchunk\|Fallback\|ERROR\]" "$test_dir/logs/latest.log" 2>/dev/null | grep -v "Download\|narrator\|Pipeline minecraft" | head -30 || true
echo "log: $test_dir/logs/latest.log"
