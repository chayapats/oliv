#!/usr/bin/env bash
# Both on-device engines through the app path (`oliv-dev eval`, the production
# sidecar) on the same public clips: one discarded warm-up pass per engine, then
# A B B A. A once-a-second `top` log beside every pass records load, CPU, memory
# and each process's footprint. Usage: run.sh MANIFEST OUT [eval flags...]
set -uo pipefail
MANIFEST=${1:?manifest}
OUT=${2:?output dir}
shift 2
TOOLS=build/native-tools
RUNTIME=build/native-runtime
A=openspeech-int8
B=typhoon-turbo-mlx
WARM_CLIPS=${WARM_CLIPS:-10}
mkdir -p "$OUT/passes" "$OUT/raw"

# Fresh runner VMs start busy (indexing, first-boot jobs). Wait, up to a limit,
# for the one-minute load average to settle, and record what it was.
wait_quiet() {
  local limit=${QUIET_LIMIT_S:-900} target=${QUIET_LOAD:-1.5} waited=0 load
  while :; do
    load=$(sysctl -n vm.loadavg | awk '{print $2}')
    if awk -v l="$load" -v t="$target" 'BEGIN{exit !(l < t)}' || [ "$waited" -ge "$limit" ]; then
      break
    fi
    sleep 15
    waited=$((waited + 15))
  done
  echo "quiet wait ${waited}s, load $(sysctl -n vm.loadavg)" | tee -a "$OUT/passes/quiet.txt"
}

pass() { # name engine [eval flags...]
  local name=$1 engine=$2 rc=0 start sampler
  shift 2
  {
    echo "name: $name"
    echo "engine: $engine"
    echo "flags: $*"
    echo "start_utc: $(date -u +%FT%TZ)"
    echo "start_loadavg: $(sysctl -n vm.loadavg)"
    echo "start_swap: $(sysctl -n vm.swapusage)"
  } > "$OUT/passes/$name.env"
  top -l 0 -s 1 -o mem -n 30 -stats pid,command,cpu,mem > "$OUT/passes/$name.top" 2>/dev/null &
  sampler=$!
  start=$(date +%s)
  "$TOOLS/oliv-dev" eval --engine "$engine" --manifest "$MANIFEST" --audio-root / \
    --runtime-dir "$RUNTIME" --label "$name" --out "$OUT/raw/$name.json" "$@" \
    > "$OUT/passes/$name.log" 2>&1 &
  local dev=$!
  # This pass's own processes (oliv-dev, the sidecar, the inference helper),
  # so memory is counted for them and nothing else on the machine.
  (
    while kill -0 "$dev" 2>/dev/null; do
      echo "$dev"
      for child in $(pgrep -P "$dev"); do echo "$child"; pgrep -P "$child"; done
      sleep 2
    done
  ) | sort -u > "$OUT/passes/$name.pids" &
  local tracker=$!
  wait "$dev" || rc=$?
  wait "$tracker" 2>/dev/null
  kill "$sampler" 2>/dev/null
  wait "$sampler" 2>/dev/null
  {
    echo "end_utc: $(date -u +%FT%TZ)"
    echo "wall_s: $(($(date +%s) - start))"
    echo "exit: $rc"
    echo "end_loadavg: $(sysctl -n vm.loadavg)"
    echo "end_swap: $(sysctl -n vm.swapusage)"
  } >> "$OUT/passes/$name.env"
  echo "$name ($engine): exit $rc, $(($(date +%s) - start)) s; $(tail -1 "$OUT/passes/$name.log")"
  return $rc
}

wait_quiet
status=0
pass warm-A "$A" --limit "$WARM_CLIPS" "$@" || status=1
pass warm-B "$B" --limit "$WARM_CLIPS" "$@" || status=1
pass 1-A "$A" "$@" || status=1
pass 2-B "$B" "$@" || status=1
pass 3-B "$B" "$@" || status=1
pass 4-A "$A" "$@" || status=1
exit $status
