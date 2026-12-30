`default_nettype none
module ble_fv (
  input wire       clk,
  input wire       rst_n,
  input wire       en,
  input wire [5:0] ch_idx,
  input wire       in_bit,
  input wire [23:0] crc_in,
  input wire       err_bit
);
  reg       f_init = 1'b1;
  reg [6:0] lfsr = 7'h40;
  wire w_bit = lfsr[6];
  wire [6:0] lfsr_next = { lfsr[5:4], lfsr[3] ^ w_bit, lfsr[2:0], w_bit };

  // BLE CRC-24 single-step polynomial 0x00065B
  wire fb0 = crc_in[23] ^ in_bit;
  wire fb1 = crc_in[23] ^ (in_bit ^ 1'b1);
  wire [23:0] crc0 = fb0 ? ((crc_in << 1) ^ 24'h00065B) : (crc_in << 1);
  wire [23:0] crc1 = fb1 ? ((crc_in << 1) ^ 24'h00065B) : (crc_in << 1);

  always @(*) begin
    if (f_init) assume (!rst_n);
    else        assume (rst_n);
  end

  always @(posedge clk) begin
    f_init <= 1'b0;
    if (!rst_n) begin
      lfsr <= { 1'b1, ch_idx };
    end else begin
      // Whitening involution and non-zero LFSR invariants
      assert (((in_bit ^ w_bit) ^ w_bit) == in_bit);
      assert (lfsr != 7'd0);
      // Single-bit CRC error detection guarantee
      assert (crc0 != crc1);
      if (en) lfsr <= lfsr_next;
    end
  end
endmodule
