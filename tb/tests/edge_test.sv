// Each group runs in a fresh simulation. POINT coordinates are audited separately
// from the cover property so an early return cannot masquerade as a full sweep.
class EdgeTest extends TestBase;
  function new(Environment e, string name, int s);
    super.new(e, name, s);
  endfunction

  virtual task execute();
    int group_id;
    if ($sscanf(test_name, "g%d", group_id) != 1) $fatal(1, "Missing edge group");
    case (group_id)
      1: parity_disabled();
      2: reset_first_access();
      3: abort_transfer();
      4: both_stops();
      5: repeated_overrun();
      6: irq_handoff();
      7: change_baud();
      8: divider_edges();
      9: cts_start();
      10: glitch_then_start();
      11: long_stream();
      12: repeat_reset();
      13: reserved_writes();
      14: pin_timing();
      default: $fatal(1, "Invalid edge group");
    endcase
    cov.record_cov(group_id);
  endtask

  function void point(int a, int b = 0, int c = 0);
    $display("POINT %s %0d %0d %0d", test_name, a, b, c);
  endfunction

  task parity_disabled();
    for (int f = 0; f < 8; f++)
      for (int b = 0; b < 7; b++)
        for (int polarity = 0; polarity < 2; polarity++) begin
          sb.scenario = $sformatf("g01 f=%0d baud=%0d type=%0d", f, BaudRates[b], polarity);
          config_link(f, b, IrqTxDone);
          wr(CFG, f | (polarity << 4));
          rd(CFG, f | (polarity << 4));
          duplex_bytes('h96, 'h69);
          point(f, b, polarity);
        end
  endtask

  task reset_first_access();
    int addresses[8] = '{TXD, RXD, CFG, CTRL, STAT, BAUD, IER, 'h1c};
    int values[8] = '{'ha5, 'hff, 'h13, 1, 'hff, 'h201b, 6, 'h101};
    time at_reset;
    line.allow_tx(0);
    foreach (addresses[i])
      for (int op = -1; op < 16; op++) begin
        int addr = addresses[i];
        int data = values[i];
        sb.scenario = $sformatf("g02 f=0 baud=115200 addr=%02h op=%0d", addr, op);
        config_link(Fmt8N1, Baud57600, IrqAll);
        wr(CTRL, 'h100, 2);
        reset_link();
        at_reset = $time - HalfClockNs;
        bus.wait_cycles();
        if (op < 0) rd(addr, addr == BAUD ? 'h900d : (addr == STAT), i == 7);
        else wr(addr, data, op, ReferenceModel::write_error(addr, data, op, 0, 0, 'h900d));
        sb.check($time - HalfClockNs - at_reset, 3 * ClockNs, "first access offset");
        rd(CFG, i == 2 && op > 0 && op[0] ? data : 0);
        rd(IER, i == 6 && op > 0 && op[0] ? data : 0);
        rd(BAUD, i == 5 && op >= 0 ? ReferenceModel::merge_lanes('h900d, data, op, 65535) : 'h900d);
        rd(CTRL, 0);
        rd(STAT, i == 3 && op > 0 && op[0] ? 0 : 1);
        if (i == 0 && op > 0 && op[0]) begin
          // Exercise the stored TX byte independently of the known read mux issue.
          env.tap.arm();
          line.allow_tx(1);
          wr(CTRL, 1);
          observe_tx(data, 0);
          line.allow_tx(0);
        end
        if (i == 3 && op > 0 && op[0]) do_soft('h100);
        point(i, op);
      end
    line.allow_tx(1);
  endtask

  task abort_transfer();
    int addresses[4] = '{TXD, CFG, CTRL, BAUD};
    int values[4] = '{'haa, 'h63, 1, 'h201b};
    foreach (addresses[i])
      for (int phase = 0; phase < 2; phase++) begin
        ApbTxn t = new;
        t.addr = addresses[i];
        t.wr = 1;
        t.data = values[i];
        t.lanes = 15;
        sb.scenario = $sformatf("g03 addr=%02h phase=%0d", t.addr, phase);
        config_link(Fmt8E1, Baud57600, IrqAll);
        wr(TXD, 'h69);
        // Reset invalidates the transfer before its commit edge. No scoreboard
        // request is queued because the monitor must discard that access.
        fork
          bus.drive(t);
          begin
            if (phase) @(posedge bus.penable);
            hard_reset_dut();
          end
        join
        defaults();
        sb.check(env.tap.tx_edges.size(), 0, "no TX on aborted access");
        point(i, phase);
      end
  endtask

  task both_stops();
    for (int f = 0; f < 24; f++)
      if (f & 4)
        for (int b = 0; b < 7; b++) begin
          FrameTxn t;
          sb.scenario = $sformatf("g04 f=%0d baud=%0d", f, BaudRates[b]);
          config_link(f, b, IrqError);
          t = frame('h53);
          t.both_stops_low = 1;
          env.gen.send(t);
          irq_level(1);
          expect_rx(t.rx_data, 'h40);
          irq_level(0);
          point(f, b);
        end
  endtask

  static function int error_flags(int faults);
    return (faults[0] ? 4 : 0) | (faults[1] ? 64 : 0);
  endfunction

  task repeated_overrun();
    config_link(Fmt8E1, .mask(IrqError));
    for (int first = 0; first < 4; first++)
      for (int later = 0; later < 4; later++)
        for (int count = 3; count <= 5; count++) begin
          int flags = error_flags(first);
          sb.scenario = $sformatf("g05 first=%0d later=%0d n=%0d", first, later, count);
          send_rx('h96, .bad_parity(first[0]), .bad_stop(first[1]));
          rd(STAT, 3 | flags);
          for (int k = 1; k < count; k++) begin
            send_rx('h30 + k, .bad_parity(later[0]), .bad_stop(later[1]));
            rd(STAT, 'h83 | flags);
            sb.check({line.rts_n, line.irq}, 3, "overrun pending");
          end
          expect_rx('h96, 'h80 | flags);
          irq_level(0);
          send_rx('h65);
          expect_rx('h65);
          point(first, later, count);
        end
  endtask

  // Launch at a falling edge so the access lands exactly on the target.
  task align_access(time target);
    UartMonitor::wait_until(target - ClockNs - HalfClockNs);
  endtask

  task irq_handoff();
    time origin, latency, target, anchor, access_at;
    int width = ReferenceModel::bit_ns(Baud115200);
    int low;
    // Replay the RX phase with an identical reset and setup sequence.
    hard_reset_dut();
    config_link(Fmt8N1, .mask(IrqTxDone | IrqRxDone));
    wr(TXD, 'h55);
    bus.wait_cycles();
    origin = $time;
    send_rx('h96);
    latency = env.tap.full_at - origin;
    if (latency < 9 * width || latency > 10 * width) $fatal(1, "invalid RX calibration");
    for (int direction = 0; direction < 2; direction++)
      for (int k = -1; k <= 1; k++) begin
        sb.scenario = $sformatf("g06 direction=%0d shift=%0d", direction, k);
        hard_reset_dut();
        config_link(Fmt8N1, .mask(IrqTxDone | IrqRxDone));
        wr(TXD, 'h55);
        bus.wait_cycles();
        if (direction == 0) begin
          line.allow_tx(0);
          anchor = $time + latency;
        end else begin
          send_rx('h96);
          env.tap.arm();
          wr(CTRL, 1);
          env.tap.await_start(2 * width);
          if (!env.tap.tx_edges.size()) $fatal(1, "missing handoff TX start");
          anchor = env.tap.tx_edges[0] + 10 * width;
        end
        // Convert only a positive delay to unsigned simulation time.
        if (k < 0) target = anchor - ClockNs;
        else target = anchor + k * ClockNs;
        low = 0;
        fork
          begin
            if (!direction) send_rx('h96);
            else observe_tx('h55, 0);
          end
          begin
            align_access(target);
            if (!direction) wr(CTRL, 1);
            else rd(RXD, 'h96);
            access_at = $time - HalfClockNs;
            sb.check(access_at, target, "handoff access edge");
          end
          begin
            UartMonitor::wait_until(anchor - 4 * ClockNs + 1);
            for (int cycle = -4; cycle <= 6; cycle++) begin
              if (line.irq === 0) low++;
              if (cycle < -1 || cycle >= 4) sb.check(line.irq, 1, "IRQ outside handoff window");
              else sb.check($isunknown(line.irq), 0, "known IRQ during handoff");
              #ClockNs;
            end
          end
        join
        if (!direction) begin
          sb.check(env.tap.full_at, anchor, "RX phase replay");
          rd(STAT, 2);
          do_soft('h100);
        end else rd(STAT, 1);
        $display("HANDOFF dir=%0d k=%0d anchor=%0d access=%0d low_cycles=%0d", direction, k,
                 anchor, access_at, low);
        point(direction, k);
      end
  endtask

  task change_baud();
    for (int prior = 0; prior < 7; prior++)
      for (int b = 0; b < 7; b++) begin
        if (prior == b) continue;
        sb.scenario = $sformatf("g07 f=3 baud=%0d next=%0d", BaudRates[prior], BaudRates[b]);
        config_link(Fmt8N1, prior, IrqTxDone);
        duplex_bytes('h55, 'h96);
        sb.scenario = $sformatf("g07 f=3 baud=%0d previous=%0d", BaudRates[b], BaudRates[prior]);
        set_baud(b);
        duplex_bytes('haa, 'h69);
        point(prior, b);
      end
  endtask

  // Measure the seven transitions between adjacent data bits of 0x55.
  // Their positions do not depend on a common inversion of the data bits.
  task measure_divider(int divisor);
    int width = (16 * (divisor & 'hfff) + (divisor >> 12)) * ClockNs;
    time origin, prev_edge;
    int found = 0;
    sb.scenario = $sformatf("g08 divisor=%04h", divisor);
    wr(BAUD, divisor);
    rd(BAUD, divisor);
    env.tap.arm();
    start_tx('h55);
    env.tap.await_start(2 * width);
    if (!env.tap.tx_edges.size()) $fatal(1, "missing divider start");
    origin = env.tap.tx_edges[0];
    UartMonitor::wait_until(origin + 10 * width + TxDoneSlackNs + 1);
    prev_edge = origin;
    foreach (env.tap.tx_edges[j]) begin
      time t = env.tap.tx_edges[j];
      if (t >= origin + 2 * width - width / 2 && t < origin + 8 * width + width / 2) begin
        int delta = t - prev_edge;
        int offset = t - origin - (2 + found) * width;
        sb.check(offset >= -ClockNs && offset <= ClockNs, 1, "divider accumulated edge drift");
        if (found)
          sb.check(delta >= width - ClockNs && delta <= width + ClockNs, 1, "divider bit period");
        prev_edge = t;
        found++;
      end
    end
    sb.check(found, 7, "alternating data edges");
    sb.check(line.tx, 1, "divider idle");
    rd(STAT, 1);
    $display("DIV code=%04h start=%0d width=%0d edges=%0d", divisor, origin, width, found);
  endtask

  task divider_edges();
    int integers[5] = '{1, 2, 3, 4094, 4095};
    config_link(Fmt8N1);
    foreach (integers[i])
      for (int frac = 0; frac < 16; frac++) begin
        measure_divider(integers[i] | (frac << 12));
        point(integers[i], frac);
      end
    measure_divider(1);
    point(1, 0, 1);
    measure_divider('hffff);
    point(4095, 15, 1);
  endtask

  task cts_start();
    int offsets[6] = '{-81, -41, -1, 1, 41, 81};
    time access_at, permit;
    foreach (offsets[i]) begin
      sb.scenario = $sformatf("g09 f=3 baud=115200 offset=%0d", offsets[i]);
      line.allow_tx(0);
      config_link(Fmt8N1, .mask(IrqTxDone));
      wr(TXD, 'ha6);
      access_at = $time + 4 * ClockNs + HalfClockNs;
      // Compute the delay as a signed int before adding it to $time.
      permit = $time + int'(4 * ClockNs + HalfClockNs + offsets[i]);
      if (permit < $time || permit > access_at + 81) $fatal(1, "bad CTS offset");
      fork
        begin
          UartMonitor::wait_until(permit);
          line.allow_tx(1);
        end
        begin
          align_access(access_at);
          wr(CTRL, 1);
          sb.check($time - HalfClockNs, access_at, "CTS access alignment");
          observe_tx('ha6);
        end
      join
      if (env.tap.tx_edges.size()) begin
        sb.check(env.tap.tx_edges[0] >= permit && env.tap.tx_edges[0] >= access_at, 1,
                 "TX must wait for both CTS and start");
      end
      rd(STAT, 1);
      env.tap.arm();
      #(11 * ReferenceModel::bit_ns(Baud115200));
      sb.check(env.tap.tx_edges.size(), 0, "no duplicate TX");
      point(offsets[i]);
    end
  endtask

  task glitch_then_start();
    int lengths[3] = '{10, 25, 39};
    for (int b = 0; b < 7; b++) begin
      int width = ReferenceModel::bit_ns(b);
      config_link(Fmt8N1, b, IrqRxDone | IrqError);
      foreach (lengths[i])
      for (int gap = 2; gap <= 4; gap++) begin
        sb.scenario = $sformatf("g10 baud=%0d low=%0d gap=%0d", BaudRates[b], lengths[i], gap);
        line.low_pulse(width * lengths[i] / 100);
        #(width * gap / 4);
        sb.check({line.rts_n, line.irq}, 0, "no phantom frame");
        send_rx('h69);
        irq_level(1);
        expect_rx('h69);
        irq_level(0);
        point(b, lengths[i], gap);
      end
    end
  endtask

  task long_stream();
    config_link(Fmt8N1, .mask(IrqRxDone));
    fork
      begin
        for (int i = 0; i < 1000; i++) send_rx((73 * i + 17) & 255, .gap(0));
      end
      begin
        realtime origin = $realtime;
        real period_ns = 1.0e9 / BaudRates[Baud115200];
        for (int i = 0; i < 1000; i++) begin
          int data = (73 * i + 17) & 255;
          sb.scenario = $sformatf("g11 RX index=%0d", i);
          UartMonitor::wait_until(time'(origin + (10 * i + 9.85) * period_ns));
          sb.check(line.irq, 1, "stream RX ready");
          expect_rx(data);
          point(0, i);
        end
      end
    join
    config_link(Fmt8N1, .mask(IrqTxDone));
    for (int i = 0; i < 1000; i++) begin
      int data = (73 * i + 17) & 255;
      sb.scenario = $sformatf("g11 f=3 baud=115200 index=%0d", i);
      env.tap.arm();
      start_tx(data);
      observe_tx(data);
      point(1, i);
    end
    rd(STAT, 1);
  endtask

  task repeat_reset();
    for (int spacing = 3; spacing <= 6; spacing++)
      for (int start = 0; start < 2; start++) begin
        time first;
        sb.scenario = $sformatf("g12 clocks=%0d start=%0d", spacing, start);
        config_link(Fmt8E1, Baud57600, IrqAll);
        wr(TXD, 'ha5);
        wr(CTRL, 'h100 | start, 3);
        first = $time;
        bus.wait_cycles(spacing - 2);
        wr(CTRL, 'h100 | start, 3);
        sb.check($time - first, spacing * ClockNs, "reset spacing");
        bus.wait_cycles(2);
        defaults();
        sb.check(env.tap.tx_edges.size(), 0, "reset priority");
        sb.check({line.tx, line.rts_n, line.irq}, 3'b100, "idle after repeated reset");
        config_link(Fmt8N1);
        send_rx('ha6);
        expect_rx('ha6);
        point(spacing, start);
      end
  endtask

  task reserved_writes();
    int addresses[4] = '{CFG, BAUD, CTRL, IER};
    int data[4] = '{'hffffff80, 'hffff0000, 'hfffffefe, 'hfffffff9};
    for (int mask = 0; mask < 16; mask++) begin
      sb.scenario = $sformatf("g13 f=3 baud=115200 mask=%0h", mask);
      config_link(Fmt8N1, .mask(IrqTxDone));
      start_tx('ha6);
      fork
        observe_tx('ha6);
        send_rx('h53);
        begin
          #(2 * ReferenceModel::bit_ns(Baud115200));
          rd(STAT, 8);
          foreach (addresses[i]) begin
            bit err = ReferenceModel::write_error(addresses[i], data[i], mask, 1, 1, 'h900d);
            wr(addresses[i], data[i], mask, err);
          end
          rd(CFG, 3);
          rd(BAUD, 'h900d);
          rd(CTRL, 0);
          rd(IER, 1);
          rd(STAT, 8);
        end
      join
      expect_rx('h53);
      point(mask);
    end
  endtask

  // Check every settled clock, including the allowed IRQ response window.
  task pin_timing();
    int width = ReferenceModel::bit_ns(Baud115200);
    for (int mask = 0; mask < 8; mask++)
      for (int faults = 0; faults < 4; faults++) begin
        bit  idle_irq = mask[0];
        bit  full_irq = ReferenceModel::expected_irq(mask, 3 | error_flags(faults));
        int  full_cycle = -1;
        time origin;
        sb.scenario = $sformatf("g14 mask=%0d faults=%0d", mask, faults);
        config_link(Fmt8E1, .mask(mask));
        irq_level(idle_irq);
        origin = $time;
        fork
          send_rx('ha6, .bad_parity(faults[0]), .bad_stop(faults[1]));
          begin
            for (int k = 0; k < 12 * width / ClockNs; k++) begin
              @(posedge bus.pclk);
              #1;
              if (full_cycle < 0 && line.rts_n === 1) begin
                time elapsed = $time - origin;
                full_cycle = k;
                sb.check(elapsed >= 10 * width && elapsed <= 11 * width, 1, "RTS timing");
              end
              sb.check(line.rts_n, full_cycle >= 0, "RTS hold");
              if (full_cycle < 0) sb.check(line.irq, idle_irq, "IRQ before RX full");
              else if (k >= full_cycle + 2 || idle_irq == full_irq)
                sb.check(line.irq, full_irq, "IRQ full");
            end
          end
        join
        sb.check(full_cycle >= 0, 1, "RTS asserted");
        rd(STAT, 3 | error_flags(faults));
        rd(RXD, 'ha6);
        sb.check(line.rts_n, 0, "RTS clear");
        for (int k = 1; k <= 8; k++) begin
          @(posedge bus.pclk);
          #1;
          sb.check(line.rts_n, 0, "RTS after clear");
          if (k >= 2 || idle_irq == full_irq) sb.check(line.irq, idle_irq, "IRQ after clear");
        end
        rd(STAT, 1);
        point(mask, faults);
      end
  endtask
endclass : EdgeTest
