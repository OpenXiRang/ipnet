package Usb2;

import FIFO::*;
import FIFOF::*;
import Vector::*;
import RegIf::*;
import Usb2Regs::*;
import Usb2Proto::*;

typedef struct {
  String mode;
  String phy;
  Bool   sof;
  Bool   stream;
  Bool   hostBridge;
} Usb2Cfg;

interface Usb2Pins;
  // Full-Speed 物理引脚
  (* always_ready, result = "dp_o" *)      method Bit#(1) dp_out;
  (* always_ready, result = "dm_o" *)      method Bit#(1) dm_out;
  (* always_ready, result = "oe" *)        method Bool    oe;
  (* always_ready, result = "dp_pullup" *) method Bool    dp_pullup;
  (* always_ready, always_enabled, prefix = "" *)
  method Action fs_in((* port = "dp_i" *) Bit#(1) dp,
                      (* port = "dm_i" *) Bit#(1) dm);
  // ULPI 8-bit 物理引脚
  (* always_ready, result = "ulpi_data_o" *) method Bit#(8) ulpi_data_out;
  (* always_ready, result = "ulpi_stp" *)    method Bool    ulpi_stp;
  (* always_ready, always_enabled, prefix = "" *)
  method Action ulpi_in((* port = "ulpi_data_i" *) Bit#(8) data,
                        (* port = "ulpi_dir" *)    Bool    dir,
                        (* port = "ulpi_nxt" *)    Bool    nxt);
endinterface

interface Usb2Ifc#(numeric type aw, numeric type dw,
                   numeric type endpoints, numeric type fifoDepth);
  interface RegIf#(aw, dw) regs;
  interface Usb2Pins       pins;
  interface RegManager#(32, 32) mgr;
  (* always_ready *) method Bool irq;
endinterface

typedef enum {
  TxIdle, TxSync, TxPid, TxData, TxCrc0, TxCrc1, TxEop0, TxEop1
} TxState deriving (Bits, Eq, FShow);

typedef enum {
  RxIdle, RxSync, RxPid, RxBody, RxDone
} RxState deriving (Bits, Eq, FShow);

typedef enum {
  HbIdle, HbReq, HbWaitRsp
} HbState deriving (Bits, Eq, FShow);

module mkUsb2#(Usb2Cfg cfg)(Usb2Ifc#(aw, dw, endpoints, fifoDepth))
    provisos (
      Mul#(TDiv#(dw, 8), 8, dw),
      Add#(_a, 8, aw),
      Add#(_w0, 1, dw), Add#(_w1, 11, dw), Add#(_w2, 2, dw),
      Add#(_w3, 32, dw), Add#(_w4, 4, dw), Add#(_w5, 6, dw),
      Add#(_w6, 7, dw), Add#(_w7, 8, dw), Add#(_w8, 5, dw),
      Add#(_ep, 1, endpoints),
      Add#(_fd, 1, fifoDepth)
    );
  Bool isUlpi = (cfg.phy == "ulpi");
  Bool canHost = (cfg.mode != "device");

  Usb2RegsIfc#(aw, dw, endpoints, fifoDepth) rg <- mkUsb2Regs(Usb2RegsCfg { sof: cfg.sof });

  // 非守卫 FIFO 避免在单个状态机规则内产生隐式条件冲突
  FIFOF#(Bit#(8)) txFifo <- mkUGSizedFIFOF(valueOf(fifoDepth));
  FIFOF#(Tuple2#(Bit#(4), Bit#(8))) rxFifo <- mkUGSizedFIFOF(valueOf(fifoDepth));

  Vector#(endpoints, Reg#(Bit#(4))) epStat <- replicateM(mkReg(4'b0001));

  // 中断状态与软件脉冲锁存全部走 CReg：port 0 归硬件状态机，port 1 归软件写入规则
  Reg#(Bit#(1)) stSof[2]    <- mkCReg(2, 0);
  Reg#(Bit#(1)) stTxDone[2] <- mkCReg(2, 0);
  Reg#(Bit#(1)) stRxDone[2] <- mkCReg(2, 0);
  Reg#(Bit#(1)) stBusRst[2] <- mkCReg(2, 0);
  Reg#(Bit#(1)) stErr[2]    <- mkCReg(2, 0);

  Reg#(Bool)    txStartPend[2] <- mkCReg(2, False);
  Reg#(Bool)    ulpiGoPend[2]  <- mkCReg(2, False);
  Reg#(Maybe#(Tuple3#(Bit#(8), Bit#(4), Bit#(1)))) swTxBuf[2] <- mkCReg(2, tagged Invalid);
  Reg#(Bool)    swRxPop[2]     <- mkCReg(2, False);
  Reg#(Bit#(1)) txLastR        <- mkReg(0);

  // SOF 帧计数
  Reg#(Bit#(11)) frameCnt <- mkReg(0);
  Reg#(Bit#(16)) sofTick  <- mkReg(0);

  // 物理引脚采样线
  Wire#(Bit#(1)) fsDpW    <- mkDWire(1);
  Wire#(Bit#(1)) fsDmW    <- mkDWire(0);
  Wire#(Bit#(8)) ulpiDatW <- mkDWire(0);
  Wire#(Bool)    ulpiDirW <- mkDWire(False);
  Wire#(Bool)    ulpiNxtW <- mkDWire(False);

  // 发送引擎状态
  Reg#(TxState)  txSt     <- mkReg(TxIdle);
  Reg#(Bit#(4))  txPidR   <- mkReg(4'b0011);
  Reg#(Bit#(8))  txByteR  <- mkReg(0);
  Reg#(Bit#(3))  txBitIdx <- mkReg(0);
  Reg#(Bit#(16)) txCrcR   <- mkReg(16'hFFFF);
  Reg#(Bit#(3))  txOnes   <- mkReg(0);
  Reg#(Bit#(1))  txNrzi   <- mkReg(1);
  Reg#(Bit#(1))  dpOutR   <- mkReg(1);
  Reg#(Bit#(1))  dmOutR   <- mkReg(0);
  Reg#(Bool)     oeR      <- mkReg(False);
  Reg#(Bit#(8))  ulpiOutR <- mkReg(0);
  Reg#(Bool)     ulpiStpR <- mkReg(False);

  // 接收引擎状态
  Reg#(RxState)  rxSt     <- mkReg(RxIdle);
  Reg#(Bit#(4))  rxPidR   <- mkReg(0);
  Reg#(Bit#(16)) rxCrcR   <- mkReg(16'hFFFF);
  Reg#(Bit#(1))  rxErrR   <- mkReg(0);
  Reg#(Bit#(1))  crcErrR  <- mkReg(0);
  Reg#(Bit#(4))  se0Cnt   <- mkReg(0);
  Reg#(Bit#(1))  prevDp   <- mkReg(1);
  Reg#(Bit#(1))  rxNrzi   <- mkReg(1);
  Reg#(Bit#(3))  rxOnes   <- mkReg(0);
  Reg#(Bit#(3))  rxBitIdx <- mkReg(0);
  Reg#(Bit#(8))  rxByteR  <- mkReg(0);

  // hostBridge RegManager 状态机
  Reg#(HbState)  hbSt     <- mkReg(HbIdle);
  Reg#(Bit#(4))  hbIdx    <- mkReg(0);
  Reg#(Bit#(8))  hbCmd    <- mkReg(0);
  Reg#(Bit#(32)) hbAddr   <- mkReg(0);
  Reg#(Bit#(32)) hbWdata  <- mkReg(0);
  Reg#(Bool)     hbReqV   <- mkReg(False);
  Reg#(RegReq#(32, 32)) hbReqR <- mkReg(unpack(0));
  Wire#(Bool)           hbRdy  <- mkDWire(False);
  Wire#(Bool)           hbRspV <- mkDWire(False);
  Wire#(RegRsp#(32))    hbRspX <- mkDWire(unpack(0));
  Reg#(Bool)            hbRxPop[2] <- mkCReg(2, False);
  Reg#(Maybe#(Bit#(8))) hbTxBuf[2] <- mkCReg(2, tagged Invalid);
  Reg#(Bool)            hbTxStart[2] <- mkCReg(2, False);

  rule update_regs;
    rg.id_in(32'h55534232);
    rg.status_tx_busy_in(txSt == TxIdle ? 0 : 1);
    rg.status_rx_ready_in(rxFifo.notEmpty ? 1 : 0);
    rg.status_rx_err_in(rxErrR);
    rg.status_crc_err_in(crcErrR);
    rg.status_line_state_in(isUlpi ? ulpiDatW[1:0] : {fsDmW, fsDpW});
    rg.status_connected_in(rg.ctrl_en);

    rg.ep_stat_tx_full_in(txFifo.notFull ? 0 : 1);
    rg.ep_stat_tx_empty_in(txFifo.notEmpty ? 0 : 1);
    rg.ep_stat_rx_full_in(rxFifo.notFull ? 0 : 1);
    rg.ep_stat_rx_empty_in(rxFifo.notEmpty ? 0 : 1);
    rg.ep_stat_rx_pid_in(rxFifo.notEmpty ? tpl_1(rxFifo.first) : rxPidR);

    rg.rx_data_data_in(rxFifo.notEmpty ? tpl_2(rxFifo.first) : 0);
    rg.rx_data_pid_in(rxFifo.notEmpty ? tpl_1(rxFifo.first) : 0);
    rg.rx_data_empty_in(rxFifo.notEmpty ? 0 : 1);

    rg.int_stat_sof_in(stSof[0]);
    rg.int_stat_tx_done_in(stTxDone[0]);
    rg.int_stat_rx_done_in(stRxDone[0]);
    rg.int_stat_bus_rst_in(stBusRst[0]);
    rg.int_stat_err_in(stErr[0]);

    Bit#(2) modeBits = (cfg.mode == "otg") ? 2'd2 : ((cfg.mode == "host") ? 2'd1 : 2'd0);
    rg.arch_id_in(32'h0600_0030);
    rg.cap_in({27'b0, pack(cfg.stream), pack(cfg.sof), pack(isUlpi), modeBits});
    rg.version_in(32'h0003_0000);

    if (cfg.sof) rg.frame_num_frame_in(frameCnt);
  endrule

  // 软件写入事件锁存（不读普通配置寄存器，消除与 tx_rx_step 的调度环）
  rule sw_latch_tx (rg.tx_data_data_wr);
    swTxBuf[1] <= tagged Valid tuple3(rg.tx_data_data, rg.tx_data_pid, rg.tx_data_last);
  endrule
  rule sw_latch_rx (rg.rx_data_data_rd);
    swRxPop[1] <= True;
  endrule
  rule sw_latch_start (rg.ctrl_tx_start_wr);
    txStartPend[1] <= True;
  endrule
  rule sw_latch_ulpi (rg.phy_ctrl_reg_go_wr);
    ulpiGoPend[1] <= True;
  endrule
  rule sw_int_ctl (rg.int_stat_sof_wr || rg.int_stat_tx_done_wr || rg.int_stat_rx_done_wr
                || rg.int_stat_bus_rst_wr || rg.int_stat_err_wr || rg.irq_set_wr);
    if (rg.int_stat_sof_wr)     stSof[1]    <= 0;
    else if (rg.irq_set_wr && rg.irq_set_wr_val[0] == 1) stSof[1] <= 1;
    if (rg.int_stat_tx_done_wr) stTxDone[1] <= 0;
    else if (rg.irq_set_wr && rg.irq_set_wr_val[1] == 1) stTxDone[1] <= 1;
    if (rg.int_stat_rx_done_wr) stRxDone[1] <= 0;
    else if (rg.irq_set_wr && rg.irq_set_wr_val[2] == 1) stRxDone[1] <= 1;
    if (rg.int_stat_bus_rst_wr) stBusRst[1] <= 0;
    else if (rg.irq_set_wr && rg.irq_set_wr_val[3] == 1) stBusRst[1] <= 1;
    if (rg.int_stat_err_wr)     stErr[1]    <= 0;
    else if (rg.irq_set_wr && rg.irq_set_wr_val[4] == 1) stErr[1] <= 1;
  endrule

  rule tx_rx_step;
    // TX/RX FIFO 与软件缓存同步
    if (swTxBuf[0] matches tagged Valid {.d, .p, .l}) begin
      if (txFifo.notFull) txFifo.enq(d);
      txPidR <= p;
      txLastR <= l;
      swTxBuf[0] <= tagged Invalid;
    end else if (hbTxBuf[1] matches tagged Valid .hd) begin
      if (txFifo.notFull) txFifo.enq(hd);
      txPidR <= 4'b0011;
      hbTxBuf[1] <= tagged Invalid;
    end
    if (swRxPop[0] || hbRxPop[1]) begin
      if (rxFifo.notEmpty) rxFifo.deq;
      swRxPop[0] <= False;
      hbRxPop[1] <= False;
    end

    // SOF 与 SE0 复位检测
    if (cfg.sof && rg.ctrl_en == 1) begin
      if (sofTick == 16'd47999) begin
        sofTick <= 0;
        frameCnt <= frameCnt + 1;
        stSof[0] <= 1;
      end else begin
        sofTick <= sofTick + 1;
      end
    end

    Bool se0 = !isUlpi && fsDpW == 0 && fsDmW == 0;
    if (rg.ctrl_en == 1 && se0) begin
      if (se0Cnt < 4'd12) se0Cnt <= se0Cnt + 1;
      if (se0Cnt == 4'd11) stBusRst[0] <= 1;
    end else begin
      se0Cnt <= 0;
    end
    prevDp <= fsDpW;

    Bit#(5) esel5 = zeroExtend(rg.ep_cfg_ep_sel);
    if (esel5 < fromInteger(valueOf(endpoints))) begin
      epStat[rg.ep_cfg_ep_sel] <= {rg.ep_cfg_ep_type[0], rg.ep_cfg_data_toggle,
                                   rg.ep_cfg_ep_stall, rg.ep_cfg_ep_en};
    end

    if (rg.ctrl_phy_rst == 1) begin
      txSt <= TxIdle;
      rxSt <= RxIdle;
      rxErrR <= 0;
      crcErrR <= 0;
      txStartPend[0] <= False;
      ulpiGoPend[0] <= False;
    end else begin
      case (txSt)
        TxIdle: begin
          oeR <= False;
          ulpiStpR <= False;
          dpOutR <= 1;
          dmOutR <= 0;
          if (ulpiGoPend[0]) begin
            ulpiGoPend[0] <= False;
            if (isUlpi && rg.phy_ctrl_reg_go == 1) begin
              ulpiOutR <= rg.phy_ctrl_reg_wr == 1
                          ? rg.phy_ctrl_reg_wdata
                          : {2'b11, rg.phy_ctrl_reg_addr};
            end
          end else if (txStartPend[0] || hbTxStart[1]) begin
            txStartPend[0] <= False;
            hbTxStart[1] <= False;
            if (rg.ctrl_en == 1 || cfg.hostBridge) begin
              txSt <= TxSync;
              txBitIdx <= 0;
              txCrcR <= 16'hFFFF;
              txOnes <= 0;
              txNrzi <= 1;
              txByteR <= 8'h80;
            end
          end
        end

        TxSync: begin
          oeR <= True;
          if (isUlpi) begin
            ulpiOutR <= {4'b0100, txPidR};
            if (ulpiNxtW) begin
              txSt <= (pidKind(txPidR) == 2'b11 && txFifo.notEmpty) ? TxData : TxEop0;
            end
          end else begin
            Bit#(1) b = txByteR[txBitIdx];
            Bit#(1) nxt = nrziEncodeBit(txNrzi, b);
            txNrzi <= nxt;
            dpOutR <= nxt;
            dmOutR <= ~nxt;
            if (txBitIdx == 7) begin
              txSt <= TxPid;
              txByteR <= pidMake(txPidR);
              txBitIdx <= 0;
            end else begin
              txBitIdx <= txBitIdx + 1;
            end
          end
        end

        TxPid: begin
          Bit#(1) b = txByteR[txBitIdx];
          match {.nOnes, .stuff} = bitStuffNext(txOnes, b);
          Bit#(1) outBit = stuff ? 1'b0 : b;
          Bit#(1) nxt = nrziEncodeBit(txNrzi, outBit);
          txNrzi <= nxt;
          txOnes <= nOnes;
          dpOutR <= nxt;
          dmOutR <= ~nxt;
          if (!stuff) begin
            if (txBitIdx == 7) begin
              txBitIdx <= 0;
              if (pidKind(txPidR) == 2'b11 && txFifo.notEmpty) begin
                txSt <= TxData;
                txByteR <= txFifo.first;
                txFifo.deq;
                txCrcR <= crc16Byte(txCrcR, txFifo.first);
              end else begin
                txSt <= TxEop0;
              end
            end else begin
              txBitIdx <= txBitIdx + 1;
            end
          end
        end

        TxData: begin
          if (isUlpi) begin
            if (txFifo.notEmpty) begin
              ulpiOutR <= txFifo.first;
              txFifo.deq;
              txCrcR <= crc16Byte(txCrcR, txFifo.first);
            end else begin
              txSt <= TxEop0;
              ulpiStpR <= True;
            end
          end else begin
            Bit#(1) b = txByteR[txBitIdx];
            match {.nOnes, .stuff} = bitStuffNext(txOnes, b);
            Bit#(1) outBit = stuff ? 1'b0 : b;
            Bit#(1) nxt = nrziEncodeBit(txNrzi, outBit);
            txNrzi <= nxt;
            txOnes <= nOnes;
            dpOutR <= nxt;
            dmOutR <= ~nxt;
            if (!stuff) begin
              if (txBitIdx == 7) begin
                txBitIdx <= 0;
                if (txFifo.notEmpty) begin
                  txByteR <= txFifo.first;
                  txFifo.deq;
                  txCrcR <= crc16Byte(txCrcR, txFifo.first);
                end else begin
                  let fc = crc16Finalize(txCrcR);
                  txByteR <= fc[7:0];
                  txCrcR <= fc;
                  txSt <= TxCrc0;
                end
              end else begin
                txBitIdx <= txBitIdx + 1;
              end
            end
          end
        end

        TxCrc0: begin
          Bit#(1) b = txByteR[txBitIdx];
          match {.nOnes, .stuff} = bitStuffNext(txOnes, b);
          Bit#(1) outBit = stuff ? 1'b0 : b;
          Bit#(1) nxt = nrziEncodeBit(txNrzi, outBit);
          txNrzi <= nxt;
          txOnes <= nOnes;
          dpOutR <= nxt;
          dmOutR <= ~nxt;
          if (!stuff) begin
            if (txBitIdx == 7) begin
              txBitIdx <= 0;
              txByteR <= txCrcR[15:8];
              txSt <= TxCrc1;
            end else begin
              txBitIdx <= txBitIdx + 1;
            end
          end
        end

        TxCrc1: begin
          Bit#(1) b = txByteR[txBitIdx];
          match {.nOnes, .stuff} = bitStuffNext(txOnes, b);
          Bit#(1) outBit = stuff ? 1'b0 : b;
          Bit#(1) nxt = nrziEncodeBit(txNrzi, outBit);
          txNrzi <= nxt;
          txOnes <= nOnes;
          dpOutR <= nxt;
          dmOutR <= ~nxt;
          if (!stuff) begin
            if (txBitIdx == 7) begin
              txSt <= TxEop0;
            end else begin
              txBitIdx <= txBitIdx + 1;
            end
          end
        end

        TxEop0: begin
          dpOutR <= 0;
          dmOutR <= 0;
          ulpiStpR <= True;
          txSt <= TxEop1;
        end

        TxEop1: begin
          dpOutR <= 1;
          dmOutR <= 0;
          oeR <= False;
          ulpiStpR <= False;
          stTxDone[0] <= 1;
          txSt <= TxIdle;
        end
      endcase

      if (rg.ctrl_en == 1 && isUlpi && ulpiDirW && ulpiNxtW) begin
        case (rxSt)
          RxIdle: begin
            if (pidValid(ulpiDatW)) begin
              rxPidR <= ulpiDatW[3:0];
              rxCrcR <= 16'hFFFF;
              rxErrR <= 0;
              crcErrR <= 0;
              rxSt <= RxBody;
            end else if (ulpiDatW != 8'h00) begin
              rxErrR <= 1;
              stErr[0] <= 1;
            end
          end
          RxBody: begin
            if (rxFifo.notFull) begin
              rxFifo.enq(tuple2(rxPidR, ulpiDatW));
              rxCrcR <= crc16Byte(rxCrcR, ulpiDatW);
            end
          end
          default: rxSt <= RxIdle;
        endcase
      end else if (rxSt == RxBody && isUlpi && !ulpiDirW) begin
        stRxDone[0] <= 1;
        rxSt <= RxIdle;
      end else if (!isUlpi && (rg.ctrl_en == 1 || cfg.hostBridge) && !oeR) begin
        Bool fsSe0 = (fsDpW == 0 && fsDmW == 0);
        if (rxSt == RxIdle) begin
          if (prevDp == 1 && fsDpW == 0 && fsDmW == 1) begin
            rxSt <= RxSync;
            rxNrzi <= 0;
            rxOnes <= 0;
            rxBitIdx <= 1;
            rxByteR <= 8'h00;
          end
        end else if (fsSe0) begin
          stRxDone[0] <= 1;
          rxSt <= RxIdle;
        end else begin
          Bit#(1) decBit = nrziDecodeBit(rxNrzi, fsDpW);
          rxNrzi <= fsDpW;
          Bool isStuff = (rxOnes == 3'd6);
          if (isStuff) begin
            rxOnes <= 0;
          end else begin
            rxOnes <= (decBit == 1) ? (rxOnes + 1) : 0;
            Bit#(8) nxtByte = {decBit, rxByteR[7:1]};
            rxByteR <= nxtByte;
            if (rxBitIdx == 3'd7) begin
              rxBitIdx <= 0;
              if (rxSt == RxSync) begin
                rxSt <= RxPid;
              end else if (rxSt == RxPid) begin
                if (pidValid(nxtByte)) begin
                  rxPidR <= nxtByte[3:0];
                  rxCrcR <= 16'hFFFF;
                  rxErrR <= 0;
                  crcErrR <= 0;
                  rxSt <= RxBody;
                end else begin
                  rxErrR <= 1;
                  stErr[0] <= 1;
                  rxSt <= RxIdle;
                end
              end else if (rxSt == RxBody) begin
                if (rxFifo.notFull) begin
                  rxFifo.enq(tuple2(rxPidR, nxtByte));
                  rxCrcR <= crc16Byte(rxCrcR, nxtByte);
                end
              end
            end else begin
              rxBitIdx <= rxBitIdx + 1;
            end
          end
        end
      end

      Bit#(7) myAddr = rg.dev_addr_addr;
      Bool isCfg = rg.dev_addr_configured == 1;
      if (canHost && rg.ctrl_host_mode == 1 && rg.ctrl_en == 1 && txLastR == 1) begin
        // 主机令牌发送完成标志位关联
      end
      if (isCfg && myAddr != 0 && rxPidR == 4'b1101) begin
        // 已配置设备状态关联
      end
    end
  endrule



  rule host_bridge_step (cfg.hostBridge);
    case (hbSt)
      HbIdle: begin
        if (rxFifo.notEmpty && !hbRxPop[0]) begin
          match {.p, .b} = rxFifo.first;
          hbRxPop[0] <= True;
          if (p == 4'b0011 || p == 4'b1011) begin
            case (hbIdx)
              4'd0: begin hbCmd <= b; hbIdx <= 1; end
              4'd1: begin hbAddr <= {hbAddr[31:8], b}; hbIdx <= 2; end
              4'd2: begin hbAddr <= {hbAddr[31:16], b, hbAddr[7:0]}; hbIdx <= 3; end
              4'd3: begin hbAddr <= {hbAddr[31:24], b, hbAddr[15:0]}; hbIdx <= 4; end
              4'd4: begin
                Bit#(32) fullA = {b, hbAddr[23:0]};
                hbAddr <= fullA;
                if (hbCmd == 8'h02) begin
                  hbReqR <= RegReq { addr: fullA, write: False, wdata: 0, wstrb: 0 };
                  hbReqV <= True;
                  hbSt <= HbReq;
                  hbIdx <= 0;
                end else begin
                  hbIdx <= 5;
                end
              end
              4'd5: begin hbWdata <= {hbWdata[31:8], b}; hbIdx <= 6; end
              4'd6: begin hbWdata <= {hbWdata[31:16], b, hbWdata[7:0]}; hbIdx <= 7; end
              4'd7: begin hbWdata <= {hbWdata[31:24], b, hbWdata[15:0]}; hbIdx <= 8; end
              4'd8: begin
                Bit#(32) fullD = {b, hbWdata[23:0]};
                hbWdata <= fullD;
                hbReqR <= RegReq { addr: hbAddr, write: (hbCmd == 8'h01), wdata: fullD, wstrb: 4'hF };
                hbReqV <= True;
                hbSt <= HbReq;
                hbIdx <= 0;
              end
              default: hbIdx <= 0;
            endcase
          end
        end
      end
      HbReq: begin
        if (hbRdy) begin
          hbReqV <= False;
          if (hbRspV) begin
            if (hbCmd == 8'h02) begin
              hbTxBuf[0] <= tagged Valid hbRspX.rdata[7:0];
              hbTxStart[0] <= True;
            end
            hbSt <= HbIdle;
          end else begin
            hbSt <= HbWaitRsp;
          end
        end
      end
      HbWaitRsp: begin
        if (hbRspV) begin
          if (hbCmd == 8'h02) begin
            hbTxBuf[0] <= tagged Valid hbRspX.rdata[7:0];
            hbTxStart[0] <= True;
          end
          hbSt <= HbIdle;
        end
      end
    endcase
  endrule

  interface RegIf regs = rg.regs;

  interface Usb2Pins pins;
    method Bit#(1) dp_out        = isUlpi ? 1'b1 : dpOutR;
    method Bit#(1) dm_out        = isUlpi ? 1'b0 : dmOutR;
    method Bool    oe            = isUlpi ? False : oeR;
    method Bool    dp_pullup     = (rg.ctrl_en == 1 && rg.ctrl_pullup == 1 && rg.ctrl_host_mode == 0);
    method Action fs_in(Bit#(1) dp, Bit#(1) dm);
      fsDpW <= dp;
      fsDmW <= dm;
    endmethod
    method Bit#(8) ulpi_data_out = isUlpi ? ulpiOutR : 8'h00;
    method Bool    ulpi_stp      = isUlpi ? ulpiStpR : False;
    method Action ulpi_in(Bit#(8) data, Bool dir, Bool nxt);
      ulpiDatW <= data;
      ulpiDirW <= dir;
      ulpiNxtW <= nxt;
    endmethod
  endinterface

  interface RegManager mgr;
    method Bool valid = hbReqV;
    method RegReq#(32, 32) req = hbReqR;
    method Action ready(Bool x);
      hbRdy <= x;
    endmethod
    method Action resp(Bool v, RegRsp#(32) x);
      hbRspV <= v;
      hbRspX <= x;
    endmethod
  endinterface

  method Bool irq = ((stSof[0]    & rg.int_en_sof_ie)     == 1)
                 || ((stTxDone[0] & rg.int_en_tx_done_ie) == 1)
                 || ((stRxDone[0] & rg.int_en_rx_done_ie) == 1)
                 || ((stBusRst[0] & rg.int_en_reset_ie)   == 1)
                 || ((stErr[0]    & rg.int_en_err_ie)     == 1);
endmodule

endpackage
