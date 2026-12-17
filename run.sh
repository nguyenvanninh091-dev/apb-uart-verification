#!/usr/bin/env bash
# Run from the project root or call by path. All generated libraries are temporary.
set -eo pipefail
source "$(dirname "$0")/scripts/questa.sh"
testname=all
seed=1
suite=(reset extended regs rx flow irq repro locks sources boundaries recovery decode random malformed stream bytes frames)
for a in "$@"; do
  case "$a" in
    +TEST=*) testname=${a#*=} ;;
    +SEED=*) seed=${a#*=} ;;
    *)
      echo "Usage: bash run.sh +TEST=all +SEED=1" >&2; exit 2
      ;;
  esac
done
[[ $seed =~ ^(0|[1-9][0-9]{0,8})$ ]] || {
  echo 'Seed must be 0..999999999'; exit 2
}
if [[ $testname != all ]]; then
  [[ " ${suite[*]} " == *" $testname "* && $testname =~ ^[a-z]+$ ]] || exit 2
  suite=("$testname")
fi
for tool in vlib vlog vsim vcover; do command -v "$tool" >/dev/null || {
  echo "Missing $tool"; exit 2
}; done
workdir=$(mktemp -d)
trap 'rm -rf -- "$workdir"' EXIT
cd "$workdir"
coverage_dir=${UART_COVERAGE_DIR:-$root/coverage}
mkdir -p "$root/logs" "$coverage_dir"
compile_uart regression "$root/logs/compile.log"
status=0
dbs=()
for t in "${suite[@]}"; do
  id="${t}_s${seed}"
  echo "Running $id"
  cmd="$(wave_command "$id"); coverage save $id.ucdb; quit -f"
  log="$root/logs/$id.log"
  if ! with_questa vsim -c -coverage -voptargs=+acc=npr tb_top "+TEST=$t" "+SEED=$seed" -do "$cmd" >"$id.log" 2>&1 ||
    ! grep -q "RESULT .*test=$t seed=$seed " "$id.log" || grep -q 'Fatal:' "$id.log" || [[ ! -s $id.ucdb ]]; then
    tail -30 "$id.log"
    cp "$id.log" "$root/logs/$id.tool-error.log"
    exit 2
  fi
  # Keep the first failure of each rule visible even in a long sweep.
  awk '/^# MISMATCH / {match($0, /rule=[A-Z_]+/); if (!seen[substr($0,RSTART,RLENGTH)]++) print}
       /^# RESULT /' "$id.log"
  echo "Log logs/$id.log"
  if ! grep -q "RESULT PASS test=$t " "$id.log"; then status=1; fi
  cp "$id.log" "$log"
  cp "$id.vcd" "$root/logs/"
  dbs+=("$id.ucdb")
done
if [[ $testname == all ]]; then
  id="all_s$seed"
  vcover merge "$id.ucdb" "${dbs[@]}" >merge.log 2>&1 || {
    tail -30 merge.log; exit 2
  }
fi
cp "$id.ucdb" "$coverage_dir/"
# Regression only needs the UCDB. Standalone runs also produce a readable report.
if [[ -z ${UART_COVERAGE_DIR:-} ]]; then
  vcover report -details -directive "$id.ucdb" >"$coverage_dir/$id.txt"
  tail -8 "$coverage_dir/$id.txt"
fi
exit "$status"
