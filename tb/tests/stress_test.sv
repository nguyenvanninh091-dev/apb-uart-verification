// Directed sweeps keep the DUT in a known state before each cross.
class StressTest extends UartTest;
  function new(Environment e, string name, int s);
    super.new(e, name, s);
  endfunction

  virtual task execute();
    case (test_name)
      "decode": sweep_apb();
      "extended": extended_rates();
      "locks": sweep_locks();
      "bytes": sweep_bytes();
      "stream": sweep_stream();
      "sources": sweep_irq();
      "boundaries": sweep_edges();
      "recovery": sweep_reset();
      default: super.execute();
    endcase
  endtask

  task extended_rates();
    for (int b = 7; b < 10; b++)
      for (int f = 0; f < 24; f++) begin
        sb.scenario = $sformatf("extension f=%0d baud=%0d", f, BaudRates[b]);
        config_link(f, b, IrqTxDone);
        duplex_bytes('ha6, 'h39);
        cov.record_cov(CovOptionalRates + 24 * (b - 7) + f);
      end
  endtask

  task sweep_apb();
    int saved, candidate, image;
    bit err;
    sb.scenario = "E1 all invalid addresses and lanes";
    for (int addr = 0; addr < 4096; addr++) begin
      if (addr <= IER && addr % 4 == 0) continue;
      rd(addr, 0, 1);
      for (int s = 0; s < 16; s++)
      wr(addr, 'hdeadbeef, s, ReferenceModel::write_error(addr, 'hdeadbeef, s, 0, 0, 'h900d));
    end
    defaults();
    cov.record_cov(CovAddressSpace);
    sb.scenario = "BAUD all 65536 encodings";
    saved = 'h900d;
    for (int i = 0; i < 65536; i++) begin
      err = ReferenceModel::write_error(BAUD, i, 15, 0, 0, saved);
      wr(BAUD, 'hffff0000 | i, 15, err);
      if (!err) saved = i;
      rd(BAUD, saved);
    end
    cov.record_cov(CovBaudSpace);
    for (int s = 0; s < 16; s++) begin
      sb.scenario = $sformatf("merge strobe=%h", s);
      for (int n = 0; n < 256; n++) begin
        candidate = 'hffff0000 | (n << 8) | (255 - n);
        image = ReferenceModel::merge_lanes(saved, candidate, s, 65535);
        err = ReferenceModel::write_error(BAUD, candidate, s, 0, 0, saved);
        wr(BAUD, candidate, s, err);
        if (!err) saved = image;
        rd(BAUD, saved);
      end
      wr(CFG, 0);
      wr(IER, 0);
      for (int n = 0; n < 128; n++) begin
        wr(CFG, 'hffffff80 | n, s);
        image = s[0] ? n : 0;
        rd(CFG, image);
        rd(STAT, 1 | ((image & 96) >> 1));
        sb.check(line.rts_n, image[6], "RTS mirrors rx_dis when empty");
        wr(IER, n, s);
        rd(IER, s[0] ? (n & 7) : 0);
      end
    end
    cov.record_cov(CovMergeMasks);
    wr(CFG, 3);
    wr(IER, 0);
    wr(BAUD, 'h900d);
    for (int n = 0; n < 256; n++) begin
      sb.scenario = $sformatf("TXDATA write %02h", n);
      wr(TXD, n);
      rd(TXD, n);
    end
    cov.record_cov(CovTxBytes);
  endtask

  task busy_access(int state);
    int value;
    bit reject;
    for (int s = 0; s < 16; s++) begin
      sb.scenario = $sformatf("locks state=%0d strb=%0h", state, s);
      for (int addr = 0; addr <= IER; addr += 4) begin
        case (addr)
          CFG: value = 'h1f;
          BAUD: value = 'h128b;
          CTRL: value = state[0] ? 1 : 0;
          default: value = 'ha5;
        endcase
        reject = ReferenceModel::write_error(addr, value, s, state[0], state[1], 'h900d);
        wr(addr, value, s, reject);
      end
      rd(CFG, 3);
      rd(BAUD, 'h900d);
      rd(CTRL, 0);
      rd(STAT, (state[0] ? 0 : 1) | (state[1] ? 8 : 0));
      cov.record_cov(CovBusyStrobes + 16 * (state - 1) + s);
    end
  endtask

  task sweep_locks();
    for (int state = 1; state <= 3; state++) begin
      line.allow_tx(0);
      config_link(Fmt8N1);
      if (state[0]) start_tx('h3c);
      if (state[1]) begin
        fork
          send_rx('h36);
          begin
            #13000;
            busy_access(state);
          end
        join
        rd(STAT, state[0] ? 2 : 3);
        rd(RXD, 'h36);
      end else busy_access(state);
      if (state[0]) begin
        // Rejected writes and unselected lanes must not alter the queued byte.
        line.allow_tx(1);
        observe_tx('h3c, 0);
      end
      rd(STAT, 1);
    end
    for (int s = 0; s < 16; s++) begin
      line.allow_tx(0);
      config_link(Fmt8N1, .mask(IrqAll));
      start_tx('h31);
      sb.scenario = $sformatf("soft_rst + start while waiting strb=%h", s);
      wr(CTRL, 'h101, s, ReferenceModel::write_error(CTRL, 'h101, s, 1, 0, 'h900d));
      bus.wait_cycles(2);
      if (!s[1]) begin
        rd(STAT, 0);
        wr(CTRL, 'h100, 2);
        bus.wait_cycles(2);
      end
      defaults();
      cov.record_cov(CovResetStrobe + s);
    end
    line.allow_tx(1);
  endtask

  task sweep_bytes();
    // All eight-bit inputs, including every possible padding pattern for N<8.
    for (int f = 0; f < 24; f++) begin
      config_link(f, .mask(IrqTxDone));
      for (int v = 0; v < 256; v++) begin
        sb.scenario = $sformatf("byte f=%0d tx=%02h rx=%02h", f, v, 255 - v);
        duplex_bytes(v, 255 - v);
        cov.record_cov(CovAllFormats + f);
        cov.record_cov(CovAllBytes + v);
      end
    end
  endtask

  task sweep_stream();
    // Read between the middle of the last stop bit and the next start.
    for (int b = 0; b < 7; b++)
      for (int f = 0; f < 24; f++) begin
        int width = ReferenceModel::bit_ns(b);
        int count = ReferenceModel::nbits(f);
        sb.scenario = $sformatf("back-to-back f=%0d baud=%0d +2%%", f, BaudRates[b]);
        config_link(f, b, IrqRxDone);
        fork
          begin
            send_rx('h81, .pct(2), .gap(0));
            send_rx('h7e, 2);
          end
          begin
            // Wait for completion rather than predicting the synchronizer phase.
            fork
              begin
                fork
                  begin
                    @(posedge line.rts_n);
                    #160;
                  end
                  #(width * count);
                join_any
                disable fork;
              end
            join
            sb.check(line.irq, 1, "first RX IRQ");
            expect_rx('h81);
          end
        join
        expect_rx('h7e);
        cov.record_cov(CovBackToBack + 24 * b + f);
      end
  endtask

  task sweep_irq();
    int flags, expected;
    for (int active = 0; active < 2; active++) begin
      for (int group_id = 0; group_id < 9; group_id++) begin
        int errors_mask = group_id - 1;
        line.allow_tx(0);
        config_link(Fmt8E1);
        if (active) begin
          start_tx('h19);
        end
        flags = active ? 0 : 1;
        if (group_id > 0) begin
          send_rx('h4a, .bad_parity(errors_mask[0]), .bad_stop(errors_mask[1]));
          flags |= 2 | (errors_mask[0] ? 4 : 0) | (errors_mask[1] ? 64 : 0);
          if (errors_mask[2]) begin
            send_rx('h35);
            flags |= 128;
          end
        end
        for (int mask = 0; mask < 8; mask++) begin
          sb.scenario = $sformatf("IER=%0d expected STAT=%02h", mask, flags);
          wr(IER, mask);
          irq_level(ReferenceModel::expected_irq(mask, flags));
          rd(STAT, flags);
          cov.record_cov(CovIrqCombinations + 72 * active + 8 * group_id + mask);
        end
        if (group_id > 0) begin
          rd(RXD, 'h4a);
          irq_level(!active);
          rd(STAT, active ? 0 : 1);
        end
        if (active) do_soft('h100);
      end
    end
    line.allow_tx(1);
  endtask

  task quiet_tx();
    FrameTxn t;
    for (int f = 0; f < 24; f++)
      for (int mode = 0; mode < 4; mode++) begin
        sb.scenario = $sformatf("quiet TX f=%0d mode=%0d", f, mode);
        line.allow_tx(mode != 3);
        config_link(f, .mask(IrqTxDone));
        t = frame();
        t.expect_idle = 1;
        wr(TXD, 'h52);
        case (mode)
          0: begin
            wr(CFG, ReferenceModel::format_cfg(f) | 32);
            wr(CTRL, 1);
          end
          1: wr(CTRL, 1, 14);
          2: wr(CTRL, 0);
          default: wr(CTRL, 1);
        endcase
        env.gen.observe(t, 0);
        if (mode == 3) begin
          rd(STAT, 0);
          irq_level(0);
          do_soft('h100);
          line.allow_tx(1);
        end else begin
          rd(STAT, mode == 0 ? 'h11 : 1);
          irq_level(1);
          wr(CFG, ReferenceModel::format_cfg(f));
        end
        #(ReferenceModel::bit_ns(Baud115200) * 2);
        sb.check(env.tap.tx_edges.size(), 0, "no delayed TX");
        rd(STAT, 1);
        cov.record_cov(CovQuietTx + 4 * f + mode);
      end
  endtask

  task sweep_edges();
    int ns;
    for (int b = 0; b < 7; b++) begin
      ns = ReferenceModel::bit_ns(b);
      config_link(Fmt8N1, b, IrqRxDone | IrqError);
      for (int shift = 0; shift < 8; shift++) begin
        sb.scenario = $sformatf("noise baud=%0d phase=%0d", BaudRates[b], shift);
        #(shift * 5 + 1);
        line.low_pulse(ns * 39 / 100);
        #(ns / 2);
        rd(STAT, 1);
        #(ns * 10);
        rd(STAT, 1);
        sb.check({line.irq, line.rts_n}, 0, "no IRQ or RTS on glitch");
        cov.record_cov(CovNoisePhase + 8 * b + shift);
      end
    end
    for (int f = 0; f < 24; f++) begin
      config_link(f, .mask(IrqError));
      for (int stop = 0; stop <= 1 + (f / 4) % 2; stop++) begin
        for (int parity = 0; parity <= (f >= 8); parity++) begin
          int flags = (parity ? 4 : 0) | (stop ? 64 : 0);
          sb.scenario = $sformatf("malformed f=%0d parity=%0d stop=%0d", f, parity, stop);
          send_rx('hbd, .bad_parity(parity), .bad_stop(stop));
          irq_level(flags != 0);
          expect_rx('hbd, flags);
          irq_level(0);
        end
      end
      cov.record_cov(CovRxErrors + f);
    end
    // Two short idle periods must not turn one noise pulse into a valid frame.
    config_link(Fmt8N1, .mask(IrqRxDone | IrqError));
    for (int phase = 0; phase < 16; phase++) begin
      sb.scenario = $sformatf("paired glitches phase=%0d", phase);
      line.low_pulse(1200);
      #5000;
      line.low_pulse(1400);
      #90000;
      rd(STAT, 1);
      #37;
    end
    cov.record_cov(CovPairedNoise);
    quiet_tx();
  endtask

  task sweep_reset();
    // Start, data, parity and stop of an 8E1 frame. CTS wait is separate.
    int symbol_index[4] = '{0, 4, 9, 10};
    int width = ReferenceModel::bit_ns(Baud115200);
    for (int kind = 0; kind < 2; kind++)
      for (int slot = 0; slot < 5; slot++) begin
        sb.scenario = $sformatf("reset soft=%0d slot=%0d", kind, slot);
        line.allow_tx(slot != 4);
        config_link(Fmt8E1, .mask(IrqAll));
        start_tx('h37);
        if (slot == 4) begin
          #14000;
          rd(STAT, 0);
        end else begin
          // A zero byte with a low stop keeps RX low until the selected cutoff.
          FrameTxn prefix = frame(0);
          prefix.bad_stop = 1;
          line.drive_prefix(prefix, width, symbol_index[slot] * width + 2500);
          if (slot > 0) rd(STAT, 8);
        end
        if (kind) do_soft('h101);
        else begin
          hard_reset_dut();
          defaults();
        end
        line.allow_tx(1);
        #120000;
        rd(STAT, 1);
        sb.check({line.tx, line.rts_n, line.irq}, 3'b100, "no stale frame after reset");
        cov.record_cov(CovResetPhase + 5 * kind + slot);
      end
    config_link(Fmt8E1, .mask(IrqError));
    send_rx('h39, .bad_parity(1), .bad_stop(1));
    rd(STAT, 'h47);
    irq_level(1);
    do_soft('h100);
    cov.record_cov(CovResetErrors);
  endtask

endclass : StressTest

class ErrorTest extends TestBase;
  function new(Environment e, string name, int s);
    super.new(e, name, s);
  endfunction

  virtual function void configure();
    BadFrame bad = new;
    env.gen.blueprint = bad;
  endfunction

  virtual task execute();
    FrameTxn t;
    for (int i = 0; i < 64; i++) begin
      t = env.gen.next_frame();
      sb.scenario = $sformatf(
          "bad n=%0d f=%0d baud=%0d rx=%02h skew=%0d stop=%0d",
          i,
          t.format_idx,
          BaudRates[t.baud_idx],
          t.rx_data,
          int'(t.skew_pct),
          t.bad_stop
      );
      $display("STIM %s", sb.scenario);
      config_link(t.format_idx, t.baud_idx, IrqError);
      env.gen.send(t);
      irq_level(1);
      expect_rx(t.rx_data, 4 | (t.bad_stop ? 64 : 0));
      irq_level(0);
      cov.record_cov(CovBadBlueprint + t.bad_stop);
    end
  endtask
endclass : ErrorTest
