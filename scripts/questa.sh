#!/usr/bin/env bash
# Common Questa setup for the regular regression and the longer sweeps.
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
if ! command -v vsim >/dev/null && [[ -f "$HOME/questa/questa-env.sh" ]]; then
  # Machine-specific setup is outside this project.
  # shellcheck source=/dev/null
  source "$HOME/questa/questa-env.sh"
fi
set -u
export PYTHONDONTWRITEBYTECODE=1

with_questa() {
  if [[ -x "$HOME/questa/bin/questa-run" && ${QUESTA_WRAPPER:-auto} != off ]]; then
    "$HOME/questa/bin/questa-run" "$@"
  else
    "$@"
  fi
}

# Compile the DUT separately. The testbench shares the uart_pkg import
# across the files below via -mfcu. UartMonitor needs ReferenceModel.
compile_uart() {
  local mode=$1 log=$2 src
  local sources=(common/uart_pkg env/reference_model agent/apb_agent agent/uart_agent
    env/coverage env/scoreboard env/environment tests/test_base)
  local opts=(-sv -mfcu) files=()
  case "$mode" in
    state)
      sources+=(tests/state_test)
      opts+=(+define+STATE_SUITE +cover=bs)
      ;;
    edges)
      sources+=(tests/edge_test tests/cross_test)
      opts+=(+define+EDGE_SUITE +cover=bs)
      ;;
    regression)
      sources+=(tests/uart_test tests/stress_test)
      opts+=(+cover=bs)
      ;;
    deep)
      sources+=(tests/apb_test tests/deep_test)
      opts+=(+define+DEEP_SWEEP)
      ;;
    *) return 2 ;;
  esac
  for src in "${sources[@]}" tb_top; do files+=("$root/tb/$src.sv"); done
  vlib work || return 2
  if ! vlog -sv "$root/apb_uart.v" "$root/apb_uart_core.svp" >"$log" 2>&1 ||
    ! vlog "${opts[@]}" "${files[@]}" >>"$log" 2>&1; then
    cat "$log"
    return 2
  fi
}

# Keep the VCD signal list identical for all waveform audits.
wave_command() {
  local id=$1 sig
  local cmd="onfinish stop; vcd file $id.vcd; vcd add"
  case "$id" in
    state_s* | g01 | g04 | g07 | g08 | g10 | g11 | g1[5-9] | g20) ;;
    readback_0 | apb_0 | apb_7 | apb_9) cmd+=" /tb_top/pclk" ;;
    frames_* | random_* | malformed_* | stream_* | bytes_* | decode_* | boundaries_* | restart_* | apb_*) ;;
    *) cmd+=" /tb_top/pclk" ;;
  esac
  for sig in presetn psel penable pwrite paddr pwdata pstrb prdata pready pslverr tx rx cts_n rts_n irq; do
    cmd+=" /tb_top/$sig"
  done
  printf '%s' "$cmd; run -all; vcd flush"
}
