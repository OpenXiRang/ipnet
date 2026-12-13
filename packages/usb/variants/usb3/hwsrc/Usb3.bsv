package Usb3;

import RegIf::*;
import Usb3Regs::*;

typedef struct {
  String mode;
  Bool   scrambler;
  String gen;
} Usb3Cfg;

interface Usb3PipePins;
  (* always_ready, result = "tx_data" *)     method Bit#(16) tx_data;
  (* always_ready, result = "tx_datak" *)    method Bit#(2)  tx_datak;
  (* always_ready, result = "tx_elecidle" *) method Bit#(1)  tx_elecidle;
  (* always_ready, result = "powerdown" *)   method Bit#(2)  powerdown;
  (* always_ready, always_enabled, prefix = "" *)
  method Action phy((* port = "rx_data" *)     Bit#(16) rx_data,
                    (* port = "rx_datak" *)    Bit#(2)  rx_datak,
                    (* port = "rx_valid" *)    Bit#(1)  rx_valid,
                    (* port = "rx_elecidle" *) Bit#(1)  rx_elecidle,
                    (* port = "phy_status" *)  Bit#(1)  phy_status);
endinterface

interface Usb3Ifc#(numeric type aw, numeric type dw, numeric type fifoDepth);
  interface RegIf#(aw, dw) regs;
  interface Usb3PipePins   pipe;
  (* always_ready *) method Bool irq;
endinterface

typedef enum { RxDetect, Polling, U0, Recovery } LtssmSt deriving (Bits, Eq);

module mkUsb3#(Usb3Cfg cfg)(Usb3Ifc#(aw, dw, fifoDepth))
    provisos (Mul#(TDiv#(dw, 8), 8, dw), Add#(_a, 8, aw),
              Add#(_b, 1, dw), Add#(_c, 3, dw), Add#(_d, 32, dw));

  Usb3RegsIfc#(aw, dw) r <- mkUsb3Regs;

  function Tuple2#(Bit#(16), Bit#(16)) usb3Scram16(Bit#(16) lfsr);
    Bit#(16) s = lfsr;
    Bit#(16) mask = 0;
    for (Integer i = 0; i < 16; i = i + 1) begin
      mask[i] = s[15];
      Bit#(1) fb = s[15];
      s = {s[14:0], 1'b0} ^ (fb == 1 ? 16'h0039 : 16'h0000);
    end
    return tuple2(s, mask);
  endfunction

  function Tuple2#(Bit#(23), Bit#(16)) usb3Scram23(Bit#(23) lfsr);
    Bit#(23) s = lfsr;
    Bit#(16) mask = 0;
    for (Integer i = 0; i < 16; i = i + 1) begin
      mask[i] = s[22];
      Bit#(1) fb = s[22];
      s = {s[21:0], 1'b0} ^ (fb == 1 ? 23'h210125 : 23'h000000);
    end
    return tuple2(s, mask);
  endfunction

  function Bit#(16) crc16Step16(Bit#(16) c, Bit#(16) d);
    Bit#(16) crc = c;
    for (Integer i = 0; i < 16; i = i + 1) begin
      Bit#(1) fb = crc[15] ^ d[i];
      crc = {crc[14:0], 1'b0} ^ (fb == 1 ? 16'h1021 : 16'h0000);
    end
    return crc;
  endfunction

  function Bit#(16) pktCrc16(Bit#(32) hdr, Bit#(32) dat);
    Bit#(16) c = 16'hFFFF;
    c = crc16Step16(c, hdr[15:0]);
    c = crc16Step16(c, hdr[31:16]);
    c = crc16Step16(c, dat[15:0]);
    c = crc16Step16(c, dat[31:16]);
    return ~c;
  endfunction

  Bool     isGen2    = (cfg.gen == "gen2");
  Bit#(23) scramSeed = isGen2 ? 23'h1DBFB2 : 23'h00FFFF;
  Bit#(2)  osSync    = isGen2 ? 2'b10 : 2'b11;
  Bit#(2)  datSync   = isGen2 ? 2'b01 : 2'b00;

  Reg#(LtssmSt)   ltssm    <- mkReg(RxDetect);
  Reg#(Bit#(23))  txLfsr   <- mkReg(scramSeed);
  Reg#(Bit#(23))  rxLfsr   <- mkReg(scramSeed);
  Reg#(Bit#(16))  txDatR   <- mkReg(16'h0000);
  Reg#(Bit#(2))   txKR     <- mkReg(2'b00);
  Reg#(Bit#(1))   txIdleR  <- mkReg(1);
  Reg#(Bit#(2))   pwrR     <- mkReg(2'b10);

  Reg#(UInt#(4))  txPh     <- mkReg(0);
  Reg#(Bool)      txBusy   <- mkReg(False);
  Reg#(Bit#(32))  txHdrLat <- mkReg(0);
  Reg#(Bit#(32))  txDatLat <- mkReg(0);

  Reg#(UInt#(4))  rxPh     <- mkReg(0);
  Reg#(Bit#(16))  rxH0     <- mkReg(0);
  Reg#(Bit#(16))  rxH1     <- mkReg(0);
  Reg#(Bit#(16))  rxD0     <- mkReg(0);
  Reg#(Bit#(16))  rxD1     <- mkReg(0);
  Reg#(Bit#(32))  rxHdrR   <- mkReg(0);
  Reg#(Bit#(32))  rxDatR   <- mkReg(0);
  Reg#(Bool)      rxValidR <- mkReg(False);
  Reg#(Bool)      crcOkR   <- mkReg(False);
  Reg#(Bool)      pktEv    <- mkReg(False);
  Reg#(Bool)      linkEv   <- mkReg(False);

  Reg#(Bool)      sendPend[2] <- mkCReg(2, False);
  Reg#(Bool)      rstPend[2]  <- mkCReg(2, False);
  Reg#(Bool)      injPend[2]  <- mkCReg(2, False);

  Wire#(Bit#(16)) phyRxD   <- mkBypassWire;
  Wire#(Bit#(2))  phyRxK   <- mkBypassWire;
  Wire#(Bit#(1))  phyRxV   <- mkBypassWire;
  Wire#(Bit#(1))  phyRxId  <- mkBypassWire;
  Wire#(Bit#(1))  phySts   <- mkBypassWire;

  rule mark;
    if (r.ctrl_tx_send_wr && r.ctrl_tx_send_wr_val == 1) sendPend[1] <= True;
    if (r.ctrl_link_rst_wr && r.ctrl_link_rst_wr_val == 1) rstPend[1] <= True;
    if (r.irq_set_wr && r.irq_set_wr_val == 1) injPend[1] <= True;
  endrule

  rule show;
    Bit#(3) stBits = (ltssm == U0) ? 3'd2 : ((ltssm == Polling) ? 3'd1 : ((ltssm == Recovery) ? 3'd3 : 3'd0));
    r.rx_hdr_in(rxHdrR);
    r.rx_data_in(rxDatR);
    r.sts_ltssm_in(stBits);
    r.sts_link_up_in(pack(ltssm == U0));
    r.sts_tx_busy_in(pack(txBusy));
    r.sts_rx_valid_in(pack(rxValidR));
    r.sts_crc_ok_in(pack(crcOkR));
    if (pktEv || injPend[0]) r.sts_pkt_rx_set(1);
    if (linkEv) r.sts_link_chg_set(1);
    r.arch_id_in(32'h0600_0031);
    r.cap_in({29'b0, pack(isGen2), pack(cfg.scrambler), pack(cfg.mode == "host")});
    r.version_in(isGen2 ? 32'h0003_0100 : 32'h0003_0000);
  endrule

  rule step;
    Bool nPktEv = False;
    Bool nLinkEv = False;
    Bool scrOn = cfg.scrambler && (r.ctrl_scr_en == 1);

    if (r.ctrl_en == 0) begin
      ltssm   <= RxDetect;
      txIdleR <= 1;
      pwrR    <= 2'b10;
      txBusy  <= False;
      txPh    <= 0;
      rxPh    <= 0;
      txLfsr  <= scramSeed;
      rxLfsr  <= scramSeed;
    end else begin
      if (rstPend[0]) begin
        ltssm   <= Recovery;
        txBusy  <= False;
        txPh    <= 0;
        rxPh    <= 0;
        nLinkEv = True;
      end else case (ltssm)
        RxDetect: begin
          pwrR    <= 2'b00;
          txIdleR <= 1;
          if (phySts == 1 || phyRxId == 0 || r.ctrl_lpbk == 1) begin
            ltssm   <= Polling;
            nLinkEv = True;
          end
        end
        Polling: begin
          txIdleR <= 0;
          txDatR  <= 16'h4ABC; // D10.2 + K28.5
          txKR    <= 2'b01;
          txLfsr  <= scramSeed;
          if (phyRxV == 1 || r.ctrl_lpbk == 1) begin
            ltssm   <= U0;
            nLinkEv = True;
          end
        end
        Recovery: begin
          txIdleR <= 0;
          txDatR  <= 16'h4ABC;
          txKR    <= 2'b01;
          ltssm   <= Polling;
        end
        U0: begin
          txIdleR <= 0;
          // TX framing
          if (!txBusy && sendPend[0]) begin
            txBusy   <= True;
            txPh     <= 0;
            txHdrLat <= r.tx_hdr;
            txDatLat <= r.tx_data;
          end else if (txBusy) begin
            Bit#(16) raw = 0;
            Bit#(2)  dk  = 2'b00;
            case (txPh)
              0: begin raw = 16'hFBBC; dk = osSync; txLfsr <= scramSeed; end
              1: begin raw = txHdrLat[15:0]; dk = datSync; end
              2: begin raw = txHdrLat[31:16]; dk = datSync; end
              3: begin raw = txDatLat[15:0]; dk = datSync; end
              4: begin raw = txDatLat[31:16]; dk = datSync; end
              5: begin raw = pktCrc16(txHdrLat, txDatLat); dk = datSync; end
              default: begin raw = 16'hFDFD; dk = osSync; end
            endcase
            if (dk == datSync && scrOn) begin
              if (isGen2) begin
                match {.nl, .mk} = usb3Scram23(txLfsr);
                txLfsr <= nl;
                txDatR <= raw ^ mk;
              end else begin
                match {.nl, .mk} = usb3Scram16(truncate(txLfsr));
                txLfsr <= zeroExtend(nl);
                txDatR <= raw ^ mk;
              end
            end else begin
              txDatR <= raw;
            end
            txKR <= dk;
            if (txPh == 6) txBusy <= False;
            else txPh <= txPh + 1;
          end else begin
            txDatR <= 16'h0000;
            txKR   <= datSync;
          end

          // RX framing
          Bit#(16) inD = (r.ctrl_lpbk == 1) ? txDatR : phyRxD;
          Bit#(2)  inK = (r.ctrl_lpbk == 1) ? txKR   : phyRxK;
          Bool     inV = (r.ctrl_lpbk == 1) ? True   : (phyRxV == 1);
          if (inV) begin
            if (inK == osSync && inD == 16'hFBBC) begin
              rxPh   <= 1;
              rxLfsr <= scramSeed;
            end else if (rxPh >= 1 && rxPh <= 5 && inK == datSync) begin
              Bit#(16) dec = inD;
              if (scrOn) begin
                if (isGen2) begin
                  match {.nl, .mk} = usb3Scram23(rxLfsr);
                  rxLfsr <= nl;
                  dec = inD ^ mk;
                end else begin
                  match {.nl, .mk} = usb3Scram16(truncate(rxLfsr));
                  rxLfsr <= zeroExtend(nl);
                  dec = inD ^ mk;
                end
              end
              case (rxPh)
                1: rxH0 <= dec;
                2: rxH1 <= dec;
                3: rxD0 <= dec;
                4: rxD1 <= dec;
                5: begin
                  Bit#(32) rh = {rxH1, rxH0};
                  Bit#(32) rd = {rxD1, rxD0};
                  rxHdrR   <= rh;
                  rxDatR   <= rd;
                  rxValidR <= True;
                  crcOkR   <= (dec == pktCrc16(rh, rd));
                  nPktEv    = True;
                  rxPh     <= 0;
                end
              endcase
              if (rxPh < 5) rxPh <= rxPh + 1;
            end
          end
        end
      endcase
    end

    pktEv  <= nPktEv;
    linkEv <= nLinkEv;
    sendPend[0] <= False;
    rstPend[0]  <= False;
    injPend[0]  <= False;
  endrule

  interface regs = r.regs;

  interface Usb3PipePins pipe;
    method Bit#(16) tx_data     = txDatR;
    method Bit#(2)  tx_datak    = txKR;
    method Bit#(1)  tx_elecidle = txIdleR;
    method Bit#(2)  powerdown   = pwrR;
    method Action phy(Bit#(16) rx_data, Bit#(2) rx_datak, Bit#(1) rx_valid, Bit#(1) rx_elecidle, Bit#(1) phy_status);
      phyRxD  <= rx_data;
      phyRxK  <= rx_datak;
      phyRxV  <= rx_valid;
      phyRxId <= rx_elecidle;
      phySts  <= phy_status;
    endmethod
  endinterface

  method Bool irq = (r.ctrl_irq_en == 1) && ((r.sts_pkt_rx == 1) || (r.sts_link_chg == 1));
endmodule

endpackage
