class UartTest extends TestBase;
  function new(Environment e, string name, int s);
    super.new(e, name, s);
  endfunction

  virtual task execute();
    case (test_name)
      "reset": begin
        defaults();
        cov.record_cov(CovHardReset);
      end
      "regs": test_regs();
      "frames": test_frames();
      "rx": test_rx();
      "flow": test_flow();
      "irq": test_irq();
      "random": test_random();
      "repro": test_repro();
      default: sb.check(0, 1, "unknown test");
    endcase
  endtask

  task test_regs();
    int oldbaud, nextbaud;
    defaults();
    for (int s = 0; s < 16; s++) begin
      sb.scenario = $sformatf("registers pstrb=%h", s[3:0]);
      wr(TXD, 'h3c);
      wr(TXD, 'hffffffa5, s);
      rd(TXD, (s & 1) ? 'ha5 : 'h3c);
      wr(CFG, 0);
      wr(CFG, 'hffffffff, s);
      rd(CFG, (s & 1) ? 'h7f : 0);
      rd(STAT, (s & 1) ? 'h31 : 1);
      wr(IER, 0);
      wr(IER, 'hffffffff, s);
      rd(IER, (s & 1) ? 7 : 0);
      wr(IER, 0);
      wr(CFG, 0);
      oldbaud  = 'h900d;
      nextbaud = ReferenceModel::merge_lanes(oldbaud, 'h128b, s, 'hffff);
      wr(BAUD, oldbaud);
      wr(BAUD, 'hffff128b, s);
      rd(BAUD, nextbaud);
      wr(CTRL, 'hfffffefe, s);
      rd(CTRL, 0);
      rd(STAT, 1);
      rd(BAUD, nextbaud);
    end
    cov.record_cov(CovRwMask);
    cov.record_cov(CovApbOk);
    wr(BAUD, 'h201b);
    wr(CTRL, 'h101, 12);
    rd(BAUD, 'h201b);
    rd(STAT, 1);
    rd(CTRL, 0);
    cov.record_cov(CovLaneCtrl);
    sb.scenario = "E1";
    wr(TXD, 'ha5);
    wr(CFG, 3);
    wr(IER, 2);
    for (int a = 0; a < 4096; a++)
      if (a > 24 || (a % 4) != 0) begin
        rd(a, 0, 1);
        wr(a, 'h5a, 15, 1);
        wr(a, 0, 0, 1);
      end
    rd(TXD, 'ha5);
    rd(CFG, 3);
    rd(IER, 2);
    rd(STAT, 1);
    rd(BAUD, 'h201b);
    cov.record_cov(CovErrE1);
    sb.scenario = "E2";
    for (int s = 0; s < 16; s++) begin
      wr(RXD, 'hffff, s, 1);
      wr(STAT, 0, s, 1);
      rd(RXD, 0);
      rd(STAT, 1);
    end
    cov.record_cov(CovErrE2);
    sb.scenario = "E5";
    wr(BAUD, 1);
    rd(BAUD, 1);
    wr(BAUD, 'hf000, 15, 1);
    rd(BAUD, 1);
    wr(BAUD, 0, 1, 1);
    rd(BAUD, 1);
    wr(BAUD, 'h100);
    wr(BAUD, 'hf000, 2, 1);
    rd(BAUD, 'h100);
    wr(BAUD, 0, 1);
    rd(BAUD, 'h100);
    wr(BAUD, 0, 0);
    rd(BAUD, 'h100);
    cov.record_cov(CovErrE5);
  endtask

  // Direct APB evidence independent of the IRQ timestamp.
  task probe_last_stop(bit trace_irq = 0);
    logic [31:0] stat_sample;
    int width = ReferenceModel::bit_ns(link_baud);
    time start_at, finish_at, access_at;
    env.tap.await_start(2 * width);
    // The parallel TX monitor reports a missing start.
    if (!env.tap.tx_edges.size()) return;
    start_at  = env.tap.tx_edges[0];
    finish_at = start_at + width * ReferenceModel::nbits(link_format);
    UartMonitor::wait_until(finish_at - width / 2 - 2 * ClockNs);
    read_bus(STAT, stat_sample);
    access_at = $time - HalfClockNs;
    if (trace_irq)
      $display(
          "STOP2 access_ns=%0d start_ns=%0d STAT=%h irq=%b",
          access_at,
          start_at,
          stat_sample,
          line.irq
      );
    sb.check(
        stat_sample, 0, $sformatf(
        "%s access_ns=%0d", trace_irq ? "tx_done inside stop2" : "STAT within last stop", access_at
        ), "STOP_STAT");
    if (trace_irq) sb.check(line.irq, 0, "irq inside stop2", "STOP_IRQ");
    else begin
      UartMonitor::wait_until(finish_at + ClockNs + HalfClockNs);
      rd(STAT, 1);
    end
  endtask

  task test_frames();
    int v;
    for (int b = 0; b < 7; b++)
      for (int f = 0; f < 24; f++) begin
        v = 'h55;
        sb.scenario = $sformatf("TX f=%0d baud=%0d data=%02h", f, BaudRates[b], v);
        config_link(f, b, IrqTxDone);
        start_tx(v);
        rd(STAT, 0);
        fork
          observe_tx(v);
          probe_last_stop();
        join
        rd(STAT, 1);
        cov.record_cov(CovTxMatrix + b * 24 + f);
        wr(IER, 0);
        for (int mode = 0; mode < 3; mode++) begin
          int pct;
          pct = (mode == 1) ? -2 : ((mode == 2) ? 2 : 0);
          v = (mode == 0) ? 'ha5 : ((mode == 1) ? 'hdb : 'h96);
          sb.scenario = $sformatf("RX f=%0d baud=%0d skew=%0d data=%02h", f, BaudRates[b], pct, v);
          send_rx(v, pct);
          expect_rx(v);
          cov.record_cov(CovRxNom + mode * (CovRxSlow - CovRxNom) + b * 24 + f);
        end
      end
  endtask

  task test_rx();
    logic [31:0] s;
    int elapsed, first_busy, first_done;
    time start_at;
    config_link(Fmt8N1);
    sb.scenario = "RX short pulse";
    fork
      line.low_pulse(3300);
      begin
        repeat (1150) begin
          rd(STAT, 1);
          sb.check(line.rts_n, 0, "RTS after noise");
        end
      end
    join
    cov.record_cov(CovGlitch);
    sb.scenario = "RX flag timing";
    first_busy = -1;
    first_done = -1;
    start_at = $time;
    fork
      send_rx('h36);
      begin
        repeat (1100) begin
          read_bus(STAT, s);
          elapsed = $time - start_at - 20;
          if (s[3] && first_busy < 0) first_busy = elapsed;
          if (s[1] && first_done < 0) first_done = elapsed;
          if (first_busy >= 0 && first_done < 0) sb.check(s, 9, "busy until done");
          if (first_done >= 0) sb.check(s, 3, "busy drops with done");
        end
      end
    join
    $display("RX_TIMING first_busy_ns=%0d first_done_ns=%0d", first_busy, first_done);
    sb.check(first_busy >= 4340 - 560 && first_busy <= 4340 + 800, 1, "start midpoint window");
    sb.check(first_done >= 82460 - 560 && first_done <= 82460 + 800, 1, "stop midpoint window");
    expect_rx('h36);
    cov.record_cov(CovBusy);
    sb.scenario = "parity error";
    config_link(Fmt8E1);
    send_rx('h39, .bad_parity(1));
    expect_rx('h39, 4);
    cov.record_cov(CovBadParity);
    sb.scenario = "single stop low";
    config_link(Fmt8N1);
    send_rx('h55, .bad_stop(1));
    expect_rx('h55, 64);
    cov.record_cov(CovStopOne);
    sb.scenario = "first of two stops low";
    config_link(Fmt8N2);
    send_rx('h55, .bad_stop(1));
    expect_rx('h55, 64);
    cov.record_cov(CovStopFirst);
    sb.scenario = "last of two stops low";
    send_rx('h55, .bad_stop(2));
    expect_rx('h55, 64);
    cov.record_cov(CovStopLast);
    sb.scenario = "overrun";
    config_link(Fmt8N1);
    send_rx('h31, .pct(2), .gap(0));
    send_rx('hce, 2);
    expect_rx('h31, 128);
    cov.record_cov(CovOverrun);
  endtask

  task lock_check(input bit sending);
    wr(CFG, 1, 1, 1);
    wr(BAUD, 'h201b, 1, 1);
    wr(BAUD, 'h201b, 2, 1);
    wr(CFG, 0, 14);
    wr(BAUD, 0, 12);
    wr(BAUD, 0, 0);
    rd(CFG, 3);
    rd(BAUD, 'h900d);
    if (sending) cov.record_cov(CovErrE4Tx);
    else cov.record_cov(CovErrE4Rx);
  endtask

  task test_flow();
    sb.scenario = "CTS wait and E3";
    line.allow_tx(0);
    config_link(Fmt8N1);
    start_tx('h55);
    rd(STAT, 0);
    wr(TXD, 'haa, 1, 1);
    wr(CTRL, 1, 1, 1);
    wr(TXD, 'haa, 14);
    wr(CTRL, 1, 14);
    wr(CTRL, 0);
    rd(TXD, 'h55);
    rd(STAT, 0);
    cov.record_cov(CovErrE3);
    sb.scenario = "E4 during TX";
    lock_check(1);
    repeat (250) begin
      bus.wait_cycles();
      sb.check(line.tx, 1, "TX waiting for CTS");
    end
    sb.scenario = "CTS deasserted mid-frame";
    line.allow_tx(1);
    fork
      begin
        #(ReferenceModel::bit_ns(Baud115200) * 3);
        line.allow_tx(0);
        wr(CFG, 0, 1, 1);
        wr(BAUD, 'h201b, 3, 1);
        wr(CTRL, 1, 1, 1);
      end
      observe_tx('h55, 0);
    join
    rd(STAT, 1);
    line.allow_tx(1);
    cov.record_cov(CovCts);
    sb.scenario = "E4 during RX";
    config_link(Fmt8N1);
    fork
      send_rx('h81);
      begin
        #13000;
        rd(STAT, 9);
        lock_check(0);
      end
    join
    expect_rx('h81);
    sb.scenario = "TX and RX disabled";
    wr(CFG, 'h63);
    start_tx('h41);
    rd(STAT, 'h31);
    fork
      send_rx('h55);
      begin
        repeat (2400) begin
          bus.wait_cycles();
          sb.check({line.tx, line.rts_n}, 3, "disabled outputs");
        end
      end
    join
    rd(STAT, 'h31);
    rd(CTRL, 0);
    cov.record_cov(CovDisabled);
    sb.scenario = "only TX disabled";
    wr(CFG, 'h23);
    wr(CTRL, 1);
    rd(STAT, 'h11);
    send_rx('h37);
    rd(STAT, 'h13);
    rd(RXD, 'h37);
    rd(STAT, 'h11);
    sb.scenario = "only RX disabled";
    wr(CFG, 'h43);
    send_rx('hba);
    rd(STAT, 'h21);
    sb.check(line.rts_n, 1, "RX disabled RTS");
    sb.scenario = "soft reset during TX";
    config_link(Fmt8N1, Baud57600, IrqAll);
    start_tx(0);
    #7000;
    sb.check(line.tx, 0, "TX start bit");
    rd(STAT, 0);
    do_soft('h101);
    cov.record_cov(CovSoftTx);
    sb.scenario = "soft reset during RX";
    config_link(Fmt8N1, Baud57600, IrqAll);
    line.set_rx(0);
    #26000;
    rd(STAT, 9);
    line.set_rx(1);
    do_soft('h100);
    cov.record_cov(CovSoftRx);
  endtask

  task test_irq();
    sb.scenario = "tx_done IRQ";
    config_link(Fmt8N1, .mask(IrqTxDone));
    irq_level(1);
    line.allow_tx(0);
    start_tx('h99);
    irq_level(0);
    line.allow_tx(1);
    observe_tx('h99);
    irq_level(1);
    wr(IER, 0);
    irq_level(0);
    cov.record_cov(CovIrqTx);
    for (int j = 0; j < 4; j++) begin
      int f, flags, mask;
      f = (j == 1) ? 11 : 3;
      flags = (j == 0) ? 0 : ((j == 1) ? 4 : ((j == 2) ? 64 : 128));
      mask = (j == 0) ? IrqRxDone : IrqError;
      sb.scenario = $sformatf("IRQ mask=%0h flags=%0h", mask, flags);
      config_link(f, .mask(mask));
      irq_level(0);
      send_rx('h53, .bad_parity(j == 1), .bad_stop(j == 2));
      if (j == 3) begin
        irq_level(0);
        send_rx('h64);
      end
      irq_level(1);
      if (j != 3)
        sb.check(env.tap.irq_rise >= env.tap.full_at && env.tap.irq_rise <= env.tap.full_at + 80, 1,
                 "IRQ timing from RX full");
      wr(IER, 0);
      irq_level(0);
      wr(IER, mask);
      irq_level(1);
      expect_rx('h53, flags, .check_irq_clear(1));
      irq_level(0);
      case (j)
        0: cov.record_cov(CovIrqRx);
        1: cov.record_cov(CovIrqParity);
        2: cov.record_cov(CovIrqFrame);
        default: cov.record_cov(CovIrqOverrun);
      endcase
    end
  endtask

  task test_random();
    FrameTxn t;
    for (int i = 0; i < 64; i++) begin
      t = env.gen.next_frame();
      sb.scenario = $sformatf(
          "duplex n=%0d f=%0d baud=%0d tx=%02h rx=%02h skew=%0d",
          i,
          t.format_idx,
          BaudRates[t.baud_idx],
          t.tx_data,
          t.rx_data,
          int'(t.skew_pct)
      );
      $display("STIM %s", sb.scenario);
      config_link(t.format_idx, t.baud_idx, IrqTxDone);
      duplex(t);
      cov.record_cov(CovDuplex);
    end
  endtask

  // Reduced waveforms for independent reproduction. All settings use 115200 baud.
  task test_repro();
    sb.scenario = "readback";
    wr(TXD, 'h96);
    rd(TXD, 'h96);
    sb.scenario = "8N1 data=96";
    config_link(Fmt8N1, .mask(IrqTxDone));
    start_tx('h96);
    observe_tx('h96);
    sb.scenario = "8N2 data=00";
    config_link(Fmt8N2, .mask(IrqTxDone));
    start_tx(0);
    fork
      observe_tx(0);
      probe_last_stop(.trace_irq(1));
    join
    rd(STAT, 1);
  endtask

endclass : UartTest
