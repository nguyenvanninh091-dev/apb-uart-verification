`timescale 1ns / 1ps
interface uart_if;
  logic rx = 1, cts_n = 0;
  wire tx, rts_n, irq;

  function automatic void allow_tx(bit enable);
    cts_n = !enable;
  endfunction

  function automatic void set_rx(bit level);
    rx = level;
  endfunction

  task automatic low_pulse(time duration_ns);
    rx = 0;
    #(duration_ns);
    rx = 1;
  endtask

  // Assemble the peer waveform separately from the TX checker's symbol_at().
  task automatic drive_frame(FrameTxn t, real period_ns = 0.0);
    int n, stops;
    bit parity;
    n = 5 + t.format_idx % 4;
    stops = 1 + (t.format_idx / 4) % 2;
    if (period_ns == 0.0) period_ns = 1.0e9 / (BaudRates[t.baud_idx] * (1.0 + t.skew_pct / 100.0));
    parity = (t.format_idx < 16);
    rx = 0;
    #(period_ns);
    for (int i = 0; i < n; i++) begin
      rx = t.rx_data[i];
      parity ^= t.rx_data[i];
      #(period_ns);
    end
    if (t.format_idx >= 8) begin
      rx = parity ^ t.bad_parity;
      #(period_ns);
    end
    for (int s = 1; s <= stops; s++) begin
      rx = !t.both_stops_low && s != t.bad_stop;
      #(period_ns);
    end
    rx = 1;
    if (t.gap) #(period_ns);
  endtask

  // Reset sweeps start at the TX edge and interrupt a clock-aligned RX frame.
  task automatic drive_prefix(FrameTxn t, int width_ns, int duration_ns);
    fork
      begin
        fork
          drive_frame(t, width_ns);
          #(duration_ns);
        join_any
        disable fork;
        rx = 1;
      end
    join
  endtask

  modport scenario(input tx, rts_n, irq, import allow_tx, set_rx, low_pulse, drive_prefix);
  modport driver(import drive_frame);
  modport monitor(input tx, rts_n, irq);
endinterface

class UartDriver;
  virtual uart_if.driver vif;
  mailbox #(FrameTxn) requests;
  mailbox #(bit) ack;
  int sent;
  function new(virtual uart_if.driver v, mailbox#(FrameTxn) mb, mailbox#(bit) done);
    vif = v;
    requests = mb;
    ack = done;
  endfunction

  task run();
    FrameTxn t;
    forever begin
      requests.get(t);
      vif.drive_frame(t);
      sent++;
      ack.put(1);
    end
  endtask
endclass : UartDriver

class UartMonitor;
  virtual uart_if.monitor vif;
  mailbox #(FrameTxn) requests;
  mailbox #(TxObservation) actual;
  time tx_edges[$], irq_rise, full_at;
  function new(virtual uart_if.monitor v, mailbox#(FrameTxn) req, mailbox#(TxObservation) outbox);
    vif = v;
    requests = req;
    actual = outbox;
  endfunction

  function void arm();
    tx_edges.delete();
    irq_rise = 0;
  endfunction

  task track();
    fork
      forever begin
        @(vif.tx);
        tx_edges.push_back($time);
      end
      forever begin
        @(posedge vif.irq);
        irq_rise = $time;
      end
      forever begin
        @(posedge vif.rts_n);
        full_at = $time;
      end
    join
  endtask

  task await_start(int timeout_ns);
    if (!tx_edges.size()) begin
      fork
        begin
          fork
            begin
              @(negedge vif.tx);
              #1;
            end
            #(timeout_ns);
          join_any
          disable fork;
        end
      join
    end
  endtask

  task capture(FrameTxn t);
    TxObservation a = new;
    int width = ReferenceModel::bit_ns(t.baud_idx);
    int count = ReferenceModel::nbits(t.format_idx);
    time target;
    await_start(t.expect_idle ? width * count : 2 * width);
    if (!tx_edges.size()) begin
      a.missing = 1;
      a.idle = vif.tx;
    end else begin
      a.start_at = tx_edges[0];
      for (int k = 0; k < count; k++) begin
        target = a.start_at + width * k + width / 2 + 1;
        wait_until(target);
        a.symbols[k] = vif.tx;
        if (k == 0) a.irq_start = vif.irq;
      end
      target = a.start_at + width * count + TxDoneSlackNs + 1;
      wait_until(target);
      a.edges = tx_edges;
      a.idle = vif.tx;
      a.irq_end = vif.irq;
      a.irq_at = irq_rise;
    end
    actual.put(a);
  endtask

  static task wait_until(time target);
    if (target > $time) #(target - $time);
  endtask

  task run();
    FrameTxn t;
    forever begin
      requests.get(t);
      capture(t);
    end
  endtask
endclass : UartMonitor
