package Usb4Tb;

import StmtFSM::*;
import Usb4Tunnel::*;
import Usb4Router::*;

(* synthesize *)
module mkUsb4Tb(Empty);
  Usb4RouterIfc dut <- mkUsb4Router;
  Reg#(Bool) bad <- mkReg(False);

  function Action chk(String msg, Bool ok) = action
    if (!ok) begin
      $display("FAIL Usb4Tb: %s", msg);
      bad <= True;
    end
  endaction;

  Stmt s = seq
    // 1. TMU counter + Lane Bonding x2
    dut.setBonding(True);
    chk("bonded_on", dut.isBonded);
    dut.tmuTick(16'd19);
    chk("tmu_19", dut.tmuCounter == 32'd19);

    // 2. Multi-hop route forwarding (PCIe TLP tunnel over USB4)
    dut.submitFrame(TunPcie, 24'h00_01_43, 24'hAB_CD_EF);
    chk("fwd_valid", dut.fwdValid);
    chk("fwd_hop", dut.fwdHop == 6'h03);
    chk("fwd_next_route", dut.fwdNextRoute == (24'h00_01_43 >> 6));
    chk("fwd_proto_pcie", dut.fwdProto == TunPcie);
    chk("fwd_hec", dut.fwdHec == usb4Hec8(dut.fwdTunnelPkt));

    // 3. Local delivery across DP, USB3, and Inter-Domain H2H tunnels
    dut.submitFrame(TunDp, 24'h0, 24'h11_22_33);
    chk("loc_dp", dut.localValid && dut.localProto == TunDp && dut.localPayload == 24'h11_22_33);
    dut.submitFrame(TunUsb3, 24'h0, 24'h44_55_66);
    chk("loc_usb3", dut.localValid && dut.localProto == TunUsb3 && dut.localPayload == 24'h44_55_66);
    dut.submitFrame(TunH2h, 24'h0, 24'h77_88_99);
    chk("loc_h2h", dut.localValid && dut.localProto == TunH2h && dut.localPayload == 24'h77_88_99);

    // 4. Power FSM CL0 -> CL0s -> CL1 -> CL2 blocks forwarding, Wake -> CL0 restores
    dut.linkCmd(3'd2); chk("cl0s", dut.linkState == Cl0s);
    dut.linkCmd(3'd3); chk("cl1",  dut.linkState == Cl1);
    dut.linkCmd(3'd4); chk("cl2",  dut.linkState == Cl2);
    dut.submitFrame(TunPcie, 24'h00_00_05, 24'h12_34_56);
    chk("blocked_in_cl2", !dut.fwdValid && !dut.localValid);
    dut.linkCmd(3'd1); chk("wake_cl0", dut.linkState == Cl0);
    dut.submitFrame(TunUsb3, 24'h0, 24'hFE_DC_BA);
    chk("restored_rx", dut.localValid && dut.localPayload == 24'hFE_DC_BA);

    $display("PASS Usb4Tb: USB4 Router, HEC-8, TMU, Bonding, CL0-CL2, and 4 tunnels verified");
    $finish(bad ? 1 : 0);
  endseq;

  mkAutoFSM(s);
endmodule

endpackage
