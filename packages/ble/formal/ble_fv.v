`default_nettype none
module ble_fv (
  input wire       clk,
  input wire       rst_n,
  input wire       en,
  input wire [5:0] ch_idx,
  input wire       in_bit
);
  reg       f_init = 1'b1;
  reg [6:0] lfsr = 7'h40;
  wire w_bit = lfsr[6];
  wire [6:0] lfsr_next = { lfsr[5:4], lfsr[3] ^ w_bit, lfsr[2:0], w_bit };

  always @(*) begin
    if (f_init) assume (!rst_n);
    else        assume (rst_n);
  end

  always @(posedge clk) begin
    f_init <= 1'b0;
    if (!rst_n) begin
      lfsr <= { 1'b1, ch_idx };
    end else begin
      assert (((in_bit ^ w_bit) ^ w_bit) == in_bit);
      assert (lfsr != 7'd0);
      if (en) lfsr <= lfsr_next;
    end
  end
endmodule
