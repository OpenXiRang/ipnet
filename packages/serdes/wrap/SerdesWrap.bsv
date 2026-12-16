package SerdesWrap;

// 由 ip.yaml 的 emit 段生成，勿手改。
// 扁平端口顶层：中立契约 + apb4 绑定 + 扁平化。可独立综合与独立流片。

import Apb4::*;
import RegIf::*;
import Serdes::*;

interface SerdesWrapIfc;
  interface Apb4SlavePins#(8, 32) bus;
  interface SerdesPins#(10) pins;
endinterface

(* synthesize *)
(* default_clock_osc = "clk", default_reset = "rst_n" *)
module mkSerdesWrap_10(SerdesWrapIfc);
  SerdesIfc#(8, 32, 1, 10, 1, 1) m <- mkSerdes(SerdesCfg { prbs: True, code8b10b: True, elastic_buf: True, oversample_cdr: False, loopback: True });
  Apb4SlavePins#(8, 32) sl <- mkApb4Bind(m.regs);

  interface bus = sl;
  interface pins = m.pins;
endmodule

endpackage
