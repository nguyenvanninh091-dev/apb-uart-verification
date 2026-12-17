#!/usr/bin/env bash
# Run independent shards on the installed simulator. DUT is never modified.
set -eo pipefail
source "$(dirname "$0")/questa.sh"
out="$root/logs/deep"
mkdir -p "$out"
run_part() (
  local g=$1 n=$2 id=${1}_${2} cmd="onfinish exit; run -all"
  local opts=()
  mkdir "$id"
  cp -r work "$id/"
  cd "$id"
  if [[ $id == readback_0 || $id == restart_0 || $g == apb ]]; then
    opts=(-voptargs=+acc=npr)
    cmd="$(wave_command "$id"); quit -f"
  fi
  if ! vsim -c "${opts[@]}" tb_top "+TEST=$g" +SEED=1 "+PART=$n" -do "$cmd" >sim.log 2>&1 ||
    ! grep -q "RESULT .*test=$g seed=1 " sim.log || grep -q 'Fatal:' sim.log; then
    tail -25 sim.log
    exit 2
  fi
  cp sim.log "$out/$id.log"
  if [[ ${#opts[@]} -gt 0 ]]; then cp "$id.vcd" "$out/"; fi
  grep 'RESULT ' sim.log | sed "s/^/$id /"
)

# A batch shares one wrapper session. Each worker owns a private work library.
if [[ ${1:-} == --batch ]]; then
  pids=()
  for ((n = $3; n <= $4; n++)); do
    run_part "$2" "$n" &
    pids+=("$!")
  done
  rc=0
  for pid in "${pids[@]}"; do wait "$pid" || rc=2; done
  exit "$rc"
fi

jobs=${JOBS:-8}
[[ $jobs =~ ^([1-9]|1[0-2])$ ]] || exit 2
group=${1:-payload}
if [[ $group == all ]]; then
  status=0
  for stage in payload isolate readback restart flags resetpos cts monte skew apb; do
    rc=0
    bash "$root/scripts/deep.sh" "$stage" || rc=$?
    if ((rc > 1)); then exit "$rc"; fi
    if ((rc == 1)); then status=1; fi
    if [[ $stage == apb ]]; then continue; fi
    python3 "$root/tools/deep_audit.py" "$stage" || {
      echo "Review $stage"
      status=1
    }
  done
  python3 "$root/tools/deep_audit.py" || status=1
  exit "$status"
fi
case "$group" in
  payload | resetpos) count=48 ;;
  cts | flags) count=24 ;;
  skew) count=72 ;;
  monte) count=12 ;;
  isolate) count=16 ;;
  readback) count=9 ;;
  restart) count=1 ;;
  apb) count=10 ;;
  *) exit 2 ;;
esac
first=${2:-0}
last=${3:-$((count - 1))}
[[ $first =~ ^[0-9]+$ && $last =~ ^[0-9]+$ ]] && ((first <= last && last < count)) || exit 2
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
cd "$tmp"
compile_uart deep "$out/$group.compile.txt"
status=0
for ((lo = first; lo <= last; lo += jobs)); do
  hi=$((lo + jobs - 1))
  if ((hi > last)); then hi=$last; fi
  echo "Batch $group $lo..$hi"
  with_questa bash "$root/scripts/deep.sh" --batch "$group" "$lo" "$hi" || exit 2
  for ((n = lo; n <= hi; n++)); do
    if grep -q 'RESULT FAIL' "$out/${group}_$n.log"; then status=1; fi
  done
done
if [[ $group == apb ]] && ((first == 0 && last == count - 1)); then
  python3 "$root/tools/apb_audit.py" || exit 2
fi
exit "$status"
