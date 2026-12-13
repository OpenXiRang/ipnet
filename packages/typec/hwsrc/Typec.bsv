package Typec;

import RegIf::*;
import TypecRegs::*;

typedef struct {
  String role;
  Bool   pd3;
} TypecCfg;

interface TypecPins;
  (* always_ready, result = "cc_tx_o" *)  method Bit#(1) cc_tx_o;
  (* always_ready, result = "cc_tx_oe" *) method Bit#(1) cc_tx_oe;
  (* always_ready, result = "cc_sel" *)   method Bit#(1) cc_sel;
  (* always_ready, result = "rp_en" *)    method Bit#(1) rp_en;
  (* always_ready, result = "rd_en" *)    method Bit#(1) rd_en;
  (* always_ready, always_enabled, prefix = "" *)
  method Action inputs((* port = "cc_rx_i" *) Bit#(1) cc_rx_i,
                       (* port = "cc1_v" *)   Bit#(1) cc1_v,
                       (* port = "cc2_v" *)   Bit#(1) cc2_v);
endinterface

interface TypecIfc#(numeric type aw, numeric type dw, numeric type div);
  interface RegIf#(aw, dw) regs;
  interface TypecPins      cc;
  (* always_ready *) method Bool irq;
endinterface

module mkTypec#(TypecCfg cfg)(TypecIfc#(aw, dw, div))
    provisos (Mul#(TDiv#(dw, 8), 8, dw), Add#(_a, 8, aw),
              Add#(_b, 1, dw), Add#(_c, 16, dw), Add#(_d, 32, dw));

  TypecRegsIfc#(aw, dw) r <- mkTypecRegs;

  Integer halfCell = valueOf(div);
  Integer fullCell = 2 * valueOf(div);
  Integer thresh   = valueOf(div) + (valueOf(div) / 2);

  function Bit#(5) enc4b5b(Bit#(4) n);
    case (n)
      4'h0: return 5'b11110;
      4'h1: return 5'b01001;
      4'h2: return 5'b10100;
      4'h3: return 5'b10101;
      4'h4: return 5'b01010;
      4'h5: return 5'b01011;
      4'h6: return 5'b01110;
      4'h7: return 5'b01111;
      4'h8: return 5'b10010;
      4'h9: return 5'b10011;
      4'hA: return 5'b10110;
      4'hB: return 5'b10111;
      4'hC: return 5'b11010;
      4'hD: return 5'b11011;
      4'hE: return 5'b11100;
      4'hF: return 5'b11101;
    endcase
  endfunction

  function Tuple2#(Bool, Bit#(4)) dec5b4b(Bit#(5) s);
    case (s)
      5'b11110: return tuple2(True, 4'h0);
      5'b01001: return tuple2(True, 4'h1);
      5'b10100: return tuple2(True, 4'h2);
      5'b10101: return tuple2(True, 4'h3);
      5'b01010: return tuple2(True, 4'h4);
      5'b01011: return tuple2(True, 4'h5);
      5'b01110: return tuple2(True, 4'h6);
      5'b01111: return tuple2(True, 4'h7);
      5'b10010: return tuple2(True, 4'h8);
      5'b10011: return tuple2(True, 4'h9);
      5'b10110: return tuple2(True, 4'hA);
      5'b10111: return tuple2(True, 4'hB);
      5'b11010: return tuple2(True, 4'hC);
      5'b11011: return tuple2(True, 4'hD);
      5'b11100: return tuple2(True, 4'hE);
      5'b11101: return tuple2(True, 4'hF);
      default:  return tuple2(False, 4'h0);
    endcase
  endfunction

  function Bit#(32) crc32StepByte(Bit#(32) crc, Bit#(8) b);
    Bit#(32) c = crc ^ zeroExtend(b);
    for (Integer i = 0; i < 8; i = i + 1)
      c = (c[0] == 1) ? ((c >> 1) ^ 32'hEDB88320) : (c >> 1);
    return c;
  endfunction

  function Bit#(32) pdCrc32(Bit#(16) hdr, Bit#(32) dat);
    Bit#(32) c = 32'hFFFF_FFFF;
    c = crc32StepByte(c, hdr[7:0]);
    c = crc32StepByte(c, hdr[15:8]);
    c = crc32StepByte(c, dat[7:0]);
    c = crc32StepByte(c, dat[15:8]);
    c = crc32StepByte(c, dat[23:16]);
    c = crc32StepByte(c, dat[31:24]);
    return ~c;
  endfunction

  Reg#(Bool)      txBusy   <- mkReg(False);
  Reg#(Bit#(141)) txBits   <- mkReg(0);
  Reg#(UInt#(8))  txBitIdx <- mkReg(0);
  Reg#(UInt#(8))  txDiv    <- mkReg(0);
  Reg#(Bit#(1))   txOutR   <- mkReg(1);
  Reg#(Bit#(1))   txOeR    <- mkReg(0);
  Reg#(Bool)      txDoneEv <- mkReg(False);

  Reg#(Bool)      rxActive <- mkReg(False);
  Reg#(Bool)      rxHalf   <- mkReg(False);
  Reg#(Bool)      rxGotSop <- mkReg(False);
  Reg#(UInt#(8))  rxGap    <- mkReg(0);
  Reg#(UInt#(8))  rxSymCnt <- mkReg(0);
  Reg#(Bit#(1))   rxPrev   <- mkReg(1);
  Reg#(Bit#(125)) rxSh     <- mkReg(0);
  Reg#(Bit#(16))  rxHdrR   <- mkReg(0);
  Reg#(Bit#(32))  rxDataR  <- mkReg(0);
  Reg#(Bool)      rxValidR <- mkReg(False);
  Reg#(Bool)      crcOkR   <- mkReg(False);
  Reg#(Bool)      rxDoneEv <- mkReg(False);

  Reg#(Bool)      prevAtt  <- mkReg(False);
  Reg#(Bool)      ccChgEv  <- mkReg(False);

  Reg#(Bool)      txPend[2]  <- mkCReg(2, False);
  Reg#(Bool)      injPend[2] <- mkCReg(2, False);

  Wire#(Bit#(1))  ccRxIn <- mkBypassWire;
  Wire#(Bit#(1))  cc1In  <- mkBypassWire;
  Wire#(Bit#(1))  cc2In  <- mkBypassWire;

  Bool attached = (cc1In == 1) || (cc2In == 1);
  Bool orient   = (cc2In == 1) && (cc1In == 0);

  rule mark;
    if (r.ctrl_tx_start_wr && r.ctrl_tx_start_wr_val == 1) txPend[1] <= True;
    if (r.irq_set_wr && r.irq_set_wr_val == 1) injPend[1] <= True;
  endrule

  rule show;
    Bit#(2) roleBits = (cfg.role == "drp") ? 2'd2 : ((cfg.role == "source") ? 2'd1 : 2'd0);
    r.rx_hdr_in(rxHdrR);
    r.rx_data_in(rxDataR);
    r.sts_tx_busy_in(pack(txBusy));
    r.sts_rx_valid_in(pack(rxValidR));
    r.sts_crc_ok_in(pack(crcOkR));
    r.sts_attached_in(pack(attached));
    r.sts_orient_in(pack(orient));
    if (txDoneEv || injPend[0]) r.sts_tx_done_set(1);
    if (rxDoneEv) r.sts_rx_done_set(1);
    if (ccChgEv) r.sts_cc_chg_set(1);
    r.arch_id_in(32'h0600_0032);
    r.cap_in({29'b0, pack(cfg.pd3), roleBits});
    r.version_in(32'h0003_0000);
  endrule

  rule step;
    Bool ntxDone = False;
    Bool nrxDone = False;

    if (r.ctrl_en == 0) begin
      txBusy   <= False;
      txOeR    <= 0;
      txOutR   <= 1;
      rxActive <= False;
      rxHalf   <= False;
      rxGotSop <= False;
    end else begin
      // BMC TX
      if (!txBusy && txPend[0]) begin
        Bit#(32) crc = pdCrc32(r.tx_hdr, r.tx_data);
        Bit#(16) pre = 16'hAAAA;
        Bit#(20) sop = {5'b10001, 5'b11000, 5'b11000, 5'b11000};
        Bit#(60) pay = {
          enc4b5b(r.tx_data[31:28]), enc4b5b(r.tx_data[27:24]),
          enc4b5b(r.tx_data[23:20]), enc4b5b(r.tx_data[19:16]),
          enc4b5b(r.tx_data[15:12]), enc4b5b(r.tx_data[11:8]),
          enc4b5b(r.tx_data[7:4]),   enc4b5b(r.tx_data[3:0]),
          enc4b5b(r.tx_hdr[15:12]),  enc4b5b(r.tx_hdr[11:8]),
          enc4b5b(r.tx_hdr[7:4]),    enc4b5b(r.tx_hdr[3:0])
        };
        Bit#(40) crcSym = {
          enc4b5b(crc[31:28]), enc4b5b(crc[27:24]),
          enc4b5b(crc[23:20]), enc4b5b(crc[19:16]),
          enc4b5b(crc[15:12]), enc4b5b(crc[11:8]),
          enc4b5b(crc[7:4]),   enc4b5b(crc[3:0])
        };
        Bit#(5) eop = 5'b01101;
        txBits   <= {eop, crcSym, pay, sop, pre};
        txBusy   <= True;
        txBitIdx <= 0;
        txDiv    <= 0;
        txOeR    <= 1;
      end else if (txBusy) begin
        if (txBitIdx == 141) begin
          txOutR  <= ~txOutR;
          txBusy  <= False;
          txOeR   <= 0;
          ntxDone = True;
        end else begin
          if (txDiv == 0) begin
            txOutR <= ~txOutR;
          end else if (txDiv == fromInteger(halfCell) && txBits[0] == 1) begin
            txOutR <= ~txOutR;
          end

          if (txDiv == fromInteger(fullCell - 1)) begin
            txDiv    <= 0;
            txBits   <= txBits >> 1;
            txBitIdx <= txBitIdx + 1;
          end else begin
            txDiv <= txDiv + 1;
          end
        end
      end

      // BMC RX
      Bit#(1) rxLine = (r.ctrl_lpbk == 1) ? txOutR : ccRxIn;
      Bool edgeSeen = (rxLine != rxPrev);
      rxPrev <= rxLine;

      Bool hasBit = False;
      Bit#(1) decBit = 0;

      if (!rxActive) begin
        if (edgeSeen) begin
          rxActive <= True;
          rxHalf   <= False;
          rxGap    <= 0;
        end
      end else if (edgeSeen) begin
        if (rxGap < fromInteger(thresh)) begin
          if (!rxHalf) begin
            rxHalf <= True;
          end else begin
            rxHalf <= False;
            hasBit = True;
            decBit = 1;
          end
        end else begin
          rxHalf <= False;
          hasBit = True;
          decBit = 0;
        end
        rxGap <= 0;
      end else begin
        if (rxGap >= fromInteger(3 * halfCell)) begin
          rxActive <= False;
          rxHalf   <= False;
          rxGotSop <= False;
        end else begin
          rxGap <= rxGap + 1;
        end
      end

      if (hasBit) begin
        Bit#(125) nsh = {decBit, rxSh[124:1]};
        rxSh <= nsh;
        if (!rxGotSop) begin
          if (nsh[124:105] == {5'b10001, 5'b11000, 5'b11000, 5'b11000}) begin
            rxGotSop <= True;
            rxSymCnt <= 0;
          end
        end else if (rxSymCnt == 104) begin
          rxGotSop <= False;
          Bool ok = (nsh[124:120] == 5'b01101);
          Bit#(16) rh = 0;
          Bit#(32) rd = 0;
          Bit#(32) rc = 0;
          for (Integer i = 0; i < 4; i = i + 1) begin
            match {.v, .nib} = dec5b4b(nsh[20 + i * 5 + 4 : 20 + i * 5]);
            ok = ok && v;
            rh[i * 4 + 3 : i * 4] = nib;
          end
          for (Integer i = 0; i < 8; i = i + 1) begin
            match {.v, .nib} = dec5b4b(nsh[40 + i * 5 + 4 : 40 + i * 5]);
            ok = ok && v;
            rd[i * 4 + 3 : i * 4] = nib;
          end
          for (Integer i = 0; i < 8; i = i + 1) begin
            match {.v, .nib} = dec5b4b(nsh[80 + i * 5 + 4 : 80 + i * 5]);
            ok = ok && v;
            rc[i * 4 + 3 : i * 4] = nib;
          end
          Bit#(32) expCrc = pdCrc32(rh, rd);
          rxHdrR   <= rh;
          rxDataR  <= rd;
          rxValidR <= ok;
          crcOkR   <= ok && (rc == expCrc);
          nrxDone   = True;
        end else begin
          rxSymCnt <= rxSymCnt + 1;
        end
      end
    end

    prevAtt  <= attached;
    ccChgEv  <= (prevAtt != attached);
    txDoneEv <= ntxDone;
    rxDoneEv <= nrxDone;
    txPend[0]  <= False;
    injPend[0] <= False;
  endrule

  interface regs = r.regs;

  interface TypecPins cc;
    method Bit#(1) cc_tx_o  = txOutR;
    method Bit#(1) cc_tx_oe = txOeR;
    method Bit#(1) cc_sel   = r.ctrl_cc_sel;
    method Bit#(1) rp_en    = (cfg.role == "sink") ? 0 : r.ctrl_rp_en;
    method Bit#(1) rd_en    = (cfg.role == "source") ? 0 : r.ctrl_rd_en;
    method Action inputs(Bit#(1) cc_rx_i, Bit#(1) cc1_v, Bit#(1) cc2_v);
      ccRxIn <= cc_rx_i;
      cc1In  <= cc1_v;
      cc2In  <= cc2_v;
    endmethod
  endinterface

  method Bool irq = (r.ctrl_irq_en == 1) && ((r.sts_tx_done == 1) || (r.sts_rx_done == 1) || (r.sts_cc_chg == 1));
endmodule

endpackage
