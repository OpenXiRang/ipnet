  always @(posedge clock) begin
    if (!reset) begin
      p_rs_sreg_zero_ind: assert (
        sReg_0 == 10'd0 && sReg_1 == 10'd0 && sReg_2 == 10'd0 && sReg_3 == 10'd0 &&
        sReg_4 == 10'd0 && sReg_5 == 10'd0 && sReg_6 == 10'd0 && sReg_7 == 10'd0 &&
        sReg_8 == 10'd0 && sReg_9 == 10'd0 && sReg_10 == 10'd0 && sReg_11 == 10'd0 &&
        sReg_12 == 10'd0 && sReg_13 == 10'd0
      );
    end
  end
endmodule
