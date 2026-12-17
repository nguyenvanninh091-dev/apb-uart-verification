class Generator;
  FrameTxn blueprint;
  mailbox #(ApbTxn) to_drv, to_sb, completed;
  mailbox #(FrameTxn) to_rx, to_tx, tx_expected;
  mailbox #(bit) rx_ack, tx_ack, bus_ack;
  int issued, frames_sent, frames_checked;

  function new();
    blueprint = new;
    to_drv = new(1);
    to_sb = new(1);
    completed = new(1);
    bus_ack = new(1);
    to_rx = new(1);
    to_tx = new(1);
    tx_expected = new(1);
    rx_ack = new(1);
    tx_ack = new(1);
  endfunction

  function FrameTxn next_frame();
    FrameTxn t = blueprint.copy();
    t.make();
    if (!t.valid()) $fatal(1, "Generator produced invalid stimulus");
    return t;
  endfunction

  task transfer(bit write_op, int addr, int data, int lanes, bit error, bit compare_read,
                int expected, output logic [31:0] value);
    ApbTxn t = new;
    t.wr = write_op;
    t.addr = addr;
    t.data = data;
    t.lanes = lanes;
    t.err = error;
    t.compare_read = compare_read;
    t.result = expected;
    issue(t, value);
  endtask

  task issue(ApbTxn t, output logic [31:0] value);
    ApbTxn a;
    bit ack;
    issued++;
    to_sb.put(t);
    to_drv.put(t);
    completed.get(a);
    bus_ack.get(ack);
    value = a.result;
  endtask

  task send(FrameTxn t);
    bit ack;
    frames_sent++;
    to_rx.put(t.copy());
    rx_ack.get(ack);
  endtask

  task observe(FrameTxn t, bit with_irq);
    bit ack;
    frames_checked++;
    t.with_irq = with_irq;
    tx_expected.put(t.copy());
    to_tx.put(t.copy());
    tx_ack.get(ack);
  endtask
endclass : Generator

class Environment;
  virtual apb_if bus;
  virtual uart_if line;
  virtual coverage_if cov;
  Generator gen;
  ApbDriver drv;
  ApbMonitor mon;
  UartDriver peer;
  UartMonitor tap;
  Scoreboard sb;
  function new(virtual apb_if bus, virtual uart_if line, virtual coverage_if cov);
    this.bus  = bus;
    this.line = line;
    this.cov  = cov;
  endfunction

  function void build(string name, int seed, int part);
    gen = new;
    sb = new(name, seed, part);
    drv = new(bus, gen.to_drv, gen.bus_ack);
    sb.actual = new(1);
    mon = new(bus, sb.actual);
    peer = new(line, gen.to_rx, gen.rx_ack);
    sb.tx_actual = new(1);
    tap = new(line, gen.to_tx, sb.tx_actual);
    sb.expected = gen.to_sb;
    sb.completed = gen.completed;
    sb.tx_expected = gen.tx_expected;
    sb.tx_ack = gen.tx_ack;
  endfunction

  task run();
    fork
      drv.run();
      mon.run();
      peer.run();
      tap.track();
      tap.run();
      sb.check_bus();
      sb.check_uart();
    join_none
  endtask

  function void wrap_up();
    sb.check(sb.compared, gen.issued, "APB transaction count");
    sb.check(peer.sent, gen.frames_sent, "RX transaction count");
    sb.check(sb.decoded, gen.frames_checked, "TX transaction count");
    sb.check(sb.actual.num() + sb.tx_actual.num() + gen.to_sb.num() + gen.tx_expected.num(), 0,
             "pending transactions");
    sb.check(cov.assertion_errors, 0, "protocol assertions");
    $display("TX_WINDOWS idle=%0d with_start=%0d", sb.quiet_windows, sb.decoded - sb.quiet_windows);
    $display("WRAP apb=%0d/%0d rx=%0d/%0d tx=%0d/%0d assertion_errors=%0d", sb.compared, gen.issued,
             peer.sent, gen.frames_sent, sb.decoded, gen.frames_checked, cov.assertion_errors);
    $display("RESULT %s %s checks=%0d errors=%0d", sb.errors ? "FAIL" : "PASS", sb.run_id,
             sb.checks, sb.errors);
  endfunction
endclass : Environment
