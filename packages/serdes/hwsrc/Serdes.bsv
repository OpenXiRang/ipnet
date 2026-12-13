package Serdes;

import RegIf::*;
import SerdesRegs::*;
import Code8b10b::*;
import Prbs::*;

typedef struct {
  Bool prbs;
  Bool code8b10b;
} SerdesCfg;

interface SerdesPins#(numeric type w);
  (* always_ready, result = "tx_data" *) method Bit#(w) tx_data;
  (* always_ready, always_enabled, prefix = "" *)
  method Action rx_data((* port = "rx_data" *) Bit#(w) d);
endinterface

interface SerdesIfc#(numeric type aw, numeric type dw, numeric type w);
  interface RegIf#(aw, dw) regs;
  interface SerdesPins#(w) pins;
endinterface

module mkSerdes#(SerdesCfg cfg)(SerdesIfc#(aw, dw, w))
    provisos (Mul#(TDiv#(dw, 8), 8, dw),
              Add#(_a, 8, aw), Add#(_b, 1, dw), Add#(_c, 8, dw), Add#(_d, 17, dw),
              Add#(_e, 8, w), Add#(_f, w, 16), Add#(_g, 16, dw), Add#(_h, 32, dw));

  SerdesRegsIfc#(aw, dw) r <- mkSerdesRegs;

  Wire#(Bit#(w)) rxPin <- mkBypassWire;
  Reg#(Bit#(10)) txSym <- mkReg(10'h0FA);
  Reg#(Bit#(1))  txRd  <- mkReg(0);
  Reg#(Bit#(1))  rxRd  <- mkReg(0);
  Reg#(Bit#(8))  rxDat <- mkReg(0);
  Reg#(Bool)     rxK   <- mkReg(False);
  Reg#(Bool)     rxErr <- mkReg(False);
  Reg#(Bool)     locked <- mkReg(False);
  Reg#(Bit#(15)) prbsTx <- mkReg(15'h7FFF);
  Reg#(Bit#(15)) prbsRx <- mkReg(15'h7FFF);
  Reg#(Bit#(2))  prbsSync <- mkReg(0);
  Reg#(Bit#(8))  prbsPrev <- mkReg(0);
  Reg#(Bit#(16)) errCnt <- mkReg(0);
  Reg#(Bool)     clrPend[2] <- mkCReg(2, False);

  rule latch_clr (r.err_clr_clr_wr);
    clrPend[1] <= True;
  endrule

  rule step;
    Bool en = r.ctrl_en == 1;
    Bool lpbk = r.ctrl_lpbk == 1;
    Bool encEn = cfg.code8b10b && (r.ctrl_enc_en == 1) && (valueOf(w) == 10);
    Bool prbsEn = cfg.prbs && (r.ctrl_prbs_en == 1);
    Bool prbs15 = r.ctrl_prbs_mode == 1;

    Bit#(8) rawByte = r.txdata;
    Bit#(15) nPrbsTx = prbsTx;
    if (en && prbsEn) begin
      if (prbs15) begin
        let p = prbs15Next(prbsTx);
        nPrbsTx = tpl_1(p);
        rawByte = tpl_2(p);
      end else begin
        let p = prbs7Next(truncate(prbsTx));
        nPrbsTx = zeroExtend(tpl_1(p));
        rawByte = tpl_2(p);
      end
    end
    prbsTx <= nPrbsTx;

    Bit#(10) nTx = zeroExtend(rawByte);
    Bit#(1) nTxRd = txRd;
    if (en && encEn) begin
      EncOut eo = encode8b10b(rawByte, r.ctrl_tx_k == 1, txRd);
      nTx = eo.sym;
      nTxRd = eo.rd;
    end
    txSym <= nTx;
    txRd  <= nTxRd;

    Bit#(16) rxWide = zeroExtend(rxPin);
    Bit#(10) rxIn = lpbk ? txSym : truncate(rxWide);

    Bit#(8) decByte = rxIn[7:0];
    Bool isK = False;
    Bool decErr = False;
    Bit#(1) nRxRd = rxRd;
    Bool nLocked = locked;
    if (en && encEn) begin
      DecOut do_ = decode8b10b(rxIn, rxRd);
      decByte = do_.dat;
      isK = do_.isk;
      decErr = do_.err;
      nRxRd = do_.rd;
      if (isK285(rxIn)) nLocked = True;
    end
    rxDat <= decByte;
    rxK   <= isK;
    rxErr <= decErr;
    rxRd  <= nRxRd;
    locked <= en ? nLocked : False;

    Bit#(16) nErrCnt = clrPend[0] ? 0 : errCnt;
    if (en && prbsEn) begin
      Bit#(8) expByte = 0;
      Bit#(15) nPrbsRx = prbsRx;
      if (prbs15) begin
        let p = prbs15Next(prbsRx);
        nPrbsRx = tpl_1(p);
        expByte = tpl_2(p);
      end else begin
        let p = prbs7Next(truncate(prbsRx));
        nPrbsRx = zeroExtend(tpl_1(p));
        expByte = tpl_2(p);
      end
      if (prbsSync < 2) begin
        prbsPrev <= decByte;
        if (decByte != 0) begin
          prbsRx <= prbs15 ? {prbsPrev[6:0], decByte} : zeroExtend(decByte[6:0]);
          prbsSync <= prbsSync + 1;
        end
      end else begin
        prbsRx <= nPrbsRx;
        if (decByte != expByte && !clrPend[0]) nErrCnt = nErrCnt + 1;
      end
    end else begin
      prbsSync <= 0;
    end
    if (decErr && !clrPend[0]) nErrCnt = nErrCnt + 1;
    errCnt <= nErrCnt;
    clrPend[0] <= False;
  endrule

  rule show;
    r.rxdata_val_in(rxDat);
    r.rxdata_isk_in(rxK ? 1 : 0);
    r.rxdata_err_in(rxErr ? 1 : 0);
    r.status_locked_in(locked ? 1 : 0);
    r.status_err_cnt_in(errCnt);
    r.arch_id_in(32'h0600_0034);
    r.cap_in({29'b0, pack(valueOf(w) == 10), pack(cfg.code8b10b), pack(cfg.prbs)});
    r.version_in(32'h0003_0000);
  endrule

  interface regs = r.regs;
  interface SerdesPins pins;
    method Bit#(w) tx_data = truncate(Bit#(16)'(zeroExtend(txSym)));
    method Action rx_data(Bit#(w) d); rxPin._write(d); endmethod
  endinterface
endmodule

endpackage
