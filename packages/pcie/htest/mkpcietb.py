"""pcie 的行为测试台：PIPE LTSSM 训练 (Detect -> Polling -> Config -> L0)、3DW TLP 收发与 LCRC-32 校验、MSI、IRQ_SET。"""
import json
import pathlib
import sys

out = pathlib.Path(sys.argv[1] if len(sys.argv) > 1 else ".")
out.mkdir(parents=True, exist_ok=True)
cfg = json.loads(sys.argv[2]) if len(sys.argv) > 2 else {}
label = cfg.get("label", "")
k = cfg.get("knobs", {})
bsb = int(k.get("barSizeBits", 12))
role = k.get("role", "ep")
msi = bool(k.get("msi", True))
gen = k.get("gen", "gen1")
cap_val = (int(gen == "gen2") << 2) | (int(msi) << 1) | int(role == "rp")
ver_val = 0x00020000 if gen == "gen2" else 0x00010000
expected_bar = 0xFEE00FFF & ~((1 << bsb) - 1)

if msi:
    msi_seq = f'''
    // Trigger MSI write TLP with unaligned BAR0 -> verify barSizeBits mask
    wr(8'h04, 32'hFEE0_0FFF);
    wr(8'h14, 32'h0000_002A);
    wr(8'h00, 32'h0000_004D); // msi_trig=1, irq_en=1, msi_en=1, en=1
    rd(8'h28);
    while ((rv & 32'h280) != 32'h280) action
      rd(8'h28);
    endaction
    chk("msi_lcrc_ok", (rv >> 6) & 1, 1);
    rd(8'h18); chk("msi_hdr0", rv, 32'h4000_0001);
    rd(8'h20); chk("msi_hdr2_masked", rv, 32'h{expected_bar:08X});
    rd(8'h24); chk("msi_data", rv, 32'h0000_002A);
    wr(8'h28, 32'h0000_0380);
    '''
else:
    msi_seq = '''
    // msi=False hardware gating check
    wr(8'h04, 32'hFEE0_0FFF);
    wr(8'h00, 32'h0000_004D);
    delay(20);
    rd(8'h28);
    chk("msi_gated_sent", (rv >> 9) & 1, 0);
    chk("msi_gated_tlp", (rv >> 7) & 1, 0);
    '''

txt = f'''package Pcie{label}Tb;

import StmtFSM::*;
import RegIf::*;
import Pcie::*;

(* synthesize *)
module mkPcie{label}Tb(Empty);
  PcieIfc#(8, 32, {bsb}) dut <- mkPcie(PcieCfg {{
    role: "{role}",
    msi: {str(msi).title()},
    gen: "{gen}"
  }});

  Reg#(Bool)      inPkt     <- mkReg(False);
  Reg#(UInt#(4))  beat      <- mkReg(0);
  Reg#(Bool)      corruptRx <- mkReg(False);

  rule pipe_loop;
    if (dut.pipe.tx_elecidle == 0) begin
      if (dut.pipe.tx_datak == 2'b11 && dut.pipe.tx_data == 16'hFBBC) begin
        inPkt <= True;
        beat  <= 1;
      end else if (inPkt && dut.pipe.tx_datak == 2'b00) begin
        beat <= beat + 1;
      end else if (dut.pipe.tx_datak == 2'b11 && dut.pipe.tx_data == 16'hFDFD) begin
        inPkt <= False;
        beat  <= 0;
      end
    end
    Bit#(16) rxD = (corruptRx && inPkt && beat == 4) ? (dut.pipe.tx_data ^ 16'h0001) : dut.pipe.tx_data;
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
    rd(8'hF4); chk("arch_id", rv, 32'h0600_0040);
    rd(8'hF8); chk("cap", rv, 32'h{cap_val:08X});
    rd(8'hFC); chk("version", rv, 32'h{ver_val:08X});

    // Enable link + msi_en + irq_en
    wr(8'h00, 32'h0000_000D);
    rd(8'h28);
    while ((rv & 8) == 0) action
      rd(8'h28);
    endaction
    chk("link_up", (rv >> 3) & 1, 1);
    wr(8'h28, 32'h0000_0380);

    // Send 3DW MemWr TLP over PIPE
    wr(8'h08, 32'h4000_0001);
    wr(8'h0C, 32'h0100_000F);
    wr(8'h10, 32'h8000_1000);
    wr(8'h14, 32'hCAFE_BABE);
    wr(8'h00, 32'h0000_001D); // tx_send=1

    rd(8'h28);
    while ((rv & 32'h80) == 0) action
      rd(8'h28);
    endaction
    chk("rx_valid", (rv >> 5) & 1, 1);
    chk("lcrc_ok", (rv >> 6) & 1, 1);
    rd(8'h18); chk("rx_hdr0", rv, 32'h4000_0001);
    rd(8'h1C); chk("rx_hdr1", rv, 32'h0100_000F);
    rd(8'h20); chk("rx_hdr2", rv, 32'h8000_1000);
    rd(8'h24); chk("rx_data", rv, 32'hCAFE_BABE);
    wr(8'h28, 32'h0000_0380);
{msi_seq}
    // Negative LCRC-32 error-injection test
    corruptRx <= True;
    wr(8'h00, 32'h0000_001D); // tx_send=1
    rd(8'h28);
    while ((rv & 32'h80) == 0) action
      rd(8'h28);
    endaction
    chk("lcrc_bad_on_corrupt", (rv >> 6) & 1, 0);
    corruptRx <= False;
    wr(8'h28, 32'h0000_0380);

    // Link reset -> Recovery -> Polling -> Config -> L0 + 2nd TLP
    wr(8'h00, 32'h0000_002D); // link_rst=1
    delay(2);
    rd(8'h28);
    while ((rv & 8) == 0) action
      rd(8'h28);
    endaction
    chk("link_chg_after_rst", (rv >> 8) & 1, 1);
    wr(8'h28, 32'h0000_0380);
    wr(8'h10, 32'h9000_2000);
    wr(8'h14, 32'h1357_2468);
    wr(8'h00, 32'h0000_001D);
    rd(8'h28);
    while ((rv & 32'h80) == 0) action
      rd(8'h28);
    endaction
    chk("tlp2_lcrc_ok", (rv >> 6) & 1, 1);
    rd(8'h20); chk("rx2_hdr2", rv, 32'h9000_2000);
    rd(8'h24); chk("rx2_data", rv, 32'h1357_2468);
    wr(8'h28, 32'h0000_0380);

    // Internal loopback (lpbk=1)
    wr(8'h00, 32'h0000_001F); // lpbk=1, tx_send=1
    rd(8'h28);
    while ((rv & 32'h80) == 0) action
      rd(8'h28);
    endaction
    chk("lpbk_lcrc_ok", (rv >> 6) & 1, 1);
    wr(8'h28, 32'h0000_0380);

    // IRQ_SET + irq_en=0 masking test
    wr(8'h00, 32'h0000_0005); // irq_en=0
    chk("irq low", zeroExtend(pack(dut.irq)), 0);
    wr(8'h2C, 1);
    delay(1);
    chk("irq masked", zeroExtend(pack(dut.irq)), 0);
    wr(8'h00, 32'h0000_000D); // irq_en=1
    chk("irq high", zeroExtend(pack(dut.irq)), 1);
    wr(8'h28, 32'h0000_0380);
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
    else $display("PASS pcie bsb={bsb} role={role} msi={msi} gen={gen}");
    $finish(bad ? 1 : 0);
  endrule
endmodule

endpackage
'''
(out / f"Pcie{label}Tb.bsv").write_text(txt, encoding="utf-8")
print(f"  pcie 行为测试台就位：bsb={bsb} role={role} msi={msi} gen={gen}")
