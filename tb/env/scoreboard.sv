class Scoreboard;
  string scenario, run_id;
  bit trace_timing;
  int checks, errors, compared, decoded, quiet_windows;
  mailbox #(ApbTxn) expected, actual, completed;
  mailbox #(FrameTxn) tx_expected;
  mailbox #(TxObservation) tx_actual;
  mailbox #(bit) tx_ack;

  function new(string name, int seed, int part);
    trace_timing = name == "repro";
    scenario = name;
    run_id = $sformatf("test=%s seed=%0d", name, seed);
    if (part >= 0) run_id = {run_id, $sformatf(" part=%0d", part)};
    $display("BEGIN %s time_unit=ns values=hex", run_id);
  endfunction

  // A rule identifies the failed observation. Issue IDs require independent evidence.
  function void check(logic [31:0] got, logic [31:0] want, string what, string rule = "SCENARIO");
    checks++;
    if (got !== want) begin
      errors++;
      $display("MISMATCH %s seq=%0d rule=%s t=%0t case=%s %s expected=%08h actual=%08h", run_id,
               checks, rule, $time, scenario, what, want, got);
    end
  endfunction

  task check_bus();
    ApbTxn e, a;
    forever begin
      actual.get(a);
      expected.get(e);
      check({a.addr, a.wr, a.lanes}, {e.addr, e.wr, e.lanes}, "paddr/pwrite/pstrb", "APB_CMD");
      if (e.wr) check(a.data, e.data, "pwdata", "APB_WRITE");
      check(a.err, e.err, $sformatf(
            "pslverr addr=%02h wr=%b data=%h strb=%h", e.addr, e.wr, e.data, e.lanes), "APB_ERROR");
      if (e.compare_read)
        check(a.result, e.result, $sformatf("prdata addr=%02h access_ns=%0d", e.addr, a.sampled),
              e.addr == TXD ? "TXDATA_READ" : (e.addr == STAT ? "STAT_READ" : "APB_READ"));
      compared++;
      completed.put(a);
    end
  endtask

  function void check_frame(FrameTxn t, TxObservation a);
    int width, count, idx, prev, span, elapsed, duration, dt;
    logic [7:0] value;
    width = ReferenceModel::bit_ns(t.baud_idx);
    count = ReferenceModel::nbits(t.format_idx);
    check(a.missing, t.expect_idle, "TX no start within observation window");
    if (a.missing) begin
      check(a.idle, 1, "TX idle level");
      quiet_windows++;
      return;
    end
    idx   = 1;
    prev  = 0;
    value = 0;
    for (int k = 0; k < count; k++) begin
      if (k >= 1 && k <= 5 + t.format_idx % 4) value[k-1] = a.symbols[k];
      else
        check(a.symbols[k], ReferenceModel::symbol_at(t.format_idx, t.tx_data, k), $sformatf(
              "start/parity/stop tx symbol %0d", k));
      if (k && a.symbols[k] !== a.symbols[k-1]) begin
        if (idx < a.edges.size()) begin
          elapsed = a.edges[idx] - a.edges[idx-1];
          span = k - prev;
          check(elapsed >= span * (width - ClockNs) && elapsed <= span * (width + ClockNs), 1,
                $sformatf(
                "TX edge span=%0d observed=%0dns target=%0dns", span, elapsed, span * width));
        end
        idx++;
        prev = k;
      end
    end
    check(value, t.tx_data & ReferenceModel::data_mask(t.format_idx), $sformatf(
          "TX decoded start_ns=%0d bits=%0d", a.start_at, 5 + t.format_idx % 4), "TX_DATA");
    check(a.edges.size(), idx, "TX transition count");
    check(a.idle, 1, "TX idle");
    if (t.with_irq) begin
      check(a.irq_start, 0, "tx_done during start");
      check(a.irq_end, 1, "tx_done IRQ by end+4 cycles");
      check(a.irq_at >= a.start_at, 1, "new IRQ rising edge");
      if (a.irq_at >= a.start_at) begin
        duration = a.irq_at - a.start_at;
        dt = duration - width * count;
        if (trace_timing)
          $display(
              "TX_TIME start_ns=%0d irq_ns=%0d frame_ns=%0d required_ns=%0d",
              a.start_at,
              a.irq_at,
              duration,
              width * count
          );
        check(dt >= 0 && dt <= TxDoneSlackNs, 1, $sformatf(
              "TX completion offset %0d ns start_ns=%0d irq_ns=%0d end_ns=%0d slack_ns=%0d",
              dt,
              a.start_at,
              a.irq_at,
              a.start_at + width * count,
              TxDoneSlackNs
              ), "TX_DONE");
        check(
            (duration*1.0*BaudRates[t.baud_idx] >= count*0.99e9) &&
              ((duration-TxDoneSlackNs)*1.0*BaudRates[t.baud_idx] <= count*1.01e9),
            1, $sformatf(
            "TX mean frame duration=%0dns required_ns=%0d tolerance_pct=1 start_ns=%0d",
            duration,
            width * count,
            a.start_at
            ), "TX_BAUD");
      end
    end
  endfunction

  task check_uart();
    FrameTxn t;
    TxObservation a;
    forever begin
      tx_actual.get(a);
      tx_expected.get(t);
      check_frame(t, a);
      decoded++;
      tx_ack.put(1);
    end
  endtask
endclass : Scoreboard
