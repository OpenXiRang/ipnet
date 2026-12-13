package Usb2Tb;

import Usb2Cfg::*;
import StmtFSM::*;
import ConfigReg::*;
import Vector::*;
import RegIf::*;
import Usb2Proto::*;
import Usb2::*;

(* synthesize *)
module mkUsb2Tb(Empty);
  Usb2Ifc#(8, 32, ENDPOINTS, FIFO_DEPTH) dut <- mkUsb2(Usb2Cfg {
    mode: cfgMode,
    phy: cfgPhy,
    sof: cfgSof,
    stream: cfgStream,
    hostBridge: cfgHostBridge
  });

  Reg#(Bit#(32)) rdV <- mkConfigReg(0);
  Reg#(Bool)     bad <- mkConfigReg(False);
  Reg#(Bool)     seenTxOe <- mkConfigReg(False);

  rule feed_phy;
    dut.pins.fs_in(1, 0);
    dut.pins.ulpi_in(8'h00, False, True);
    dut.mgr.ready(True);
    dut.mgr.resp(dut.mgr.valid, RegRsp { rdata: 32'hCAFE_BEEF, err: False });
    if (dut.pins.oe || dut.pins.ulpi_stp) seenTxOe <= True;
  endrule

  function Stmt regWr(Bit#(8) a, Bit#(32) d) = seq
    action
      let r <- dut.regs.access(RegReq { addr: a, write: True, wdata: d, wstrb: '1 });
      if (r.err) begin
        $display("FAIL Usb2Tb write err at %02h", a);
        bad <= True;
      end
    endaction
  endseq;

  function Stmt regRd(Bit#(8) a) = seq
    action
      let r <- dut.regs.access(RegReq { addr: a, write: False, wdata: 0, wstrb: 0 });
      rdV <= r.rdata;
      if (r.err) begin
        $display("FAIL Usb2Tb read err at %02h", a);
        bad <= True;
      end
    endaction
  endseq;

  Stmt test = seq
    // 1. 验证 BH 协议原语：CRC5 / CRC16 / PID / NRZI / 位填充
    action
      if (crc5Token(11'h000) != 5'h02) begin
        $display("FAIL crc5(0)=%02h want 02", crc5Token(11'h000));
        bad <= True;
      end
      if (crc5Token(11'h2A3) != 5'h07) begin
        $display("FAIL crc5(2A3)=%02h want 07", crc5Token(11'h2A3));
        bad <= True;
      end
      Bit#(16) c16 = 16'hFFFF;
      c16 = crc16Byte(c16, 8'h80);
      c16 = crc16Byte(c16, 8'h06);
      c16 = crc16Byte(c16, 8'h00);
      c16 = crc16Byte(c16, 8'h01);
      c16 = crc16Byte(c16, 8'h00);
      c16 = crc16Byte(c16, 8'h00);
      c16 = crc16Byte(c16, 8'h40);
      c16 = crc16Byte(c16, 8'h00);
      if (crc16Finalize(c16) != 16'h94DD) begin
        $display("FAIL crc16(GET_DESC)=%04h want 94dd", crc16Finalize(c16));
        bad <= True;
      end
      if (!pidValid(pidMake(4'b0011)) || pidValid(8'hFF) || pidKind(4'b0011) != 2'b11) begin
        $display("FAIL PID check");
        bad <= True;
      end
      Bit#(1) enc0 = nrziEncodeBit(1'b1, 1'b0);
      Bit#(1) dec0 = nrziDecodeBit(1'b1, enc0);
      if (dec0 != 1'b0) begin
        $display("FAIL NRZI round-trip");
        bad <= True;
      end
      match {.ones5, .st5} = bitStuffNext(3'd5, 1'b1);
      if (!st5 || ones5 != 3'd0) begin
        $display("FAIL bit-stuff trigger at 6th 1");
        bad <= True;
      end
    endaction

    // 2. 验证 ID 与控制寄存器
    regRd(8'h00);
    action
      if (rdV != 32'h55534232) begin
        $display("FAIL Usb2 ID=%08h want 55534232", rdV);
        bad <= True;
      end
    endaction
    regRd(8'hF4);
    action if (rdV != 32'h0600_0030) begin $display("FAIL arch_id=%08h", rdV); bad <= True; end endaction
    regRd(8'hFC);
    action if (rdV != 32'h0003_0000) begin $display("FAIL version=%08h", rdV); bad <= True; end endaction

    // 使能控制器、拉高 pullup、开启 tx_done 中断
    regWr(8'h04, 32'h00000005);
    regWr(8'h08, 32'h00000085);
    regWr(8'h10, 32'h00000002);

    // 3. 压入 DATA0 字节并触发发送
    regWr(8'h24, 32'h000003A5);
    regWr(8'h24, 32'h0000135A);
    regWr(8'h04, 32'h00000015);  // en | pullup | tx_start

    // 等待 tx_done 中断拉高
    await(dut.irq);
    regRd(8'h14);
    action
      if ((rdV & 32'h02) == 0) begin
        $display("FAIL tx_done not set in INT_STAT: %08h", rdV);
        bad <= True;
      end
    endaction

    // 写 1 清中断，验证 irq 释放
    regWr(8'h14, 32'h00000002);
    delay(2);
    action
      if (dut.irq) begin
        $display("FAIL irq did not clear after W1C");
        bad <= True;
      end
    endaction

    // irq_set 注入测试
    regWr(8'hF0, 32'h00000002);
    delay(2);
    action if (!dut.irq) begin $display("FAIL irq_set did not raise irq"); bad <= True; end endaction
    regWr(8'h14, 32'h00000002);
    delay(2);
    action
      if (!seenTxOe) begin
        $display("FAIL PHY tx output never asserted");
        bad <= True;
      end
    endaction
    action
      if (bad) $display("FAILED");
      else $display("PASS usb2: BH CRC5/CRC16/PID/NRZI/bitstuff and BSV TX/IRQ/regmap passed");
      $finish(bad ? 1 : 0);
    endaction
  endseq;

  FSM fsm <- mkFSM(test);
  Reg#(Bool) go <- mkReg(False);
  Reg#(UInt#(16)) cyc <- mkReg(0);
  rule start (!go); go <= True; fsm.start; endrule
  rule wdt;
    cyc <= cyc + 1;
    if (cyc > 10000) begin $display("TIMEOUT"); $finish(1); end
  endrule
endmodule

endpackage
