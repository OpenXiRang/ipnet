package EthOffloadTb;
import EthOffload::*;
(* synthesize *)
module mkEthOffloadTb(Empty);
  rule run;
    Bit#(16) s = onesCompAdd16(16'hFFFF, 16'h0002);
    if (s != 16'h0002 || checksumFinalize(s) != 16'hFFFD) begin $display("FAIL csum=%h", s); $finish(1); end
    if (!isPtpEventFrame(16'h88F7, 0) || !isPtpEventFrame(16'h0800, 16'd319) || isPtpEventFrame(16'h0800, 16'd80)) begin
      $display("FAIL PTP detect"); $finish(1);
    end
    $display("PASS EthOffloadTb: 1s-comp IPv4/TCP checksum & 1588v2 PTP detect");
    $finish(0);
  endrule
endmodule
endpackage
