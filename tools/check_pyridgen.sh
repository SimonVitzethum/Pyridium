#!/usr/bin/env bash
# Neue Welt, zu jedem Bauwerk springen, alles aufschreiben: einmal mit Zig, einmal mit Minecraft allein. Ohne Fenster.
# check_pyridgen.sh <Ausgabeordner> [zig|java] [-Dprobe.only=village_plains -Dprobe.seed=... ...]
set -euo pipefail
project_dir=$(cd -- "$(dirname -- "$0")/.." && pwd)
out=$(mkdir -p -- "$1" && realpath -- "$1"); mode=$2; shift 2
exec 9>"$project_dir/build/gpu-test.lock"
flock 9
dir=$out/$mode
rm -rf -- "$dir/saves/probe"
mkdir -p -- "$dir"
cat > "$dir/options.txt" <<O
enableVsync:false
maxFps:260
renderDistance:${VIEW:-8}
simulationDistance:5
onboardAccessibility:false
soundCategory_master:0.0
pauseOnLostFocus:false
O
jvm="-Xmx${HEAP:-3g} -Dpyridgen.mib=${MIB:-1300} -Dpyridium.headless=true -Dpyridium.testTimeout=${TIMEOUT:-600} -Dprobe.out=$out/$mode.txt $*"
[[ $mode == java ]] && jvm="$jvm -Dpyridgen.off=true"
cd -- "$project_dir"
# Wird der Speicher des Rechners knapp, stirbt nur dieser Lauf
(
    exec 9>&-
    while sleep 1; do
        pid=$(pgrep -f "[D]probe.out=$out/$mode.txt" | xargs -r ps -o pid=,comm= -p | awk '$2=="java"{print $1}' | tail -n 1)
        free=$(awk '/MemAvailable/{print int($2/1024)}' /proc/meminfo)
        [[ -n $pid ]] || continue
        echo "$(date +%T) frei $free Prozess $(awk '/VmRSS/{print int($2/1024)}' "/proc/$pid/status" 2>/dev/null)"
        if grep -q "fatal error has been detected" "$dir/native.log"; then sleep 3; kill -9 "$pid"; echo "ABBRUCH: abgestürzt"; fi
        if ((free < 3000)); then kill -9 "$pid"; echo "ABBRUCH: Speicher knapp"; fi
    done > "$dir/speicher.log" 2>&1
) &
watch=$!
trap 'kill $watch 2>/dev/null' EXIT
SDL_VIDEODRIVER=dummy SDL_AUDIODRIVER=dummy ALSOFT_DRIVERS=null \
./gradlew ${GRADLE_EXTRA:-} :runClient --offline -Pprobe -PgpuLockHeld=1 -PpydRunDir="$dir" "-PpydSize=${SIZE:-640x360}" "-PpydJvm=$jvm" > "$dir/native.log" 2>&1 || true
grep -E "Pyridgen|Probe|ERROR|Exception" "$dir/logs/latest.log" | cut -c1-260 | tail -n "${LINES_OUT:-60}"
grep Prozess "$dir/speicher.log" | sort -k5 -n | tail -n 1
grep ABBRUCH "$dir/speicher.log" || true
