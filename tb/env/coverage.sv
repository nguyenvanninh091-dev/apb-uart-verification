interface coverage_if (
    input logic pclk,
    input logic presetn,
    input logic psel,
    input logic penable,
    input logic pwrite,
    input logic pready,
    input logic pslverr,
    input logic irq,
    input logic [11:0] paddr,
    input logic [3:0] pstrb,
    input logic [31:0] pwdata,
    input logic [31:0] prdata
);
  int assertion_errors;
  string run_id;
  function automatic void failed(string rule);
    assertion_errors++;
    $display("ASSERT_FAIL %s t=%0t rule=%s", run_id, $time, rule);
  endfunction

  ready_fixed :
  assert property (@(posedge pclk) pready === 1'b1)
  else failed("pready");
  setup_then_access :
  assert property (@(posedge pclk) disable iff (!presetn) psel && !penable |=> psel && penable)
  else failed("missing access");
  // PENABLE is shared. PSEL for this UART must stay stable from setup to access.
  access_selected :
  assert property (@(posedge pclk) disable iff (!presetn) penable |-> $stable(
      psel
  ) && $past(
      !penable
  ))
  else failed("missing setup");
  hold_control :
  assert property (@(posedge pclk) disable iff (!presetn) penable |-> $stable(
      {paddr, pwrite, pstrb, pwdata}
  ))
  else failed("unstable APB");
  exit_access :
  assert property (@(posedge pclk) disable iff (!presetn) penable |=> !penable)
  else failed("extended access");
  error_window :
  assert property (@(posedge pclk) !(psel && penable && pready) |-> pslverr === 0)
  else failed("pslverr outside access");
  read_strobe :
  assert property (@(posedge pclk) psel && !pwrite |-> pstrb == 0)
  else failed("strobe on read");
  // One pulse per checked scenario. A hit is independent of its verdict.
  bit cov_sample;
  int cov_id;
  task automatic record_cov(input int id);
    cov_id = id;
    #1 cov_sample = 1;
    #1 cov_sample = 0;
  endtask

  property recorded(int id);
    @(posedge cov_sample) cov_id == id;
  endproperty

`ifdef STATE_SUITE
  for (genvar i = 0; i < 24; i++) begin : gen_history
    exercised :
    cover property (recorded(i));
  end
`elsif EDGE_SUITE
  for (genvar i = 1; i <= 20; i++) begin : gen_edge
    completed :
    cover property (recorded(i));
  end
`else
  // verilog_format: off
  hard_reset:     cover property (recorded(CovHardReset));
  rw_mask:        cover property (recorded(CovRwMask));
  lane_ctrl:      cover property (recorded(CovLaneCtrl));
  apb_ok:         cover property (recorded(CovApbOk));
  err_e1:         cover property (recorded(CovErrE1));
  err_e2:         cover property (recorded(CovErrE2));
  err_e3:         cover property (recorded(CovErrE3));
  err_e4_tx:      cover property (recorded(CovErrE4Tx));
  err_e4_rx:      cover property (recorded(CovErrE4Rx));
  err_e5:         cover property (recorded(CovErrE5));
  glitch:         cover property (recorded(CovGlitch));
  busy:           cover property (recorded(CovBusy));
  bad_parity:     cover property (recorded(CovBadParity));
  stop_one:       cover property (recorded(CovStopOne));
  stop_first:     cover property (recorded(CovStopFirst));
  stop_last:      cover property (recorded(CovStopLast));
  overrun:        cover property (recorded(CovOverrun));
  cts:            cover property (recorded(CovCts));
  disabled:       cover property (recorded(CovDisabled));
  soft_tx:        cover property (recorded(CovSoftTx));
  soft_rx:        cover property (recorded(CovSoftRx));
  irq_tx:         cover property (recorded(CovIrqTx));
  irq_rx:         cover property (recorded(CovIrqRx));
  irq_parity:     cover property (recorded(CovIrqParity));
  irq_frame:      cover property (recorded(CovIrqFrame));
  irq_overrun:    cover property (recorded(CovIrqOverrun));
  duplex:         cover property (recorded(CovDuplex));
  for (genvar i = 0; i < 168; i++) begin : gen_matrix
    tx_matrix:      cover property (recorded(CovTxMatrix + i));
    rx_nom:         cover property (recorded(CovRxNom + i));
    rx_slow:        cover property (recorded(CovRxSlow + i));
    rx_fast:        cover property (recorded(CovRxFast + i));
  end

  // verilog_format: on
  // Sample the actual public bus at the access edge, independently of record_cov().
  wire apb_sample = pclk && psel && penable;
  for (genvar j = 0; j < 8; j++) begin : gen_status_bits
    observed_high :
    cover property (@(posedge apb_sample) !pwrite && paddr == STAT && prdata[j]);
    observed_low :
    cover property (@(posedge apb_sample) !pwrite && paddr == STAT && !prdata[j]);
  end
  for (genvar j = 0; j < 16; j++) begin : gen_byte_lanes
    applied :
    cover property (@(posedge apb_sample) pwrite && pstrb == j && !pslverr);
  end
  for (genvar j = 0; j < 7; j++) begin : gen_registers
    read_seen :
    cover property (@(posedge apb_sample) !pwrite && paddr == 4 * j && !pslverr);
    write_seen :
    cover property (@(posedge apb_sample) pwrite && paddr == 4 * j);
  end
  invalid_addr :
  cover property (@(posedge apb_sample) pslverr && (paddr > IER || paddr[1:0] != 0));
  read_only :
  cover property (@(posedge apb_sample) pslverr && pwrite && (paddr == STAT || paddr == RXD));
  tx_locked :
  cover property (@(posedge apb_sample) pslverr && pwrite && (paddr == TXD || paddr == CTRL));
  cfg_locked :
  cover property (@(posedge apb_sample) pslverr && pwrite && paddr == CFG);
  wire zero_divisor_write = pwrite && paddr == BAUD && pstrb == 15 && pwdata[11:0] == 0;
  invalid_div :
  cover property (@(posedge apb_sample) pslverr && zero_divisor_write);
  irq_asserted :
  cover property (@(posedge apb_sample) irq);
  irq_cleared :
  cover property (@(posedge apb_sample) !irq);

  // verilog_format: off
  address_space:  cover property (recorded(CovAddressSpace));
  baud_space:     cover property (recorded(CovBaudSpace));
  merge_masks:    cover property (recorded(CovMergeMasks));
  tx_bytes:       cover property (recorded(CovTxBytes));
  paired_noise:   cover property (recorded(CovPairedNoise));
  reset_errors:   cover property (recorded(CovResetErrors));
  for (genvar i = 0; i < 48; i++) begin : gen_busy_strobes
    exercised:      cover property (recorded(CovBusyStrobes + i));
  end
  for (genvar i = 0; i < 16; i++) begin : gen_reset_strobe
    exercised:      cover property (recorded(CovResetStrobe + i));
  end
  for (genvar i = 0; i < 24; i++) begin : gen_all_formats
    exercised:      cover property (recorded(CovAllFormats + i));
  end
  for (genvar i = 0; i < 256; i++) begin : gen_all_bytes
    exercised:      cover property (recorded(CovAllBytes + i));
  end
  for (genvar i = 0; i < 168; i++) begin : gen_back_to_back
    exercised:      cover property (recorded(CovBackToBack + i));
  end
  for (genvar i = 0; i < 144; i++) begin : gen_irq_combinations
    exercised:      cover property (recorded(CovIrqCombinations + i));
  end
  for (genvar i = 0; i < 56; i++) begin : gen_noise_phase
    exercised:      cover property (recorded(CovNoisePhase + i));
  end
  for (genvar i = 0; i < 24; i++) begin : gen_rx_errors
    exercised:      cover property (recorded(CovRxErrors + i));
  end
  for (genvar i = 0; i < 10; i++) begin : gen_reset_phase
    exercised:      cover property (recorded(CovResetPhase + i));
  end
  for (genvar i = 0; i < 3; i++) begin : gen_bad_blueprint
    exercised:      cover property (recorded(CovBadBlueprint + i));
  end
  for (genvar i = 0; i < 72; i++) begin : gen_optional_rates
    exercised:      cover property (recorded(CovOptionalRates + i));
  end
  for (genvar i = 0; i < 96; i++) begin : gen_quiet_tx
    exercised:      cover property (recorded(CovQuietTx + i));
  end
  // verilog_format: on
`endif
endinterface
