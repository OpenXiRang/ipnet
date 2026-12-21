package Etherbone;

import Vector::*;
import ConfigReg::*;
import RegIf::*;
import EtherboneRegs::*;
import EbProto::*;

typedef struct {
  Bool wrPtp;
  Bool master;
} EtherboneCfg;

interface EtherboneIfc#(numeric type aw, numeric type dw, numeric type words);
  interface RegIf#(aw, dw) regs;
  (* always_ready *) method Bool irq;
endinterface

module mkEtherbone#(EtherboneCfg cfg)(EtherboneIfc#(aw, dw, words))
    provisos (Mul#(TDiv#(dw, 8), 8, dw), Add#(_a, 8, aw), Add#(_w0, 32, dw));

  EtherboneRegsIfc#(aw, dw) r <- mkEtherboneRegs(EtherboneRegsCfg { master: cfg.master });

  Integer nWords = valueOf(words);
  Vector#(words, Reg#(Bit#(32))) csrMem <- replicateM(mkConfigReg(0));
  Reg#(Bit#(32)) rspHdrR  <- mkConfigReg(0);
  Reg#(Bit#(32)) mstHdrR  <- mkConfigReg(0);
  Reg#(Bit#(32)) rdatR    <- mkConfigReg(0);
  Reg#(Bit#(32)) taiR     <- mkConfigReg(32'd1700000000);
  Reg#(Bit#(32)) subNsR   <- mkConfigReg(0);
  Reg#(Bool)     doneR    <- mkConfigReg(False);
  Reg#(Bool)     probeOkR <- mkConfigReg(False);
  Reg#(Bool)     errR     <- mkConfigReg(False);

  Reg#(Bool)     cmdP[2]  <- mkCReg(2, False);
  Reg#(Bit#(8))  cmdV[2]  <- mkCReg(2, 0);

  (* no_implicit_conditions, fire_when_enabled *)
  rule drive_regs;
    Bit#(16) nw16 = fromInteger(nWords);
    r.arch_id_in(32'h0600_0069);
    r.cap_in({ 14'b0, pack(cfg.master), pack(cfg.wrPtp), nw16 });
    r.version_in(32'h0001_0000);
    r.rsp_hdr_in(rspHdrR);
    r.mst_hdr_in(cfg.master ? mstHdrR : 0);
    r.rec_rdata_in(rdatR);
    r.tai_sec_in(cfg.wrPtp ? taiR : 0);
    r.sub_ns_in(cfg.wrPtp ? subNsR : 0);
    r.sts_in({ 29'b0, pack(errR), pack(probeOkR), pack(doneR) });
  endrule

  rule step_eb;
    if (cfg.wrPtp && r.ctrl[1] == 1'b1) begin
      let wrNx = ebWrPhaseStep(taiR, subNsR);
      taiR   <= tpl_1(wrNx);
      subNsR <= tpl_2(wrNx);
    end

    if (cmdP[0]) begin
      cmdP[0] <= False;
      Bit#(8) c = cmdV[0];
      if (!ebMagicOk(r.eb_hdr)) begin
        errR     <= True;
        probeOkR <= False;
        doneR    <= True;
      end else begin
        errR <= False;
        case (ebDecodeCmd(c))
          EbProbe: begin
            rspHdrR  <= ebProbeRspHdr;
            probeOkR <= True;
            doneR    <= True;
          end
          EbWrite: begin
            for (Integer i = 0; i < nWords; i = i + 1)
              if (r.rec_addr == fromInteger(i)) csrMem[i] <= r.rec_wdata;
            doneR <= True;
          end
          EbRead: begin
            Bit#(32) rv = 0;
            for (Integer i = 0; i < nWords; i = i + 1)
              if (r.rec_addr == fromInteger(i)) rv = csrMem[i];
            rdatR <= rv;
            doneR <= True;
          end
          EbWrPhase: if (cfg.wrPtp) begin
            rdatR <= subNsR;
            doneR <= True;
          end
          default: if (cfg.master && c == 8'h05) begin
            // Master outgoing probe/CSR header builder (magic 0x4E6F, v1, PF=1)
            mstHdrR  <= 32'h4E6F_1101;
            probeOkR <= True;
            doneR    <= True;
          end
        endcase
      end
    end
  endrule

  interface RegIf regs;
    method ActionValue#(RegRsp#(dw)) access(RegReq#(aw, dw) req);
      Bit#(8) a = truncate(req.addr);
      if (req.write && a == 8'h10 && r.ctrl[0] == 1'b1) begin
        Bit#(32) v = truncate(req.wdata);
        if (v[7:0] != 0) begin
          cmdP[1] <= True;
          cmdV[1] <= v[7:0];
        end
      end
      let rsp <- r.regs.access(req);
      return rsp;
    endmethod
  endinterface

  method Bool irq = doneR && (r.ctrl[2] == 1'b1);
endmodule

endpackage
