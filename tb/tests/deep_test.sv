// Extended tests reuse the same interfaces, driver, monitor, model and scoreboard.
// Each part stays below the existing 2 s simulation watchdog.
class DeepTest extends ApbTest;
  function new(Environment e, string name, int s);
    super.new(e, name, s);
    if (part < 0) $fatal(1, "missing part");
  endfunction

  virtual task execute();
    case (test_name)
      "apb": run_apb(part);
      "restart": restart();
      "readback": readback();
      "payload": payload();
      "isolate": isolate_writes();
      "cts": cts_edges();
      "resetpos": reset_edges();
      "skew": skew();
      "flags": flags();
      "monte": extra_random();
      default: $fatal(1, "Unknown sweep %s", test_name);
    endcase
  endtask

  // Hold TXDATA constant across two distinct RX frames, then cross all bytes.
  task readback();
    logic [31:0] got;
    int r;
    config_link(Fmt8N1, .mask(IrqRxDone));
    if (part == 0) begin
      wr(TXD, 'h96);
      for (int i = 0; i < 5; i++) begin
        r = (i == 0) ? 0 : ((i <= 2) ? 'h49 : 'h37);
        sb.scenario = $sformatf("readback f=3 baud=115200 tx=96 rx=%02h phase=%0d", r, i);
        if (i % 2) send_rx(r);
        read_bus(TXD, got);
        sb.check(got, 'h96, $sformatf("prdata addr=00 fixed TX access_ns=%0d", $time - HalfClockNs),
                 "TXDATA_READ");
        $display("ROUTE access_ns=%0d tx=96 rx=%02h unread=%0d read=%08h", $time - HalfClockNs, r,
                 i % 2, got);
        rd(STAT, (i % 2) ? 3 : 1);
        irq_level(i % 2);
        sb.check(line.rts_n, i % 2, "RTS after TXDATA read");
        if (i % 2) rd(RXD, r);
        $display("POINT readback 0 %0d %0d", i, r);
      end
    end else begin
      for (r = (part - 1) * 32; r < part * 32; r++) begin
        send_rx(r);
        rd(STAT, 3);
        for (int v = 0; v < 256; v++) begin
          sb.scenario = $sformatf("readback f=3 baud=115200 tx=%02h rx=%02h phase=matrix", v, r);
          wr(TXD, v);
          read_bus(TXD, got);
          sb.check(got, v, $sformatf("prdata addr=00 matrix access_ns=%0d", $time - HalfClockNs),
                   "TXDATA_READ");
          $display("POINT readback 1 %0d %0d %08h", r, v, got);
        end
        rd(STAT, 3);
        irq_level(1);
        rd(RXD, r);
        rd(STAT, 1);
        irq_level(0);
      end
    end
  endtask

  // A bus master may request the next frame once IRQ and STAT report done.
  // Measure both start edges on TX without inferring the second edge from IRQ.
  task restart();
    time first, second, done_at;
    int width, span, delta;
    for (int b = 0; b < 7; b++)
      for (int f = 0; f < 24; f++) begin
        width = ReferenceModel::bit_ns(b);
        span = width * ReferenceModel::nbits(f);
        sb.scenario = $sformatf("restart f=%0d baud=%0d data=ff", f, BaudRates[b]);
        config_link(f, b, IrqTxDone);
        start_tx('hff);
        env.tap.await_start(2 * width);
        if (!env.tap.tx_edges.size()) begin
          sb.check(0, 1, "first start");
          return;
        end
        first = env.tap.tx_edges[0];
        UartMonitor::wait_until(first + width / 2 + 1);
        sb.check(line.irq, 0, "first frame active");
        while (line.irq === 0 && $time < first + span + TxDoneSlackNs + 1) bus.wait_cycles();
        sb.check(line.irq, 1, "done before restart");
        done_at = env.tap.irq_rise;
        rd(STAT, 1);
        sb.check(line.tx, 1, "stop high before restart");
        env.tap.arm();
        wr(CTRL, 1);
        env.tap.await_start(2 * width);
        if (!env.tap.tx_edges.size()) begin
          sb.check(0, 1, "second start");
          return;
        end
        second = env.tap.tx_edges[0];
        delta  = second - first - span;
        $display("RESTART first_ns=%0d irq_ns=%0d second_ns=%0d required_ns=%0d delta_ns=%0d",
                 first, done_at, second, span, delta);
        sb.check(delta >= 0, 1, $sformatf(
                 "second start offset %0d ns first_ns=%0d second_ns=%0d required_ns=%0d",
                 delta,
                 first,
                 second,
                 span
                 ), "TX_RESTART");
        observe_tx('hff);
        rd(STAT, 1);
        $display("POINT restart %0d %0d 0", f, b);
      end
  endtask

  task payload();
    int f = part % 24;
    int base = 128 * (part / 24);
    for (int b = 0; b < 7; b++) begin
      config_link(f, b, IrqTxDone);
      for (int v = base; v < base + 128; v++) begin
        sb.scenario =
            $sformatf("payload f=%0d baud=%0d tx=%02h rx=%02h", f, BaudRates[b], v, 255 - v);
        duplex_bytes(v, 255 - v, .gap(0));
        $display("POINT payload %0d %0d %0d", f, b, v);
      end
    end
  endtask

  // Receiver sweep in basis points: no rounding of the peer's baud to a pclk edge.
  task skew();
    int f = part % 24;
    int stride = part / 24;
    for (int b = 0; b < 7; b++) begin
      config_link(f, b, IrqRxDone);
      for (int bp = -200 + stride; bp <= 200; bp += 3) begin
        int data = ((bp + 200) * 73 + f * 31 + b * 11) & 255;
        sb.scenario = $sformatf("skew f=%0d baud=%0d bp=%0d rx=%02h", f, BaudRates[b], bp, data);
        // Keep a different asynchronous start phase for successive offsets.
        #((bp + 201) % 39 + 1);
        send_rx(data, .pct(bp / 100.0), .gap(0));
        sb.check(line.irq, 1, "RX IRQ by end of stop");
        expect_rx(data);
        irq_level(0);
        $display("POINT skew %0d %0d %0d", f, b, bp);
      end
    end
  endtask

  task cts_edges();
    int  f = part;
    int  width = ReferenceModel::bit_ns(Baud115200);
    int  cycles = ReferenceModel::nbits(f) * (width / ClockNs);
    time ref_start;
    line.allow_tx(0);
    config_link(f, .mask(IrqTxDone));
    for (int k = 0; k < cycles; k++) begin
      sb.scenario = $sformatf("cts f=%0d baud=115200 cycle=%0d", f, k);
      env.tap.arm();
      start_tx('h4d);
      // Vary waiting duration too. No start may precede CTS permission.
      bus.wait_cycles(k % (width / ClockNs));
      rd(STAT, 0);
      sb.check(line.tx, 1, "TX idle before CTS");
      sb.check(env.tap.tx_edges.size(), 0, "no TX glitch while blocked");
      line.allow_tx(1);
      fork
        observe_tx('h4d);
        begin
          env.tap.await_start(2 * width);
          if (env.tap.tx_edges.size()) begin
            ref_start = env.tap.tx_edges[0];
            UartMonitor::wait_until(ref_start + k * ClockNs + HalfClockNs + 1);
          end
          line.allow_tx(0);
        end
      join
      rd(STAT, 1);
      sb.check(line.irq, 1, "completion after CTS deassertion");
      $display("POINT cts %0d 6 %0d", f, k);
    end
    line.allow_tx(1);
  endtask

  // Arm the receiver at the observed TX start, then truncate both directions.
  task reset_edges();
    int  f = part % 24;
    int  soft_cmd = part / 24;
    int  width = ReferenceModel::bit_ns(Baud115200);
    int  cycles = ReferenceModel::nbits(f) * (width / ClockNs);
    time ref_start;
    for (int k = 0; k < cycles; k++) begin
      sb.scenario = $sformatf("resetpos f=%0d mode=%0d cycle=%0d", f, soft_cmd, k);
      config_link(f, .mask(IrqAll));
      start_tx('h3c);
      env.tap.await_start(width * 2);
      if (!env.tap.tx_edges.size()) begin
        sb.check(0, 1, "start before reset");
        return;
      end
      ref_start = env.tap.tx_edges[0];
      UartMonitor::wait_until(ref_start + 1);
      line.drive_prefix(frame('ha5), width, k * ClockNs + HalfClockNs - 2);
      if (soft_cmd) begin
        wr(CTRL, 'h101, 3);
        sb.check($time - HalfClockNs - ref_start, (k + 2) * ClockNs, "soft reset access offset");
        bus.wait_cycles(2);
        sb.check({line.tx, line.irq}, 2'b10, "soft reset outputs");
        defaults();
      end else begin
        hard_reset_dut();
        defaults();
      end
      bus.wait_cycles(10);
      rd(STAT, 1);
      sb.check({line.tx, line.rts_n, line.irq}, 3'b100, "post-reset pins");
      $display("POINT resetpos %0d %0d %0d", f, soft_cmd, k);
    end
  endtask

  // Probe STAT only around transitions. Adjacent APB reads are two clocks apart.
  task probe_flags(time t0, int width, int count, int phase);
    int tick = (width + 15) / 16;
    int mid = width / 2;
    int stop_mid = width * count - mid;
    int dt, busy_seen = -1, done_seen = -1;
    logic [31:0] stat_value;
    UartMonitor::wait_until(t0 + mid - tick - 320 + 40 * (phase % 2));
    do begin
      read_bus(STAT, stat_value);
      dt = $time - HalfClockNs - t0;
      if (stat_value[3] && busy_seen < 0) busy_seen = dt;
      sb.check(stat_value, (busy_seen < 0) ? 1 : 9, "busy at start");
    end while (dt < mid + 320);
    sb.check(busy_seen >= mid - tick - 40 && busy_seen <= mid + 320, 1, "busy onset window");
    UartMonitor::wait_until(t0 + stop_mid - tick - 320 + 40 * (phase % 2));
    do begin
      read_bus(STAT, stat_value);
      dt = $time - HalfClockNs - t0;
      if (stat_value[1] && done_seen < 0) done_seen = dt;
      sb.check(stat_value, (done_seen < 0) ? 9 : 3, "rx_busy and rx_done atomic");
    end while (dt < stop_mid + 320);
    sb.check(done_seen >= stop_mid - tick - 40 && done_seen <= stop_mid + 320, 1, "done window");
    sb.check(
        env.tap.full_at >= t0 && env.tap.full_at <= t0 + done_seen &&
             t0 + done_seen - env.tap.full_at <= 80,
        1, "STAT and RTS consistency");
    sb.check(env.tap.irq_rise >= env.tap.full_at && env.tap.irq_rise - env.tap.full_at <= 80, 1,
             "RX IRQ within two clocks of RTS");
    $display("TIMING phase=%0d busy_ns=%0d done_ns=%0d rts_ns=%0d irq_lag_ns=%0d", phase,
             busy_seen, done_seen, env.tap.full_at - t0, env.tap.irq_rise - env.tap.full_at);
  endtask

  task flags();
    int f = part;
    for (int b = 0; b < 7; b++) begin
      int width = ReferenceModel::bit_ns(b);
      int count = ReferenceModel::nbits(f);
      config_link(f, b, IrqRxDone);
      for (int p = 0; p < 16; p++) begin
        time t0;
        sb.scenario = $sformatf("flags f=%0d baud=%0d phase=%0d", f, BaudRates[b], p);
        bus.wait_cycles();
        #(1 + 5 * (p / 2));
        t0 = $time;
        fork
          send_rx('hb2, .gap(0));
          probe_flags(t0, width, count, p);
        join
        rd(RXD, 'hb2 & ReferenceModel::data_mask(f));
        sb.check(line.rts_n, 0, "RTS after RXDATA");
        irq_level(0);
        rd(STAT, 1);
        $display("POINT flags %0d %0d %0d", f, b, p);
      end
    end
  endtask

  task extra_random();
    // A fresh process seed per stream, independent of job scheduling.
    for (int i = 0; i < 8; i++) begin
      int s = 1000 + part * 8 + i;
      process::self().srandom(s);
      $display("RANDOM_SEED %0d", s);
      for (int j = 0; j < 64; j++) begin
        FrameTxn t;
        if (j % 2 == 0) begin
          FrameTxn good = new;
          env.gen.blueprint = good;
        end else begin
          BadFrame bad = new;
          env.gen.blueprint = bad;
        end
        t = env.gen.next_frame();
        sb.scenario = $sformatf(
            "monte stream_seed=%0d i=%0d f=%0d baud=%0d tx=%02h rx=%02h skew=%0d badstop=%0d",
            s,
            j,
            t.format_idx,
            BaudRates[t.baud_idx],
            t.tx_data,
            t.rx_data,
            int'(t.skew_pct),
            t.bad_stop
        );
        config_link(t.format_idx, t.baud_idx, IrqTxDone);
        duplex(t);
        $display("POINT monte %0d %0d %0d", s, j, t.format_idx);
      end
    end
  endtask

  // Compare two on-wire bytes with and without an attempted overwrite.
  // Do not use TXDATA readback as an oracle: U01 could conceal a byte-lane error.
  task isolate_writes();
    int s = part;
    int cfg = Fmt8E1;
    int previous, merged;
    logic [7:0] raw_a, raw_b;
    config_link(cfg, .mask(IrqTxDone));
    for (int v = 0; v < 256; v++) begin
      previous = v ^ 255;
      merged = ReferenceModel::merge_lanes(previous, 'hffff0000 | v, s, 255);
      sb.scenario = $sformatf("isolate f=19 baud=115200 mask=%0h v=%02h", s, v);
      env.tap.arm();
      start_tx(previous);
      fork
        observe_tx(previous);
        sample_data(raw_a);
        send_rx((v + 73) & 255);
      join
      rd(STAT, 3);
      wr(RXD, previous, s, 1);
      wr(STAT, 0, s, 1);
      rd(STAT, 3);
      line.allow_tx(0);
      wr(TXD, 'hffff0000 | v, s);
      rd(TXD, merged);
      wr(CTRL, 1);
      rd(STAT, 2);
      wr(TXD, merged ^ 255, s, s[0]);
      wr(CTRL, 1, s, s[0]);
      rd(RXD, (v + 73) & 255);
      rd(STAT, 0);
      env.tap.arm();
      line.allow_tx(1);
      fork
        observe_tx(merged);
        sample_data(raw_b);
      join
      // The XOR comparison cancels a common polarity error. The regular
      // scoreboard still checks both bytes against the unmodified spec.
      sb.check(raw_a ^ raw_b, previous ^ merged, "TX delta after masked and rejected writes");
      rd(STAT, 1);
      $display("POINT isolate %0d %0d %0d", s, v, merged);
    end
  endtask

  task sample_data(output logic [7:0] raw);
    int width = ReferenceModel::bit_ns(Baud115200);
    raw = 'x;
    env.tap.await_start(2 * width);
    if (!env.tap.tx_edges.size()) return;
    for (int j = 0; j < 8; j++) begin
      UartMonitor::wait_until(env.tap.tx_edges[0] + width * (1 + j) + width / 2 + 1);
      raw[j] = line.tx;
    end
  endtask
endclass : DeepTest
