package Usb2CdcTb;

import Clocks::*;
import StmtFSM::*;
import ConfigReg::*;
import RegIf::*;
import Usb2::*;
import Usb2Cdc::*;

(* synthesize *)
module mkUsb2CdcTb(Empty);
  Clock sysClk <- exposeCurrentClock;
  Reset sysRst <- exposeCurrentReset;

  // Asynchronous PHY clocks: 48 MHz FS (period 21 ticks) and 60 MHz ULPI (period 17 ticks)
  // vs 50 MHz system clock (default 20 ticks).
  Clock phy48Clk <- mkAbsoluteClock(3, 21);
  Reset phy48Rst <- mkAsyncResetFromCR(2, phy48Clk);

  Clock phy60Clk <- mkAbsoluteClock(5, 17);
  Reset phy60Rst <- mkAsyncResetFromCR(2, phy60Clk);

  Usb2CdcIfc#(8, 32, 4, 16) fsDut <- mkUsb2Cdc(
    Usb2Cfg { mode: "device", phy: "fs", sof: False, stream: False, hostBridge: False, usb3: False, xhci: False },
    phy48Clk, phy48Rst
  );
  Usb2CdcIfc#(8, 32, 4, 16) ulpiDut <- mkUsb2Cdc(
    Usb2Cfg { mode: "device", phy: "ulpi", sof: False, stream: False, hostBridge: False, usb3: False, xhci: False },
    phy60Clk, phy60Rst
  );

  Reg#(Bool)     bad <- mkConfigReg(False);
  Reg#(Bool)     seenFsOe   <- mkReg(False, clocked_by phy48Clk, reset_by phy48Rst);
  Reg#(Bool)     seenUlpiStp <- mkReg(False, clocked_by phy60Clk, reset_by phy60Rst);
  SyncBitIfc#(Bit#(1)) fsOeSync    <- mkSyncBitToCC(phy48Clk, phy48Rst);
  SyncBitIfc#(Bit#(1)) ulpiStpSync <- mkSyncBitToCC(phy60Clk, phy60Rst);

  rule feed_fs_phy;
    // Drive K-state (dp=0, dm=1 -> line_state=2'b10) across phy48Clk -> sysClk
    fsDut.phy.fs_in(0, 1);
    fsDut.phy.ulpi_in(8'h00, False, True);
    if (fsDut.phy.oe) seenFsOe <= True;
    fsOeSync.send(pack(seenFsOe));
  endrule

  rule feed_ulpi_phy;
    ulpiDut.phy.fs_in(1, 0);
    ulpiDut.phy.ulpi_in(8'h03, False, True);
    if (ulpiDut.phy.ulpi_stp) seenUlpiStp <= True;
    ulpiStpSync.send(pack(seenUlpiStp));
  endrule

  Stmt test = seq
    delay(16);
    // Verify PHY -> SYS CDC propagation of line_state (FS K=2'b10, ULPI=2'b11)
    action
      let fsSt <- fsDut.regs.access(RegReq { addr: 8'h0C, write: False, wdata: 0, wstrb: 0 });
      let ulSt <- ulpiDut.regs.access(RegReq { addr: 8'h0C, write: False, wdata: 0, wstrb: 0 });
      if (fsSt.rdata[5:4] != 2'b10 || ulSt.rdata[5:4] != 2'b11) begin
        $display("FAIL PHY->SYS CDC line_state fs=%b ulpi=%b", fsSt.rdata[5:4], ulSt.rdata[5:4]);
        bad <= True;
      end
    endaction
    // Enable both FS (48 MHz CDC) and ULPI (60 MHz CDC) controllers
    action
      let _r1 <- fsDut.regs.access(RegReq { addr: 8'h04, write: True, wdata: 32'h00000005, wstrb: '1 });
      let _r2 <- ulpiDut.regs.access(RegReq { addr: 8'h04, write: True, wdata: 32'h00000005, wstrb: '1 });
      let _r3 <- fsDut.regs.access(RegReq { addr: 8'h10, write: True, wdata: 32'h00000002, wstrb: '1 });
      let _r4 <- ulpiDut.regs.access(RegReq { addr: 8'h10, write: True, wdata: 32'h00000002, wstrb: '1 });
    endaction
    // Push 2-byte DATA0 packet and trigger TX on both
    action
      let _r5 <- fsDut.regs.access(RegReq { addr: 8'h24, write: True, wdata: 32'h000003A5, wstrb: '1 });
      let _r6 <- ulpiDut.regs.access(RegReq { addr: 8'h24, write: True, wdata: 32'h0000035A, wstrb: '1 });
    endaction
    action
      let _r7 <- fsDut.regs.access(RegReq { addr: 8'h24, write: True, wdata: 32'h000013C3, wstrb: '1 });
      let _r8 <- ulpiDut.regs.access(RegReq { addr: 8'h24, write: True, wdata: 32'h0000133C, wstrb: '1 });
    endaction
    action
      let _r9 <- fsDut.regs.access(RegReq { addr: 8'h04, write: True, wdata: 32'h00000015, wstrb: '1 });
      let _r10 <- ulpiDut.regs.access(RegReq { addr: 8'h04, write: True, wdata: 32'h00000015, wstrb: '1 });
    endaction
    await(fsDut.irq && ulpiDut.irq);
    delay(16);
    action
      Bool failNow = bad;
      if (fsOeSync.read == 0) begin
        $display("FAIL USB2 48MHz FS CDC did not observe oe in phy48Clk domain");
        failNow = True;
      end
      if (ulpiStpSync.read == 0) begin
        $display("FAIL USB2 60MHz ULPI CDC did not observe ulpi_stp in phy60Clk domain");
        failNow = True;
      end
      if (failNow) $display("USB2_CDC_FAIL");
      else $display("PASS usb2_cdc: 50MHz sys <-> 48MHz FS & 60MHz ULPI async CDC passed");
      $finish(failNow ? 1 : 0);
    endaction
  endseq;

  FSM fsm <- mkFSM(test);
  Reg#(Bool) go <- mkReg(False);
  Reg#(UInt#(16)) cyc <- mkReg(0);
  rule start (!go); go <= True; fsm.start; endrule
  rule wdt;
    cyc <= cyc + 1;
    if (cyc > 20000) begin $display("TIMEOUT"); $finish(1); end
  endrule
endmodule

endpackage
