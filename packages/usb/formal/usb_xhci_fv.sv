module usb_xhci_fv (
  input  wire        clk,
  input  wire        rst,
  input  wire        db_valid,
  input  wire        trb_c,
  input  wire        trb_tc,
  input  wire [5:0]  trb_type,
  input  wire [15:0] link_target
);
  reg        pcs;
  reg [15:0] cmd_ptr;
  reg [4:0]  next_slot;
  reg        evt_valid;

  always @(posedge clk) begin
    if (rst) begin
      pcs       <= 1'b1;
      cmd_ptr   <= 16'h1000;
      next_slot <= 5'd1;
      evt_valid <= 1'b0;
    end else begin
      evt_valid <= 1'b0;
      if (db_valid && (trb_c == pcs)) begin
        if (trb_type == 6'd6) begin
          cmd_ptr <= {link_target[15:4], 4'b0};
          if (trb_tc) pcs <= ~pcs;
        end else begin
          cmd_ptr   <= cmd_ptr + 16'd16;
          evt_valid <= 1'b1;
          if (trb_type == 6'd11 && next_slot < 5'd16)
            next_slot <= next_slot + 5'd1;
        end
      end
    end
  end

  reg init = 1'b1;
  always @(posedge clk) begin
    if (init) begin
      assume(rst);
      init <= 1'b0;
    end else begin
      assume(!rst);
      // Cycle-bit ownership: mismatched C bit never emits an event or advances cmd_ptr.
      if (!$past(rst) && $past(trb_c) != $past(pcs)) begin
        assert(!evt_valid);
        assert(cmd_ptr == $past(cmd_ptr));
        assert(pcs == $past(pcs));
      end
      // Slot ID monotonicity and upper bound (1..16).
      assert(next_slot >= 5'd1 && next_slot <= 5'd16);
      if (!$past(rst)) assert(next_slot >= $past(next_slot));
      // Command ring pointer always stays 16-byte aligned.
      assert(cmd_ptr[3:0] == 4'b0000);
      // Link TRB with TC=1 flips PCS cleanly and produces no spurious event.
      if (!$past(rst) && $past(db_valid) && $past(trb_c) == $past(pcs) && $past(trb_type) == 6'd6) begin
        assert(!evt_valid);
        assert(pcs == ($past(trb_tc) ? ~$past(pcs) : $past(pcs)));
        assert(cmd_ptr == {$past(link_target[15:4]), 4'b0});
      end
    end
  end
endmodule
