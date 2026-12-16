package SerdesUnifiedTb;

import ConfigReg::*;
import RegIf::*;
import SerdesAbi::*;
import SerdesPcs::*;
import Serdes::*;

(* synthesize *)
module mkSerdesUnifiedTb(Empty);
  SerdesIfc#(8, 32, 10) dut <- mkSerdes(SerdesCfg {
    lanes: 1, coding: 1, speed_tier: 1, prbs: True, code8b10b: True,
    elastic_buf: True, oversample_cdr: False, loopback: True
  });
  Reg#(Bit#(8)) step <- mkConfigReg(0);

  rule wire_loop;
    dut.pins.rx_data(dut.pins.tx_data);
    dut.pma.rx_data(dut.pma.tx_data);
    dut.pma.rx_valid(True);
  endrule

  rule run_seq (step < 12);
    if (step == 0) begin
      let _ <- dut.regs.access(RegReq { addr: 8'h04, write: True, wdata: 32'hBC, wstrb: 4'hF });
    end else if (step == 1) begin
      let _ <- dut.regs.access(RegReq { addr: 8'h00, write: True, wdata: 32'h27, wstrb: 4'hF });
    end else if (step == 4) begin
      let _ <- dut.regs.access(RegReq { addr: 8'h04, write: True, wdata: 32'h5A, wstrb: 4'hF });
    end else if (step == 5) begin
      let _ <- dut.regs.access(RegReq { addr: 8'h00, write: True, wdata: 32'h07, wstrb: 4'hF });
    end else if (step == 8) begin
      let rx <- dut.regs.access(RegReq { addr: 8'h08, write: False, wdata: 0, wstrb: 4'hF });
      if (rx.rdata[7:0] != 8'h5A) $finish(1);
    end else if (step == 9) begin
      let st <- dut.regs.access(RegReq { addr: 8'h0C, write: False, wdata: 0, wstrb: 4'hF });
      if (st.rdata[0] != 1) $finish(1);
    end else if (step == 10) begin
      dut.pipe.tx_data(10'h2AA);
      dut.pipe.tx_ctrl(4'h1);
    end else if (step == 11) begin
      $display("PASS SerdesUnifiedTb");
      $finish(0);
    end
    step <= step + 1;
  endrule
endmodule
endpackage
