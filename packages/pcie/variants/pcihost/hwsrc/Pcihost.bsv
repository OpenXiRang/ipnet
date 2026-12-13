package Pcihost;

import Vector::*;
import ConfigReg::*;
import RegIf::*;
import PcihostRegs::*;
import EcamAddr::*;

typedef struct {
  Bool msi;
} PcihostCfg;

interface PcihostIfc#(numeric type aw, numeric type dw, numeric type slots);
  interface RegIf#(aw, dw) regs;
  (* always_ready *) method Bool irq;
endinterface

module mkPcihost#(PcihostCfg cfg)(PcihostIfc#(aw, dw, slots))
    provisos (Mul#(TDiv#(dw, 8), 8, dw), Add#(_a, 12, aw), Add#(_w0, 32, dw));

  PcihostRegsIfc#(aw, dw) r <- mkPcihostRegs(PcihostRegsCfg { msi: cfg.msi });

  Integer nSlots = valueOf(slots);
  Vector#(slots, Reg#(Bit#(16))) cmdR     <- replicateM(mkConfigReg(0));
  Vector#(slots, Reg#(Bit#(32))) bar0R    <- replicateM(mkConfigReg(0));
  Vector#(slots, Reg#(Bit#(32))) bar1R    <- replicateM(mkConfigReg(0));
  Vector#(slots, Reg#(Bit#(8)))  intLineR <- replicateM(mkConfigReg(0));
  Vector#(slots, Reg#(Bit#(1)))  msiEnR   <- replicateM(mkConfigReg(0));
  Vector#(slots, Reg#(Bit#(32))) msiAddrR <- replicateM(mkConfigReg(0));
  Vector#(slots, Reg#(Bit#(16))) msiDataR <- replicateM(mkConfigReg(0));

  Reg#(Bit#(32)) hitsR    <- mkConfigReg(0);
  Reg#(Bit#(32)) msiVecR  <- mkConfigReg(0);
  Reg#(Bit#(32)) rawR[2]  <- mkCReg(2, 0);

  Bit#(32) active = rawR[0] & r.intx_en;

  (* no_implicit_conditions, fire_when_enabled *)
  rule drive_regs;
    Bit#(16) ns = fromInteger(nSlots);
    r.arch_id_in(32'h0600_0050);
    r.cap_in({ 15'b0, pack(cfg.msi), ns });
    r.version_in(32'h0001_0000);
    r.ecam_hits_in(hitsR);
    r.msi_vec_in(cfg.msi ? msiVecR : 0);
    r.intx_raw_in(rawR[0]);
    r.intx_sts_in(active);
  endrule

  rule catch_sw;
    Bit#(32) nextRaw = rawR[1];
    if (r.intx_clr_wr) nextRaw = nextRaw & ~r.intx_clr_wr_val;
    if (r.intx_inj_wr) nextRaw = nextRaw | r.intx_inj_wr_val;
    if (cfg.msi && r.msi_doorbell_wr && r.bridge_ctrl[1] == 1'b1) begin
      msiVecR <= r.msi_doorbell_wr_val;
      nextRaw = nextRaw | 32'h0001_0000;
    end
    rawR[1] <= nextRaw;
  endrule

  interface RegIf regs;
    method ActionValue#(RegRsp#(dw)) access(RegReq#(aw, dw) req);
      Bit#(12) a = truncate(req.addr);
      if (a < 12'h400 && r.bridge_ctrl[0] == 1'b1) begin
        hitsR <= hitsR + 1;
        Bit#(4) sl = ecamSlot(a);
        Bit#(6) off = ecamOff(a);
        if (sl >= fromInteger(nSlots)) begin
          return RegRsp { rdata: zeroExtend(32'hFFFF_FFFF), err: False };
        end else begin
          Bit#(2) si = truncate(sl);
          if (req.write) begin
            Bit#(32) v = truncate(req.wdata);
            case (off)
              6'h01: cmdR[si]     <= v[15:0];
              6'h04: bar0R[si]    <= pciBarMask0(v); // 1MB probe mask
              6'h05: bar1R[si]    <= pciBarMask1(v); // 64KB probe mask
              6'h0F: intLineR[si] <= v[7:0];
              6'h10: if (cfg.msi) msiEnR[si]   <= v[16];
              6'h11: if (cfg.msi) msiAddrR[si] <= v & 32'hFFFF_FFFC;
              6'h12: if (cfg.msi) msiDataR[si] <= v[15:0];
              default: noAction;
            endcase
            return RegRsp { rdata: 0, err: False };
          end else begin
            Bit#(32) rd = 0;
            case (off)
              6'h00: rd = ecamDevId(sl);
              6'h01: rd = { 16'h0010, cmdR[si] };
              6'h02: rd = 32'h0200_0001;
              6'h04: rd = bar0R[si];
              6'h05: rd = bar1R[si];
              6'h0D: rd = cfg.msi ? 32'h0000_0040 : 32'h0;
              6'h0F: rd = { 16'h0101, 8'h0, intLineR[si] };
              6'h10: rd = cfg.msi ? { 15'h0040, msiEnR[si], 16'h0005 } : 0;
              6'h11: rd = cfg.msi ? msiAddrR[si] : 0;
              6'h12: rd = cfg.msi ? { 16'h0, msiDataR[si] } : 0;
              default: rd = 0;
            endcase
            return RegRsp { rdata: zeroExtend(rd), err: False };
          end
        end
      end else begin
        let rsp <- r.regs.access(req);
        return rsp;
      end
    endmethod
  endinterface

  method Bool irq = (active != 0);
endmodule

endpackage
