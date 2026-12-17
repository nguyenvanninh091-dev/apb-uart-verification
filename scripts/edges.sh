#!/usr/bin/env bash
# One simulation per group keeps the waveform and verdict independent.
set -eo pipefail
source "$(dirname "$0")/questa.sh"
group=${1:-all}
out="$root/logs/edges"
if [[ $group != all && ! $group =~ ^g(0[1-9]|1[0-9]|20)$ ]]; then
  echo 'Usage: bash scripts/edges.sh [all|g01..g20]' >&2
  exit 2
fi
mkdir -p "$out" "$root/coverage"
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
cd "$tmp"
compile_uart edges "$out/compile.txt"
status=0
dbs=()
for id in g{01..20}; do
  if [[ $group != all && $group != "$id" ]]; then continue; fi
  echo "Running $id"
  cmd="$(wave_command "$id"); coverage save $id.ucdb; quit -f"
  if ! with_questa vsim -c -coverage -voptargs=+acc=npr tb_top "+TEST=$id" +SEED=1 -do "$cmd" >"$id.log" 2>&1 ||
    ! grep -q "RESULT .*test=$id seed=1 " "$id.log" || grep -q 'Fatal:' "$id.log" ||
    [[ ! -s $id.ucdb || ! -s $id.vcd ]]; then
    tail -30 "$id.log"
    cp "$id.log" "$out/$id.tool-error.txt"
    exit 2
  fi
  cp "$id.log" "$id.vcd" "$out/"
  grep 'RESULT ' "$id.log"
  dbs+=("$id.ucdb")
  if grep -q 'RESULT FAIL' "$id.log"; then status=1; fi
done
if [[ $group == all ]]; then
  vcover merge edges.ucdb "${dbs[@]}" >merge.log || {
    tail -20 merge.log; exit 2
  }
  cp edges.ucdb "$root/coverage/"
  vcover report -directive -details edges.ucdb >"$root/coverage/edges.txt"
  vcover report -assert -details edges.ucdb >"$root/coverage/edges_assertions.txt"
  python3 "$root/tools/edge_audit.py" || exit 2
fi
exit "$status"
