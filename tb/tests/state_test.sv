// Starter-compatible constrained random generation (specification 9.4).
// Draw every field before forking. Monitor scheduling never selects stimulus.
typedef enum int {
  WriteByte,
  StartTx,
  ChangeCfg,
  ChangeRate,
  SetMask,
  ReadReg,
  IllegalAccess,
  ToggleCts,
  Receive,
  Duplex,
  SoftReset,
  HardReset,
  Noise,
  InterruptFrame
} state_op_t;

class StateGenerator;
  state_op_t op;
  ApbTxn request, during;
  FrameTxn frame;
  int delay_cycles;
  bit abort_hard;

  static function ApbTxn command(bit wr, int addr, int data = 0, int lanes = 15);
    ApbTxn t = new;
    t.wr = wr;
    t.addr = addr;
    t.data = data;
    t.lanes = wr ? lanes : 0;
    return t;
  endfunction

  // Stay in a standard baud configuration after every accepted write. Partial
  // BAUD writes here either touch only RFU, are locked, or write a zero divisor.
  local function ApbTxn illegal();
    int addr = $urandom_range(4095, 29);
    int choice = $urandom_range(3);
    case (choice)
      0: return command($urandom_range(1), addr, $urandom, $urandom_range(15));
      1: return command(1, $urandom_range(1) ? STAT : RXD, $urandom, $urandom_range(15));
      2: return command(1, BAUD, $urandom & 'hfffff000, $urandom_range(15) | 3);
      default:
      return command($urandom_range(1), $urandom_range(6) * 4 + 1, $urandom, $urandom_range(15));
    endcase
  endfunction

  local function ApbTxn active_access(UartStateModel m);
    int lanes = $urandom_range(15);
    int choice = $urandom_range(7);
    case (choice)
      0: return command(1, CFG, $urandom, lanes);
      1: return command(1, BAUD, $urandom, lanes);
      2: return command(1, TXD, $urandom, lanes);
      3: return command(0, RXD);
      4: return command(0, TXD);
      5: return illegal();
      6: if (m.ier != IrqTxDone) return command(1, IER, $urandom, lanes);
      default: return command(0, STAT);
    endcase
    return command(0, IER);
  endfunction

  local function state_op_t choose(UartStateModel m);
    int roll = $urandom_range(99);
    // Give queued bytes time to encounter writes, errors, RX, or a reset.
    if (m.phase == UartStateModel::WaitCts && $urandom_range(4) == 0) return ToggleCts;
    if (m.rx_done && $urandom_range(9) == 0) return ReadReg;
    if (roll < 12) return WriteByte;
    if (roll < 22) return StartTx;
    if (roll < 34) return ChangeCfg;
    if (roll < 40) return ChangeRate;
    if (roll < 48) return SetMask;
    if (roll < 58) return ReadReg;
    if (roll < 65) return IllegalAccess;
    if (roll < 72) return ToggleCts;
    if (roll < 84) return Receive;
    if (roll < 91) return Duplex;
    if (roll < 94) return SoftReset;
    if (roll < 96) return HardReset;
    if (roll < 99) return Noise;
    return InterruptFrame;
  endfunction

  function void make(UartStateModel m);
    int lanes = $urandom_range(15);
    int data = $urandom;
    int addr = 4 * $urandom_range(6);
    int f = m.format_index();
    int b = m.baud_index();
    op = choose(m);
    delay_cycles = $urandom_range(6);
    abort_hard = $urandom_range(1);
    request = null;
    case (op)
      WriteByte: request = command(1, TXD, data, lanes);
      StartTx, Duplex: request = command(1, CTRL, 1, op == Duplex ? 1 : lanes);
      ChangeCfg: begin
        data[5] = $urandom_range(7) == 0;
        data[6] = $urandom_range(7) == 0;
        request = command(1, CFG, data, lanes | 1);
      end
      ChangeRate: request = command(1, BAUD, BaudCodes[$urandom_range(6)], lanes | 3);
      SetMask: request = command(1, IER, data, lanes | 1);
      ReadReg: begin
        if (m.rx_done && $urandom_range(1)) addr = RXD;
        request = command(0, addr, data);
      end
      IllegalAccess: request = illegal();
      SoftReset: request = command(1, CTRL, 'h100 | data[0], lanes | 2);
      default: ;
    endcase
    during = active_access(m);
    frame = new;
    frame.format_idx = f;
    frame.baud_idx = b;
    frame.rx_data = $urandom_range(255);
    frame.skew_pct = int'($urandom_range(4)) - 2;
    frame.bad_parity = f >= 8 && $urandom_range(3) == 0;
    if ($urandom_range(3) == 0) frame.bad_stop = $urandom_range(1 + (f / 4) % 2, 1);
    if (!frame.valid() || m.rx_busy || m.phase == UartStateModel::Shifting)
      $fatal(1, "Invalid state or frame at sequence boundary");
    if (request != null && !request.wr && request.lanes != 0) $fatal(1, "Nonzero PSTRB on read");
  endfunction
endclass : StateGenerator

class StateTest extends TestBase;
  UartStateModel model;
  StateGenerator gen;
  int steps = 512;
  int index;
  // Order matches history points H00..H23 in the test plan.
  typedef enum int {
    TxRead,
    PartialByte,
    Queued,
    Released,
    DisabledTx,
    DuplexFrame,
    DisabledRx,
    BadParity,
    BadStop,
    Overrun,
    ReadClear,
    PendingCfg,
    PendingIer,
    ErrE1,
    ErrE2,
    ErrE3,
    TxLock,
    RxLock,
    ErrE5,
    ResetWaiting,
    ResetFull,
    ReadDuringRx,
    MaskBusy,
    CancelFrame
  } history_id_t;
  bit [23:0] hits;

  function new(Environment e, string name, int s);
    super.new(e, name, s);
    model = new;
    gen   = new;
    void'($value$plusargs("STEPS=%d", steps));
    if (steps < 1 || steps > 1024) $fatal(1, "STEPS must be 1..1024");
  endfunction

  // The same pre-state supplies both the predicted bus response and the coverage
  // qualifiers. Only the requested transaction can alter the reference model.
  task access_bus(ApbTxn t);
    int err = model.predict(t);
    ApbTxn snapshot;
    logic [31:0] observed;
    bit waiting = model.phase == UartStateModel::WaitCts;
    bit reset = !err && t.wr && t.addr == CTRL && t.lanes[1] && t.data[8];
    bit pending = model.rx_done;
    if (err != 0) begin
      if (err == 4) begin
        if (model.phase != UartStateModel::Idle) hits[TxLock] = 1;
        if (model.rx_busy) hits[RxLock] = 1;
      end else begin
        case (err)
          1: hits[ErrE1] = 1;
          2: hits[ErrE2] = 1;
          3: hits[ErrE3] = 1;
          5: hits[ErrE5] = 1;
          default: $fatal(1, "Unexpected APB error code");
        endcase
      end
    end else if (t.wr) begin
      if (t.addr == TXD && t.lanes[0] && t.lanes != 15) hits[PartialByte] = 1;
      if (t.addr == CFG && t.lanes[0] && pending) hits[PendingCfg] = 1;
      if (t.addr == CTRL && !reset && t.lanes[0] && t.data[0]) begin
        if (model.cfg[5]) hits[DisabledTx] = 1;
        else if (!model.cts_allowed) hits[Queued] = 1;
      end
      if (t.addr == IER && t.lanes[0] && t.data[2:0] != model.ier) begin
        if (pending) hits[PendingIer] = 1;
        if (model.rx_busy || model.phase == UartStateModel::Shifting) hits[MaskBusy] = 1;
      end
      if (reset && waiting) hits[ResetWaiting] = 1;
    end else begin
      if (t.addr == TXD && model.tx_data != 0) hits[TxRead] = 1;
      if (t.addr == RXD && (model.status() & 'hc4)) hits[ReadClear] = 1;
      if (t.addr == RXD && model.rx_busy) hits[ReadDuringRx] = 1;
    end
    snapshot = new t;
    env.gen.issue(snapshot, observed);
    $display(
        "BUS step=%0d at=%0d wr=%0d addr=%03h data=%08h lanes=%h e=%0d want=%08h rx=%02h prdata=%s",
        index, $time - HalfClockNs, t.wr, t.addr, t.data, t.lanes, err, t.result, model.rx_data,
        t.wr ? "-" : $sformatf("%08h", observed));
    model.commit(t);
    if (reset) begin
      bus.wait_cycles(2);
      sb.check({line.tx, line.irq}, 2'b10, "soft reset outputs");
    end
  endtask

  task read_reg(int addr);
    access_bus(StateGenerator::command(0, addr));
  endtask

  task reset_hard();
    if (model.rx_done) hits[ResetFull] = 1;
    hard_reset_dut();
    model.reset(1);
  endtask

  task check_stable();
    bus.wait_cycles(3);
    sb.check(line.tx, 1, "TX idle or waiting");
    sb.check(line.rts_n, model.rts_n(), "RTS from reference");
    sb.check(line.irq, model.irq(), "IRQ from reference");
    read_reg(STAT);
    // Periodic readback intentionally leaves RXDATA untouched.
    if (index % 16 == 15) begin
      read_reg(CFG);
      read_reg(BAUD);
      read_reg(IER);
      read_reg(TXD);
      read_reg(CTRL);
    end
  endtask

  // Anchor only the observation window to the physical start. Its length and
  // the expected STAT come from the model, independent of IRQ or DUT readback.
  task check_last_stop(int width);
    time origin, midpoint;
    if (!env.tap.tx_edges.size()) return;
    origin   = env.tap.tx_edges[0];
    midpoint = origin + ReferenceModel::nbits(model.format_index()) * width - width / 2;
    UartMonitor::wait_until(midpoint - 2 * ClockNs);
    read_reg(STAT);
    $display("PROBE step=%0d start=%0d at=%0d", index, origin, $time - HalfClockNs);
  endtask

  task traffic(bit receive);
    bit transmit = model.phase == UartStateModel::Shifting;
    bit measure_irq = model.ier == IrqTxDone;
    int width = ReferenceModel::bit_ns(model.baud_index());
    FrameTxn tx = gen.frame.copy();
    tx.tx_data = model.active_byte;
    if (transmit && receive && !model.cfg[6]) hits[DuplexFrame] = 1;
    fork
      begin
        if (transmit) env.gen.observe(tx, measure_irq);
      end
      begin
        if (receive) env.gen.send(gen.frame);
      end
      begin
        // Two bit periods are safely inside all supported frames, including
        // clock-domain crossing delay and the fastest permitted peer.
        #(2 * width);
        if (receive) model.start_rx();
        read_reg(STAT);
        if (transmit || model.rx_busy) access_bus(gen.during);
        bus.wait_cycles(3);
        sb.check(line.rts_n, model.rts_n(), "RTS during traffic");
        sb.check(line.irq, model.irq(), "IRQ during traffic");
        read_reg(STAT);
        if (transmit && !receive) check_last_stop(width);
      end
    join
    if (receive) begin
      if (model.cfg[6]) hits[DisabledRx] = 1;
      else if (model.rx_done) hits[Overrun] = 1;
      else begin
        if (gen.frame.bad_parity) hits[BadParity] = 1;
        if (gen.frame.bad_stop) hits[BadStop] = 1;
      end
      model.finish_rx(gen.frame);
    end
    if (transmit) model.finish_tx();
  endtask

  task interrupt_frame();
    int width = ReferenceModel::bit_ns(model.baud_index());
    if (model.phase == UartStateModel::Idle) access_bus(StateGenerator::command(1, CTRL, 1, 1));
    line.drive_prefix(gen.frame, width, 2 * width);
    model.start_rx();
    read_reg(STAT);
    if (model.rx_busy || model.phase == UartStateModel::Shifting) hits[CancelFrame] = 1;
    if (gen.abort_hard) reset_hard();
    else access_bus(StateGenerator::command(1, CTRL, 'h101, 3));
  endtask

  task step();
    bit receive = gen.op inside {Receive, Duplex};
    bit shifted;
    hits = 0;
    sb.scenario = $sformatf(
        "state step=%0d op=%s f=%0d baud=%0d",
        index,
        gen.op.name(),
        model.format_index(),
        BaudRates[model.baud_index()]
    );
    $display("STEP seed=%0d %s delay=%0d rx=%02h skew=%0d parity=%0d stop=%0d hard=%0d", seed,
             sb.scenario, gen.delay_cycles, gen.frame.rx_data, int'(gen.frame.skew_pct),
             gen.frame.bad_parity, gen.frame.bad_stop, gen.abort_hard);
    env.tap.arm();
    bus.wait_cycles(gen.delay_cycles);
    case (gen.op)
      HardReset: reset_hard();
      ToggleCts: begin
        if (model.phase == UartStateModel::WaitCts) hits[Released] = 1;
        model.set_cts(!model.cts_allowed);
        line.allow_tx(model.cts_allowed);
      end
      Noise: begin
        int width = ReferenceModel::bit_ns(model.baud_index());
        line.low_pulse(width / 4);
        // Let the start validation window expire before the next operation.
        #(width);
      end
      InterruptFrame: interrupt_frame();
      Receive: ;
      default: access_bus(gen.request);
    endcase
    shifted = model.phase == UartStateModel::Shifting;
    if (shifted || receive) traffic(receive);
    check_stable();
    if (!shifted && gen.op != InterruptFrame)
      sb.check(env.tap.tx_edges.size(), 0, "unexpected TX transitions");
    for (int i = 0; i < 24; i++) if (hits[i]) cov.record_cov(i);
    $display("STATE step=%0d cfg=%02h baud=%04h ier=%h tx=%02h rx=%02h stat=%02h cts=%b hit=%06h",
             index, model.cfg, model.baud, model.ier, model.tx_data, model.rx_data, model.status(),
             model.cts_allowed, hits);
  endtask

  virtual task execute();
    for (index = 0; index < steps; index++) begin
      gen.make(model);
      step();
    end
  endtask
endclass : StateTest
