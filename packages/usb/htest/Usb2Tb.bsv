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
    hostBridge: cfgHostBridge,
    usb3: cfgUsb3,
    xhci: cfgXhci
  });

  // Simulated 64-word DMA RAM backing xHCI 16-byte Command Ring (0x1000..) & Event Ring (0x2000..)
  Vector#(64, Reg#(Bit#(32))) dmaMem <- replicateM(mkConfigReg(0));
  Reg#(Bool)     dmaRspV <- mkConfigReg(False);
  Reg#(Bit#(32)) dmaRspD <- mkConfigReg(0);
  Reg#(Bit#(32)) rdV     <- mkConfigReg(0);
  Reg#(Bool)     bad     <- mkConfigReg(False);
  Reg#(Bool)     seenTxOe <- mkConfigReg(False);

  rule feed_phy;
    dut.pins.fs_in(1, 0);
    dut.pins.ulpi_in(8'h00, False, True);
    dut.mgr.ready(True);
    dut.mgr.resp(dut.mgr.valid, RegRsp { rdata: 32'hCAFE_BEEF, err: False });
    dut.pipe.phy(dut.pipe.tx_data, dut.pipe.tx_datak, 1'b1, 1'b0, 1'b1);
    if (dut.pins.oe || dut.pins.ulpi_stp) seenTxOe <= True;
  endrule

  rule dma_slave;
    dut.dma.ready(True);
    Bool isHit = False;
    Bit#(32) rval = 0;
    if (dut.dma.valid) begin
      let r = dut.dma.req;
      Bit#(6) idx = 0;
      if (r.addr >= 32'h1000 && r.addr < 32'h1080) begin
        idx = truncate((r.addr - 32'h1000) >> 2);
        isHit = True;
      end else if (r.addr >= 32'h2000 && r.addr < 32'h2080) begin
        idx = truncate(((r.addr - 32'h2000) >> 2) + 32);
        isHit = True;
      end
      if (isHit) begin
        if (r.write) dmaMem[idx] <= r.wdata;
        else rval = dmaMem[idx];
      end
      dmaRspV <= True;
      dmaRspD <= rval;
    end else begin
      dmaRspV <= False;
    end
    dut.dma.resp(dmaRspV, RegRsp { rdata: dmaRspD, err: False });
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
    // 1. Verify BH protocol primitives: CRC5 / CRC16 / PID / NRZI / bit-stuff
    action
      if (crc5Token(11'h000) != 5'h02) begin $display("FAIL crc5(0)"); bad <= True; end
      if (crc5Token(11'h2A3) != 5'h07) begin $display("FAIL crc5(2A3)"); bad <= True; end
      Bit#(16) c16 = 16'hFFFF;
      c16 = crc16Byte(c16, 8'h80); c16 = crc16Byte(c16, 8'h06);
      c16 = crc16Byte(c16, 8'h00); c16 = crc16Byte(c16, 8'h01);
      c16 = crc16Byte(c16, 8'h00); c16 = crc16Byte(c16, 8'h00);
      c16 = crc16Byte(c16, 8'h40); c16 = crc16Byte(c16, 8'h00);
      if (crc16Finalize(c16) != 16'h94DD) begin $display("FAIL crc16"); bad <= True; end
      if (!pidValid(pidMake(4'b0011)) || pidValid(8'hFF) || pidKind(4'b0011) != 2'b11) begin
        $display("FAIL PID check"); bad <= True;
      end
      if (nrziDecodeBit(1'b1, nrziEncodeBit(1'b1, 1'b0)) != 1'b0) begin
        $display("FAIL NRZI round-trip"); bad <= True;
      end
      match {.ones5, .st5} = bitStuffNext(3'd5, 1'b1);
      if (!st5 || ones5 != 3'd0) begin $display("FAIL bit-stuff"); bad <= True; end
    endaction

    // 2. Verify ID, arch_id, version
    regRd(8'h00);
    action if (rdV != 32'h55534232) begin $display("FAIL Usb2 ID=%08h", rdV); bad <= True; end endaction
    regRd(8'hF4);
    action if (rdV != 32'h0600_0030) begin $display("FAIL arch_id=%08h", rdV); bad <= True; end endaction
    regRd(8'hFC);
    action if (rdV != (cfgXhci ? 32'h0004_0000 : 32'h0003_0000)) begin $display("FAIL version=%08h", rdV); bad <= True; end endaction

    // 3. USB 2.0 TX + IRQ + W1C + irq_set
    regWr(8'h04, 32'h00000005);
    regWr(8'h08, 32'h00000085);
    regWr(8'h10, 32'h00000002);
    regWr(8'h24, 32'h000003A5);
    regWr(8'h24, 32'h0000135A);
    regWr(8'h04, 32'h00000015);
    await(dut.irq);
    regRd(8'h14);
    action if ((rdV & 32'h02) == 0) begin $display("FAIL tx_done INT_STAT=%08h", rdV); bad <= True; end endaction
    regWr(8'h14, 32'h00000002);
    delay(2);
    action if (dut.irq) begin $display("FAIL irq did not clear"); bad <= True; end endaction
    regWr(8'hF0, 32'h00000002);
    delay(2);
    action if (!dut.irq) begin $display("FAIL irq_set"); bad <= True; end endaction
    regWr(8'h14, 32'h00000002);
    delay(2);
    action if (!seenTxOe) begin $display("FAIL PHY tx output never asserted"); bad <= True; end endaction

    // 4. Optional USB 3.x SuperSpeed PIPE LTSSM + Scrambler + CRC-16 loopback
    if (cfgUsb3) seq
      regWr(8'h30, 32'h0000_000B); // en | scr_en | lpbk
      delay(6);
      regWr(8'h38, 32'hA1B2_C3D4);
      regWr(8'h3C, 32'hDEAD_BEEF);
      regWr(8'h30, 32'h0000_001B); // + tx_send
      delay(16);
      regRd(8'h34);
      action
        if (rdV[4] != 1'b1 || rdV[6] != 1'b1 || rdV[7] != 1'b1) begin
          $display("FAIL usb3 ss_sts=%08h", rdV);
          bad <= True;
        end
      endaction
      regRd(8'h40);
      action if (rdV != 32'hA1B2_C3D4) begin $display("FAIL usb3 rx_hdr=%08h", rdV); bad <= True; end endaction
      regRd(8'h44);
      action if (rdV != 32'hDEAD_BEEF) begin $display("FAIL usb3 rx_data=%08h", rdV); bad <= True; end endaction
    endseq

    // 5. Optional xHCI 1.2 16-byte TRB Ring DMA (Enable Slot -> Link TRB wrap + TC=1 -> Address Device -> cycle stop)
    if (cfgXhci) seq
      action
        // TRB 0 @ 0x1000: Enable Slot (type=11, C=1)
        dmaMem[3]  <= (32'd11 << 10) | 32'h1;
        // TRB 1 @ 0x1010: Link TRB (type=6, target=0x1000, TC=1, C=1)
        dmaMem[4]  <= 32'h0000_1000;
        dmaMem[7]  <= (32'd6 << 10) | 32'h3;
        // TRB 0 now has C=1 while PCS flipped to 0 -> engine must stop cleanly after 1 completion!
      endaction
      regRd(8'h60);
      action if (rdV != 32'h0120_0020) begin $display("FAIL xhci hciver=%08h", rdV); bad <= True; end endaction
      regWr(8'h74, 32'h0000_1001); // CRCR = 0x1000, RCS=1
      regWr(8'h80, 32'h0000_2000); // ERDP = 0x2000
      regWr(8'h84, 32'h0000_0002); // IMAN.IE = 1
      regWr(8'h68, 32'h0000_0005); // USBCMD: RS=1 | INTE=1
      regWr(8'h8C, 32'h0000_0000); // Doorbell 0 (Host Command Ring)
      await(dut.irq);
      regRd(8'h90);
      action if (rdV != 32'h0100_0001) begin $display("FAIL xhci evt_trb=%08h want 01000001", rdV); bad <= True; end endaction
      regRd(8'h94);
      action if (rdV != 32'd1) begin $display("FAIL xhci_cnt=%08h want 1", rdV); bad <= True; end endaction
      action
        if (dmaMem[34] != 32'h0100_0001 || dmaMem[35][15:10] != 6'd33) begin
          $display("FAIL xhci event ring dw2=%08h dw3=%08h", dmaMem[34], dmaMem[35]);
          bad <= True;
        end
      endaction
      regWr(8'h84, 32'h0000_0003); // W1C IMAN.IP
      regWr(8'h70, 32'h0000_0018); // W1C EINT|PCD
      delay(2);
      action if (dut.irq) begin $display("FAIL xhci irq did not clear"); bad <= True; end endaction
    endseq

    action
      if (bad) $display("FAILED");
      else $display("PASS usb2: BH CRC/PID/NRZI + BSV TX/IRQ + optional USB3/xHCI TRB ring passed");
      $finish(bad ? 1 : 0);
    endaction
  endseq;

  FSM fsm <- mkFSM(test);
  Reg#(Bool) go <- mkReg(False);
  Reg#(UInt#(16)) cyc <- mkReg(0);
  rule start (!go); go <= True; fsm.start; endrule
  rule wdt;
    cyc <= cyc + 1;
    if (cyc > 12000) begin $display("TIMEOUT"); $finish(1); end
  endrule
endmodule

endpackage
