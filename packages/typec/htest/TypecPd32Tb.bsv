package TypecPd32Tb;

import StmtFSM::*;
import TypecPd32::*;

(* synthesize *)
module mkTypecPd32Tb(Empty);
  Reg#(Bool) bad <- mkReg(False);
  Reg#(EprState) epr <- mkReg(EprOff);
  Reg#(AltModeState) alt <- mkReg(AltIdle);
  Reg#(PdRoleState) role <- mkReg(RoleSink);

  function Action chk(String msg, Bool ok) = action
    if (!ok) begin
      $display("FAIL TypecPd32Tb: %s", msg);
      bad <= True;
    end
  endaction;

  Stmt s = seq
    // 1. SPR 20V 5A (100W) vs EPR 48V 5A (240W) PDO bit encoding
    action
      Bit#(32) spr = mkEprPdo(400, 500);
      Bit#(32) eprPdo = mkEprPdo(960, 500);
      chk("spr_epr_bit0", spr[25] == 1'b0);
      chk("epr_48v_bit1", eprPdo[25] == 1'b1);
      chk("epr_48v_val", eprPdo[19:10] == 10'd960);
    endaction

    // 2. EUDO USB4 entry object & DP Alt-Mode VDM (SVID 0xFF01)
    action
      Bit#(32) eudo = mkEnterUsbDo(3'b010, 3'b010, 2'b01);
      Bit#(32) vdm = mkDpCfgVdm(5'h11, 1'b1);
      chk("eudo_usb4", eudo[30:28] == 3'b010);
      chk("dp_svid", vdm[31:16] == 16'hFF01);
      chk("dp_ack", vdm[7:6] == 2'b01);
    endaction

    // 3. EPR_Mode Enter -> Ack -> KeepAlive -> Ack -> Exit
    action epr <= eprFsmNext(epr, 3'd1); endaction chk("epr_entering", epr == EprEntering);
    action epr <= eprFsmNext(epr, 3'd2); endaction chk("epr_active", epr == EprActive);
    action epr <= eprFsmNext(epr, 3'd3); endaction chk("epr_ka", epr == EprKeepAlive);
    action epr <= eprFsmNext(epr, 3'd2); endaction chk("epr_active2", epr == EprActive);
    action epr <= eprFsmNext(epr, 3'd4); endaction chk("epr_off", epr == EprOff);

    // 4. DP Alt-Mode Discovery -> Enter -> Configure -> Reset
    action alt <= altModeFsmNext(alt, 3'd1); endaction chk("alt_disc_id", alt == AltDiscId);
    action alt <= altModeFsmNext(alt, 3'd2); endaction chk("alt_disc_svid", alt == AltDiscSvid);
    action alt <= altModeFsmNext(alt, 3'd3); endaction chk("alt_disc_mode", alt == AltDiscMode);
    action alt <= altModeFsmNext(alt, 3'd4); endaction chk("alt_entered", alt == AltEntered);
    action alt <= altModeFsmNext(alt, 3'd5); endaction chk("alt_dpcfg", alt == AltDpCfg);
    action alt <= altModeFsmNext(alt, 3'd6); endaction chk("alt_reset", alt == AltIdle);

    // 5. PR_Swap / DR_Swap
    action role <= pdRoleSwapNext(role, 3'd1); endaction chk("pr_swap", role == RolePrSwapping);
    action role <= pdRoleSwapNext(role, 3'd3); endaction chk("pr_source", role == RoleSource);
    action role <= pdRoleSwapNext(role, 3'd2); endaction chk("dr_swap", role == RoleDrSwapping);
    action role <= pdRoleSwapNext(role, 3'd4); endaction chk("dr_reject", role == RoleSink);

    $display("PASS TypecPd32Tb: PD 3.2 EPR 240W + EUDO + DP Alt-Mode + PR/DR Swap verified");
    $finish(bad ? 1 : 0);
  endseq;

  mkAutoFSM(s);
endmodule

endpackage
