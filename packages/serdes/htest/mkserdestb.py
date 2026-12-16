"""Generate SerDes PCS testbench verifying 8b/10b codec, K28.5 comma lock, loopback, and PRBS BIST."""
import json
import pathlib
import sys

out = pathlib.Path(sys.argv[1] if len(sys.argv) > 1 else ".")
out.mkdir(parents=True, exist_ok=True)
cfg = json.loads(sys.argv[2]) if len(sys.argv) > 2 else {}
label = cfg.get("label", "")
k = cfg.get("knobs", {})
lanes = int(k.get("lanes", 1))
width = int(k.get("width", 10))
coding = int(k.get("coding", 1))
speed_tier = int(k.get("speed_tier", 1))
prbs = bool(k.get("prbs", True))
code8b10b = bool(k.get("code8b10b", True))
elastic_buf = bool(k.get("elastic_buf", True))
oversample_cdr = bool(k.get("oversample_cdr", False))
loopback = bool(k.get("loopback", True))
cap_val = (int(width == 10) << 2) | (int(code8b10b) << 1) | int(prbs)

txt = f'''package Serdes{label}Tb;

import ConfigReg::*;
import RegIf::*;
import Serdes::*;

(* synthesize *)
module mkSerdes{label}Tb(Empty);
  SerdesIfc#(8, 32, {lanes}, {width}, {coding}, {speed_tier}) dut <- mkSerdes(SerdesCfg {{
    prbs: {str(prbs).title()},
    code8b10b: {str(code8b10b).title()},
    elastic_buf: {str(elastic_buf).title()},
    oversample_cdr: {str(oversample_cdr).title()},
    loopback: {str(loopback).title()}
  }});

  Reg#(Bit#(8))  step <- mkConfigReg(0);
  Reg#(Bit#(32)) cyc  <- mkConfigReg(0);
  Reg#(Bool)     bad  <- mkConfigReg(False);

  rule tick;
    cyc <= cyc + 1;
    if (cyc > 2000) begin
      $display("TIMEOUT");
      $finish(1);
    end
  endrule

  rule wire_loop;
    dut.pins.rx_data(dut.pins.tx_data);
  endrule

  rule test_seq (step < 40);
    case (step)
      0: begin
        let _ <- dut.regs.access(RegReq {{ addr: 8'h04, write: True, wdata: 32'hBC, wstrb: 4'hF }});
      end
      1: begin
        let _ <- dut.regs.access(RegReq {{ addr: 8'h00, write: True, wdata: 32'h27, wstrb: 4'hF }}); // en=1, lpbk=1, enc_en=1, tx_k=1
      end
      4: begin
        let _ <- dut.regs.access(RegReq {{ addr: 8'h04, write: True, wdata: 32'h5A, wstrb: 4'hF }});
      end
      5: begin
        let _ <- dut.regs.access(RegReq {{ addr: 8'h00, write: True, wdata: 32'h07, wstrb: 4'hF }}); // data=0x5A
      end
      8: begin
        let rx <- dut.regs.access(RegReq {{ addr: 8'h08, write: False, wdata: 0, wstrb: 4'hF }});
        if (rx.rdata[7:0] != 8'h5A) begin
          $display("FAIL rxdata got %02h want 5A", rx.rdata[7:0]);
          bad <= True;
        end
      end
      9: begin
        if ({str(code8b10b).title()} && {width} == 10) begin
          let st <- dut.regs.access(RegReq {{ addr: 8'h0C, write: False, wdata: 0, wstrb: 4'hF }});
          if (st.rdata[0] != 1) begin
            $display("FAIL comma lock not set");
            bad <= True;
          end
        end
      end
      10: begin
        if ({str(prbs).title()}) begin
          let _ <- dut.regs.access(RegReq {{ addr: 8'h00, write: True, wdata: 32'h0F, wstrb: 4'hF }}); // prbs_en=1
        end
      end
      25: begin
        if ({str(prbs).title()}) begin
          let st <- dut.regs.access(RegReq {{ addr: 8'h0C, write: False, wdata: 0, wstrb: 4'hF }});
          if (st.rdata[16:1] != 0) begin
            $display("FAIL PRBS err_cnt=%0d", st.rdata[16:1]);
            bad <= True;
          end
        end
      end
      26: begin
        let av <- dut.regs.access(RegReq {{ addr: 8'hF4, write: False, wdata: 0, wstrb: 4'hF }});
        if (av.rdata != 32'h0600_0034) begin $display("FAIL arch_id=%08h", av.rdata); bad <= True; end
      end
      27: begin
        let kv <- dut.regs.access(RegReq {{ addr: 8'hF8, write: False, wdata: 0, wstrb: 4'hF }});
        if (kv.rdata != 32'h{cap_val:08X}) begin $display("FAIL cap=%08h", kv.rdata); bad <= True; end
      end
      28: begin
        let vv <- dut.regs.access(RegReq {{ addr: 8'hFC, write: False, wdata: 0, wstrb: 4'hF }});
        if (vv.rdata != 32'h0003_0000) begin $display("FAIL version=%08h", vv.rdata); bad <= True; end
      end
      default: noAction;
    endcase
    step <= step + 1;
  endrule

  rule fin (step == 40);
    if (bad) $display("FAILED");
    else $display("PASS serdes (width={width} prbs={str(prbs).lower()} 8b10b={str(code8b10b).lower()})");
    $finish(bad ? 1 : 0);
  endrule
endmodule

endpackage
'''
(out / f"Serdes{label}Tb.bsv").write_text(txt, encoding="utf-8")
