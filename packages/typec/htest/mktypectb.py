"""typec 的行为测试台：CC1/CC2 连接与极性检测、USB-PD 4b/5b + BMC 环回与 IEEE 802.3 CRC-32 校验、IRQ_SET。"""
import json
import pathlib
import sys

out = pathlib.Path(sys.argv[1] if len(sys.argv) > 1 else ".")
out.mkdir(parents=True, exist_ok=True)
cfg = json.loads(sys.argv[2]) if len(sys.argv) > 2 else {}
label = cfg.get("label", "")
k = cfg.get("knobs", {})
div = int(k.get("div", 4))
role = k.get("role", "drp")
pd3 = bool(k.get("pd3", True))
role_bits = {"sink": 0, "source": 1, "drp": 2}[role]
cap_val = (int(pd3) << 2) | role_bits
rp_en_exp = 0 if role == "sink" else 1
rd_en_exp = 0 if role == "source" else 1

txt = f'''package Typec{label}Tb;

import StmtFSM::*;
import RegIf::*;
import Typec::*;

(* synthesize *)
module mkTypec{label}Tb(Empty);
  TypecIfc#(8, 32, {div}) dut <- mkTypec(TypecCfg {{
    role: "{role}",
    pd3: {str(pd3).title()}
  }});

  Reg#(Bit#(1)) cc1 <- mkReg(0);
  Reg#(Bit#(1)) cc2 <- mkReg(0);
  Reg#(Bool)    injectErr <- mkReg(False);
  Reg#(Bool)    errPulse  <- mkReg(False);
  Reg#(UInt#(4)) errBurst <- mkReg(0);
  Reg#(UInt#(16)) txEdges <- mkReg(0);
  Reg#(Bit#(1)) txPrev <- mkReg(1);
  Reg#(Bit#(1)) rxWirePrev <- mkReg(1);

  rule drive_cc;
    Bit#(1) rxWire = dut.cc.cc_tx_o;
    if ({div} == 1) begin
      if (injectErr && !errPulse && txEdges == 100) begin
        errPulse <= True;
        errBurst <= 5;
        rxWire = ~rxWirePrev;
      end else if (errBurst > 0) begin
        errBurst <= errBurst - 1;
        rxWire = ~rxWirePrev;
      end
    end else begin
      Bool stableCyc = (dut.cc.cc_tx_o == txPrev);
      Bool doGlitch = injectErr && !errPulse && txEdges >= 100 && stableCyc;
      if (doGlitch) errPulse <= True;
      if (doGlitch) rxWire = ~dut.cc.cc_tx_o;
    end
    rxWirePrev <= rxWire;
    dut.cc.inputs(rxWire, cc1, cc2);
    if (dut.cc.cc_tx_oe == 1 && dut.cc.cc_tx_o != txPrev) txEdges <= txEdges + 1;
    txPrev <= dut.cc.cc_tx_o;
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
    rd(8'hF4); chk("arch_id", rv, 32'h0600_0032);
    rd(8'hF8); chk("cap", rv, 32'h{cap_val:08X});
    rd(8'hFC); chk("version", rv, 32'h0003_0000);

    // CC2 attach -> attached=1, orient=1
    action cc1 <= 0; cc2 <= 1; endaction
    delay(2);
    rd(8'h14);
    chk("attached", (rv >> 3) & 1, 1);
    chk("orient", (rv >> 4) & 1, 1);

    // Enable controller + loopback + irq_en, send PD message
    wr(8'h00, 32'h0000_0061); // en=1, irq_en=1, lpbk=1
    wr(8'h04, 32'h0000_11A1); // PD header
    wr(8'h08, 32'h0401_912C); // PD 5V 3A PDO
    wr(8'h14, 32'h0000_00E0); // clear W1C
    wr(8'h00, 32'h0000_0063); // tx_start=1

    rd(8'h14);
    while ((rv & 32'h40) == 0) action
      rd(8'h14);
    endaction
    chk("rx_valid", (rv >> 1) & 1, 1);
    chk("crc_ok", (rv >> 2) & 1, 1);
    chk("bmc edges", zeroExtend(pack(txEdges > 100)), 1);

    rd(8'h0C); chk("rx_hdr", rv, 32'h0000_11A1);
    rd(8'h10); chk("rx_data", rv, 32'h0401_912C);

    // CC1 attach (orient=0), role pins gating, and detach (attached=0, cc_chg=1)
    wr(8'h00, 32'h0000_003D); // en=1, rp_en=1, rd_en=1, cc_sel=1, irq_en=1
    chk("rp_en_pin", zeroExtend(dut.cc.rp_en), {rp_en_exp});
    chk("rd_en_pin", zeroExtend(dut.cc.rd_en), {rd_en_exp});
    chk("cc_sel_pin", zeroExtend(dut.cc.cc_sel), 1);
    action cc1 <= 1; cc2 <= 0; endaction
    delay(2);
    rd(8'h14);
    chk("cc1_attached", (rv >> 3) & 1, 1);
    chk("cc1_orient", (rv >> 4) & 1, 0);
    action cc1 <= 0; cc2 <= 0; endaction
    delay(2);
    rd(8'h14);
    chk("detached", (rv >> 3) & 1, 0);
    chk("cc_chg", (rv >> 7) & 1, 1);

    // External wire mode (lpbk=0): negative error-injection test -> crc_ok=0
    wr(8'h08, 32'h0000_0000); // includes 0-bits for clean mid-cell glitch at any div
    wr(8'h14, 32'h0000_00E0);
    action txEdges <= 0; errPulse <= False; injectErr <= True; endaction
    wr(8'h00, 32'h0000_0023); // en=1, irq_en=1, lpbk=0, tx_start=1
    rd(8'h14);
    while ((rv & 32'h41) != 32'h40) action
      rd(8'h14);
    endaction
    chk("crc_bad_on_err", (rv >> 2) & 1, 0);
    injectErr <= False;

    // External wire mode (lpbk=0): clean recovery packet
    wr(8'h04, 32'h0000_22B2);
    wr(8'h08, 32'h1234_5678);
    wr(8'h14, 32'h0000_00E0);
    wr(8'h00, 32'h0000_0023);
    rd(8'h14);
    while ((rv & 32'h40) == 0) action
      rd(8'h14);
    endaction
    chk("rx2_valid", (rv >> 1) & 1, 1);
    chk("rx2_crc_ok", (rv >> 2) & 1, 1);
    rd(8'h0C); chk("rx2_hdr", rv, 32'h0000_22B2);
    rd(8'h10); chk("rx2_data", rv, 32'h1234_5678);

    // IRQ_SET + irq_en=0 masking test
    wr(8'h14, 32'h0000_00E0);
    wr(8'h00, 32'h0000_0001); // irq_en=0
    chk("irq low", zeroExtend(pack(dut.irq)), 0);
    wr(8'h18, 1);
    delay(1);
    chk("irq masked", zeroExtend(pack(dut.irq)), 0);
    wr(8'h00, 32'h0000_0021); // irq_en=1
    chk("irq high", zeroExtend(pack(dut.irq)), 1);
    wr(8'h14, 32'h0000_00E0);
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
    if (cyc > 200000) begin
      $display("TIMEOUT");
      $finish(1);
    end
  endrule

  rule fin (started && fsm.done);
    if (bad) $display("FAILED");
    else $display("PASS typec div={div} role={role} pd3={pd3}");
    $finish(bad ? 1 : 0);
  endrule
endmodule

endpackage
'''
(out / f"Typec{label}Tb.bsv").write_text(txt, encoding="utf-8")
print(f"  typec 行为测试台就位：div={div} role={role} pd3={pd3}")
