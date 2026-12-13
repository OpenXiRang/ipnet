package Pcie;

import RegIf::*;
import PcieRegs::*;

typedef struct {
  String role;
  Bool   msi;
  String gen;
} PcieCfg;

interface PciePipePins;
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

interface PcieIfc#(numeric type aw, numeric type dw, numeric type barSizeBits);
  interface RegIf#(aw, dw) regs;
  interface PciePipePins   pipe;
  (* always_ready *) method Bool irq;
endinterface

typedef enum { Detect, Polling, Config, L0, Recovery } LtssmSt deriving (Bits, Eq);

module mkPcie#(PcieCfg cfg)(PcieIfc#(aw, dw, barSizeBits))
    provisos (Mul#(TDiv#(dw, 8), 8, dw), Add#(_a, 8, aw),
              Add#(_b, 1, dw), Add#(_c, 3, dw), Add#(_d, 32, dw));

  PcieRegsIfc#(aw, dw) r <- mkPcieRegs;

  function Bit#(32) crc32Step16(Bit#(32) c, Bit#(16) d);
    Bit#(32) crc = c;
    for (Integer i = 0; i < 16; i = i + 1) begin
      Bit#(1) fb = crc[0] ^ d[i];
      crc = {1'b0, crc[31:1]} ^ (fb == 1 ? 32'hEDB88320 : 32'h00000000);
    end
    return crc;
  endfunction

  function Bit#(32) tlpCrc32(Bit#(32) h0, Bit#(32) h1, Bit#(32) h2, Bit#(32) dat);
    Bit#(32) c = 32'hFFFFFFFF;
    c = crc32Step16(c, h0[15:0]);
    c = crc32Step16(c, h0[31:16]);
    c = crc32Step16(c, h1[15:0]);
    c = crc32Step16(c, h1[31:16]);
    c = crc32Step16(c, h2[15:0]);
    c = crc32Step16(c, h2[31:16]);
    c = crc32Step16(c, dat[15:0]);
    c = crc32Step16(c, dat[31:16]);
    return ~c;
  endfunction

  Bool     isGen2  = (cfg.gen == "gen2");
  Bit#(32) barMask = ~((32'd1 << valueOf(barSizeBits)) - 32'd1);

  Reg#(LtssmSt)   ltssm    <- mkReg(Detect);
  Reg#(Bit#(16))  txDatR   <- mkReg(16'h0000);
  Reg#(Bit#(2))   txKR     <- mkReg(2'b00);
  Reg#(Bit#(1))   txIdleR  <- mkReg(1);
  Reg#(Bit#(2))   pwrR     <- mkReg(2'b10);

  Reg#(UInt#(4))  txPh     <- mkReg(0);
  Reg#(Bool)      txBusy   <- mkReg(False);
  Reg#(Bit#(32))  txH0Lat  <- mkReg(0);
  Reg#(Bit#(32))  txH1Lat  <- mkReg(0);
  Reg#(Bit#(32))  txH2Lat  <- mkReg(0);
  Reg#(Bit#(32))  txDatLat <- mkReg(0);

  Reg#(UInt#(4))  rxPh     <- mkReg(0);
  Reg#(Bit#(16))  rxH0L    <- mkReg(0);
  Reg#(Bit#(16))  rxH0H    <- mkReg(0);
  Reg#(Bit#(16))  rxH1L    <- mkReg(0);
  Reg#(Bit#(16))  rxH1H    <- mkReg(0);
  Reg#(Bit#(16))  rxH2L    <- mkReg(0);
  Reg#(Bit#(16))  rxH2H    <- mkReg(0);
  Reg#(Bit#(16))  rxDL     <- mkReg(0);
  Reg#(Bit#(16))  rxDH     <- mkReg(0);
  Reg#(Bit#(16))  rxCrcL   <- mkReg(0);

  Reg#(Bit#(32))  rxHdr0R  <- mkReg(0);
  Reg#(Bit#(32))  rxHdr1R  <- mkReg(0);
  Reg#(Bit#(32))  rxHdr2R  <- mkReg(0);
  Reg#(Bit#(32))  rxDatR   <- mkReg(0);
  Reg#(Bool)      rxValidR <- mkReg(False);
  Reg#(Bool)      lcrcOkR  <- mkReg(False);
  Reg#(Bool)      tlpEv    <- mkReg(False);
  Reg#(Bool)      linkEv   <- mkReg(False);
  Reg#(Bool)      msiEv    <- mkReg(False);

  Reg#(Bool)      sendPend[2] <- mkCReg(2, False);
  Reg#(Bool)      rstPend[2]  <- mkCReg(2, False);
  Reg#(Bool)      msiPend[2]  <- mkCReg(2, False);
  Reg#(Bool)      injPend[2]  <- mkCReg(2, False);

  Wire#(Bit#(16)) phyRxD   <- mkBypassWire;
  Wire#(Bit#(2))  phyRxK   <- mkBypassWire;
  Wire#(Bit#(1))  phyRxV   <- mkBypassWire;
  Wire#(Bit#(1))  phyRxId  <- mkBypassWire;
  Wire#(Bit#(1))  phySts   <- mkBypassWire;

  rule mark;
    if (r.ctrl_tx_send_wr  && r.ctrl_tx_send_wr_val  == 1) sendPend[1] <= True;
    if (r.ctrl_link_rst_wr && r.ctrl_link_rst_wr_val == 1) rstPend[1]  <= True;
    if (r.ctrl_msi_trig_wr && r.ctrl_msi_trig_wr_val == 1) msiPend[1]  <= True;
    if (r.irq_set_wr       && r.irq_set_wr_val       == 1) injPend[1]  <= True;
  endrule

  rule show;
    Bit#(3) stBits = (ltssm == L0) ? 3'd3 : ((ltssm == Config) ? 3'd2 : ((ltssm == Polling) ? 3'd1 : ((ltssm == Recovery) ? 3'd4 : 3'd0)));
    r.rx_hdr0_in(rxHdr0R);
    r.rx_hdr1_in(rxHdr1R);
    r.rx_hdr2_in(rxHdr2R);
    r.rx_data_in(rxDatR);
    r.sts_ltssm_in(stBits);
    r.sts_link_up_in(pack(ltssm == L0));
    r.sts_tx_busy_in(pack(txBusy));
    r.sts_rx_valid_in(pack(rxValidR));
    r.sts_lcrc_ok_in(pack(lcrcOkR));
    if (tlpEv || injPend[0]) r.sts_tlp_rx_set(1);
    if (linkEv) r.sts_link_chg_set(1);
    if (msiEv) r.sts_msi_sent_set(1);
    r.arch_id_in(32'h0600_0040);
    r.cap_in({29'b0, pack(isGen2), pack(cfg.msi), pack(cfg.role == "rp")});
    r.version_in(isGen2 ? 32'h0002_0000 : 32'h0001_0000);
  endrule

  rule step;
    Bool nTlpEv  = False;
    Bool nLinkEv = False;
    Bool nMsiEv  = False;

    if (r.ctrl_en == 0) begin
      ltssm   <= Detect;
      txIdleR <= 1;
      pwrR    <= 2'b10;
      txBusy  <= False;
      txPh    <= 0;
      rxPh    <= 0;
    end else begin
      if (rstPend[0]) begin
        ltssm   <= Recovery;
        txBusy  <= False;
        txPh    <= 0;
        rxPh    <= 0;
        nLinkEv = True;
      end else case (ltssm)
        Detect: begin
          pwrR    <= 2'b00;
          txIdleR <= 1;
          if (phySts == 1 || phyRxId == 0 || r.ctrl_lpbk == 1) begin
            ltssm   <= Polling;
            nLinkEv = True;
          end
        end
        Polling: begin
          txIdleR <= 0;
          txDatR  <= 16'h4ABC;
          txKR    <= 2'b01;
          if (phyRxV == 1 || r.ctrl_lpbk == 1) ltssm <= Config;
        end
        Config: begin
          txIdleR <= 0;
          txDatR  <= 16'h4ABC;
          txKR    <= 2'b01;
          if (phyRxV == 1 || r.ctrl_lpbk == 1) begin
            ltssm   <= L0;
            nLinkEv = True;
          end
        end
        Recovery: begin
          txIdleR <= 0;
          txDatR  <= 16'h4ABC;
          txKR    <= 2'b01;
          ltssm   <= Polling;
        end
        L0: begin
          txIdleR <= 0;
          if (!txBusy) begin
            if (cfg.msi && r.ctrl_msi_en == 1 && msiPend[0]) begin
              txBusy   <= True;
              txPh     <= 0;
              txH0Lat  <= 32'h4000_0001;
              txH1Lat  <= 32'h0000_000F;
              txH2Lat  <= r.bar0 & barMask;
              txDatLat <= r.tx_data;
              nMsiEv    = True;
            end else if (sendPend[0]) begin
              txBusy   <= True;
              txPh     <= 0;
              txH0Lat  <= r.tx_hdr0;
              txH1Lat  <= r.tx_hdr1;
              txH2Lat  <= r.tx_hdr2;
              txDatLat <= r.tx_data;
            end else begin
              txDatR <= 16'h0000;
              txKR   <= 2'b00;
            end
          end else begin
            Bit#(32) lc = tlpCrc32(txH0Lat, txH1Lat, txH2Lat, txDatLat);
            Bit#(16) raw = 0;
            Bit#(2)  dk  = 2'b00;
            case (txPh)
              0:  begin raw = 16'hFBBC; dk = 2'b11; end
              1:  raw = txH0Lat[15:0];
              2:  raw = txH0Lat[31:16];
              3:  raw = txH1Lat[15:0];
              4:  raw = txH1Lat[31:16];
              5:  raw = txH2Lat[15:0];
              6:  raw = txH2Lat[31:16];
              7:  raw = txDatLat[15:0];
              8:  raw = txDatLat[31:16];
              9:  raw = lc[15:0];
              10: raw = lc[31:16];
              default: begin raw = 16'hFDFD; dk = 2'b11; end
            endcase
            txDatR <= raw;
            txKR   <= dk;
            if (txPh == 11) txBusy <= False;
            else txPh <= txPh + 1;
          end

          Bit#(16) inD = (r.ctrl_lpbk == 1) ? txDatR : phyRxD;
          Bit#(2)  inK = (r.ctrl_lpbk == 1) ? txKR   : phyRxK;
          Bool     inV = (r.ctrl_lpbk == 1) ? True   : (phyRxV == 1);
          if (inV) begin
            if (inK == 2'b11 && inD == 16'hFBBC) begin
              rxPh <= 1;
            end else if (rxPh >= 1 && rxPh <= 10 && inK == 2'b00) begin
              case (rxPh)
                1: rxH0L  <= inD;
                2: rxH0H  <= inD;
                3: rxH1L  <= inD;
                4: rxH1H  <= inD;
                5: rxH2L  <= inD;
                6: rxH2H  <= inD;
                7: rxDL   <= inD;
                8: rxDH   <= inD;
                9: rxCrcL <= inD;
                10: begin
                  Bit#(32) h0 = {rxH0H, rxH0L};
                  Bit#(32) h1 = {rxH1H, rxH1L};
                  Bit#(32) h2 = {rxH2H, rxH2L};
                  Bit#(32) rd = {rxDH, rxDL};
                  Bit#(32) gc = {inD, rxCrcL};
                  rxHdr0R  <= h0;
                  rxHdr1R  <= h1;
                  rxHdr2R  <= h2;
                  rxDatR   <= rd;
                  rxValidR <= True;
                  lcrcOkR  <= (gc == tlpCrc32(h0, h1, h2, rd));
                  nTlpEv    = True;
                  rxPh     <= 0;
                end
              endcase
              if (rxPh < 10) rxPh <= rxPh + 1;
            end
          end
        end
      endcase
    end

    tlpEv  <= nTlpEv;
    linkEv <= nLinkEv;
    msiEv  <= nMsiEv;
    sendPend[0] <= False;
    rstPend[0]  <= False;
    msiPend[0]  <= False;
    injPend[0]  <= False;
  endrule

  interface regs = r.regs;

  interface PciePipePins pipe;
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

  method Bool irq = (r.ctrl_irq_en == 1) && ((r.sts_tlp_rx == 1) || (r.sts_link_chg == 1) || (r.sts_msi_sent == 1));
endmodule

endpackage
