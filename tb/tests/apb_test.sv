// Directed APB stress. The monitor and scoreboard still see every selected transfer.
virtual class ApbTest extends TestBase;
  function new(Environment e, string name, int s);
    super.new(e, name, s);
  endfunction

  task run_apb(int part_id);
    case (part_id)
      0: shared_bus();
      1: illegal_access();
      2: divider_lanes();
      3: active_locks();
      4: rx_ownership();
      5: lock_edges();
      6: read_edges();
      7: reset_access();
      8: ordered_pairs();
      9: setup_effects();
      default: $fatal(1, "Invalid APB part");
    endcase
  endtask

  // Keep distinctive non-reset fields and pending error flags while probing.
  task prime();
    config_link(Fmt8E1, .mask(IrqError));
    wr(TXD, 'h93);
    send_rx('h59, .bad_parity(1), .bad_stop(1));
    send_rx('h22);
    set_baud(Baud57600);
    rd(STAT, 'hc7);
    irq_level(1);
    env.tap.arm();
  endtask

  task guard_image();
    rd(STAT, 'hc7);
    rd(CFG, 'h1b);
    rd(BAUD, 'h201b);
    rd(IER, 4);
    sb.check({line.tx, line.rts_n, line.irq}, 7, "pending state");
    sb.check(env.tap.tx_edges.size(), 0, "no unintended start");
  endtask

  task end_image();
    rd(RXD, 'h59);
    rd(STAT, 1);
    irq_level(0);
    sb.check(line.rts_n, 0, "RX empty after explicit read");
    // U01 makes PRDATA unsuitable for checking stored TX data. Observe the wire.
    env.tap.arm();
    wr(CTRL, 1);
    observe_tx('h93, 0);
    rd(STAT, 1);
  endtask

  // Bus occupied by another slave. Drive only while the ordinary driver is idle.
  task other_target(int addr, bit write_op, int s);
    logic [2:0] status;
    ApbTxn t = new;
    t.addr = addr;
    t.wr = write_op;
    t.data = 'hffff01ff;
    t.lanes = s;
    fork
      bus.drive(t, 0);
      begin
        bus.sample_access(status);
        sb.check(status, 3'b010, "foreign access");
        sb.check({line.irq, line.rts_n}, 3, "pending in foreign access");
      end
    join
    #1ps;
  endtask

  task shared_bus();
    int addresses[10] = '{TXD, RXD, CFG, CTRL, STAT, BAUD, IER, 'h005, 'h020, 'hffc};
    int a;
    prime();
    foreach (addresses[j]) begin
      a = addresses[j];
      for (int op = 0; op <= 16; op++) begin
        sb.scenario = $sformatf("apb foreign f=19 baud=57600 addr=%03h op=%0d", a, op);
        other_target(a, op != 0, op ? op - 1 : 0);
        guard_image();
        $display("POINT apb 0 %0d %0d", j, op);
      end
    end
    for (int n = 0; n < 32; n++) begin
      int noise = 1 << n;
      sb.scenario = $sformatf("apb noisy f=19 baud=57600 bit=%0d", n);
      rd(CTRL, 0, .noise(noise));
      rd(CFG, 'h1b, .noise(noise));
      rd(BAUD, 'h201b, .noise(noise));
      rd(IER, 4, .noise(noise));
      rd(STAT, 'hc7, .noise(noise));
      rd('h104, 0, 1, .noise(noise));
      guard_image();
      $display("POINT apb 0 10 %0d", n);
    end
    end_image();
  endtask

  task illegal_access();
    prime();
    for (int a = 0; a < 4096; a++) begin
      bit ro = (a == RXD || a == STAT);
      if (a <= IER && a % 4 == 0 && !ro) continue;
      for (int op = ro ? 1 : 0; op <= 16; op++) begin
        sb.scenario = $sformatf("apb reject f=19 baud=57600 addr=%03h op=%0d", a, op);
        if (op == 0) rd(a, 0, 1, .noise('hffffffff));
        else wr(a, 'hffff01ff, op - 1, 1);
        guard_image();
        $display("POINT apb 1 %0d %0d", a, op);
      end
    end
    end_image();
  endtask

  // Make both selected and unselected halves disagree with the stored byte.
  task divider_lanes();
    int initval[4] = '{'h100, 'h055, 'ha55a, 'hffff};
    int low[4] = '{0, 'h0c3, 'h700, 'h7c3};
    int data, merged, prior_value;
    bit e5;
    wr(CFG, 'h33);
    wr(IER, 5);
    foreach (initval[i])
      for (int s = 0; s < 16; s++)
        for (int frac = 0; frac < 16; frac++)
          foreach (low[j]) begin
            sb.scenario =
                $sformatf("apb E5 prev=%04h mask=%h frac=%h j=%0d", initval[i], s, frac, j);
            prior_value = initval[i];
            wr(BAUD, prior_value);
            data = 'hcafe0000 | (frac << 12) | low[j];
            merged = ReferenceModel::merge_lanes(prior_value, data, s, 'hffff);
            e5 = (merged & 4095) == 0;
            wr(BAUD, data, s, e5);
            rd(BAUD, e5 ? prior_value : merged);
            rd(CFG, 'h33);
            rd(IER, 5);
            rd(STAT, 'h11);
            $display("POINT apb 2 %0d %0d", i * 16 + s, frac * 4 + j);
          end
  endtask

  task active_locks();
    int addr[4] = '{TXD, CTRL, CFG, BAUD};
    int val[4] = '{'h69, 1, 'h60, 'h128b};
    int offset[4] = '{0, 1, 43400, 82460};
    int bit_ns = ReferenceModel::bit_ns(Baud115200);
    time access_at;
    for (int p = 0; p < 4; p++)
      for (int j = 0; j < 4; j++)
        for (int s = 0; s < 16; s++) begin
          sb.scenario =
              $sformatf("apb live f=3 baud=115200 phase=%0d addr=%h mask=%h", p, addr[j], s);
          config_link(Fmt8N1, .mask(IrqTxDone));
          start_tx('ha5);
          access_at = $time - HalfClockNs;
          fork
            observe_tx('ha5);
            begin
              if (p != 0) begin
                env.tap.await_start(2 * bit_ns);
                if (env.tap.tx_edges.size())
                  UartMonitor::wait_until(env.tap.tx_edges[0] + offset[p]);
              end
              wr(addr[j], val[j], s, j == 3 ? |s[1:0] : s[0]);
              if (p == 0)
                sb.check($time - HalfClockNs - access_at, 2 * ClockNs, "immediate write spacing");
              rd(STAT, 0);
              rd(CFG, 3);
              rd(BAUD, 'h900d);
              rd(IER, 1);
            end
          join
          rd(STAT, 1);
          // A rejected write could leave the current shifter intact but corrupt the next frame.
          env.tap.arm();
          wr(CTRL, 1);
          observe_tx('ha5);
          rd(STAT, 1);
          $display("POINT apb 3 %0d %0d", p * 4 + j, s);
        end
  endtask

  task rx_ownership();
    int flags, dis;
    for (int olderr = 0; olderr < 4; olderr++)
      for (int newerr = 0; newerr < 4; newerr++)
        for (int k = 0; k < 4; k++) begin
          sb.scenario = $sformatf("apb overrun old=%0d new=%0d disable=%0d", olderr, newerr, k);
          config_link(Fmt8E1, .mask(IrqRxDone | IrqError));
          send_rx('hda, .bad_parity(olderr[0]), .bad_stop(olderr[1]));
          send_rx('h25, .bad_parity(newerr[0]), .bad_stop(newerr[1]));
          flags = 'h83 | (olderr[0] ? 4 : 0) | (olderr[1] ? 64 : 0);
          rd(STAT, flags);
          dis = k << 5;
          wr(CFG, dis | 3);
          rd(STAT, flags | (k << 4));
          rd(CTRL, 0);
          wr(RXD, 0, 15, 1);
          wr(STAT, 0, 15, 1);
          rd(STAT, flags | (k << 4), .noise('h101));
          sb.check({line.rts_n, line.irq}, 3, "unread flags survive CFG and E2");
          rd(RXD, 'hda, .noise('h101));
          sb.check(line.rts_n, k[1], "RTS at end of RXDATA access");
          rd(STAT, 1 | (k << 4));
          irq_level(0);
          wr(CFG, 3);
          rd(STAT, 1);
          sb.check(line.rts_n, 0, "re-enabled empty RX");
          $display("POINT apb 4 %0d %0d", olderr * 4 + newerr, k);
        end
  endtask

  // Replay the same reset and start phase. First sample STAT, then replace
  // that access with a write at precisely the same relative clock edge.
  task lock_edges();
    int addr[5] = '{TXD, CTRL, CFG, BAUD, BAUD};
    int data[5] = '{'h5a, 1, 'h23, 'h1b, 'h2000};
    int dt;
    logic [31:0] control;
    time origin, target;
    bit busy, deny;
    for (int region = 0; region < 3; region++)
      for (int k = -20; k <= 20; k++) begin
        for (int j = -1; j < 5; j++) begin
          sb.scenario = $sformatf("apb boundary region=%0d edge=%0d action=%0d", region, k, j);
          hard_reset_dut();
          config_link(Fmt8N1);
          wr(TXD, 'ha5);
          if (region == 0) begin
            wr(CTRL, 1);
            env.tap.await_start(18000);
            if (!env.tap.tx_edges.size()) begin
              sb.check(0, 1, "missing TX start");
              return;
            end
            origin = env.tap.tx_edges[0];
            dt = 86800 + ClockNs * k;
          end else begin
            bus.wait_cycles();
            origin = $time;
            dt = (region == 1 ? 4340 : 82460) + ClockNs * k;
          end
          target = origin + dt;
          fork
            begin
              if (region != 0) send_rx('h53);
            end
            begin
              UartMonitor::wait_until(target - 61);
              if (j < 0) begin
                read_bus(STAT, control);
                busy = region == 0 ? !control[0] : control[3];
                sb.check(control, region == 0 ? (busy ? 0 : 1) : (busy ? 9 : (region == 1 ? 1 : 3)),
                         "control STAT");
                if (k == -20 || k == 20)
                  sb.check(busy, region == 1 ? k > 0 : k < 0, "busy window endpoints");
                $display("GATE region=%0d edge=%0d busy=%0d", region, k, busy);
              end else begin
                deny = busy && (region == 0 || j >= 2);
                wr(addr[j], data[j], j == 4 ? 2 : 1, deny);
              end
              sb.check($time - HalfClockNs - origin, dt, "matched access offset");
              if (j >= 2) begin
                rd(CFG, (j == 2 && !deny) ? 'h23 : 3);
                rd(BAUD, (deny || j == 2) ? 'h900d : (j == 3 ? 'h901b : 'h200d));
              end
            end
          join
          $display("POINT apb 5 %0d %0d", region * 41 + k + 20, j + 1);
        end
      end
  endtask

  // Find the last stop sample through RTS with an empty receive register.
  // Replay with a pending byte. Skip the unspecified simultaneous read.
  task read_edges();
    time origin, latency, target;
    int data_a, flags_a, flags_b, ticks;
    for (int a = 0; a < 4; a++)
      for (int b = 0; b < 4; b++) begin
        data_a  = 'hd6;
        flags_a = (a[0] ? 4 : 0) | (a[1] ? 64 : 0);
        flags_b = (b[0] ? 4 : 0) | (b[1] ? 64 : 0);
        for (int k = -5; k <= 4; k++) begin
          if (k == 0) continue;
          sb.scenario = $sformatf("apb read_edge old=%0d new=%0d edge=%0d", a, b, k);
          hard_reset_dut();
          config_link(Fmt8E1, .mask(IrqRxDone | IrqError));
          send_rx(data_a, .bad_parity(a[0]), .bad_stop(a[1]));
          if (k == -5) rd(RXD, data_a);
          else rd(STAT, 3 | flags_a);
          bus.wait_cycles();
          origin = $time;
          fork
            send_rx('h29, .bad_parity(b[0]), .bad_stop(b[1]));
            begin
              if (k != -5) begin
                // Keep signed edge arithmetic out of unsigned SystemVerilog time.
                ticks  = k + 5;
                target = origin + latency - 200 + ticks * ClockNs;
                if (target <= origin + 80 || target > origin + 100000)
                  $fatal(1, "bad access offset k=%0d latency=%0d", k, latency);
                UartMonitor::wait_until(target - 61);
                rd(RXD, data_a);
                sb.check($time - HalfClockNs, target, "read relative to RX complete");
              end
            end
          join
          if (k == -5) begin
            latency = env.tap.full_at - origin;
            sb.check(latency > 89000 && latency < 93000, 1, "calibration RTS");
          end
          if (k < 0) begin
            sb.check(env.tap.full_at - origin, latency, "replayed RX complete");
            rd(STAT, 3 | flags_b);
            rd(RXD, 'h29);
          end
          rd(STAT, 1);
          irq_level(0);
          sb.check(line.rts_n, 0, "empty after edge case");
          $display("POINT apb 6 %0d %0d", a * 4 + b, k);
        end
      end
  endtask

  task reset_access();
    int addr[6] = '{CFG, IER, BAUD, CTRL, RXD, 'h02c};
    int dat[6] = '{3, 7, 'h201b, 1, 'h55, 'h101};
    time reset_at;
    for (int kind = 0; kind < 2; kind++)
      for (int i = 0; i < 6; i++)
        for (int s = 0; s < 16; s++) begin
          sb.scenario = $sformatf("apb reset kind=%0d first=%0d mask=%0h", kind, i, s);
          line.allow_tx(0);
          config_link(Fmt8N1, Baud57600, IrqAll);
          start_tx('hff);
          rd(STAT, 0);
          wr(CTRL, kind ? 'hffffffff : 'h100, kind ? 15 : 2);
          reset_at = $time - HalfClockNs;
          // SETUP begins after two full clocks, access completes on A+4.
          bus.wait_cycles(2);
          wr(addr[i], dat[i], s, i >= 4);
          sb.check($time - HalfClockNs - reset_at, 160, "first write after reset");
          rd(CFG, (i == 0 && s[0]) ? 3 : 0);
          rd(IER, (i == 1 && s[0]) ? 7 : 0);
          rd(BAUD, i == 2 ? ReferenceModel::merge_lanes('h900d, 'h201b, s, 65535) : 'h900d);
          rd(STAT, (i == 3 && s[0]) ? 0 : 1);
          rd(CTRL, 0);
          rd(RXD, 0);
          rd(TXD, 0);
          sb.check({line.rts_n, line.tx, line.irq}, (i == 1 && s[0]) ? 3 : 2,
                   "pins after first command");
          if (i == 3 && s[0]) do_soft('h100);
          $display("POINT apb 7 %0d %0d", kind * 6 + i, s);
        end
    line.allow_tx(1);
  endtask

  // Every ordered pair of 8 addresses x (read or one of 16 write masks).
  // CTS stays high, so a valid start locks TX until reset. No RX peer here.
  task ordered_pairs();
    int addresses[8] = '{TXD, RXD, CFG, CTRL, STAT, BAUD, IER, 'h02c};
    int payloads [8] = '{'h69, 'hff, 'h63, 1, 'hff, 'hf000, 6, 'h101};
    int cmd, a, s, d, expected, tx_byte, cfg_value, ier_value, divisor, status;
    time stamp;
    bit locked, err;
    line.allow_tx(0);
    for (int x = 0; x < 136; x++)
      for (int y = 0; y < 136; y++) begin
        sb.scenario = $sformatf("apb pair x=%0d y=%0d", x, y);
        wr(CTRL, 'h100, 2);
        bus.wait_cycles(2);
        tx_byte = 'h96;
        cfg_value = 3;
        ier_value = 1;
        divisor = 'h900d;
        locked = 0;
        wr(CFG, cfg_value);
        wr(IER, ier_value);
        wr(TXD, tx_byte);
        for (int index = 0; index < 2; index++) begin
          cmd = index == 0 ? x : y;
          a = addresses[cmd/17];
          s = cmd % 17 - 1;
          d = 'hffff0000 | payloads[cmd/17];
          status = (!locked) | ((cfg_value & 96) >> 1);
          if (s < 0) begin
            case (a)
              TXD: expected = tx_byte;
              CFG: expected = cfg_value;
              STAT: expected = status;
              IER: expected = ier_value;
              BAUD: expected = divisor;
              default: expected = 0;
            endcase
            rd(a, expected, a == 'h02c, .noise('hffffffff));
          end else begin
            err = ReferenceModel::write_error(a, d, s, locked, 0, divisor);
            if (!err)
              case (a)
                TXD: if (s[0]) tx_byte = d & 255;
                CFG: if (s[0]) cfg_value = d & 127;
                CTRL: if (s[0] && !cfg_value[5]) locked = 1;
                IER: if (s[0]) ier_value = d & 7;
                BAUD: divisor = ReferenceModel::merge_lanes(divisor, d, s, 'hffff);
                default: ;
              endcase
            wr(a, d, s, err);
          end
          if (index == 0) stamp = $time;
          else sb.check($time - stamp, 2 * ClockNs, "adjacent APB accesses");
        end
        rd(STAT, (!locked) | ((cfg_value & 96) >> 1));
        rd(CTRL, 0);
        rd(CFG, cfg_value);
        rd(BAUD, divisor);
        rd(IER, ier_value);
        sb.check({line.tx, line.rts_n, line.irq}, {1'b1, cfg_value[6], ier_value[0] && !locked},
                 "pins after pair");
        $display("POINT apb 8 %0d %0d", x, y);
      end
    line.allow_tx(1);
  endtask

  // Determine whether writes and read-to-clear are visible a cycle too early.
  task before_commit(bit rts, bit irq_value);
    @(posedge bus.penable);
    #1;
    sb.check({line.rts_n, line.irq}, {rts, irq_value}, "after setup before access");
    // Sample asynchronous UART pins 1 ps before the rising APB edge.
    #(HalfClockNs * 1ns - 1ns - 1ps);
    sb.check({line.rts_n, line.irq}, {rts, irq_value}, "at access before update");
  endtask

  task checked_write(int addr, int data, int lanes, bit rts, bit irq_value);
    fork
      wr(addr, data, lanes);
      before_commit(rts, irq_value);
    join
  endtask

  task setup_effects();
    for (int s = 0; s < 16; s++) begin
      sb.scenario = $sformatf("apb commit CFG mask=%0h", s);
      wr(CFG, 3);
      checked_write(CFG, 'h43, s, 0, 0);
      sb.check(line.rts_n, s[0], "RTS after CFG disable");
      checked_write(CFG, 3, 15, s[0], 0);
      sb.check(line.rts_n, 0, "RTS after CFG enable");
      checked_write(IER, 1, s, 0, 0);
      irq_level(s[0]);
      checked_write(IER, 0, 15, 0, s[0]);
      irq_level(0);
      $display("POINT apb 9 0 %0d", s);
    end
    for (int flags = 0; flags < 8; flags++) begin
      sb.scenario = $sformatf("apb commit RX flags=%0d", flags);
      config_link(Fmt8E1, .mask(IrqRxDone | IrqError));
      send_rx('h4b, .bad_parity(flags[0]), .bad_stop(flags[1]));
      if (flags[2]) send_rx('h91);
      fork
        rd(RXD, 'h4b, .noise('hffffffff));
        before_commit(1, 1);
      join
      sb.check(line.rts_n, 0, "RTS after RX read access");
      rd(STAT, 1);
      irq_level(0);
      $display("POINT apb 9 1 %0d", flags);
    end
  endtask
endclass : ApbTest
