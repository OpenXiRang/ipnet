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
dma = bool(k.get("dma", False))
cap_val = (int(gen == "gen3") << 4) | (int(dma) << 3) | (int(gen == "gen2") << 2) | (int(msi) << 1) | int(role == "rp")
ver_val = 0x00030000 if gen == "gen3" else (0x00020000 if gen == "gen2" else 0x00010000)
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
    gen: "{gen}",
    dma: {str(dma).title()}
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
print(f"  pcie 行为测试台就位：bsb={bsb} role={role} msi={msi} gen={gen} dma={dma}")

if gen == "gen3" or dma:
    b2b_tb = f'''package Pcie{label}Tb;

import Vector::*;
import StmtFSM::*;
import RegIf::*;
import Pcie::*;

(* synthesize *)
module mkPcie{label}Tb(Empty);
  PcieIfc#(8, 32, {bsb}) rp <- mkPcie(PcieCfg {{ role: "rp", msi: True, gen: "{gen}", dma: {str(dma).title()} }});
  PcieIfc#(8, 32, {bsb}) ep <- mkPcie(PcieCfg {{ role: "ep", msi: True, gen: "{gen}", dma: False }});

  rule wire_pipe;
    rp.pipe.phy(ep.pipe.tx_data, ep.pipe.tx_datak, pack(ep.pipe.tx_elecidle == 0), ep.pipe.tx_elecidle, 1);
    ep.pipe.phy(rp.pipe.tx_data, rp.pipe.tx_datak, pack(rp.pipe.tx_elecidle == 0), rp.pipe.tx_elecidle, 1);
  endrule

  // Simple 16-word memory slave for RP DMA read
  Vector#(16, Reg#(Bit#(32))) mem <- replicateM(mkReg(0));
  Reg#(Bool)        rspV <- mkReg(False);
  Reg#(RegRsp#(32)) rspX <- mkReg(unpack(0));
  rule dma_mem;
    Bool fire = rp.dma.valid;
    rp.dma.ready(True);
    rp.dma.resp(rspV, rspX);
    if (fire) begin
      rspV <= True;
      rspX <= RegRsp {{ rdata: mem[rp.dma.req.addr[5:2]], err: False }};
    end else rspV <= False;
  endrule

  Reg#(Bit#(32)) rv  <- mkReg(0);
  Reg#(Bool)     bad <- mkReg(False);
  Reg#(Bit#(32)) cyc <- mkReg(0);

  function Action wrR(Bit#(8) a, Bit#(32) v) = action
    let _ <- rp.regs.access(RegReq {{ addr: a, write: True, wdata: v, wstrb: 4'hF }});
  endaction;
  function Action rdR(Bit#(8) a) = action
    let x <- rp.regs.access(RegReq {{ addr: a, write: False, wdata: 0, wstrb: 4'hF }});
    rv <= x.rdata;
  endaction;
  function Action wrE(Bit#(8) a, Bit#(32) v) = action
    let _ <- ep.regs.access(RegReq {{ addr: a, write: True, wdata: v, wstrb: 4'hF }});
  endaction;
  function Action rdE(Bit#(8) a) = action
    let x <- ep.regs.access(RegReq {{ addr: a, write: False, wdata: 0, wstrb: 4'hF }});
    rv <= x.rdata;
  endaction;
  function Action chk(String what, Bit#(32) got, Bit#(32) want) = action
    if (got != want) begin
      $display("FAIL %s: got %08h want %08h", what, got, want);
      bad <= True;
    end
  endaction;

  Stmt test = seq
    // Verify IDs & Config Space Capability list
    rdR(8'hF8); chk("rp_cap", rv, 32'h{cap_val | 1:08X});
    rdR(8'hFC); chk("rp_ver", rv, 32'h{ver_val:08X});
    wrE(8'h38, 32'h00); rdE(8'h3C); chk("ep_vid_did", rv, 32'h7021_10EE);
    wrE(8'h38, 32'h34); rdE(8'h3C); chk("ep_cap_ptr", rv, 32'h0000_0040);
    wrE(8'h38, 32'h40); rdE(8'h3C); chk("ep_pm_cap", rv, 32'h0003_5001);
    wrE(8'h38, 32'h50); rdE(8'h3C); chk("ep_msi_cap", rv, 32'h0080_6005);
    wrE(8'h38, 32'h60); rdE(8'h3C); chk("ep_pcie_cap", rv, 32'h0002_0010);
    wrE(8'h38, 32'h70); rdE(8'h3C); chk("ep_link_spd", (rv >> 12) & 32'hF, {3 if gen == "gen3" else (2 if gen == "gen2" else 1)});

    // Bring up RP <-> EP link over PIPE with auto_cpl enabled on EP
    wrR(8'h00, 32'h0000_000D);
    wrE(8'h00, 32'h0000_010D); // auto_cpl=1
    rdR(8'h28);
    while ((rv & 8) == 0) action rdR(8'h28); endaction
    rdE(8'h28);
    while ((rv & 8) == 0) action rdE(8'h28); endaction
    rdR(8'h40); chk("fc_init", (rv >> 24) & 1, 1);

    // 1. RP sends CfgRd0 (offset 0x00) -> EP auto-replies CplD with Vendor/Device ID
    wrR(8'h08, 32'h0400_0001);
    wrR(8'h0C, 32'h0001_000F);
    wrR(8'h10, 32'h0000_0000);
    wrR(8'h14, 32'h0000_0000);
    wrR(8'h00, 32'h0000_001D);
    rdR(8'h28);
    while ((rv & 32'h80) == 0) action rdR(8'h28); endaction
    chk("cpld_lcrc_ok", (rv >> 6) & 1, 1);
    rdR(8'h18); chk("cpld_hdr0", rv, 32'h4A00_0001);
    rdR(8'h24); chk("cpld_vid_did", rv, 32'h7021_10EE);
    wrR(8'h28, 32'h0000_0380);
    wrE(8'h28, 32'h0000_0380);

    // 2. 4DW (64-bit address) MemWr TLP over PIPE (with Gen3 128b/130b scrambling)
    wrR(8'h08, 32'h6000_0001); // 4DW MemWr (fmt[0]=1)
    wrR(8'h0C, 32'h0001_000F);
    wrR(8'h10, 32'h0000_0004); // addr hi
    wrR(8'h30, 32'h8000_2000); // addr lo
    wrR(8'h14, 32'hA5C3_F00D);
    wrR(8'h00, 32'h0000_009D); // is_4dw=1, tx_send=1
    rdE(8'h28);
    while ((rv & 32'h80) == 0) action rdE(8'h28); endaction
    chk("4dw_lcrc_ok", (rv >> 6) & 1, 1);
    rdE(8'h20); chk("4dw_hdr2", rv, 32'h0000_0004);
    rdE(8'h34); chk("4dw_hdr3", rv, 32'h8000_2000);
    rdE(8'h24); chk("4dw_data", rv, 32'hA5C3_F00D);
    wrE(8'h28, 32'h0000_0380);

    // 3. DMA: stream 2 words from RAM -> EP over MemWr TLPs
    if ({str(dma).title()}) seq
      action mem[0] <= 32'h1122_3344; mem[1] <= 32'h5566_7788; endaction
      wrR(8'h44, 32'h0000_0000);
      wrR(8'h48, 32'h9000_0000);
      wrR(8'h4C, 32'd2);
      wrR(8'h50, 32'h1); // start
      rdE(8'h28);
      while ((rv & 32'h80) == 0) action rdE(8'h28); endaction
      rdE(8'h24); chk("dma_w0", rv, 32'h1122_3344);
      wrE(8'h28, 32'h0000_0380);
      rdE(8'h28);
      while ((rv & 32'h80) == 0) action rdE(8'h28); endaction
      rdE(8'h24); chk("dma_w1", rv, 32'h5566_7788);
      rdR(8'h50); chk("dma_done", (rv >> 9) & 1, 1);
    endseq
  endseq;

  FSM fsm <- mkFSM(test);
  Reg#(Bool) started <- mkReg(False);
  rule go (!started); started <= True; fsm.start; endrule
  rule tick; cyc <= cyc + 1; if (cyc > 50000) begin $display("TIMEOUT"); $finish(1); end endrule
  rule fin (started && fsm.done);
    if (bad) $display("FAILED");
    else $display("PASS pcie RP<->EP back-to-back gen={gen} dma={dma} Config/4DW/CplD");
    $finish(bad ? 1 : 0);
  endrule
endmodule

endpackage
'''
    (out / f"Pcie{label}Tb.bsv").write_text(b2b_tb, encoding="utf-8")
