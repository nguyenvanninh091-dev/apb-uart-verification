class CrossTest extends EdgeTest;
  function new(Environment e, string name, int s);
    super.new(e, name, s);
  endfunction

  function int fault_flags(int f, int k);
    return ((k[0] && (f >= 8)) ? 4 : 0) | (k[1] ? 64 : 0);
  endfunction

  virtual task execute();
    case (test_name)
      "g15":   drain_while_busy();
      "g16":   noise_limit();
      "g17":   retain_after_cfg();
      "g18":   blocked_duplex();
      "g19":   alternating_rates();
      "g20":   held_low();
      default: super.execute();
    endcase
  endtask

  task drain_while_busy();
    int f, slot, k, old_flags, new_flags;
    for (f = 0; f < 24; f++) begin
      for (slot = 0; slot <= (5 + (f % 4)); slot++) begin
        for (k = 0; k < 4; k += (f < 8 ? 2 : 1)) begin
          sb.scenario = $sformatf("g15 f=%0d slot=%0d k=%0d", f, slot, k);
          old_flags   = fault_flags(f, k);
          new_flags   = fault_flags(f, 3 - k);
          config_link(f, Baud115200, IrqRxDone | IrqError);
          send_rx('h96, 0, k[0] && (f >= 8), k[1]);
          send_rx('h37);
          fork
            send_rx('h65, 0, (!k[0]) && (f >= 8), !k[1]);
            begin
              #((1 + slot) * ReferenceModel::bit_ns(Baud115200));
              rd(STAT, 'h8b | old_flags);
              rd(RXD, 'h96 & ReferenceModel::data_mask(f));
              rd(STAT, 9);
              irq_level(0);
              sb.check(line.rts_n, 0, "rts_n");
            end
          join
          expect_rx('h65, new_flags, 1);
          point(f, slot, k);
        end
      end
    end
    cov.record_cov(15);
  endtask

  task noise_limit();
    int b, phase, k, limit_ns, programmed_ns;
    for (b = 0; b < 7; b++) begin
      // Strictly below 0.4 bit for both nominal and programmed periods.
      limit_ns = 399999999 / BaudRates[b];
      programmed_ns = (2 * ReferenceModel::bit_ns(b) - 1) / 5;
      if (programmed_ns < limit_ns) limit_ns = programmed_ns;
      config_link(23, b, IrqRxDone | IrqError);
      for (phase = 0; phase < 40; phase++) begin
        for (k = 0; k < 8; k++) begin
          sb.scenario = $sformatf("g16 b=%0d phase=%0d k=%0d", b, phase, k);
          bus.wait_cycles();
          #(phase + 0.25);
          line.low_pulse(limit_ns - k);
          #($rtoi(1.1e9 / BaudRates[b]));
          rd(STAT, 1);
          sb.check({line.irq, line.rts_n}, 2'b00, "irq_rts_n");
          point(b, phase, k);
        end
      end
      sb.scenario = $sformatf("g16 b=%0d post", b);
      send_rx('ha5);
      expect_rx('ha5, 0, 1);
    end
    cov.record_cov(16);
  endtask

  task retain_after_cfg();
    int f, j, k, old_flags;
    for (f = 0; f < 24; f++) begin
      for (j = 0; j < 24; j++) begin
        for (k = 0; k < 4; k += (f < 8 ? 2 : 1)) begin
          sb.scenario = $sformatf("g17 f=%0d j=%0d k=%0d", f, j, k);
          old_flags   = fault_flags(f, k);
          config_link(f, Baud115200, IrqRxDone | IrqError);
          send_rx('hfd, 0, k[0] && (f >= 8), k[1]);
          config_link(j, Baud115200, IrqRxDone | IrqError);
          rd(STAT, 3 | old_flags);
          rd(RXD, 'hfd & ReferenceModel::data_mask(f));
          rd(STAT, 1);
          irq_level(0);
          send_rx('hda);
          expect_rx('hda, 0, 1);
          point(f, j, k);
        end
      end
    end
    cov.record_cov(17);
  endtask

  task blocked_duplex();
    int lanes, mask, k, old_flags, exp_ier;
    line.allow_tx(0);
    for (lanes = 0; lanes < 16; lanes++) begin
      for (mask = 0; mask < 8; mask++) begin
        for (k = 0; k < 4; k++) begin
          sb.scenario = $sformatf("g18 lanes=%0d mask=%0d k=%0d", lanes, mask, k);
          old_flags = fault_flags(Fmt8E1, k);
          exp_ier = lanes[0] ? ((~mask) & 7) : mask;
          config_link(Fmt8E1, Baud115200, mask);
          wr(TXD, 'h5a);
          wr(CTRL, 1);
          send_rx('h96, 0, k[0], k[1]);
          fork
            send_rx('h37);
            begin
              #18000;
              rd(STAT, 10 | old_flags);
              wr(TXD, 'h35, lanes, lanes[0]);
              wr(CTRL, 1, lanes, lanes[0]);
              wr(CFG, 'h7f, lanes, lanes[0]);
              wr(BAUD, 0, lanes, lanes[0] || lanes[1]);
              wr(IER, (~mask) & 7, lanes);
              rd(IER, exp_ier);
              rd(CFG, 'h1b);
              rd(BAUD, 'h900d);
              rd(STAT, 10 | old_flags);
            end
          join
          rd(STAT, 'h82 | old_flags);
          irq_level(|(exp_ier & 6));
          sb.check(line.tx, 1, "tx");
          rd(RXD, 'h96);
          rd(STAT, 0);
          irq_level(0);
          do_soft('h101);
          point(lanes, mask, k);
        end
      end
    end
    line.allow_tx(1);
    cov.record_cov(18);
  endtask

  task alternating_rates();
    int f, b, k, old_parity;
    real pct1, pct2;
    for (f = 0; f < 24; f++) begin
      for (b = 0; b < 7; b++) begin
        for (k = 0; k < 4; k++) begin
          sb.scenario = $sformatf("g19 f=%0d b=%0d k=%0d", f, b, k);
          old_parity = (f >= 8) ? 4 : 0;
          pct1 = k[0] ? 2.0 : -2.0;
          pct2 = k[1] ? 2.0 : -2.0;
          config_link(f, b, IrqRxDone | IrqError);
          send_rx('h55, pct1, (f >= 8), 0, 0);
          fork
            send_rx('haa, pct2, 0, (f[2]) ? 2 : 1, 0);
            begin
              #($rtoi(2.0e9 / BaudRates[b]));
              rd(STAT, 11 | old_parity);
              rd(RXD, 'h55 & ReferenceModel::data_mask(f));
              rd(STAT, 9);
              irq_level(0);
            end
          join
          expect_rx('haa, 64, 1);
          point(f, b, k);
        end
      end
    end
    cov.record_cov(19);
  endtask

  task held_low();
    int f, b, k;
    int  flags;
    time bit_dur_ns;
    time frame_dur_ns;
    time pulse_dur_ns;
    time wait_dur_ns;

    for (f = 0; f <= 23; f++) begin
      for (b = 0; b <= 6; b++) begin
        for (k = 0; k <= 1; k++) begin
          sb.scenario = $sformatf("g20 f=%0d b=%0d k=%0d", f, b, k);
          config_link(f, b, IrqRxDone | IrqError);

          flags = 64 | ((f >= 8 && f < 16) ? 4 : 0);
          bit_dur_ns = time'(ReferenceModel::bit_ns(b));
          frame_dur_ns = time'(ReferenceModel::nbits(f)) * bit_dur_ns;
          pulse_dur_ns = 3 * frame_dur_ns;
          wait_dur_ns = (frame_dur_ns * 5) / 4;

          fork
            line.low_pulse(pulse_dur_ns);
            begin
              #(wait_dur_ns);
              rd(STAT, 3 | flags);
              irq_level(1);
              if (k == 1) begin
                rd(RXD, 0);
                irq_level(0);
              end
              #(frame_dur_ns);
              rd(STAT, (k == 1) ? 1 : (3 | flags));
              sb.check(line.rts_n, (k == 0) ? 1 : 0, "rts_n");
              irq_level((k == 0) ? 1 : 0);
            end
          join

          #(bit_dur_ns);
          rd(STAT, (k == 1) ? 1 : (3 | flags));
          if (k == 0) begin
            expect_rx(0, flags, 1);
          end
          send_rx('h69);
          expect_rx('h69, 0, 1);
          point(f, b, k);
        end
      end
    end

    cov.record_cov(20);
  endtask
endclass : CrossTest
