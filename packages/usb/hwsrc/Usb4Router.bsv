package Usb4Router;

import Usb4Tunnel::*;

typedef struct {
  Bool   gen4;
  Bool   bonded;
  Bit#(6) myHopId;
} Usb4Cfg deriving (Bits, Eq);

interface Usb4RouterIfc;
  method Action      linkCmd(Bit#(3) cmd);
  method Usb4LinkState linkState;
  method Action      setBonding(Bool en);
  method Bool        isBonded;
  method Action      tmuTick(Bit#(16) delta);
  method Bit#(32)    tmuCounter;
  method Action      submitFrame(Usb4Proto proto, Bit#(24) route, Bit#(24) payload);
  method Bool        fwdValid;
  method Bit#(6)     fwdHop;
  method Bit#(24)    fwdNextRoute;
  method Bit#(8)     fwdHec;
  method Bit#(32)    fwdTunnelPkt;
  method Usb4Proto   fwdProto;
  method Bool        localValid;
  method Bit#(24)    localPayload;
  method Usb4Proto   localProto;
  method Bit#(32)    pktCount;
endinterface

(* synthesize *)
module mkUsb4Router(Usb4RouterIfc);
  Reg#(Usb4LinkState) linkR   <- mkReg(Cl0);
  Reg#(Bool)          bondR   <- mkReg(True);
  Reg#(Bit#(32))      tmuR    <- mkReg(0);
  Reg#(Bool)          fwdVR   <- mkReg(False);
  Reg#(Bit#(6))       fwdHopR <- mkReg(0);
  Reg#(Bit#(24))      fwdRtR  <- mkReg(0);
  Reg#(Bit#(8))       fwdHecR <- mkReg(0);
  Reg#(Bit#(32))      fwdPktR <- mkReg(0);
  Reg#(Usb4Proto)     fwdPrR  <- mkReg(TunUsb3);
  Reg#(Bool)          locVR   <- mkReg(False);
  Reg#(Bit#(24))      locPlR  <- mkReg(0);
  Reg#(Usb4Proto)     locPrR  <- mkReg(TunUsb3);
  Reg#(Bit#(32))      cntR    <- mkReg(0);

  method Action linkCmd(Bit#(3) cmd);
    linkR <= usb4LinkNext(linkR, cmd);
  endmethod

  method Usb4LinkState linkState = linkR;

  method Action setBonding(Bool en);
    bondR <= en;
  endmethod

  method Bool isBonded = bondR;

  method Action tmuTick(Bit#(16) delta);
    tmuR <= tmuR + zeroExtend(delta);
  endmethod

  method Bit#(32) tmuCounter = tmuR;

  method Action submitFrame(Usb4Proto proto, Bit#(24) route, Bit#(24) payload);
    Bit#(32) pkt = usb4TunnelEncap(proto, bondR, tmuR[4:0], payload);
    Bit#(8)  hec = usb4Hec8(pkt);
    Bit#(6)  hop = usb4NextHop(route);
    Bit#(24) nxt = usb4RoutePop(route);
    cntR <= cntR + 1;
    if (linkR == Cl0) begin
      if (hop == 6'd0) begin
        match {.dp, .db, .dt, .dl} = usb4TunnelDecap(pkt);
        locVR  <= True;
        locPrR <= dp;
        locPlR <= dl;
        fwdVR  <= False;
      end else begin
        fwdVR   <= True;
        fwdHopR <= hop;
        fwdRtR  <= nxt;
        fwdHecR <= hec;
        fwdPktR <= pkt;
        fwdPrR  <= proto;
        locVR   <= False;
      end
    end else begin
      fwdVR <= False;
      locVR <= False;
    end
  endmethod

  method Bool      fwdValid     = fwdVR;
  method Bit#(6)   fwdHop       = fwdHopR;
  method Bit#(24)  fwdNextRoute = fwdRtR;
  method Bit#(8)   fwdHec       = fwdHecR;
  method Bit#(32)  fwdTunnelPkt = fwdPktR;
  method Usb4Proto fwdProto     = fwdPrR;
  method Bool      localValid   = locVR;
  method Bit#(24)  localPayload = locPlR;
  method Usb4Proto localProto   = locPrR;
  method Bit#(32)  pktCount     = cntR;
endmodule

endpackage
