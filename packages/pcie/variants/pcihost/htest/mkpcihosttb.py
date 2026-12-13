"""pcihost behavior testbench: verifies ECAM slot enumeration, BAR size probing, out-of-range ~0, MSI doorbell, and INTx."""
import json
import pathlib
import sys

out = pathlib.Path(sys.argv[1] if len(sys.argv) > 1 else ".").resolve()
out.mkdir(parents=True, exist_ok=True)
cfg = json.loads(sys.argv[2]) if len(sys.argv) > 2 else {}
label = cfg.get("label", "")
k = cfg.get("knobs") or {}
slots = int(k.get("slots", 2))
msi = bool(k.get("msi", True))

txt = f'''package Pcihost{label}Tb;

import ConfigReg::*;
import RegIf::*;
import Pcihost::*;

(* synthesize *)
module mkPcihost{label}Tb(Empty);
  PcihostIfc#(12, 32, {slots}) dut <- mkPcihost(PcihostCfg {{ msi: {str(msi).title()} }});
  Reg#(Bit#(12)) cyc <- mkConfigReg(0);
  Reg#(Bool) bad <- mkReg(False);

  rule tick;
    cyc <= cyc + 1;
    if (cyc > 1000) begin $display("TIMEOUT"); $finish(1); end
  endrule

  rule step (cyc >= 2 && cyc[0] == 0);
    Bool failNow = False;
    case (cyc >> 1)
      1: begin
        let x <- dut.regs.access(RegReq {{ addr: 12'hFF4, write: False, wdata: 0, wstrb: 4'hF }});
        if (x.rdata != 32'h0600_0050) begin $display("FAIL arch_id=%08h", x.rdata); failNow = True; end
      end
      2: begin
        let id0 <- dut.regs.access(RegReq {{ addr: 12'h000, write: False, wdata: 0, wstrb: 4'hF }});
        if (id0.rdata != 32'h0001_5852) begin $display("FAIL slot0 VID=%08h", id0.rdata); failNow = True; end
      end
      3: begin
        // Probe BAR0 size mask
        let _ <- dut.regs.access(RegReq {{ addr: 12'h010, write: True, wdata: 32'hFFFF_FFFF, wstrb: 4'hF }});
      end
      4: begin
        let b0 <- dut.regs.access(RegReq {{ addr: 12'h010, write: False, wdata: 0, wstrb: 4'hF }});
        if (b0.rdata != 32'hFFF0_0000) begin $display("FAIL BAR0 probe=%08h", b0.rdata); failNow = True; end
      end
      5: begin
        let miss <- dut.regs.access(RegReq {{ addr: {slots} * 12'h100, write: False, wdata: 0, wstrb: 4'hF }});
        if (miss.rdata != 32'hFFFF_FFFF && {slots} < 4) begin
          $display("FAIL missing slot=%08h", miss.rdata);
          failNow = True;
        end
      end
      6: begin
        let _ <- dut.regs.access(RegReq {{ addr: 12'h814, write: True, wdata: 32'h0001_0001, wstrb: 4'hF }});
      end
      7: begin
        if ({str(msi).title()}) begin
          let _ <- dut.regs.access(RegReq {{ addr: 12'h808, write: True, wdata: 32'h0000_002A, wstrb: 4'hF }});
        end else begin
          let _ <- dut.regs.access(RegReq {{ addr: 12'h81C, write: True, wdata: 32'h1, wstrb: 4'hF }});
        end
      end
      9: begin
        if (!dut.irq) begin $display("FAIL irq"); failNow = True; end
        if ({str(msi).title()}) begin
          let v <- dut.regs.access(RegReq {{ addr: 12'h80C, write: False, wdata: 0, wstrb: 4'hF }});
          if (v.rdata != 32'h2A) begin $display("FAIL msi_vec=%08h", v.rdata); failNow = True; end
        end
      end
      10: begin
        let h <- dut.regs.access(RegReq {{ addr: 12'h804, write: False, wdata: 0, wstrb: 4'hF }});
        if (h.rdata == 0) begin $display("FAIL ecam_hits=0"); failNow = True; end
        if (bad || failNow) $finish(1);
        $display("PASS pcihost");
        $finish(0);
      end
    endcase
    if (failNow) bad <= True;
  endrule
endmodule
endpackage
'''
(out / f"Pcihost{label}Tb.bsv").write_text(txt, encoding="utf-8")
