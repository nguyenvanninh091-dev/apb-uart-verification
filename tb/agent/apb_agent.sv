`timescale 1ns / 1ps
interface apb_if (
    input logic pclk
);
  logic presetn = 1, psel = 0, penable = 0, pwrite = 0;
  logic [11:0] paddr = 0;
  logic [31:0] pwdata = 0;
  logic [ 3:0] pstrb = 0;
  wire pready, pslverr;
  wire [31:0] prdata;

  clocking drv_cb @(negedge pclk);
    default input #1step output #0;
    output psel, penable, paddr, pwrite, pwdata, pstrb;
  endclocking
  clocking mon_cb @(posedge pclk);
    default input #1step;
    input presetn, psel, penable, paddr, pwrite, pwdata, pstrb, prdata, pready, pslverr;
  endclocking

  task automatic wait_cycles(int count = 1);
    repeat (count) @(negedge pclk);
  endtask

  // Only a selected transfer can reuse the previous transfer's final falling edge.
  task automatic drive(ApbTxn t, bit selected = 1);
    if (!selected || pclk !== 0 || $time % ClockNs != 0 || $realtime != $time) @(drv_cb);
    drv_cb.psel   <= selected;
    drv_cb.paddr  <= t.addr;
    drv_cb.pwrite <= t.wr;
    drv_cb.pstrb  <= t.lanes;
    drv_cb.pwdata <= t.data;
    #1ps;  // Do not reuse the current negedge if the request arrived in Active.
    @(drv_cb);
    drv_cb.penable <= 1;
    @(drv_cb);
    drv_cb.penable <= 0;
    drv_cb.psel <= 0;
    drv_cb.pwrite <= 0;
    drv_cb.pstrb <= 0;
  endtask

  // Only sampled pins feed the monitor. The driver request is never consulted.
  task automatic capture(output ApbTxn t);
    do begin
      @(posedge penable);
      @(mon_cb);
    end while ({mon_cb.presetn, mon_cb.psel, mon_cb.penable} !== 3'b111);
    t = new;
    t.wr = mon_cb.pwrite;
    t.addr = mon_cb.paddr;
    t.lanes = mon_cb.pstrb;
    t.data = mon_cb.pwdata;
    t.err = mon_cb.pslverr;
    t.result = mon_cb.prdata;
    t.sampled = $time;
  endtask

  task automatic sample_access(output logic [2:0] status);
    @(posedge penable);
    @(mon_cb);
    status = {mon_cb.psel, mon_cb.penable, mon_cb.pslverr};
  endtask

  modport scenario(
      input pclk, penable, pready, pslverr,
      output presetn,
      import wait_cycles, drive, sample_access
  );
  modport driver(import drive);
  modport monitor(import capture);
endinterface

class ApbDriver;
  virtual apb_if.driver vif;
  mailbox #(ApbTxn) requests;
  mailbox #(bit) ack;
  function new(virtual apb_if.driver v, mailbox#(ApbTxn) req, mailbox#(bit) done);
    vif = v;
    requests = req;
    ack = done;
  endfunction

  task run();
    ApbTxn t;
    forever begin
      requests.get(t);
      vif.drive(t);
      ack.put(1);
    end
  endtask
endclass : ApbDriver

class ApbMonitor;
  virtual apb_if.monitor vif;
  mailbox #(ApbTxn) actual;
  function new(virtual apb_if.monitor v, mailbox#(ApbTxn) mb);
    vif = v;
    actual = mb;
  endfunction

  task run();
    ApbTxn t;
    forever begin
      vif.capture(t);
      actual.put(t);
    end
  endtask
endclass : ApbMonitor
