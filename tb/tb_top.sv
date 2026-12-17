`timescale 1ns / 1ps
module tb_top;
  logic pclk = 0;
  always #HalfClockNs pclk = ~pclk;
  apb_if bus (pclk);
  uart_if line ();
  // Named top-level aliases keep waveform scripts independent of class internals.
  wire presetn = bus.presetn, psel = bus.psel, penable = bus.penable, pwrite = bus.pwrite;
  wire [11:0] paddr = bus.paddr;
  wire [3:0] pstrb = bus.pstrb;
  wire [31:0] pwdata = bus.pwdata;
  wire pready = bus.pready, pslverr = bus.pslverr;
  wire [31:0] prdata = bus.prdata;
  wire rx = line.rx, cts_n = line.cts_n, tx = line.tx, rts_n = line.rts_n, irq = line.irq;

  apb_uart dut (
      .pclk(pclk),
      .presetn(presetn),
      .psel(psel),
      .penable(penable),
      .pwrite(pwrite),
      .paddr(paddr),
      .pwdata(pwdata),
      .pstrb(pstrb),
      .pready(bus.pready),
      .pslverr(bus.pslverr),
      .prdata(bus.prdata),
      .rx(rx),
      .tx(line.tx),
      .cts_n(cts_n),
      .rts_n(line.rts_n),
      .irq(line.irq)
  );
  coverage_if cov (.*);

  // Compile only the requested suite. All suites share the same run sequence.
  function automatic TestBase make_test(Environment env, string name, int seed);
`ifdef STATE_SUITE
    StateTest normal;
`elsif EDGE_SUITE
    CrossTest normal;
`elsif DEEP_SWEEP
    DeepTest normal;
`else
    StressTest normal;
    if (name == "malformed") begin
      ErrorTest bad = new(env, name, seed);
      return bad;
    end
`endif
    normal = new(env, name, seed);
    return normal;
  endfunction

  initial begin
    Environment env;
    TestBase test_case;
    int seed;
    string name;
    $timeformat(-9, 0, " ns", 10);
    name = "reset";
    seed = 1;
    void'($value$plusargs("TEST=%s", name));
    void'($value$plusargs("SEED=%d", seed));
    env = new(bus, line, cov);
    test_case = make_test(env, name, seed);
    test_case.run();
    $finish;
  end
endmodule
