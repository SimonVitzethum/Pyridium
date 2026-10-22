#!/usr/bin/env bash
# Compile only while no GPU test run is active: runs hold the same lock for their whole duration and a recompile
# (build/classes) during a run crashes the test JVM. Usage: tools/gc.sh   (waits for running tests, then compileJava)
set -euo pipefail
# build.zig needs Zig 0.16 (the system Zig may be newer): use a local copy under build/scratch/zig16 when present
_z16=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)/build/scratch/zig16/usr/bin; zig_arg=(); [[ -x $_z16/zig ]] && zig_arg=("-PzigExe=$_z16/zig")
project_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd); cd "$project_dir"
common_git=$(git rev-parse --path-format=absolute --git-common-dir 2>/dev/null || true)
lock_root=${common_git:+$(dirname -- "$common_git")}
exec 9>"${lock_root:-$project_dir}/build/gpu-test.lock"; flock 9
./gradlew "${zig_arg[@]}" compileJava compileClientJava --offline -q 2>&1 | grep -E "Fehler|error:" -A3 | head -30 || true
