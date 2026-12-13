package SerdesRegs;

// 由 regmap.yaml 生成，勿手改。改 regmap.yaml 后重新生成。

import RegIf::*;
import Vector::*;

interface SerdesRegsIfc#(numeric type aw, numeric type dw);
  interface RegIf#(aw, dw) regs;
  (* always_ready *) method Bit#(1) ctrl_en;
  (* always_ready *) method Bit#(1) ctrl_lpbk;
  (* always_ready *) method Bit#(1) ctrl_enc_en;
  (* always_ready *) method Bit#(1) ctrl_prbs_en;
  (* always_ready *) method Bit#(1) ctrl_prbs_mode;
  (* always_ready *) method Bit#(1) ctrl_tx_k;
  (* always_ready *) method Bit#(8) txdata;
  (* always_ready *) method Action rxdata_val_in(Bit#(8) v);
  (* always_ready *) method Action rxdata_isk_in(Bit#(1) v);
  (* always_ready *) method Action rxdata_err_in(Bit#(1) v);
  (* always_ready *) method Action status_locked_in(Bit#(1) v);
  (* always_ready *) method Action status_err_cnt_in(Bit#(16) v);
  (* always_ready *) method Bool err_clr_clr_wr;   // 软件写过一次
endinterface

module mkSerdesRegs(SerdesRegsIfc#(aw, dw))
    provisos (Mul#(TDiv#(dw, 8), 8, dw), Add#(_a, 8, aw), Add#(_w0, 1, dw), Add#(_w1, 16, dw), Add#(_w2, 8, dw));

  Reg#(Bit#(1)) ctrl_en_r <- mkReg(0);
  Reg#(Bit#(1)) ctrl_lpbk_r <- mkReg(0);
  Reg#(Bit#(1)) ctrl_enc_en_r <- mkReg(1);
  Reg#(Bit#(1)) ctrl_prbs_en_r <- mkReg(0);
  Reg#(Bit#(1)) ctrl_prbs_mode_r <- mkReg(0);
  Reg#(Bit#(1)) ctrl_tx_k_r <- mkReg(0);
  Reg#(Bit#(8)) txdata_r <- mkReg(0);
  Wire#(Bit#(8)) rxdata_val_r <- mkDWire(0);
  Wire#(Bit#(1)) rxdata_isk_r <- mkDWire(0);
  Wire#(Bit#(1)) rxdata_err_r <- mkDWire(0);
  Wire#(Bit#(1)) status_locked_r <- mkDWire(0);
  Wire#(Bit#(16)) status_err_cnt_r <- mkDWire(0);
  Reg#(Bit#(1)) err_clr_clr_r <- mkReg(0);
  PulseWire err_clr_clr_mod <- mkPulseWire;

  RegIf#(aw, dw) rf = interface RegIf;
    method ActionValue#(RegRsp#(dw)) access(RegReq#(aw, dw) r);
      Bit#(dw) rd = 0;
      Bool err = True;   // 先假定未命中
      Bit#(8) off = truncate(r.addr);
      Bit#(16) offw = zeroExtend(off);
      Bit#(dw) wd = r.wdata;
      case (off)
        8'h00: begin err = False; Bit#(dw) cur = (zeroExtend(ctrl_en_r) << 0) |
                      (zeroExtend(ctrl_lpbk_r) << 1) |
                      (zeroExtend(ctrl_enc_en_r) << 2) |
                      (zeroExtend(ctrl_prbs_en_r) << 3) |
                      (zeroExtend(ctrl_prbs_mode_r) << 4) |
                      (zeroExtend(ctrl_tx_k_r) << 5);
               Bit#(dw) nw = applyStrb(cur, wd, r.wstrb);
               if (r.write) begin
                 ctrl_en_r <= nw[0:0];
                 ctrl_lpbk_r <= nw[1:1];
                 ctrl_enc_en_r <= nw[2:2];
                 ctrl_prbs_en_r <= nw[3:3];
                 ctrl_prbs_mode_r <= nw[4:4];
                 ctrl_tx_k_r <= nw[5:5];
               end else begin
                 rd = cur;
               end end
        8'h04: begin err = False; if (r.write) txdata_r <= truncate(applyStrb(zeroExtend(txdata_r), wd, r.wstrb));
               else rd = zeroExtend(txdata_r); end
        8'h08: begin err = False; Bit#(dw) cur = (zeroExtend(rxdata_val_r) << 0) |
                      (zeroExtend(rxdata_isk_r) << 8) |
                      (zeroExtend(rxdata_err_r) << 9);
               Bit#(dw) nw = applyStrb(cur, wd, r.wstrb);
               if (r.write) begin
               end else begin
                 rd = cur;
               end end
        8'h0C: begin err = False; Bit#(dw) cur = (zeroExtend(status_locked_r) << 0) |
                      (zeroExtend(status_err_cnt_r) << 1);
               Bit#(dw) nw = applyStrb(cur, wd, r.wstrb);
               if (r.write) begin
               end else begin
                 rd = cur;
               end end
        8'h10: begin err = False; if (r.write) err_clr_clr_r <= truncate(applyStrb(zeroExtend(err_clr_clr_r), wd, r.wstrb));
               if (r.write) err_clr_clr_mod.send(); end
        default: noAction;
      endcase
      return RegRsp { rdata: rd, err: err };
    endmethod
  endinterface;

  interface regs = rf;
  method Bit#(1) ctrl_en = ctrl_en_r;
  method Bit#(1) ctrl_lpbk = ctrl_lpbk_r;
  method Bit#(1) ctrl_enc_en = ctrl_enc_en_r;
  method Bit#(1) ctrl_prbs_en = ctrl_prbs_en_r;
  method Bit#(1) ctrl_prbs_mode = ctrl_prbs_mode_r;
  method Bit#(1) ctrl_tx_k = ctrl_tx_k_r;
  method Bit#(8) txdata = txdata_r;
  method Action rxdata_val_in(Bit#(8) v); rxdata_val_r <= v; endmethod
  method Action rxdata_isk_in(Bit#(1) v); rxdata_isk_r <= v; endmethod
  method Action rxdata_err_in(Bit#(1) v); rxdata_err_r <= v; endmethod
  method Action status_locked_in(Bit#(1) v); status_locked_r <= v; endmethod
  method Action status_err_cnt_in(Bit#(16) v); status_err_cnt_r <= v; endmethod
  method Bool err_clr_clr_wr = err_clr_clr_mod;
endmodule

endpackage
