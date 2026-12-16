package Usb2Cdc;

import Clocks::*;
import RegIf::*;
import Usb2::*;

interface Usb2PhyPins;
  (* always_ready, result = "dp_o" *)      method Bit#(1) dp_out;
  (* always_ready, result = "dm_o" *)      method Bit#(1) dm_out;
  (* always_ready, result = "oe" *)        method Bool    oe;
  (* always_ready, result = "dp_pullup" *) method Bool    dp_pullup;
  (* always_ready, always_enabled, prefix = "" *)
  method Action fs_in((* port = "dp_i" *) Bit#(1) dp,
                      (* port = "dm_i" *) Bit#(1) dm);
  (* always_ready, result = "ulpi_data_o" *) method Bit#(8) ulpi_data_out;
  (* always_ready, result = "ulpi_stp" *)    method Bool    ulpi_stp;
  (* always_ready, always_enabled, prefix = "" *)
  method Action ulpi_in((* port = "ulpi_data_i" *) Bit#(8) data,
                        (* port = "ulpi_dir" *)    Bool    dir,
                        (* port = "ulpi_nxt" *)    Bool    nxt);
endinterface

interface Usb2CdcIfc#(numeric type aw, numeric type dw,
                      numeric type endpoints, numeric type fifoDepth);
  interface RegIf#(aw, dw)      regs;
  interface Usb2PhyPins         phy;
  interface RegManager#(32, 32) mgr;
  (* always_ready *) method Bool irq;
endinterface

// Dual-clock CDC wrapper bridging system clock (e.g. 50 MHz) to USB PHY clock
// (48 MHz Full-Speed or 60 MHz ULPI).
module mkUsb2Cdc#(Usb2Cfg cfg, Clock phyClk, Reset phyRst)
                (Usb2CdcIfc#(aw, dw, endpoints, fifoDepth))
    provisos (
      Mul#(TDiv#(dw, 8), 8, dw),
      Add#(_a, 8, aw),
      Add#(_w0, 1, dw), Add#(_w1, 11, dw), Add#(_w2, 2, dw),
      Add#(_w3, 32, dw), Add#(_w4, 4, dw), Add#(_w5, 6, dw),
      Add#(_w6, 7, dw), Add#(_w7, 8, dw), Add#(_w8, 5, dw),
      Add#(_ep, 1, endpoints),
      Add#(_fd, 1, fifoDepth)
    );
  Usb2Ifc#(aw, dw, endpoints, fifoDepth) core <- mkUsb2(cfg);

  // SYS -> PHY synchronizer FIFO: {dp_out, dm_out, oe, dp_pullup, ulpi_data_out[7:0], ulpi_stp} = 13 bits
  SyncFIFOIfc#(Bit#(13)) txSync <- mkSyncFIFOFromCC(4, phyClk);
  // PHY -> SYS synchronizer FIFO: {fs_dp, fs_dm, ulpi_data[7:0], ulpi_dir, ulpi_nxt} = 12 bits
  SyncFIFOIfc#(Bit#(12)) rxSync <- mkSyncFIFOToCC(4, phyClk, phyRst);

  Reg#(Bit#(13))  phyTxHold <- mkReg(13'b10000_00000000, clocked_by phyClk, reset_by phyRst);
  Wire#(Bit#(2))  phyFsW    <- mkDWire(2'b10, clocked_by phyClk, reset_by phyRst);
  Wire#(Bit#(10)) phyUlpiW  <- mkDWire(0, clocked_by phyClk, reset_by phyRst);
  Reg#(Bit#(12))  sysRxHold <- mkReg(12'b10_00000000_00);

  rule sys_push_tx (txSync.notFull);
    Bit#(13) pkt = {
      core.pins.dp_out,
      core.pins.dm_out,
      pack(core.pins.oe),
      pack(core.pins.dp_pullup),
      core.pins.ulpi_data_out,
      pack(core.pins.ulpi_stp)
    };
    txSync.enq(pkt);
  endrule

  rule phy_pop_tx (txSync.notEmpty);
    phyTxHold <= txSync.first;
    txSync.deq;
  endrule

  rule phy_push_rx (rxSync.notFull);
    rxSync.enq({phyFsW, phyUlpiW});
  endrule

  rule sys_pop_rx (rxSync.notEmpty);
    sysRxHold <= rxSync.first;
    rxSync.deq;
  endrule

  rule sys_drive_core;
    core.pins.fs_in(sysRxHold[11], sysRxHold[10]);
    core.pins.ulpi_in(sysRxHold[9:2], unpack(sysRxHold[1]), unpack(sysRxHold[0]));
  endrule

  interface regs = core.regs;
  interface mgr  = core.mgr;
  method Bool irq = core.irq;

  interface Usb2PhyPins phy;
    method Bit#(1) dp_out        = phyTxHold[12];
    method Bit#(1) dm_out        = phyTxHold[11];
    method Bool    oe            = unpack(phyTxHold[10]);
    method Bool    dp_pullup     = unpack(phyTxHold[9]);
    method Bit#(8) ulpi_data_out = phyTxHold[8:1];
    method Bool    ulpi_stp      = unpack(phyTxHold[0]);
    method Action fs_in(Bit#(1) dp, Bit#(1) dm);
      phyFsW <= {dp, dm};
    endmethod
    method Action ulpi_in(Bit#(8) data, Bool dir, Bool nxt);
      phyUlpiW <= {data, pack(dir), pack(nxt)};
    endmethod
  endinterface
endmodule

endpackage
