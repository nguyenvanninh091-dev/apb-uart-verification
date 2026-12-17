`timescale 1ns / 1ps

// Shared constants for the 25 MHz APB testbench. All durations use ns.
package uart_pkg;
  localparam int ClockNs = 40;
  localparam int HalfClockNs = ClockNs / 2;
  localparam int TxDoneSlackNs = 4 * ClockNs;
  localparam int WatchdogNs = 2_000_000_000;

  // Byte addresses, specification section 5.1.
  localparam int TXD = 'h00;
  localparam int RXD = 'h04;
  localparam int CFG = 'h08;
  localparam int CTRL = 'h0c;
  localparam int STAT = 'h10;
  localparam int BAUD = 'h14;
  localparam int IER = 'h18;

  // Directed frame presets, baud table indices and interrupt enables.
  localparam int Fmt8N1 = 3;
  localparam int Fmt8N2 = 7;
  localparam int Fmt8E1 = 19;
  localparam int Baud57600 = 5;
  localparam int Baud115200 = 6;
  localparam int IrqTxDone = 1;
  localparam int IrqRxDone = 2;
  localparam int IrqError = 4;
  localparam int IrqAll = IrqTxDone | IrqRxDone | IrqError;

  // Entries 0..6 are mandatory, 7..9 are extension rates.
  localparam int BaudRates[10] = '{
      2400,
      4800,
      9600,
      19200,
      38400,
      57600,
      115200,
      230400,
      460800,
      921600
  };
  localparam int BaudCodes[10] = '{
      'h128b,
      'h8145,
      'hc0a2,
      'h6051,
      'hb028,
      'h201b,
      'h900d,
      'hd006,
      'h6003,
      'hb001
  };

  // Single cover points and base indices for the generated coverage arrays.
  typedef enum int {
    CovHardReset = 0,
    CovRwMask = 1,
    CovLaneCtrl = 2,
    CovApbOk = 3,
    CovErrE1 = 4,
    CovErrE2 = 5,
    CovErrE3 = 6,
    CovErrE4Tx = 7,
    CovErrE4Rx = 8,
    CovErrE5 = 9,
    CovGlitch = 10,
    CovBusy = 11,
    CovBadParity = 12,
    CovStopOne = 13,
    CovStopFirst = 14,
    CovStopLast = 15,
    CovOverrun = 16,
    CovCts = 17,
    CovDisabled = 18,
    CovSoftTx = 19,
    CovSoftRx = 20,
    CovIrqTx = 21,
    CovIrqRx = 22,
    CovIrqParity = 23,
    CovIrqFrame = 24,
    CovIrqOverrun = 25,
    CovDuplex = 26,
    CovAddressSpace = 100,
    CovBaudSpace = 101,
    CovMergeMasks = 102,
    CovTxBytes = 103,
    CovPairedNoise = 104,
    CovResetErrors = 105,
    CovTxMatrix = 1000,
    CovRxNom = 2000,
    CovRxSlow = 3000,
    CovRxFast = 4000,
    CovBusyStrobes = 5000,
    CovResetStrobe = 5100,
    CovAllFormats = 5200,
    CovAllBytes = 5300,
    CovBackToBack = 5600,
    CovIrqCombinations = 6000,
    CovNoisePhase = 6200,
    CovRxErrors = 6300,
    CovResetPhase = 6400,
    CovBadBlueprint = 6500,
    CovOptionalRates = 6600,
    CovQuietTx = 6800
  } coverage_id_t;

  class ApbTxn;
    logic wr, err;
    logic [11:0] addr;
    logic [3:0] lanes;
    logic [31:0] data, result;
    bit compare_read;
    time sampled;
  endclass : ApbTxn

  class FrameTxn;
    int format_idx, baud_idx, tx_data, rx_data;
    real skew_pct;
    bit expect_idle, with_irq, bad_parity, both_stops_low, gap = 1;
    int bad_stop;

    virtual function FrameTxn copy();
      FrameTxn t = new this;
      return t;
    endfunction

    // Questa FPGA without svverification: bounded draws, checked independently.
    virtual function void make();
      format_idx = $urandom_range(23);
      baud_idx = $urandom_range(6);
      tx_data = $urandom_range(255);
      rx_data = $urandom_range(255);
      skew_pct = int'($urandom_range(4)) - 2;
    endfunction

    function bit valid();
      return format_idx inside {[0:23]} && baud_idx inside {[0:6]} &&
        tx_data inside {[0:255]} && rx_data inside {[0:255]} &&
        skew_pct >= -2.0 && skew_pct <= 2.0 &&
        (!bad_parity || format_idx >= 8) && bad_stop >= 0 && bad_stop <= 1 + (format_idx / 4) % 2;
    endfunction
  endclass : FrameTxn

  class BadFrame extends FrameTxn;
    virtual function FrameTxn copy();
      BadFrame t = new this;
      return t;
    endfunction

    virtual function void make();
      super.make();
      format_idx = $urandom_range(23, 8);
      bad_parity = 1;
      bad_stop   = $urandom_range(1 + (format_idx / 4) % 2);
    endfunction
  endclass : BadFrame

  class TxObservation;
    time start_at, irq_at, edges[$];
    logic [11:0] symbols;
    logic irq_start, irq_end, idle;
    bit missing;
  endclass : TxObservation

endpackage : uart_pkg

import uart_pkg::*;
