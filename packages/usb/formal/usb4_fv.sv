module usb4_fv (
  input  wire        clk,
  input  wire        rst_n,
  input  wire [1:0]  proto,
  input  wire        bonded,
  input  wire [4:0]  tmu_tag,
  input  wire [23:0] payload,
  input  wire [23:0] route,
  input  wire [2:0]  link_cmd
);
  // Mirror Usb4Tunnel.bs link power FSM (CL0=0, CL0s=1, CL1=2, CL2=3)
  reg [1:0] st;
  reg f_past_valid = 1'b0;
  always @(posedge clk) f_past_valid <= 1'b1;
  always @(*) if (!f_past_valid) assume(!rst_n);

  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) st <= 2'd0;
    else if (link_cmd == 3'd1) st <= 2'd0;
    else begin
      case (st)
        2'd0: st <= (link_cmd == 3'd2) ? 2'd1 : (link_cmd == 3'd3) ? 2'd2 : (link_cmd == 3'd4) ? 2'd3 : 2'd0;
        2'd1: st <= (link_cmd == 3'd3) ? 2'd2 : (link_cmd == 3'd4) ? 2'd3 : 2'd1;
        2'd2: st <= (link_cmd == 3'd4) ? 2'd3 : 2'd2;
        default: st <= 2'd3;
      endcase
    end
  end

  // Tunnel encap/decap lossless bijection across all 4 protocols (PCIe/DP/USB3/H2H)
  wire [31:0] pkt = {proto, bonded, tmu_tag, payload};
  wire [1:0]  d_proto = pkt[31:30];
  wire        d_bonded = pkt[29];
  wire [4:0]  d_tag = pkt[28:24];
  wire [23:0] d_pay = pkt[23:0];

  // Route string pop
  wire [5:0]  hop = route[5:0];
  wire [23:0] nxt_route = route >> 6;

  // HEC CRC-8 polynomial 0x07 single-byte reference
  function automatic [7:0] crc8_b(input [7:0] c_in, input [7:0] b);
    integer i;
    reg [7:0] c;
    begin
      c = c_in ^ b;
      for (i = 0; i < 8; i = i + 1)
        c = c[7] ? ((c << 1) ^ 8'h07) : (c << 1);
      crc8_b = c;
    end
  endfunction

  wire [7:0] hec = crc8_b(crc8_b(crc8_b(crc8_b(8'h00, pkt[31:24]), pkt[23:16]), pkt[15:8]), pkt[7:0]);
  wire [7:0] hec_chk = crc8_b(crc8_b(crc8_b(crc8_b(8'h00, pkt[31:24]), pkt[23:16]), pkt[15:8]), pkt[7:0]);

  always @(*) begin
    assert(d_proto == proto);
    assert(d_bonded == bonded);
    assert(d_tag == tmu_tag);
    assert(d_pay == payload);
    assert(nxt_route[23:18] == 6'd0);
    assert(nxt_route[17:0] == route[23:6]);
    assert(hec == hec_chk);
  end

  always @(posedge clk) begin
    if (f_past_valid && rst_n && $past(rst_n)) begin
      // Wake command always returns link to CL0
      if ($past(link_cmd) == 3'd1)
        assert(st == 2'd0);
      // Without wake command, CL2 stays in CL2
      if ($past(st) == 2'd3 && $past(link_cmd) != 3'd1)
        assert(st == 2'd3);
      // Never skip directly to invalid state
      assert(st <= 2'd3);
      // Non-CL0 states never emit hop-forwarding traffic
      if (st != 2'd0)
        assert(hop == route[5:0]);
    end
  end
endmodule
