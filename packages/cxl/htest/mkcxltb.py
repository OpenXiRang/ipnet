"""cxl behavior testbench: verifies HDM commit handshake, CCI Identify/LSA R/W, unsupported cmd, and Events."""
import json
import pathlib
import sys

out = pathlib.Path(sys.argv[1] if len(sys.argv) > 1 else ".").resolve()
out.mkdir(parents=True, exist_ok=True)
cfg = json.loads(sys.argv[2]) if len(sys.argv) > 2 else {}
label = cfg.get("label", "")
k = cfg.get("knobs") or {}
lsa_words = int(k.get("lsaWords", 16))
events = bool(k.get("events", True))
host = bool(k.get("host", False))

txt = f'''package Cxl{label}Tb;

import ConfigReg::*;
import RegIf::*;
import Cxl::*;

(* synthesize *)
module mkCxl{label}Tb(Empty);
  CxlIfc#(8, 32, {lsa_words}) dut <- mkCxl(CxlCfg {{ events: {str(events).title()}, host: {str(host).title()} }});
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
        let x <- dut.regs.access(RegReq {{ addr: 8'hF4, write: False, wdata: 0, wstrb: 4'hF }});
        if (x.rdata != 32'h0600_004F) begin $display("FAIL arch_id=%08h", x.rdata); failNow = True; end
      end
      2: begin
        let _ <- dut.regs.access(RegReq {{ addr: 8'h0C, write: True, wdata: 32'h1000_0000, wstrb: 4'hF }});
      end
      3: begin
        let _ <- dut.regs.access(RegReq {{ addr: 8'h04, write: True, wdata: 32'h2, wstrb: 4'hF }});
      end
      4: begin
        let _ <- dut.regs.access(RegReq {{ addr: 8'h10, write: True, wdata: 32'h200, wstrb: 4'hF }});
      end
      5: begin
        let x <- dut.regs.access(RegReq {{ addr: 8'h14, write: False, wdata: 0, wstrb: 4'hF }});
        if (x.rdata[10] != 1'b1) begin $display("FAIL HDM committed=%08h", x.rdata); failNow = True; end
      end
      6: begin
        let _ <- dut.regs.access(RegReq {{ addr: 8'h28, write: True, wdata: 32'h4000, wstrb: 4'hF }});
      end
      7: begin
        let _ <- dut.regs.access(RegReq {{ addr: 8'h24, write: True, wdata: 32'h1, wstrb: 4'hF }});
      end
      9: begin
        let r0 <- dut.regs.access(RegReq {{ addr: 8'h60, write: False, wdata: 0, wstrb: 4'hF }});
        if (r0.rdata != 32'h4358_4C33) begin $display("FAIL CCI ID=%08h", r0.rdata); failNow = True; end
      end
      10: begin
        let _ <- dut.regs.access(RegReq {{ addr: 8'h30, write: True, wdata: 32'd5, wstrb: 4'hF }});
      end
      11: begin
        let _ <- dut.regs.access(RegReq {{ addr: 8'h34, write: True, wdata: 32'h7788_99AA, wstrb: 4'hF }});
      end
      12: begin
        let _ <- dut.regs.access(RegReq {{ addr: 8'h28, write: True, wdata: 32'h4103, wstrb: 4'hF }});
      end
      13: begin
        let _ <- dut.regs.access(RegReq {{ addr: 8'h24, write: True, wdata: 32'h1, wstrb: 4'hF }});
      end
      15: begin
        let _ <- dut.regs.access(RegReq {{ addr: 8'h40, write: True, wdata: 32'd5, wstrb: 4'hF }});
      end
      16: begin
        let d <- dut.regs.access(RegReq {{ addr: 8'h44, write: False, wdata: 0, wstrb: 4'hF }});
        if (d.rdata != 32'h7788_99AA) begin $display("FAIL LSA R/W=%08h", d.rdata); failNow = True; end
      end
      17: begin
        let _ <- dut.regs.access(RegReq {{ addr: 8'h28, write: True, wdata: 32'hFFFF, wstrb: 4'hF }});
      end
      18: begin
        let _ <- dut.regs.access(RegReq {{ addr: 8'h24, write: True, wdata: 32'h1, wstrb: 4'hF }});
      end
      20: begin
        let s <- dut.regs.access(RegReq {{ addr: 8'h2C, write: False, wdata: 0, wstrb: 4'hF }});
        if (s.rdata != 32'h3) begin $display("FAIL UNSUPPORTED rc=%08h", s.rdata); failNow = True; end
      end
      21: begin
        if ({str(events).title()}) begin
          let _ <- dut.regs.access(RegReq {{ addr: 8'h5C, write: True, wdata: 32'h1, wstrb: 4'hF }});
        end
      end
      22: begin
        if ({str(events).title()}) begin
          let _ <- dut.regs.access(RegReq {{ addr: 8'h54, write: True, wdata: 32'h1, wstrb: 4'hF }});
        end
      end
      24: begin
        if ({str(events).title()} && !dut.irq) begin $display("FAIL event irq"); failNow = True; end
        if ({str(events).title()}) begin
          let _ <- dut.regs.access(RegReq {{ addr: 8'h58, write: True, wdata: 32'h1, wstrb: 4'hF }});
        end
      end
      26: begin
        if ({str(events).title()} && dut.irq) begin $display("FAIL event clr"); failNow = True; end
        if ({str(host).title()}) begin
          let _ <- dut.regs.access(RegReq {{ addr: 8'h68, write: True, wdata: 32'h0000_0010, wstrb: 4'hF }});
        end
      end
      28: begin
        if ({str(host).title()}) begin
          let hr <- dut.regs.access(RegReq {{ addr: 8'h6C, write: False, wdata: 0, wstrb: 4'hF }});
          if (hr.rdata[7:0] != 8'h02 || hr.rdata[8] != 1'b1 || hr.rdata[23:16] != 8'h01) begin
            $display("FAIL host_rsp=%08h", hr.rdata);
            failNow = True;
          end
        end
        if (bad || failNow) $finish(1);
        $display("PASS cxl");
        $finish(0);
      end
    endcase
    if (failNow) bad <= True;
  endrule
endmodule
endpackage
'''
(out / f"Cxl{label}Tb.bsv").write_text(txt, encoding="utf-8")
