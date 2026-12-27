module serdes_chisel_dsp_props (
  input  logic        clk,
  input  logic        rst,
  input  logic        valid,
  input  logic signed [15:0] sample,
  input  logic signed [15:0] h1,
  input  logic signed [15:0] h2,
  input  logic signed [15:0] h3,
  input  logic signed [15:0] h4,
  input  logic signed [15:0] phase_err,
  input  logic        fec_clear,
  input  logic        fec_valid
);
  logic signed [2:0]  dfe_prev_dec;
  logic signed [15:0] dfe_eq_sample;
  logic               dfe_out_valid;
  logic [1:0]         dfe_out_sym;

  Dfe dfe_dut (
    .clock(clk), .reset(rst), .io_inValid(valid), .io_inData(sample),
    .io_taps_0(h1), .io_taps_1(h2), .io_taps_2(h3), .io_taps_3(h4),
    .io_prevDec(dfe_prev_dec), .io_eqSample(dfe_eq_sample),
    .io_outValid(dfe_out_valid), .io_outSym(dfe_out_sym)
  );

  logic [5:0]         pi_code, pi_code_gray;
  logic signed [17:0] freq_acc;
  logic               cdr_locked;

  PiLoop pi_dut (
    .clock(clk), .reset(rst), .io_errValid(valid), .io_phaseErr(phase_err),
    .io_piCode(pi_code), .io_piCodeGray(pi_code_gray),
    .io_freqAcc(freq_acc), .io_locked(cdr_locked)
  );

  logic uncorr_flag;
  RsFec rs_dut (
    .clock(clk), .reset(rst), .io_clear(fec_clear), .io_inValid(fec_valid),
    .io_inSym(10'd0), .io_uncorrFlag(uncorr_flag)
  );

  localparam signed [17:0] FREQ_MAX = 18'sd10240;
  localparam signed [17:0] FREQ_MIN = -18'sd10240;

  logic init = 1'b1;
  always @(posedge clk) begin
    if (init) begin
      assume (rst);
      init <= 1'b0;
    end else begin
      assume (!rst);
      p_dfe_dec_nrz: assert (dfe_prev_dec == 3'sd1 || dfe_prev_dec == -3'sd1);
      p_pi_freq_hi:  assert (freq_acc <= FREQ_MAX);
      p_pi_freq_lo:  assert (freq_acc >= FREQ_MIN);
      p_pi_gray:     assert (pi_code_gray == (pi_code ^ (pi_code >> 1)));
      p_rs_zero_cw:  assert (!uncorr_flag);
    end
  end
endmodule
