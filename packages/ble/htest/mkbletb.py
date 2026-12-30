"""ble behavior testbench: dual-instance TX->IQ->RX over BLE 5.4 preamble/AA/whitening/CRC24 + 1-bit error rejection."""
import json, pathlib, sys
out = pathlib.Path(sys.argv[1] if len(sys.argv) > 1 else ".").resolve(); out.mkdir(parents=True, exist_ok=True)
cfg = json.loads(sys.argv[2]) if len(sys.argv) > 2 else {}
label = cfg.get("label", "")
k = cfg.get("knobs") or {}
rate2m = int(k.get("rate2m", 0))
whitening = bool(k.get("whitening", True))
(out / f"Ble{label}Tb.bsv").write_text(f"""package Ble{label}Tb;
import ConfigReg::*; import RegIf::*; import Ble::*;
(* synthesize *)
module mkBle{label}Tb(Empty);
  BleIfc#(8, 32, {rate2m}) txDut <- mkBle(BleCfg {{ whitening: {str(whitening).title()} }});
  BleIfc#(8, 32, {rate2m}) rxDut <- mkBle(BleCfg {{ whitening: {str(whitening).title()} }});
  Reg#(Bit#(12)) cyc <- mkConfigReg(0);
  Reg#(Bool) injectErr <- mkConfigReg(False);
  Reg#(Bool) bad <- mkReg(False);

  rule tick;
    cyc <= cyc + 1;
    if (cyc > 800) begin $display("TIMEOUT cyc=%0d", cyc); $finish(1); end
  endrule

  rule air_link;
    Bit#(24) iq = txDut.pins.txIqOut;
    if (injectErr && cyc == 250) begin
      Bit#(12) ci = iq[23:12];
      Bit#(12) cq = iq[11:0];
      rxDut.pins.rxIqIn({{0 - ci, 0 - cq}});
    end else begin
      rxDut.pins.rxIqIn(iq);
    end
    rxDut.pins.rxValid(txDut.pins.txValid);
  endrule

  rule step (cyc >= 2 && cyc[0] == 0);
    Bool failNow = False;
    case (cyc >> 1)
      1: begin
        let x <- txDut.regs.access(RegReq {{ addr: 8'hF4, write: False, wdata: 0, wstrb: 4'hF }});
        if (x.rdata != 32'h0600_00A5) begin $display("FAIL arch_id=%08h", x.rdata); failNow = True; end
      end
      2: begin
        let _ <- txDut.regs.access(RegReq {{ addr: 8'h08, write: True, wdata: 32'h424C_5258, wstrb: 4'hF }});
      end
      3: begin
        let _ <- rxDut.regs.access(RegReq {{ addr: 8'h00, write: True, wdata: 32'h0003_2515, wstrb: 4'hF }});
      end
      4: begin
        let _ <- txDut.regs.access(RegReq {{ addr: 8'h00, write: True, wdata: 32'h0003_251B, wstrb: 4'hF }});
      end
      75: begin
        let s <- rxDut.regs.access(RegReq {{ addr: 8'h14, write: False, wdata: 0, wstrb: 4'hF }});
        if ((s.rdata & 32'h0000_000E) != 32'h0000_000E) begin
          $display("FAIL good_sts=%08h", s.rdata); failNow = True;
        end
      end
      76: begin
        let d <- rxDut.regs.access(RegReq {{ addr: 8'h0C, write: False, wdata: 0, wstrb: 4'hF }});
        if (d.rdata != 32'h424C_5258) begin
          $display("FAIL good_data=%08h", d.rdata); failNow = True;
        end
      end
      77: begin
        let _t <- txDut.regs.access(RegReq {{ addr: 8'h00, write: True, wdata: 32'h0, wstrb: 4'hF }});
        let _r <- rxDut.regs.access(RegReq {{ addr: 8'h00, write: True, wdata: 32'h0, wstrb: 4'hF }});
        injectErr <= True;
      end
      79: begin
        let _ <- rxDut.regs.access(RegReq {{ addr: 8'h00, write: True, wdata: 32'h0003_2515, wstrb: 4'hF }});
      end
      80: begin
        let _ <- txDut.regs.access(RegReq {{ addr: 8'h00, write: True, wdata: 32'h0003_251B, wstrb: 4'hF }});
      end
      156: begin
        let s <- rxDut.regs.access(RegReq {{ addr: 8'h14, write: False, wdata: 0, wstrb: 4'hF }});
        if ((s.rdata & 32'h0000_000E) != 32'h0000_000A) begin
          $display("FAIL err_frame_crc sts=%08h", s.rdata); failNow = True;
        end
        if (bad || failNow) $finish(1);
        $display("PASS ble"); $finish(0);
      end
    endcase
    if (failNow) bad <= True;
  endrule
endmodule
endpackage
""", encoding="utf-8", newline="\n")
