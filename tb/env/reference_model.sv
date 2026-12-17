// Pure reference calculations. No handle to a DUT or an interface.
class ReferenceModel;
  // Frame format is independent of the hardware CFG bit encoding.
  static function int format_cfg(input int f);
    return (f % 8) | ((f >= 16) ? 24 : ((f >= 8) ? 8 : 0));
  endfunction

  static function int nbits(input int f);
    return 1 + 5 + f % 4 + (f >= 8) + 1 + ((f / 4) % 2);
  endfunction

  static function int data_mask(input int f);
    return (1 << (5 + f % 4)) - 1;
  endfunction

  static function bit symbol_at(input int f, input int v, input int k);
    int n;
    n = 5 + f % 4;
    if (k == 0) return 0;
    if (k <= n) return (v >> (k - 1)) & 1;
    if (k == n + 1 && f >= 8) return (^(v & data_mask(f))) ^ (f < 16);
    return 1;
  endfunction

  static function int bit_ns(input int b);
    return ClockNs * (16 * (BaudCodes[b] & 4095) + (BaudCodes[b] >> 12));
  endfunction

  static function int merge_lanes(int prior, int data, int lanes, int mask);
    int result;
    result = prior;
    for (int i = 0; i < 4; i++) if (lanes[i]) result[8*i+:8] = data[8*i+:8];
    return result & mask;
  endfunction

  // Write response for E1-E5. Read responses are specified directly by each test.
  static function bit write_error(int addr, int data, int lanes, bit tx_active, bit rx_active,
                                  int prev_baud);
    int merged;
    if (addr > IER || addr[1:0] != 0) return 1;
    if (addr == RXD || addr == STAT) return 1;
    if (addr == CTRL && lanes[1] && data[8]) return 0;
    if (tx_active && lanes[0] && (addr == TXD || (addr == CTRL && data[0]))) return 1;
    if (tx_active || rx_active) begin
      if (addr == CFG && lanes[0]) return 1;
      if (addr == BAUD && |lanes[1:0]) return 1;
    end
    if (addr != BAUD) return 0;
    merged = merge_lanes(prev_baud, data, lanes, 'hffff);
    return merged[11:0] == 0;
  endfunction

  static function bit expected_irq(int ier, int flags);
    return (ier[0] && flags[0]) || (ier[1] && flags[1]) || (ier[2] && |(flags & 'hc4));
  endfunction
endclass : ReferenceModel

`ifdef STATE_SUITE
// Transaction-level predictor. No pins, observed data, or scoreboard handles.
// The caller advances RX at a confirmed start and TX/RX at frame boundaries.
class UartStateModel extends ReferenceModel;
  typedef enum {
    Idle,
    WaitCts,
    Shifting
  } tx_phase_t;
  tx_phase_t phase;
  bit cts_allowed;
  int cfg, baud, ier, tx_data, rx_data;
  bit rx_busy, rx_done, parity_err, frame_err, overrun;
  int active_byte;

  function new();
    reset(1);
  endfunction

  function void clear_rx_flags();
    rx_done = 0;
    parity_err = 0;
    frame_err = 0;
    overrun = 0;
  endfunction

  function void reset(bit hard);
    if (hard) cts_allowed = 1;
    cfg = 0;
    baud = 'h900d;
    ier = 0;
    tx_data = 0;
    active_byte = 0;
    rx_data = 0;
    phase = Idle;
    rx_busy = 0;
    clear_rx_flags();
  endfunction

  function int format_index();
    return (cfg & 7) + (cfg[3] ? (cfg[4] ? 16 : 8) : 0);
  endfunction

  function int baud_index();
    for (int i = 0; i <= Baud115200; i++) if (BaudCodes[i] == baud) return i;
    $fatal(1, "Unscheduled divider %h", baud);
    return -1;
  endfunction

  function int status();
    return {overrun, frame_err, cfg[6:5], rx_busy, parity_err, rx_done, phase == Idle};
  endfunction

  function bit irq();
    return expected_irq(ier, status());
  endfunction

  function bit rts_n();
    return cfg[6] || rx_done;
  endfunction

  function int read_value(int addr);
    case (addr)
      TXD: return tx_data;
      RXD: return rx_data;
      CFG: return cfg;
      STAT: return status();
      BAUD: return baud;
      IER: return ier;
      default: return 0;
    endcase
  endfunction

  // E1..E5. An effective reset command takes priority over a locked start.
  function int error_code(ApbTxn t);
    if (t.addr > IER || t.addr[1:0] != 0) return 1;
    if (!t.wr) return 0;
    if (!write_error(t.addr, t.data, t.lanes, phase != Idle, rx_busy, baud)) return 0;
    if (t.addr == RXD || t.addr == STAT) return 2;
    if (t.addr == TXD || t.addr == CTRL) return 3;
    return (phase != Idle || rx_busy) ? 4 : 5;
  endfunction

  // Snapshot the response before applying access side effects.
  function int predict(ApbTxn t);
    int code = error_code(t);
    t.err = code != 0;
    t.result = read_value(t.addr);
    t.compare_read = !t.wr;
    return code;
  endfunction

  function void commit(ApbTxn t);
    if (t.err) return;
    if (!t.wr) begin
      if (t.addr == RXD) clear_rx_flags();
      return;
    end
    case (t.addr)
      TXD: tx_data = merge_lanes(tx_data, t.data, t.lanes, 'hff);
      CFG: cfg = merge_lanes(cfg, t.data, t.lanes, 'h7f);
      BAUD: baud = merge_lanes(baud, t.data, t.lanes, 'hffff);
      IER: ier = merge_lanes(ier, t.data, t.lanes, 7);
      CTRL: begin
        if (t.lanes[1] && t.data[8]) reset(0);
        else if (t.lanes[0] && t.data[0] && !cfg[5]) begin
          active_byte = tx_data;
          phase = cts_allowed ? Shifting : WaitCts;
        end
      end
      default: $fatal(1, "Unexpected accepted write");
    endcase
  endfunction

  function void set_cts(bit allow);
    cts_allowed = allow;
    if (allow && phase == WaitCts) phase = Shifting;
  endfunction

  function void finish_tx();
    if (phase != Shifting) $fatal(1, "TX completion without start");
    phase = Idle;
  endfunction

  function void start_rx();
    if (rx_busy) $fatal(1, "RX already active");
    rx_busy = !cfg[6];
  endfunction

  function void finish_rx(FrameTxn t);
    if (!rx_busy) return;
    rx_busy = 0;
    if (rx_done) begin
      overrun = 1;
      return;
    end
    rx_data = t.rx_data & data_mask(format_index());
    parity_err = cfg[3] && t.bad_parity;
    frame_err = t.bad_stop != 0 || t.both_stops_low;
    rx_done = 1;
  endfunction
endclass : UartStateModel
`endif
