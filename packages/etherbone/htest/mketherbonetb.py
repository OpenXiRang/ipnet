"""Etherbone behavioral testbench: 0x4E6F probe, remote CSR R/W, and optional WR TAI/sub-ns."""
import json
import pathlib
import sys

out = pathlib.Path(sys.argv[1] if len(sys.argv) > 1 else ".").resolve()
out.mkdir(parents=True, exist_ok=True)
cfg = json.loads(sys.argv[2]) if len(sys.argv) > 2 else {}
label = cfg.get("label", "")
k = cfg.get("knobs") or {}
words = int(k.get("words", 32))
wr = bool(k.get("wrPtp", True))
master = bool(k.get("master", False))

(out / f"Etherbone{label}Tb.bsv").write_text(f'''package Etherbone{label}Tb;

import ConfigReg::*;
import RegIf::*;
import Etherbone::*;

(* synthesize *)
module mkEtherbone{label}Tb(Empty);
  EtherboneIfc#(8, 32, {words}) dut <- mkEtherbone(EtherboneCfg {{ wrPtp: {str(wr).title()}, master: {str(master).title()} }});
  Reg#(Bit#(8)) step <- mkConfigReg(0);
  Reg#(Bool) bad <- mkReg(False);
  Reg#(Bool) irqObs <- mkConfigReg(False);

  rule obs_irq;
    irqObs <= dut.irq;
  endrule

  rule run;
    Bool failNow = False;
    case (step)
      0: noAction;
      1: begin
        let _ <- dut.regs.access(RegReq {{ addr: 8'h00, write: True, wdata: 32'h7, wstrb: 4'hF }});
      end
      2: begin
        let _ <- dut.regs.access(RegReq {{ addr: 8'h10, write: True, wdata: 32'h1, wstrb: 4'hF }}); // probe
      end
      4: noAction;
      5: begin
        let rh <- dut.regs.access(RegReq {{ addr: 8'h14, write: False, wdata: 0, wstrb: 4'hF }});
        let st <- dut.regs.access(RegReq {{ addr: 8'h24, write: False, wdata: 0, wstrb: 4'hF }});
        if (!irqObs || rh.rdata != 32'h4E6F_1102 || st.rdata[1:0] != 2'b11) begin
          $display("FAIL probe rh=%08h st=%08h irq=%b", rh.rdata, st.rdata, irqObs);
          failNow = True;
        end
      end
      6: begin
        let _ <- dut.regs.access(RegReq {{ addr: 8'h08, write: True, wdata: 32'd3, wstrb: 4'hF }});
      end
      7: begin
        let _ <- dut.regs.access(RegReq {{ addr: 8'h0C, write: True, wdata: 32'hDEAD_BEEF, wstrb: 4'hF }});
      end
      8: begin
        let _ <- dut.regs.access(RegReq {{ addr: 8'h10, write: True, wdata: 32'h2, wstrb: 4'hF }}); // csr_wr
      end
      10: begin
        let _ <- dut.regs.access(RegReq {{ addr: 8'h10, write: True, wdata: 32'h3, wstrb: 4'hF }}); // csr_rd
      end
      12: begin
        let rd <- dut.regs.access(RegReq {{ addr: 8'h18, write: False, wdata: 0, wstrb: 4'hF }});
        let sn <- dut.regs.access(RegReq {{ addr: 8'h20, write: False, wdata: 0, wstrb: 4'hF }});
        if (rd.rdata != 32'hDEAD_BEEF || ({str(wr).title()} && sn.rdata == 0)) begin
          $display("FAIL csr rd=%08h sn=%0d", rd.rdata, sn.rdata);
          failNow = True;
        end
        if ({str(master).title()}) begin
          let _ <- dut.regs.access(RegReq {{ addr: 8'h10, write: True, wdata: 32'h5, wstrb: 4'hF }});
        end
      end
      14: begin
        if ({str(master).title()}) begin
          let mh <- dut.regs.access(RegReq {{ addr: 8'h28, write: False, wdata: 0, wstrb: 4'hF }});
          if (mh.rdata != 32'h4E6F_1101) begin
            $display("FAIL mst_hdr=%08h", mh.rdata);
            failNow = True;
          end
        end
      end
      default: if (step >= 16) begin
        if (bad || failNow) $finish(1);
        else begin $display("PASS EtherboneTb"); $finish(0); end
      end
    endcase
    if (failNow) bad <= True;
    step <= step + 1;
  endrule
endmodule

endpackage
''', encoding="utf-8")
