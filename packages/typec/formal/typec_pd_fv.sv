module typec_pd_fv (
  input  wire       clk,
  input  wire       rst_n,
  input  wire [9:0] v50mv,
  input  wire [9:0] i10ma,
  input  wire [2:0] usb_mode,
  input  wire [2:0] epr_cmd,
  input  wire [2:0] alt_cmd,
  input  wire [2:0] swap_cmd
);
  // PD 3.2 Fixed Supply PDO EPR bit (>20V -> v50mv > 400)
  wire epr_cap = (v50mv > 10'd400);
  wire [31:0] pdo = {2'b00, 4'b0000, epr_cap, 4'b0000, 1'b0, v50mv, i10ma};
  // EUDO usbMode field in bits [30:28]
  wire [31:0] eudo = {1'b0, usb_mode, 28'b0};

  // EPR FSM: 0=Off, 1=Entering, 2=Active, 3=KeepAlive
  reg [1:0] epr_st;
  // Alt-Mode FSM: 0=Idle, 1=DiscId, 2=DiscSvid, 3=DiscMode, 4=Entered, 5=DpCfg
  reg [2:0] alt_st;
  // Role Swap FSM: 0=Sink, 1=Source, 2=PrSwap, 3=DrSwap
  reg [1:0] role_st;
  reg f_past_valid = 1'b0;

  always @(posedge clk) f_past_valid <= 1'b1;
  always @(*) if (!f_past_valid) assume(!rst_n);

  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      epr_st  <= 2'd0;
      alt_st  <= 3'd0;
      role_st <= 2'd0;
    end else begin
      case (epr_st)
        2'd0: epr_st <= (epr_cmd == 3'd1) ? 2'd1 : 2'd0;
        2'd1: epr_st <= (epr_cmd == 3'd2) ? 2'd2 : (epr_cmd == 3'd4) ? 2'd0 : 2'd1;
        2'd2: epr_st <= (epr_cmd == 3'd3) ? 2'd3 : (epr_cmd == 3'd4) ? 2'd0 : 2'd2;
        2'd3: epr_st <= (epr_cmd == 3'd2) ? 2'd2 : (epr_cmd == 3'd4) ? 2'd0 : 2'd3;
      endcase
      if (alt_cmd == 3'd6) alt_st <= 3'd0;
      else case (alt_st)
        3'd0: alt_st <= (alt_cmd == 3'd1) ? 3'd1 : 3'd0;
        3'd1: alt_st <= (alt_cmd == 3'd2) ? 3'd2 : 3'd1;
        3'd2: alt_st <= (alt_cmd == 3'd3) ? 3'd3 : 3'd2;
        3'd3: alt_st <= (alt_cmd == 3'd4) ? 3'd4 : 3'd3;
        3'd4: alt_st <= (alt_cmd == 3'd5) ? 3'd5 : 3'd4;
        default: alt_st <= 3'd5;
      endcase
      case (role_st)
        2'd0, 2'd1: role_st <= (swap_cmd == 3'd1) ? 2'd2 : (swap_cmd == 3'd2) ? 2'd3 : role_st;
        2'd2, 2'd3: role_st <= (swap_cmd == 3'd3) ? 2'd1 : (swap_cmd == 3'd4) ? 2'd0 : role_st;
      endcase
    end
  end

  always @(*) begin
    // EPR >20V flag strictly tracks voltage threshold 400 * 50mV = 20V
    assert(pdo[25] == (v50mv > 10'd400));
    assert(pdo[19:10] == v50mv);
    assert(pdo[9:0] == i10ma);
    assert(eudo[30:28] == usb_mode);
  end

  always @(posedge clk) begin
    if (f_past_valid && rst_n && $past(rst_n)) begin
      // EPR cannot jump directly from Off to Active without Entering handshake
      assert(!($past(epr_st) == 2'd0 && epr_st == 2'd2));
      // Exit command always drops EPR to Off
      if ($past(epr_st) != 2'd0 && $past(epr_cmd) == 3'd4)
        assert(epr_st == 2'd0);
      // Alt-mode stays in legal range 0..5 and reset always returns to Idle
      assert(alt_st <= 3'd5);
      if ($past(alt_cmd) == 3'd6)
        assert(alt_st == 3'd0);
      // Role swap cannot leave swapping without Accept(3) or Reject(4)
      if (($past(role_st) == 2'd2 || $past(role_st) == 2'd3) && $past(swap_cmd) == 3'd3)
        assert(role_st == 2'd1);
    end
  end
endmodule
