#!/usr/bin/env bash
# Run all directed tests once. Only the two seeded generators change across seeds.
set -eo pipefail
source "$(dirname "$0")/questa.sh"
cd "$root"
mkdir -p coverage
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
export UART_COVERAGE_DIR="$tmp"
status=0
run_case() {
  local rc=0
  bash run.sh "+TEST=$1" "+SEED=$2" || rc=$?
  if ((rc > 1)); then exit "$rc"; fi
  if ((rc == 1)); then status=1; fi
}
run_case all 1
dbs=("$tmp/all_s1.ucdb")
for seed in 17 4356; do
  for t in random malformed; do
    run_case "$t" "$seed"
    dbs+=("$tmp/${t}_s${seed}.ucdb")
  done
done
vcover merge "$tmp/regression.ucdb" "${dbs[@]}" >"$tmp/merge.log" || {
  cat "$tmp/merge.log"; exit 2
}
cp "$tmp/regression.ucdb" coverage/
vcover report -directive -details coverage/regression.ucdb >coverage/regression.txt
vcover report -assert -details coverage/regression.ucdb >coverage/assertions.txt
vcover report -code bs coverage/regression.ucdb >coverage/tb_code.txt
vcover report -code bs -details -zeros coverage/regression.ucdb >coverage/tb_missing.txt
python3 tools/audit_wave.py
python3 tools/summary.py
exit "$status"
