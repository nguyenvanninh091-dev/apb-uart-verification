#!/usr/bin/env bash
# Each seed runs a single, uninterrupted sequence on an isolated work library.
set -eo pipefail
source "$(dirname "$0")/questa.sh"
seeds=(
  1 17 42 73 101 217 512 769 1024 2025 4095 4356 8191 12345 24301 65535
  10001 10002 10003 10004 10005 10006 10007 10008 10009 10010 10011 10012 10013 10014 10015 10016
  10017 10018 10019 10020 10021 10022 10023 10024 10025 10026 10027 10028 10029 10030 10031 10032
  10033 10034 10035 10036 10037 10038 10039 10040 10041 10042 10043 10044 10045 10046 10047 10048
  10049 10050 10051 10052 10053 10054 10055 10056 10057 10058 10059 10060 10061 10062 10063 10064
  10065 10066 10067 10068 10069 10070 10071 10072 10073 10074 10075 10076 10077 10078 10079 10080
  10081 10082 10083 10084 10085 10086 10087 10088 10089 10090 10091 10092 10093 10094 10095 10096
  10097 10098 10099 10100 10101 10102 10103 10104 10105 10106 10107 10108 10109 10110 10111 10112
)

run_seed() (
  local seed=$1 steps=$2 out=$3 id="state_s$1" cmd
  mkdir "$id"
  cp -r work "$id/"
  cd "$id"
  cmd="$(wave_command "$id"); coverage save $id.ucdb; quit -f"
  if ! vsim -c -coverage -voptargs=+acc=npr tb_top +TEST=state "+SEED=$seed" "+STEPS=$steps" \
    -do "$cmd" >"$id.log" 2>&1 || ! grep -q "RESULT .*test=state seed=$seed " "$id.log" ||
    grep -Eq 'Fatal:|watchdog timeout' "$id.log" || [[ ! -s $id.ucdb || ! -s $id.vcd ]]; then
    tail -24 "$id.log"
    cp "$id.log" "$out/$id.tool-error.txt"
    exit 2
  fi
  cp "$id.log" "$id.vcd" "$out/"
  grep 'RESULT ' "$id.log"
)

if [[ ${1:-} == --batch ]]; then
  out=$2
  steps=$3
  shift 3
  pids=()
  for seed in "$@"; do
    run_seed "$seed" "$steps" "$out" &
    pids+=("$!")
  done
  rc=0
  for pid in "${pids[@]}"; do wait "$pid" || rc=2; done
  exit "$rc"
fi

mode=${1:-all}
steps=${2:-512}
out="$root/logs/state"
jobs=${JOBS:-4}
if [[ ! $jobs =~ ^([1-9]|1[0-2])$ || ! $steps =~ ^[1-9][0-9]{0,3}$ ]] || ((steps > 1024 || $# > 2)); then
  echo 'Expected JOBS 1..12 and 1..1024 steps' >&2
  exit 2
fi
if [[ $mode == all ]]; then
  [[ $steps == 512 ]] || exit 2
else
  [[ $mode =~ ^(0|[1-9][0-9]{0,8})$ ]] || exit 2
  seeds=("$mode")
  out="$out/replay"
fi
mkdir -p "$out" "$root/coverage"
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
cd "$tmp"
compile_uart state "$out/compile.txt"
for ((i = 0; i < ${#seeds[@]}; i += jobs)); do
  with_questa bash "$root/scripts/state.sh" --batch "$out" "$steps" "${seeds[@]:i:jobs}" || exit 2
done
dbs=()
status=0
for seed in "${seeds[@]}"; do
  id="state_s$seed"
  dbs+=("$id/$id.ucdb")
  if grep -q 'RESULT FAIL' "$out/$id.log"; then status=1; fi
done
if [[ $mode == all ]]; then
  vcover merge state.ucdb "${dbs[@]}" >merge.log || {
    tail -20 merge.log; exit 2
  }
  cp state.ucdb "$root/coverage/"
  vcover report -directive -details state.ucdb >"$root/coverage/state.txt"
  vcover report -assert -details state.ucdb >"$root/coverage/state_assertions.txt"
  python3 "$root/tools/state_audit.py" || exit 2
else
  python3 "$root/tools/state_audit.py" "$mode" "$steps" || exit 2
fi
exit "$status"
