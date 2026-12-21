package Usb2;

import FIFO::*;
import FIFOF::*;
import Vector::*;
import RegIf::*;
import UsbRegs::*;
import Usb2Proto::*;
import Usb3Xhci::*;

typedef struct {
  String mode;
  String phy;
  Bool   sof;
  Bool   stream;
  Bool   hostBridge;
  Bool   usb3;
  Bool   xhci;
} Usb2Cfg;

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
  interface RegIf#(aw, dw)      regs;
  interface Usb2Pins            pins;
  interface RegManager#(32, 32) mgr;
  interface Usb3PipePins        pipe;
  interface RegManager#(32, 32) dma;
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

  UsbRegsIfc#(aw, dw, endpoints, fifoDepth) rg <- mkUsbRegs(UsbRegsCfg {
    sof: cfg.sof,
    usb3: cfg.usb3,
    xhci: cfg.xhci
  });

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
  Reg#(Bool) swTxPend[2] <- mkCReg(2, False);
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
  Reg#(Bool)            hbReqV[2] <- mkCReg(2, False);
  Reg#(RegReq#(32, 32)) hbReqR[2] <- mkCReg(2, unpack(0));
  Reg#(Bool)            hbRdy  <- mkReg(False);
  Reg#(Bool)            hbRspV <- mkReg(False);
  Reg#(RegRsp#(32))     hbRspX <- mkReg(unpack(0));
  Reg#(Bool)            hbRxPop[2] <- mkCReg(2, False);
  Reg#(Maybe#(Bit#(8))) hbTxBuf[2] <- mkCReg(2, tagged Invalid);
  Reg#(Bool)            hbTxStart[2] <- mkCReg(2, False);

  // Device EP0 standard request auto-responder state (GET_DESCRIPTOR / SET_ADDRESS)
  Reg#(Bit#(4))  ep0Idx     <- mkReg(0);
  Reg#(Bit#(8))  ep0ReqTyp  <- mkReg(0);
  Reg#(Bit#(8))  ep0Req     <- mkReg(0);
  Reg#(Bit#(8))  ep0ValLo   <- mkReg(0);
  Reg#(Bit#(4))  ep0FillCnt <- mkReg(0);
  Reg#(Bool)     ep0Filling <- mkReg(False);
  Reg#(Bit#(7))  autoAddrR  <- mkReg(0);
  Reg#(Bool)     autoAddrV  <- mkReg(False);
  Reg#(Bool)     ep0RxPop[2] <- mkCReg(2, False);
  Reg#(Maybe#(Bit#(8))) ep0TxBuf[2] <- mkCReg(2, tagged Invalid);
  Reg#(Bool)     ep0TxStart[2] <- mkCReg(2, False);
  Reg#(Bit#(4))  ep0TxPid[2] <- mkCReg(2, 4'b1011); // DATA1

  // USB 3.x SuperSpeed PIPE engine state
  Reg#(SsLtssm)  ssLtssm    <- mkReg(SsRxDetect);
  Reg#(Bit#(23)) ssTxLfsr   <- mkReg(23'h00FFFF);
  Reg#(Bit#(23)) ssRxLfsr   <- mkReg(23'h00FFFF);
  Reg#(Bit#(16)) ssTxDatR   <- mkReg(16'h0000);
  Reg#(Bit#(2))  ssTxKR     <- mkReg(2'b00);
  Reg#(Bit#(1))  ssTxIdleR  <- mkReg(1);
  Reg#(Bit#(2))  ssPwrR     <- mkReg(2'b10);
  Reg#(UInt#(4)) ssTxPh     <- mkReg(0);
  Reg#(Bool)     ssTxBusy   <- mkReg(False);
  Reg#(Bit#(32)) ssTxHdrLat <- mkReg(0);
  Reg#(Bit#(32)) ssTxDatLat <- mkReg(0);
  Reg#(UInt#(4)) ssRxPh     <- mkReg(0);
  Reg#(Bit#(16)) ssRxH0     <- mkReg(0);
  Reg#(Bit#(16)) ssRxH1     <- mkReg(0);
  Reg#(Bit#(16)) ssRxD0     <- mkReg(0);
  Reg#(Bit#(16)) ssRxD1     <- mkReg(0);
  Reg#(Bit#(32)) ssRxHdrR   <- mkReg(0);
  Reg#(Bit#(32)) ssRxDatR   <- mkReg(0);
  Reg#(Bool)     ssRxValidR <- mkReg(False);
  Reg#(Bool)     ssCrcOkR   <- mkReg(False);
  Reg#(Bool)     ssSendP[2] <- mkCReg(2, False);
  Reg#(Bool)     ssRstP[2]  <- mkCReg(2, False);
  Wire#(Bit#(16)) pipeRxD   <- mkDWire(0);
  Wire#(Bit#(2))  pipeRxK   <- mkDWire(0);
  Wire#(Bit#(1))  pipeRxV   <- mkDWire(0);
  Wire#(Bit#(1))  pipeRxId  <- mkDWire(1);
  Wire#(Bit#(1))  pipeSts   <- mkDWire(0);

  // xHCI 1.2 TRB Ring DMA engine state
  Reg#(XhState)  xhSt       <- mkReg(XhIdle);
  Reg#(Bit#(32)) xhCmdPtr   <- mkReg(0);
  Reg#(Bit#(32)) xhEvtPtr   <- mkReg(0);
  Reg#(Bit#(1))  xhPcs      <- mkReg(1);
  Reg#(Bit#(1))  xhEcs      <- mkReg(1);
  Reg#(Bit#(8))  xhNxSlot   <- mkReg(1);
  Reg#(Bit#(32)) xhTrb0     <- mkReg(0);
  Reg#(Bit#(32)) xhTrb1     <- mkReg(0);
  Reg#(Bit#(32)) xhTrb2     <- mkReg(0);
  Reg#(Bit#(32)) xhTrb3     <- mkReg(0);
  Reg#(Bit#(32)) xhEvtWord  <- mkReg(0);
  Reg#(Bit#(32)) xhCntR     <- mkReg(0);
  Reg#(Bit#(32)) xhStsR[2]  <- mkCReg(2, 0);
  Reg#(Bit#(1))  xhIpR[2]   <- mkCReg(2, 0);
  Reg#(Bool)     xhDbP[2]   <- mkCReg(2, False);
  Reg#(Bit#(32)) xhDbVal[2] <- mkCReg(2, 0);
  Reg#(Bool)     xhRstP[2]  <- mkCReg(2, False);
  Reg#(Bool)     xhPrtP[2]  <- mkCReg(2, False);
  Reg#(Bool)     xhPtrInit  <- mkReg(False);
  Reg#(Bool)     xhReqBusy  <- mkReg(False);
  Reg#(Bool)     xhReqSent  <- mkReg(False);
  Reg#(RegReq#(32, 32)) xhReqR <- mkReg(unpack(0));
  Wire#(Bool)           dmaRdy  <- mkDWire(False);
  Wire#(Bool)           dmaRspV <- mkDWire(False);
  Wire#(RegRsp#(32))    dmaRspX <- mkDWire(unpack(0));
  Reg#(Bool)            xhTxPktP[2] <- mkCReg(2, False);
  Reg#(Bit#(8))         xhTxByte[2] <- mkCReg(2, 0);
  Reg#(Bool)            xhSsKick[2] <- mkCReg(2, False);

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
    rg.cap_in({25'b0, pack(cfg.xhci), pack(cfg.usb3), pack(cfg.stream), pack(cfg.sof), pack(isUlpi), modeBits});
    rg.version_in(cfg.xhci ? 32'h0004_0000 : 32'h0003_0000);

    if (cfg.sof) rg.frame_num_frame_in(frameCnt);

    if (cfg.usb3) begin
      Bit#(4) ltBits = (ssLtssm == SsU0) ? 4'd2 : ((ssLtssm == SsPolling) ? 4'd1 : ((ssLtssm == SsRecovery) ? 4'd3 : 4'd0));
      rg.ss_sts_ltssm_in(ltBits);
      rg.ss_sts_link_up_in(pack(ssLtssm == SsU0));
      rg.ss_sts_tx_busy_in(pack(ssTxBusy));
      rg.ss_sts_rx_valid_in(pack(ssRxValidR));
      rg.ss_sts_crc_ok_in(pack(ssCrcOkR));
      rg.ss_rx_hdr_in(ssRxHdrR);
      rg.ss_rx_data_in(ssRxDatR);
    end

    if (cfg.xhci) begin
      rg.cap_hciver_in(32'h0120_0020);
      rg.hcsparams1_in(32'h0100_0110); // MaxPorts=1, MaxIntrs=1, MaxSlots=16
      rg.usbsts_in({xhStsR[0][31:1], pack(rg.usbcmd_rs == 1'b0)});
      rg.iman_ip_in(xhIpR[0]);
      rg.evt_trb_in(xhEvtWord);
      rg.xhci_cnt_in(xhCntR);
    end
  endrule

  // 软件写入事件锁存（不读普通配置寄存器，消除与 tx_rx_step 的调度环）
  rule sw_latch_tx (rg.tx_data_data_wr);
    swTxPend[1] <= True;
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

  rule sw_latch_ss (cfg.usb3 && (rg.ss_ctrl_tx_send_wr || rg.ss_ctrl_link_rst_wr));
    if (rg.ss_ctrl_tx_send_wr)  ssSendP[1] <= True;
    if (rg.ss_ctrl_link_rst_wr) ssRstP[1]  <= True;
  endrule

  rule sw_latch_xhci (cfg.xhci && (rg.usbsts_clr_wr || rg.usbcmd_hcrst_wr || rg.doorbell_wr || rg.portsc0_wr || rg.iman_ip_wr));
    if (rg.usbsts_clr_wr)   xhStsR[1] <= xhStsR[1] & ~rg.usbsts_clr_wr_val;
    if (rg.iman_ip_wr)      xhIpR[1]  <= 0;
    if (rg.usbcmd_hcrst_wr) xhRstP[1] <= True;
    if (rg.portsc0_wr)      xhPrtP[1] <= True;
    if (rg.doorbell_wr) begin xhDbP[1] <= True; xhDbVal[1] <= rg.doorbell_wr_val; end
  endrule

  rule tx_rx_step;
    // TX/RX FIFO 与软件缓存同步
    if (swTxPend[0]) begin
      if (txFifo.notFull) txFifo.enq(rg.tx_data_data);
      txPidR <= rg.tx_data_pid;
      txLastR <= rg.tx_data_last;
      swTxPend[0] <= False;
    end else if (hbTxBuf[1] matches tagged Valid .hd) begin
      if (txFifo.notFull) txFifo.enq(hd);
      txPidR <= 4'b0011;
      hbTxBuf[1] <= tagged Invalid;
    end else if (ep0TxBuf[1] matches tagged Valid .ed) begin
      if (txFifo.notFull) txFifo.enq(ed);
      txPidR <= ep0TxPid[1];
      ep0TxBuf[1] <= tagged Invalid;
    end else if (xhTxPktP[1]) begin
      if (txFifo.notFull) txFifo.enq(xhTxByte[1]);
      txPidR <= 4'b0011;
      xhTxPktP[1] <= False;
    end
    if (swRxPop[0] || hbRxPop[1] || ep0RxPop[1]) begin
      if (rxFifo.notEmpty) rxFifo.deq;
      swRxPop[0] <= False;
      hbRxPop[1] <= False;
      ep0RxPop[1] <= False;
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
          end else if ((txStartPend[0] && rg.ctrl_tx_start == 1) || hbTxStart[1] || ep0TxStart[1]) begin
            txStartPend[0] <= False;
            hbTxStart[1] <= False;
            ep0TxStart[1] <= False;
            if (rg.ctrl_en == 1 || cfg.hostBridge || rg.ctrl_auto_ep0 == 1 || cfg.xhci) begin
              txSt <= TxSync;
              txBitIdx <= 0;
              txCrcR <= 16'hFFFF;
              txOnes <= 0;
              txNrzi <= 1;
              txByteR <= 8'h80;
            end
          end else if (txStartPend[0]) begin
            txStartPend[0] <= False;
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

      Bit#(7) myAddr = autoAddrV ? autoAddrR : rg.dev_addr_addr;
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
                  hbReqR[0] <= RegReq { addr: fullA, write: False, wdata: 0, wstrb: 0 };
                  hbReqV[0] <= True;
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
                hbReqR[0] <= RegReq { addr: hbAddr, write: (hbCmd == 8'h01), wdata: fullD, wstrb: 4'hF };
                hbReqV[0] <= True;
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
          hbReqV[0] <= False;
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

  // Device EP0 standard request auto-responder (handles SETUP -> GET_DESCRIPTOR / SET_ADDRESS)
  rule auto_ep0_step (rg.ctrl_auto_ep0 == 1 && !cfg.hostBridge);
    if (ep0Filling) begin
      if (ep0FillCnt < 4'd8 && !isValid(ep0TxBuf[0])) begin
        ep0TxBuf[0] <= tagged Valid usbDevDescByte(ep0FillCnt[2:0]);
        ep0TxPid[0] <= 4'b1011; // DATA1
        ep0FillCnt  <= ep0FillCnt + 1;
      end else if (ep0FillCnt == 4'd8) begin
        ep0TxStart[0] <= True;
        ep0Filling    <= False;
        ep0FillCnt    <= 0;
      end
    end else if (rxFifo.notEmpty && !ep0RxPop[0]) begin
      match {.p, .b} = rxFifo.first;
      ep0RxPop[0] <= True;
      if (p == 4'b0011 || p == 4'b1011 || p == 4'b1101) begin
        case (ep0Idx)
          4'd0: begin ep0ReqTyp <= b; ep0Idx <= 1; end
          4'd1: begin ep0Req    <= b; ep0Idx <= 2; end
          4'd2: begin ep0ValLo  <= b; ep0Idx <= 3; end
          4'd3, 4'd4, 4'd5, 4'd6: ep0Idx <= ep0Idx + 1;
          4'd7: begin
            ep0Idx <= 0;
            if (ep0ReqTyp == 8'h80 && ep0Req == 8'h06) begin
              ep0Filling <= True;
              ep0FillCnt <= 0;
            end else if (ep0ReqTyp == 8'h00 && ep0Req == 8'h05) begin
              autoAddrR     <= ep0ValLo[6:0];
              autoAddrV     <= True;
              ep0TxPid[0]   <= 4'b1011;
              ep0TxStart[0] <= True;
            end
          end
          default: ep0Idx <= 0;
        endcase
      end
    end
  endrule

  // USB 3.x SuperSpeed PIPE LTSSM + Gen1 16b / Gen2 23b Scrambler + CRC-16
  rule usb3_pipe_step (cfg.usb3);
    Bool     isGen2    = (rg.ss_ctrl_gen2 == 1);
    Bool     scrOn     = (rg.ss_ctrl_scr_en == 1);
    Bit#(23) scramSeed = isGen2 ? 23'h1DBFB2 : 23'h00FFFF;
    Bit#(2)  osSync    = isGen2 ? 2'b10 : 2'b11;
    Bit#(2)  datSync   = isGen2 ? 2'b01 : 2'b00;
    if (rg.ss_ctrl_en == 0) begin
      ssLtssm   <= SsRxDetect;
      ssTxIdleR <= 1;
      ssPwrR    <= 2'b10;
      ssTxBusy  <= False;
      ssTxPh    <= 0;
      ssRxPh    <= 0;
      ssTxLfsr  <= scramSeed;
      ssRxLfsr  <= scramSeed;
      ssSendP[0] <= False;
      ssRstP[0]  <= False;
    end else if (ssRstP[0]) begin
      ssRstP[0] <= False;
      ssLtssm   <= SsRecovery;
      ssTxBusy  <= False;
      ssTxPh    <= 0;
      ssRxPh    <= 0;
    end else case (ssLtssm)
      SsRxDetect: begin
        ssPwrR    <= 2'b00;
        ssTxIdleR <= 1;
        if (pipeSts == 1 || pipeRxId == 0 || rg.ss_ctrl_lpbk == 1) ssLtssm <= SsPolling;
      end
      SsPolling: begin
        ssTxIdleR <= 0;
        ssTxDatR  <= 16'h4ABC;
        ssTxKR    <= 2'b01;
        ssTxLfsr  <= scramSeed;
        if (pipeRxV == 1 || rg.ss_ctrl_lpbk == 1) ssLtssm <= SsU0;
      end
      SsRecovery: begin
        ssTxIdleR <= 0;
        ssTxDatR  <= 16'h4ABC;
        ssTxKR    <= 2'b01;
        ssLtssm   <= SsPolling;
      end
      SsU0: begin
        ssTxIdleR <= 0;
        if (!ssTxBusy && (ssSendP[0] || xhSsKick[1])) begin
          ssSendP[0]  <= False;
          xhSsKick[1] <= False;
          ssTxBusy    <= True;
          ssTxPh      <= 0;
          ssTxHdrLat  <= rg.ss_tx_hdr;
          ssTxDatLat  <= rg.ss_tx_data;
        end else if (ssTxBusy) begin
          Bit#(16) raw = 0;
          Bit#(2)  dk  = datSync;
          case (ssTxPh)
            0: begin raw = 16'hFBBC; dk = osSync; ssTxLfsr <= scramSeed; end
            1: raw = ssTxHdrLat[15:0];
            2: raw = ssTxHdrLat[31:16];
            3: raw = ssTxDatLat[15:0];
            4: raw = ssTxDatLat[31:16];
            5: raw = ssPktCrc16(ssTxHdrLat, ssTxDatLat);
            default: begin raw = 16'hFDFD; dk = osSync; end
          endcase
          if (dk == datSync && scrOn) begin
            if (isGen2) begin
              match {.nl, .mk} = ssScram23(ssTxLfsr);
              ssTxLfsr <= nl;
              ssTxDatR <= raw ^ mk;
            end else begin
              match {.nl, .mk} = ssScram16(truncate(ssTxLfsr));
              ssTxLfsr <= zeroExtend(nl);
              ssTxDatR <= raw ^ mk;
            end
          end else ssTxDatR <= raw;
          ssTxKR <= dk;
          if (ssTxPh == 6) ssTxBusy <= False;
          else ssTxPh <= ssTxPh + 1;
        end else begin
          ssTxDatR <= 16'h0000;
          ssTxKR   <= datSync;
        end

        Bit#(16) inD = (rg.ss_ctrl_lpbk == 1) ? ssTxDatR : pipeRxD;
        Bit#(2)  inK = (rg.ss_ctrl_lpbk == 1) ? ssTxKR   : pipeRxK;
        Bool     inV = (rg.ss_ctrl_lpbk == 1) ? True     : (pipeRxV == 1);
        if (inV) begin
          if (inK == osSync && inD == 16'hFBBC) begin
            ssRxPh   <= 1;
            ssRxLfsr <= scramSeed;
          end else if (ssRxPh >= 1 && ssRxPh <= 5 && inK == datSync) begin
            Bit#(16) dec = inD;
            if (scrOn) begin
              if (isGen2) begin
                match {.nl, .mk} = ssScram23(ssRxLfsr);
                ssRxLfsr <= nl;
                dec = inD ^ mk;
              end else begin
                match {.nl, .mk} = ssScram16(truncate(ssRxLfsr));
                ssRxLfsr <= zeroExtend(nl);
                dec = inD ^ mk;
              end
            end
            case (ssRxPh)
              1: ssRxH0 <= dec;
              2: ssRxH1 <= dec;
              3: ssRxD0 <= dec;
              4: ssRxD1 <= dec;
              5: begin
                Bit#(32) rh = {ssRxH1, ssRxH0};
                Bit#(32) rd = {ssRxD1, ssRxD0};
                ssRxHdrR   <= rh;
                ssRxDatR   <= rd;
                ssRxValidR <= True;
                ssCrcOkR   <= (dec == ssPktCrc16(rh, rd));
                ssRxPh     <= 0;
              end
            endcase
            if (ssRxPh < 5) ssRxPh <= ssRxPh + 1;
          end
        end
      end
    endcase
  endrule

  // xHCI 1.2 16-byte TRB Ring DMA engine (Cycle-bit C check, Link TRB wrap + TC flip, Event Ring write)
  rule xhci_dma_step (cfg.xhci);
    if (xhRstP[0]) begin
      xhRstP[0] <= False;
      if (rg.usbcmd_hcrst == 1) begin
        xhSt      <= XhIdle;
        xhNxSlot  <= 1;
        xhEvtWord <= 0;
        xhCntR    <= 0;
        xhPtrInit <= False;
        xhReqBusy <= False;
        xhReqSent <= False;
        xhPcs     <= 1;
        xhEcs     <= 1;
      end
    end else if (xhPrtP[0]) begin
      xhPrtP[0] <= False;
      if (rg.portsc0[4] == 1) xhStsR[0] <= xhStsR[0] | 32'h0000_0010; // PCD
    end else if (xhReqBusy) begin
      if (dmaRspV) begin
        Bool nextBusy = False;
        xhReqSent <= False;
        case (xhSt)
          XhFetch0: begin
            xhTrb0 <= dmaRspX.rdata;
            xhReqR <= RegReq { addr: xhCmdPtr + 4, write: False, wdata: 0, wstrb: 4'hF };
            nextBusy = True;
            xhSt <= XhFetch1;
          end
          XhFetch1: begin
            xhTrb1 <= dmaRspX.rdata;
            xhReqR <= RegReq { addr: xhCmdPtr + 8, write: False, wdata: 0, wstrb: 4'hF };
            nextBusy = True;
            xhSt <= XhFetch2;
          end
          XhFetch2: begin
            xhTrb2 <= dmaRspX.rdata;
            xhReqR <= RegReq { addr: xhCmdPtr + 12, write: False, wdata: 0, wstrb: 4'hF };
            nextBusy = True;
            xhSt <= XhFetch3;
          end
          XhFetch3: begin
            xhTrb3 <= dmaRspX.rdata;
            xhSt   <= XhDecode;
          end
          XhWrEvt0: begin
            xhReqR <= RegReq { addr: xhEvtPtr + 4, write: True, wdata: 0, wstrb: 4'hF };
            nextBusy = True;
            xhSt <= XhWrEvt1;
          end
          XhWrEvt1: begin
            xhReqR <= RegReq { addr: xhEvtPtr + 8, write: True, wdata: xhEvtWord, wstrb: 4'hF };
            nextBusy = True;
            xhSt <= XhWrEvt2;
          end
          XhWrEvt2: begin
            Bit#(32) evtDw3 = {xhTrb3[31:24], 8'h00, 6'd33, 9'h0, xhEcs}; // Command Completion Event
            xhReqR <= RegReq { addr: xhEvtPtr + 12, write: True, wdata: evtDw3, wstrb: 4'hF };
            nextBusy = True;
            xhSt <= XhWrEvt3;
          end
          XhWrEvt3: begin
            xhEvtPtr <= xhEvtPtr + 16;
            xhCntR   <= xhCntR + 1;
            xhStsR[0] <= xhStsR[0] | 32'h0000_0008; // EINT
            xhIpR[0]  <= 1;
            // Continue draining ring until Cycle bit mismatch
            xhReqR <= RegReq { addr: xhCmdPtr, write: False, wdata: 0, wstrb: 4'hF };
            nextBusy = True;
            xhSt <= XhFetch0;
          end
          default: xhSt <= XhIdle;
        endcase
        xhReqBusy <= nextBusy;
      end else if (!xhReqSent && dmaRdy) begin
        xhReqSent <= True;
      end
    end else begin
      case (xhSt)
        XhIdle: begin
          if (xhDbP[0] && rg.usbcmd_rs == 1) begin
            xhDbP[0] <= False;
            Bit#(32) startPtr = xhPtrInit ? xhCmdPtr : {rg.crcr[31:4], 4'b0};
            Bit#(32) evBase   = xhPtrInit ? xhEvtPtr : (rg.erdp != 0 ? {rg.erdp[31:4], 4'b0} : {rg.erstba[31:4], 4'b0});
            if (!xhPtrInit) begin
              xhPcs     <= rg.crcr[0];
              xhCmdPtr  <= startPtr;
              xhEvtPtr  <= evBase;
              xhPtrInit <= True;
            end
            if (startPtr != 0 && xhDbVal[0] == 0) begin
              xhReqR    <= RegReq { addr: startPtr, write: False, wdata: 0, wstrb: 4'hF };
              xhReqBusy <= True;
              xhReqSent <= False;
              xhSt      <= XhFetch0;
            end else if (startPtr != 0) begin
              // Non-zero doorbell: emit USB2/USB3 TX packet & transfer completion
              xhTxByte[0] <= xhDbVal[0][7:0];
              xhTxPktP[0] <= True;
              if (cfg.usb3 && ssLtssm == SsU0) xhSsKick[0] <= True;
              xhEvtWord <= {8'h01, 16'h0000, xhDbVal[0][7:0]};
              xhReqR    <= RegReq { addr: evBase, write: True, wdata: rg.dcbaap, wstrb: 4'hF };
              xhReqBusy <= True;
              xhReqSent <= False;
              xhSt      <= XhWrEvt0;
            end
          end
        end
        XhDecode: begin
          Bit#(1) trbC  = xhTrb3[0];
          Bit#(1) trbTc = xhTrb3[1];
          Bit#(6) trbTy = xhTrb3[15:10];
          if (trbC != xhPcs) begin
            xhSt <= XhIdle;
          end else if (trbTy == 6'd6) begin
            // Link TRB: wrap command ring pointer to DW0 target and toggle PCS if TC=1
            Bit#(32) nextPtr = {xhTrb0[31:4], 4'b0};
            xhCmdPtr <= nextPtr;
            if (trbTc == 1) xhPcs <= ~xhPcs;
            xhReqR    <= RegReq { addr: nextPtr, write: False, wdata: 0, wstrb: 4'hF };
            xhReqBusy <= True;
            xhReqSent <= False;
            xhSt      <= XhFetch0;
          end else begin
            Bit#(32) ev = xhciEvalTrb(xhTrb3, xhNxSlot);
            if (trbTy == 6'd11 && xhNxSlot < 8'd16) xhNxSlot <= xhNxSlot + 1;
            if (trbTy == 6'd1 || trbTy == 6'd2) begin
              xhTxByte[0] <= xhTrb2[7:0];
              xhTxPktP[0] <= True;
              if (cfg.usb3 && ssLtssm == SsU0) xhSsKick[0] <= True;
            end
            xhEvtWord <= ev;
            xhCmdPtr  <= xhCmdPtr + 16;
            xhReqR    <= RegReq { addr: xhEvtPtr, write: True, wdata: xhCmdPtr + xhTrb1, wstrb: 4'hF };
            xhReqBusy <= True;
            xhReqSent <= False;
            xhSt      <= XhWrEvt0;
          end
        end
        default: xhSt <= XhIdle;
      endcase
    end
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
    method Bool valid = hbReqV[1] && !hbRdy;
    method RegReq#(32, 32) req = hbReqR[1];
    method Action ready(Bool x);
      hbRdy <= x;
    endmethod
    method Action resp(Bool v, RegRsp#(32) x);
      hbRspV <= v;
      hbRspX <= x;
    endmethod
  endinterface

  interface RegManager dma;
    method Bool valid = cfg.xhci && xhReqBusy && !xhReqSent;
    method RegReq#(32, 32) req = xhReqR;
    method Action ready(Bool x);
      dmaRdy <= x;
    endmethod
    method Action resp(Bool v, RegRsp#(32) x);
      dmaRspV <= v;
      dmaRspX <= x;
    endmethod
  endinterface

  interface Usb3PipePins pipe;
    method Bit#(16) tx_data     = cfg.usb3 ? ssTxDatR : 16'h0000;
    method Bit#(2)  tx_datak    = cfg.usb3 ? ssTxKR : 2'b00;
    method Bit#(1)  tx_elecidle = cfg.usb3 ? ssTxIdleR : 1'b1;
    method Bit#(2)  powerdown   = cfg.usb3 ? ssPwrR : 2'b10;
    method Action phy(Bit#(16) rx_data, Bit#(2) rx_datak, Bit#(1) rx_valid, Bit#(1) rx_elecidle, Bit#(1) phy_status);
      pipeRxD  <= rx_data;
      pipeRxK  <= rx_datak;
      pipeRxV  <= rx_valid;
      pipeRxId <= rx_elecidle;
      pipeSts  <= phy_status;
    endmethod
  endinterface

  method Bool irq = ((stSof[0]    & rg.int_en_sof_ie)     == 1)
                 || ((stTxDone[0] & rg.int_en_tx_done_ie) == 1)
                 || ((stRxDone[0] & rg.int_en_rx_done_ie) == 1)
                 || ((stBusRst[0] & rg.int_en_reset_ie)   == 1)
                 || ((stErr[0]    & rg.int_en_err_ie)     == 1)
                 || (cfg.xhci && (rg.usbcmd_inte == 1) && (rg.iman_ie == 1) && (xhIpR[0] == 1));
endmodule

endpackage
