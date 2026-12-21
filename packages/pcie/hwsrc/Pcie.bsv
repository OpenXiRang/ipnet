package Pcie;

// PCIe Gen1/Gen2/Gen3 PIPE Controller (LTSSM, 3DW/4DW TLP, LCRC-32, Gen3 128b/130b scrambler,
// FC credits, Type 0/1 Config Space + PM/MSI/PCIe Cap list, EP auto CplD/Cpl responder, DMA).

import RegIf::*;
import PcieRegs::*;

typedef struct {
  String role;
  Bool   msi;
  String gen;
  Bool   dma;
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
  interface RegIf#(aw, dw)      regs;
  interface PciePipePins        pipe;
  interface RegManager#(32, 32) dma;
  (* always_ready *) method Bool irq;
endinterface

typedef enum { Detect, Polling, Config, L0, Recovery } LtssmSt deriving (Bits, Eq);

module mkPcie#(PcieCfg cfg)(PcieIfc#(aw, dw, barSizeBits))
    provisos (Mul#(TDiv#(dw, 8), 8, dw), Add#(_a, 8, aw),
              Add#(_b, 1, dw), Add#(_c, 3, dw), Add#(_d, 32, dw), Add#(_e, 8, dw));

  PcieRegsIfc#(aw, dw) r <- mkPcieRegs(PcieRegsCfg { dma: cfg.dma });

  function Bit#(32) crc32Step16(Bit#(32) c, Bit#(16) d);
    Bit#(32) crc = c;
    for (Integer i = 0; i < 16; i = i + 1) begin
      Bit#(1) fb = crc[0] ^ d[i];
      crc = {1'b0, crc[31:1]} ^ (fb == 1 ? 32'hEDB88320 : 32'h00000000);
    end
    return crc;
  endfunction

  function Bit#(32) tlpCrc32(Bit#(32) h0, Bit#(32) h1, Bit#(32) h2, Bit#(32) h3, Bool is4dw, Bit#(32) dat);
    Bit#(32) c = 32'hFFFFFFFF;
    c = crc32Step16(c, h0[15:0]);
    c = crc32Step16(c, h0[31:16]);
    c = crc32Step16(c, h1[15:0]);
    c = crc32Step16(c, h1[31:16]);
    c = crc32Step16(c, h2[15:0]);
    c = crc32Step16(c, h2[31:16]);
    if (is4dw) begin
      c = crc32Step16(c, h3[15:0]);
      c = crc32Step16(c, h3[31:16]);
    end
    c = crc32Step16(c, dat[15:0]);
    c = crc32Step16(c, dat[31:16]);
    return ~c;
  endfunction

  // Gen3 128b/130b LFSR scrambler: G(x) = x^23 + x^21 + x^16 + x^8 + x^5 + x^2 + 1
  function Tuple2#(Bit#(23), Bit#(16)) pcieScram23(Bit#(23) lfsr);
    Bit#(23) s = lfsr;
    Bit#(16) mk = 0;
    for (Integer i = 0; i < 16; i = i + 1) begin
      mk[i] = s[22];
      Bit#(1) fb = s[22];
      s = {s[21:0], 1'b0} ^ (fb == 1 ? 23'h210125 : 23'h000000);
    end
    return tuple2(s, mk);
  endfunction

  Bool     isGen2  = (cfg.gen == "gen2");
  Bool     isGen3  = (cfg.gen == "gen3");
  Bool     isRp    = (cfg.role == "rp");
  Bit#(32) barMask = ~((32'd1 << valueOf(barSizeBits)) - 32'd1);
  Bit#(2)  osSync  = isGen3 ? 2'b10 : 2'b11;
  Bit#(2)  datSync = isGen3 ? 2'b01 : 2'b00;
  Bit#(23) scSeed  = 23'h1DBFB2;
  Bit#(4)  spdCode = isGen3 ? 4'd3 : (isGen2 ? 4'd2 : 4'd1);

  // Type 0 (EP) / Type 1 (RP) Config Space with PM (0x40), MSI (0x50), PCIe (0x60) Caps
  function Bit#(32) cfgRead(Bit#(8) byteOff, Bit#(32) bar0Val);
    case (byteOff & 8'hFC)
      8'h00: return isRp ? 32'h7020_10EE : 32'h7021_10EE; // Device/Vendor ID
      8'h04: return 32'h0010_0007;                        // CapList=1, BusMst+Mem+IO
      8'h08: return isRp ? 32'h0604_0001 : 32'h0200_0001; // Class Code
      8'h0C: return isRp ? 32'h0001_0000 : 32'h0000_0000; // Header Type 1 / Type 0
      8'h10: return bar0Val & barMask;                    // BAR0
      8'h34: return 32'h0000_0040;                        // Cap Pointer -> PM @ 0x40
      8'h40: return 32'h0003_5001;                        // PM Cap -> MSI @ 0x50
      8'h50: return cfg.msi ? 32'h0080_6005 : 32'h0000_6000; // MSI Cap -> PCIe @ 0x60
      8'h60: return isRp ? 32'h0042_0010 : 32'h0002_0010; // PCIe Cap v2 (RP / EP)
      8'h6C: return {24'h0000_00, 4'd1, spdCode};         // Link Cap: x1, Gen1/2/3
      8'h70: return {12'h000, 4'd1, spdCode, 12'h000};    // Link Status: x1, Gen1/2/3
      default: return 32'h0000_0000;
    endcase
  endfunction

  Reg#(LtssmSt)   ltssm    <- mkReg(Detect);
  Reg#(Bit#(23))  txLfsr   <- mkReg(scSeed);
  Reg#(Bit#(23))  rxLfsr   <- mkReg(scSeed);
  Reg#(Bit#(16))  txDatR   <- mkReg(16'h0000);
  Reg#(Bit#(2))   txKR     <- mkReg(2'b00);
  Reg#(Bit#(1))   txIdleR  <- mkReg(1);
  Reg#(Bit#(2))   pwrR     <- mkReg(2'b10);

  Reg#(UInt#(4))  txPh     <- mkReg(0);
  Reg#(Bool)      txBusy   <- mkReg(False);
  Reg#(Bool)      tx4dwLat <- mkReg(False);
  Reg#(Bit#(32))  txH0Lat  <- mkReg(0);
  Reg#(Bit#(32))  txH1Lat  <- mkReg(0);
  Reg#(Bit#(32))  txH2Lat  <- mkReg(0);
  Reg#(Bit#(32))  txH3Lat  <- mkReg(0);
  Reg#(Bit#(32))  txDatLat <- mkReg(0);

  Reg#(UInt#(4))  rxPh     <- mkReg(0);
  Reg#(Bool)      rx4dw    <- mkReg(False);
  Reg#(Bit#(16))  rxH0L    <- mkReg(0);
  Reg#(Bit#(16))  rxH0H    <- mkReg(0);
  Reg#(Bit#(16))  rxH1L    <- mkReg(0);
  Reg#(Bit#(16))  rxH1H    <- mkReg(0);
  Reg#(Bit#(16))  rxH2L    <- mkReg(0);
  Reg#(Bit#(16))  rxH2H    <- mkReg(0);
  Reg#(Bit#(16))  rxH3L    <- mkReg(0);
  Reg#(Bit#(16))  rxH3H    <- mkReg(0);
  Reg#(Bit#(16))  rxDL     <- mkReg(0);
  Reg#(Bit#(16))  rxDH     <- mkReg(0);
  Reg#(Bit#(16))  rxCrcL   <- mkReg(0);

  Reg#(Bit#(32))  rxHdr0R  <- mkReg(0);
  Reg#(Bit#(32))  rxHdr1R  <- mkReg(0);
  Reg#(Bit#(32))  rxHdr2R  <- mkReg(0);
  Reg#(Bit#(32))  rxHdr3R  <- mkReg(0);
  Reg#(Bit#(32))  rxDatR   <- mkReg(0);
  Reg#(Bool)      rxValidR <- mkReg(False);
  Reg#(Bool)      lcrcOkR  <- mkReg(False);
  Reg#(Bool)      tlpEv    <- mkReg(False);
  Reg#(Bool)      linkEv   <- mkReg(False);
  Reg#(Bool)      msiEv    <- mkReg(False);
  Reg#(Bit#(32))  barRegR  <- mkReg(0);

  // Flow Control credits (P/NP/CPL)
  Reg#(Bit#(8))   fcP      <- mkReg(8'd16);
  Reg#(Bit#(8))   fcNp     <- mkReg(8'd8);
  Reg#(Bit#(8))   fcCpl    <- mkReg(8'd16);
  Reg#(Bool)      fcInit   <- mkReg(False);

  // Auto-completion queue for EP responder (CfgRd0/CfgWr0/MemRd32)
  Reg#(Bool)      cplPend  <- mkReg(False);
  Reg#(Bit#(32))  cplH0    <- mkReg(0);
  Reg#(Bit#(32))  cplH1    <- mkReg(0);
  Reg#(Bit#(32))  cplH2    <- mkReg(0);
  Reg#(Bit#(32))  cplDat   <- mkReg(0);

  // Optional RegManager DMA engine (reads local RAM -> emits MemWr TLPs)
  Reg#(Bool)            dmaBusy <- mkReg(False);
  Reg#(Bool)            dmaSent <- mkReg(False);
  Reg#(Bool)            dmaWaitTx <- mkReg(False);
  Reg#(Bit#(32))        dmaCurS <- mkReg(0);
  Reg#(Bit#(32))        dmaCurD <- mkReg(0);
  Reg#(Bit#(8))         dmaRem  <- mkReg(0);
  Reg#(Bit#(32))        dmaData <- mkReg(0);
  Reg#(RegReq#(32, 32)) dmaReqR <- mkReg(unpack(0));
  Wire#(Bool)           dmaRdy  <- mkDWire(False);
  Wire#(Bool)           dmaRspV <- mkDWire(False);
  Wire#(RegRsp#(32))    dmaRspX <- mkDWire(unpack(0));

  Reg#(Bool)      sendPend[2] <- mkCReg(2, False);
  Reg#(Bool)      rstPend[2]  <- mkCReg(2, False);
  Reg#(Bool)      msiPend[2]  <- mkCReg(2, False);
  Reg#(Bool)      injPend[2]  <- mkCReg(2, False);
  Reg#(Bool)      dmaPend[2]  <- mkCReg(2, False);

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
    if (cfg.dma && r.dma_ctrl_start_wr && r.dma_ctrl_start_wr_val == 1) dmaPend[1] <= True;
  endrule

  rule show;
    Bit#(3) stBits = (ltssm == L0) ? 3'd3 : ((ltssm == Config) ? 3'd2 : ((ltssm == Polling) ? 3'd1 : ((ltssm == Recovery) ? 3'd4 : 3'd0)));
    r.rx_hdr0_in(rxHdr0R);
    r.rx_hdr1_in(rxHdr1R);
    r.rx_hdr2_in(rxHdr2R);
    r.rx_hdr3_in(rxHdr3R);
    r.rx_data_in(rxDatR);
    r.cfg_rdata_in(cfgRead(r.cfg_addr, r.bar0 | barRegR));
    r.fc_sts_in({ 7'b0, pack(fcInit), fcCpl, fcNp, fcP });
    r.dma_ctrl_busy_in(cfg.dma && (dmaRem != 0 || dmaBusy || dmaWaitTx) ? 1 : 0);
    r.sts_ltssm_in(stBits);
    r.sts_link_up_in(pack(ltssm == L0));
    r.sts_tx_busy_in(pack(txBusy));
    r.sts_rx_valid_in(pack(rxValidR));
    r.sts_lcrc_ok_in(pack(lcrcOkR));
    if (tlpEv || injPend[0]) r.sts_tlp_rx_set(1);
    if (linkEv) r.sts_link_chg_set(1);
    if (msiEv) r.sts_msi_sent_set(1);
    r.arch_id_in(32'h0600_0040);
    r.cap_in({27'b0, pack(isGen3), pack(cfg.dma), pack(isGen2), pack(cfg.msi), pack(isRp)});
    r.version_in(isGen3 ? 32'h0003_0000 : (isGen2 ? 32'h0002_0000 : 32'h0001_0000));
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
      fcInit  <= False;
      cplPend <= False;
      dmaBusy <= False;
      dmaSent <= False;
      dmaWaitTx <= False;
      dmaRem  <= 0;
      txLfsr  <= scSeed;
      rxLfsr  <= scSeed;
    end else begin
      if (rstPend[0]) begin
        ltssm   <= Recovery;
        txBusy  <= False;
        txPh    <= 0;
        rxPh    <= 0;
        fcInit  <= False;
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
          txKR    <= isGen3 ? osSync : 2'b01;
          txLfsr  <= scSeed;
          if (phyRxV == 1 || r.ctrl_lpbk == 1) ltssm <= Config;
        end
        Config: begin
          txIdleR <= 0;
          txDatR  <= 16'h4ABC;
          txKR    <= isGen3 ? osSync : 2'b01;
          if (phyRxV == 1 || r.ctrl_lpbk == 1) begin
            ltssm   <= L0;
            fcP     <= 8'd16;
            fcNp    <= 8'd8;
            fcCpl   <= 8'd16;
            fcInit  <= True;
            nLinkEv = True;
          end
        end
        Recovery: begin
          txIdleR <= 0;
          txDatR  <= 16'h4ABC;
          txKR    <= isGen3 ? osSync : 2'b01;
          ltssm   <= Polling;
        end
        L0: begin
          Bit#(8) nFcNp      = fcNp;
          Bool    nDmaWaitTx = dmaWaitTx;
          Bool    nCplPend   = cplPend;
          Bool    clrDmaSent = False;
          Bool    setDmaSent = False;
          txIdleR <= 0;

          // DMA trigger & memory fetch
          if (cfg.dma) begin
            if (dmaPend[0] && dmaRem == 0 && !dmaBusy && !dmaWaitTx && r.dma_len != 0) begin
              dmaCurS <= r.dma_sar;
              dmaCurD <= r.dma_dar;
              dmaRem  <= r.dma_len;
            end else if (dmaRem != 0 && !dmaBusy && !dmaWaitTx) begin
              dmaReqR <= RegReq { addr: dmaCurS, write: False, wdata: 0, wstrb: 4'hF };
              dmaBusy <= True;
              clrDmaSent = True;
            end else if (dmaBusy && dmaRspV) begin
              dmaBusy    <= False;
              clrDmaSent = True;
              dmaData    <= dmaRspX.rdata;
              nDmaWaitTx = True;
            end else if (dmaBusy && !dmaSent && dmaRdy) begin
              setDmaSent = True;
            end
          end

          if (!txBusy) begin
            if (cfg.msi && r.ctrl_msi_en == 1 && msiPend[0]) begin
              txBusy   <= True;
              tx4dwLat <= False;
              txPh     <= 0;
              txH0Lat  <= 32'h4000_0001;
              txH1Lat  <= 32'h0000_000F;
              txH2Lat  <= r.bar0 & barMask;
              txDatLat <= r.tx_data;
              nMsiEv    = True;
            end else if (cplPend) begin
              nCplPend = False;
              txBusy   <= True;
              tx4dwLat <= False;
              txPh     <= 0;
              txH0Lat  <= cplH0;
              txH1Lat  <= cplH1;
              txH2Lat  <= cplH2;
              txDatLat <= cplDat;
              if (fcCpl > 0) fcCpl <= fcCpl - 1;
            end else if (cfg.dma && dmaWaitTx) begin
              nDmaWaitTx = False;
              txBusy    <= True;
              tx4dwLat  <= False;
              txPh      <= 0;
              txH0Lat   <= 32'h4000_0001;
              txH1Lat   <= 32'h0000_000F;
              txH2Lat   <= dmaCurD;
              txDatLat  <= dmaData;
              dmaCurS   <= dmaCurS + 4;
              dmaCurD   <= dmaCurD + 4;
              dmaRem    <= dmaRem - 1;
              if (dmaRem == 1) r.dma_ctrl_done_set(1);
              if (fcP > 0) fcP <= fcP - 1;
            end else if (sendPend[0]) begin
              txBusy   <= True;
              tx4dwLat <= (r.ctrl_is_4dw == 1);
              txPh     <= 0;
              txH0Lat  <= r.tx_hdr0;
              txH1Lat  <= r.tx_hdr1;
              txH2Lat  <= r.tx_hdr2;
              txH3Lat  <= r.tx_hdr3;
              txDatLat <= r.tx_data;
              if (r.tx_hdr0[30] == 1 && fcP > 0) fcP <= fcP - 1;
              else if (r.tx_hdr0[30] == 0 && nFcNp > 0) nFcNp = nFcNp - 1;
            end else begin
              txDatR <= 16'h0000;
              txKR   <= datSync;
            end
          end else begin
            Bit#(32) lc = tlpCrc32(txH0Lat, txH1Lat, txH2Lat, txH3Lat, tx4dwLat, txDatLat);
            UInt#(4) lastPh = tx4dwLat ? 13 : 11;
            Bit#(16) raw = 0;
            Bit#(2)  dk  = datSync;
            if (!tx4dwLat) begin
              case (txPh)
                0:  begin raw = 16'hFBBC; dk = osSync; txLfsr <= scSeed; end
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
                default: begin raw = 16'hFDFD; dk = osSync; end
              endcase
            end else begin
              case (txPh)
                0:  begin raw = 16'hFBBC; dk = osSync; txLfsr <= scSeed; end
                1:  raw = txH0Lat[15:0];
                2:  raw = txH0Lat[31:16];
                3:  raw = txH1Lat[15:0];
                4:  raw = txH1Lat[31:16];
                5:  raw = txH2Lat[15:0];
                6:  raw = txH2Lat[31:16];
                7:  raw = txH3Lat[15:0];
                8:  raw = txH3Lat[31:16];
                9:  raw = txDatLat[15:0];
                10: raw = txDatLat[31:16];
                11: raw = lc[15:0];
                12: raw = lc[31:16];
                default: begin raw = 16'hFDFD; dk = osSync; end
              endcase
            end
            if (isGen3 && dk == datSync) begin
              match {.nl, .mk} = pcieScram23(txLfsr);
              txLfsr <= nl;
              txDatR <= raw ^ mk;
            end else begin
              txDatR <= raw;
            end
            txKR <= dk;
            if (txPh == lastPh) txBusy <= False;
            else txPh <= txPh + 1;
          end

          Bit#(16) inD = (r.ctrl_lpbk == 1) ? txDatR : phyRxD;
          Bit#(2)  inK = (r.ctrl_lpbk == 1) ? txKR   : phyRxK;
          Bool     inV = (r.ctrl_lpbk == 1) ? True   : (phyRxV == 1);
          if (inV) begin
            if (inK == osSync && inD == 16'hFBBC) begin
              rxPh   <= 1;
              rx4dw  <= False;
              rxLfsr <= scSeed;
            end else if (rxPh >= 1 && inK == datSync) begin
              Bit#(16) dec = inD;
              if (isGen3) begin
                match {.nl, .mk} = pcieScram23(rxLfsr);
                rxLfsr <= nl;
                dec = inD ^ mk;
              end
              UInt#(4) endPh = rx4dw ? 12 : 10;
              if (rxPh == 1) rxH0L <= dec;
              else if (rxPh == 2) begin rxH0H <= dec; rx4dw <= (dec[13] == 1); end
              else if (rxPh == 3) rxH1L <= dec;
              else if (rxPh == 4) rxH1H <= dec;
              else if (rxPh == 5) rxH2L <= dec;
              else if (rxPh == 6) rxH2H <= dec;
              else if (rx4dw && rxPh == 7) rxH3L <= dec;
              else if (rx4dw && rxPh == 8) rxH3H <= dec;
              else if ((!rx4dw && rxPh == 7) || (rx4dw && rxPh == 9))  rxDL <= dec;
              else if ((!rx4dw && rxPh == 8) || (rx4dw && rxPh == 10)) rxDH <= dec;
              else if ((!rx4dw && rxPh == 9) || (rx4dw && rxPh == 11)) rxCrcL <= dec;
              else if (rxPh == endPh) begin
                Bit#(32) h0 = {rxH0H, rxH0L};
                Bit#(32) h1 = {rxH1H, rxH1L};
                Bit#(32) h2 = {rxH2H, rxH2L};
                Bit#(32) h3 = rx4dw ? {rxH3H, rxH3L} : 32'h0;
                Bit#(32) rd = {rxDH, rxDL};
                Bit#(32) gc = {dec, rxCrcL};
                Bool ok = (gc == tlpCrc32(h0, h1, h2, h3, rx4dw, rd));
                rxHdr0R  <= h0;
                rxHdr1R  <= h1;
                rxHdr2R  <= h2;
                rxHdr3R  <= h3;
                rxDatR   <= rd;
                rxValidR <= True;
                lcrcOkR  <= ok;
                nTlpEv    = True;
                rxPh     <= 0;
                // Replenish FC on valid Cpl/CplD receipt
                if (ok && h0[31:24] == 8'h4A && nFcNp < 8'd8) nFcNp = nFcNp + 1;
                // Auto-responder for EP Config & MemRd requests
                if (!isRp && ok && r.ctrl_auto_cpl == 1) begin
                  if (h0[31:24] == 8'h04) begin
                    // CfgRd0 -> CplD
                    nCplPend = True;
                    cplH0   <= 32'h4A00_0001;
                    cplH1   <= 32'h0001_0004;
                    cplH2   <= { h1[31:16], h1[15:8], 8'h00 };
                    cplDat  <= cfgRead(h2[7:0], r.bar0 | barRegR);
                  end else if (h0[31:24] == 8'h44) begin
                    // CfgWr0 -> Cpl (update BAR0 if offset 0x10)
                    if ((h2[7:0] & 8'hFC) == 8'h10) barRegR <= rd & barMask;
                    nCplPend = True;
                    cplH0   <= 32'h0A00_0001;
                    cplH1   <= 32'h0001_0000;
                    cplH2   <= { h1[31:16], h1[15:8], 8'h00 };
                    cplDat  <= 32'h0000_0000;
                  end else if (h0[31:24] == 8'h00) begin
                    // MemRd32 -> CplD echoing BAR0 masked readback
                    nCplPend = True;
                    cplH0   <= 32'h4A00_0001;
                    cplH1   <= 32'h0001_0004;
                    cplH2   <= { h1[31:16], h1[15:8], 8'h00 };
                    cplDat  <= r.tx_data ^ (h2 & ~barMask);
                  end
                end
              end
              if (rxPh < endPh) rxPh <= rxPh + 1;
            end
          end
          fcNp      <= nFcNp;
          dmaWaitTx <= nDmaWaitTx;
          cplPend   <= nCplPend;
          if (clrDmaSent) dmaSent <= False;
          else if (setDmaSent) dmaSent <= True;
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
    dmaPend[0]  <= False;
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

  interface RegManager dma;
    method Bool valid = cfg.dma && dmaBusy && !dmaSent;
    method RegReq#(32, 32) req = dmaReqR;
    method Action ready(Bool v); dmaRdy._write(v); endmethod
    method Action resp(Bool v, RegRsp#(32) x);
      dmaRspV._write(v);
      dmaRspX._write(x);
    endmethod
  endinterface

  method Bool irq = (r.ctrl_irq_en == 1) && ((r.sts_tlp_rx == 1) || (r.sts_link_chg == 1) || (r.sts_msi_sent == 1));
endmodule

endpackage
