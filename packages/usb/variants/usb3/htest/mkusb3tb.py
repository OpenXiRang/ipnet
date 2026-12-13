"""usb3 的行为测试台：PIPE PHY 链路训练 (RxDetect -> Polling -> U0)、16-bit 加扰/解扰、包收发与 CRC-16 校验、IRQ_SET。"""
import json
import pathlib
import sys

out = pathlib.Path(sys.argv[1] if len(sys.argv) > 1 else ".")
out.mkdir(parents=True, exist_ok=True)
cfg = json.loads(sys.argv[2]) if len(sys.argv) > 2 else {}
label = cfg.get("label", "")
k = cfg.get("knobs", {})
fd = int(k.get("fifoDepth", 8))
mode = k.get("mode", "device")
scrambler = bool(k.get("scrambler", True))
gen = k.get("gen", "gen1")
cap_val = (int(gen == "gen2") << 2) | (int(scrambler) << 1) | int(mode == "host")
ver_val = 0x00030100 if gen == "gen2" else 0x00030000
os_sync = "2'b10" if gen == "gen2" else "2'b11"
dat_sync = "2'b01" if gen == "gen2" else "2'b00"
scram_chk = 'chk("scrambled_wire", zeroExtend(pack(capW0 != 16\'hC3D4)), 1);' if scrambler else ""

txt = f'''package Usb3{label}Tb;

import StmtFSM::*;
import RegIf::*;
import Usb3::*;

(* synthesize *)
module mkUsb3{label}Tb(Empty);
  Usb3Ifc#(8, 32, {fd}) dut <- mkUsb3(Usb3Cfg {{
    mode: "{mode}",
    scrambler: {str(scrambler).title()},
    gen: "{gen}"
  }});

  Reg#(Bool)      inPkt     <- mkReg(False);
  Reg#(UInt#(4))  beat      <- mkReg(0);
  Reg#(Bit#(16))  capW0     <- mkReg(0);
  Reg#(Bool)      corruptRx <- mkReg(False);

  rule pipe_loop;
    if (dut.pipe.tx_elecidle == 0) begin
      if (dut.pipe.tx_datak == {os_sync} && dut.pipe.tx_data == 16'hFBBC) begin
        inPkt <= True;
        beat  <= 1;
      end else if (inPkt && dut.pipe.tx_datak == {dat_sync}) begin
        if (beat == 1) capW0 <= dut.pipe.tx_data;
        beat <= beat + 1;
      end else if (dut.pipe.tx_datak == {os_sync} && dut.pipe.tx_data == 16'hFDFD) begin
        inPkt <= False;
        beat  <= 0;
      end
    end
    Bit#(16) rxD = (corruptRx && inPkt && beat == 3) ? (dut.pipe.tx_data ^ 16'h0001) : dut.pipe.tx_data;
    dut.pipe.phy(rxD, dut.pipe.tx_datak, pack(dut.pipe.tx_elecidle == 0), dut.pipe.tx_elecidle, 1);
  endrule

  Reg#(Bit#(32)) rv  <- mkReg(0);
  Reg#(Bool)     bad <- mkReg(False);
  Reg#(Bit#(32)) cyc <- mkReg(0);

  function Action wr(Bit#(8) a, Bit#(32) v) = action
    let _ <- dut.regs.access(RegReq {{ addr: a, write: True, wdata: v, wstrb: 4'hF }});
  endaction;
  function Action rd(Bit#(8) a) = action
    let x <- dut.regs.access(RegReq {{ addr: a, write: False, wdata: 0, wstrb: 4'hF }});
    rv <= x.rdata;
  endaction;
  function Action chk(String what, Bit#(32) got, Bit#(32) want) = action
    if (got != want) begin
      $display("FAIL %s: got %08h want %08h", what, got, want);
      bad <= True;
    end
  endaction;

  Stmt test = seq
    rd(8'hF4); chk("arch_id", rv, 32'h0600_0031);
    rd(8'hF8); chk("cap", rv, 32'h{cap_val:08X});
    rd(8'hFC); chk("version", rv, 32'h{ver_val:08X});

    // Enable link + scrambler + irq_en
    wr(8'h00, 32'h0000_000B);
    rd(8'h14);
    while ((rv & 8) == 0) action
      rd(8'h14);
    endaction
    chk("link_up", (rv >> 3) & 1, 1);
    wr(8'h14, 32'h0000_0180);

    // Send USB3 packet over PIPE (loopback through pipe_loop)
    wr(8'h04, 32'hA1B2_C3D4);
    wr(8'h08, 32'hDEAD_BEEF);
    wr(8'h00, 32'h0000_001B); // tx_send=1

    rd(8'h14);
    while ((rv & 32'h80) == 0) action
      rd(8'h14);
    endaction
    chk("rx_valid", (rv >> 5) & 1, 1);
    chk("crc_ok", (rv >> 6) & 1, 1);

    rd(8'h0C); chk("rx_hdr", rv, 32'hA1B2_C3D4);
    rd(8'h10); chk("rx_data", rv, 32'hDEAD_BEEF);
    {scram_chk}

    // Scrambler bypass (scr_en=0) -> exact plaintext on wire
    wr(8'h14, 32'h0000_0180);
    wr(8'h00, 32'h0000_0019); // scr_en=0, tx_send=1
    rd(8'h14);
    while ((rv & 32'h80) == 0) action
      rd(8'h14);
    endaction
    chk("unscrambled_wire", zeroExtend(capW0), 32'h0000_C3D4);
    chk("crc_ok_noscr", (rv >> 6) & 1, 1);

    // Negative CRC error-injection test
    wr(8'h14, 32'h0000_0180);
    corruptRx <= True;
    wr(8'h00, 32'h0000_001B); // scr_en=1, tx_send=1
    rd(8'h14);
    while ((rv & 32'h80) == 0) action
      rd(8'h14);
    endaction
    chk("crc_bad_on_corrupt", (rv >> 6) & 1, 0);
    corruptRx <= False;

    // Link reset -> Recovery -> Polling -> U0 + 2nd packet
    wr(8'h14, 32'h0000_0180);
    wr(8'h00, 32'h0000_002B); // link_rst=1
    delay(2);
    rd(8'h14);
    while ((rv & 8) == 0) action
      rd(8'h14);
    endaction
    chk("link_chg_after_rst", (rv >> 8) & 1, 1);
    wr(8'h14, 32'h0000_0180);
    wr(8'h04, 32'h55AA_1234);
    wr(8'h08, 32'h8765_4321);
    wr(8'h00, 32'h0000_001B);
    rd(8'h14);
    while ((rv & 32'h80) == 0) action
      rd(8'h14);
    endaction
    chk("pkt2_crc_ok", (rv >> 6) & 1, 1);
    rd(8'h0C); chk("rx2_hdr", rv, 32'h55AA_1234);
    rd(8'h10); chk("rx2_data", rv, 32'h8765_4321);

    // Internal loopback (lpbk=1)
    wr(8'h14, 32'h0000_0180);
    wr(8'h00, 32'h0000_001F); // lpbk=1, tx_send=1
    rd(8'h14);
    while ((rv & 32'h80) == 0) action
      rd(8'h14);
    endaction
    chk("lpbk_crc_ok", (rv >> 6) & 1, 1);

    // IRQ_SET + irq_en=0 masking test
    wr(8'h14, 32'h0000_0180);
    wr(8'h00, 32'h0000_0003); // irq_en=0
    chk("irq low", zeroExtend(pack(dut.irq)), 0);
    wr(8'h18, 1);
    delay(1);
    chk("irq masked", zeroExtend(pack(dut.irq)), 0);
    wr(8'h00, 32'h0000_000B); // irq_en=1
    chk("irq high", zeroExtend(pack(dut.irq)), 1);
    wr(8'h14, 32'h0000_0180);
    chk("irq cleared", zeroExtend(pack(dut.irq)), 0);
  endseq;

  FSM fsm <- mkFSM(test);
  Reg#(Bool) started <- mkReg(False);

  rule go (!started);
    started <= True;
    fsm.start;
  endrule

  rule tick;
    cyc <= cyc + 1;
    if (cyc > 50000) begin
      $display("TIMEOUT");
      $finish(1);
    end
  endrule

  rule fin (started && fsm.done);
    if (bad) $display("FAILED");
    else $display("PASS usb3 fd={fd} mode={mode} scrambler={scrambler} gen={gen}");
    $finish(bad ? 1 : 0);
  endrule
endmodule

endpackage
'''
(out / f"Usb3{label}Tb.bsv").write_text(txt, encoding="utf-8")
print(f"  usb3 行为测试台就位：fd={fd} mode={mode} scrambler={scrambler} gen={gen}")
