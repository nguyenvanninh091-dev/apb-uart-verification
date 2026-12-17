virtual class TestBase;
  Environment env;
  Scoreboard sb;
  virtual apb_if.scenario bus;
  virtual uart_if.scenario line;
  virtual coverage_if cov;
  string test_name;
  int seed;
  int part = -1;
  // Intended UART settings for directed traffic, independent of DUT readback.
  protected int link_format, link_baud;
  function new(Environment e, string name, int s);
    env = e;
    bus = e.bus;
    line = e.line;
    cov = e.cov;
    test_name = name;
    seed = s;
    void'($value$plusargs("PART=%d", part));
  endfunction

  // Subclasses may change the generator blueprint before the drivers start.
  virtual function void configure();
  endfunction

  pure virtual task execute();

  task run();
    env.build(test_name, seed, part);
    sb = env.sb;
    cov.run_id = sb.run_id;
    configure();
    env.run();
    fork
      begin
        process::self().srandom(seed);
        hard_reset_dut();
        execute();
        repeat (3) @(posedge bus.pclk);
        #1;
      end
      begin
        #WatchdogNs;
        sb.check(0, 1, "watchdog timeout");
      end
    join_any
    disable fork;
    env.wrap_up();
  endtask

  task wr(int addr, int data, int lanes = 15, bit err = 0);
    logic [31:0] unused;
    env.gen.transfer(1, addr, data, lanes, err, 0, 0, unused);
  endtask

  task read_bus(input int addr, output logic [31:0] value);
    env.gen.transfer(0, addr, 0, 0, 0, 0, 0, value);
  endtask

  // PWDATA may toggle on a read. PSTRB must remain zero.
  task rd(int addr, int expected, bit err = 0, int noise = 0);
    logic [31:0] unused;
    env.gen.transfer(0, addr, noise, 0, err, 1, expected, unused);
  endtask

  task set_baud(int index);
    link_baud = index;
    wr(BAUD, BaudCodes[index]);
  endtask

  task config_link(int format_idx, int baud_idx = Baud115200, int mask = 0);
    link_format = format_idx;
    wr(IER, 0);
    wr(CFG, ReferenceModel::format_cfg(format_idx));
    set_baud(baud_idx);
    wr(IER, mask);
    env.tap.arm();
  endtask

  function FrameTxn frame(int rx_data = 0);
    FrameTxn t = new;
    t.format_idx = link_format;
    t.baud_idx = link_baud;
    t.rx_data = rx_data;
    return t;
  endfunction

  task start_tx(int data);
    wr(TXD, data);
    wr(CTRL, 1);
  endtask

  task send_rx(int data, real pct = 0, bit bad_parity = 0, int bad_stop = 0, bit gap = 1);
    FrameTxn t = frame(data);
    t.skew_pct = pct;
    t.bad_parity = bad_parity;
    t.bad_stop = bad_stop;
    t.gap = gap;
    env.gen.send(t);
  endtask

  task observe_tx(int data, bit measure_done = 1);
    FrameTxn t = frame();
    t.tx_data = data;
    env.gen.observe(t, measure_done);
  endtask

  task duplex(FrameTxn t);
    env.tap.arm();
    start_tx(t.tx_data);
    fork
      env.gen.observe(t, 1);
      env.gen.send(t);
    join
    expect_rx(t.rx_data, (t.bad_parity ? 4 : 0) | (t.bad_stop ? 64 : 0));
  endtask

  task duplex_bytes(int tx_data, int rx_data, bit gap = 1);
    FrameTxn t = frame(rx_data);
    t.tx_data = tx_data;
    t.gap = gap;
    duplex(t);
  endtask

  function void reset_link();
    link_format = 0;
    link_baud   = Baud115200;
  endfunction

  task hard_reset_dut();
    reset_link();
    line.set_rx(1);
    line.allow_tx(1);
    #7;
    bus.presetn = 0;
    #2;
    sb.check({line.tx, line.rts_n, bus.pready, line.irq, bus.pslverr}, 5'b11100, "async reset");
    bus.wait_cycles(4);
    #3;
    bus.presetn = 1;
    #1;
    sb.check({line.tx, line.rts_n, bus.pready, line.irq, bus.pslverr}, 5'b11100, "reset release");
    bus.wait_cycles(3);
    sb.check({line.tx, line.rts_n, bus.pready, line.irq, bus.pslverr}, 5'b10100,
             "idle after reset");
  endtask

  task defaults();
    reset_link();
    rd(TXD, 0);
    rd(RXD, 0);
    rd(CFG, 0);
    rd(CTRL, 0);
    rd(STAT, 1);
    rd(BAUD, 'h900d);
    rd(IER, 0);
  endtask

  task expect_rx(int data, int flags = 0, bit check_irq_clear = 0);
    rd(STAT, 3 | flags);
    sb.check(line.rts_n, 1, "RTS with unread byte");
    rd(STAT, 3 | flags);
    rd(RXD, data & ReferenceModel::data_mask(link_format));
    sb.check(line.rts_n, 0, "RTS after read");
    if (check_irq_clear) begin
      bus.wait_cycles(2);
      sb.check(line.irq, 0, "IRQ clear after RXDATA read");
    end
    rd(STAT, 1);
  endtask

  task do_soft(input int command);
    bit saw_rts;
    wr(CTRL, command, 3);
    saw_rts = (line.rts_n === 1);
    repeat (2) begin
      bus.wait_cycles();
      if (line.rts_n === 1) saw_rts = 1;
    end
    sb.check(saw_rts, 1, "RTS during soft reset");
    sb.check({line.tx, line.irq}, 2'b10, "soft reset outputs");
    defaults();
    sb.check(line.rts_n, 0, "RX ready after soft reset");
  endtask

  task irq_level(input bit level);
    bus.wait_cycles(2);
    sb.check(line.irq, level, "line.irq after two clocks");
  endtask
endclass : TestBase
