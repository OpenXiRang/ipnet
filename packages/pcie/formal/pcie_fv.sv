module pcie_fv (
  input wire clk,
  input wire rst,
  input wire en,
  input wire tx_posted,
  input wire tx_nonposted,
  input wire cpl_rx
);
  reg [7:0] fc_p = 8'd16;
  reg [7:0] fc_np = 8'd8;
  reg fc_init = 1'b0;

  always @(posedge clk) begin
    if (rst || !en) begin
      fc_p <= 8'd16;
      fc_np <= 8'd8;
      fc_init <= 1'b0;
    end else begin
      fc_init <= 1'b1;
      if (tx_posted && fc_p > 0) fc_p <= fc_p - 8'd1;
      if (cpl_rx && fc_np < 8'd8) begin
        if (!(tx_nonposted && fc_np > 0))
          fc_np <= fc_np + 8'd1;
      end else if (tx_nonposted && fc_np > 0) begin
        fc_np <= fc_np - 8'd1;
      end
    end
  end

  reg past_valid = 1'b0;
  always @(posedge clk) begin
    past_valid <= 1'b1;
    if (!past_valid) assume(rst);
    if (past_valid && !rst && en) begin
      assert(fc_p <= 8'd16);
      assert(fc_np <= 8'd8);
      if (!$past(rst) && $past(en && tx_posted && fc_p == 0))
        assert(fc_p == 0);
    end
  end
endmodule
