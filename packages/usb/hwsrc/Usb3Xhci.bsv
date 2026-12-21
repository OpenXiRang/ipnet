package Usb3Xhci;

import ConfigReg::*;
import RegIf::*;

// SuperSpeed USB 3.x PIPE LFSR scramblers & CRC-16 helpers (pure combinational).
function Tuple2#(Bit#(16), Bit#(16)) ssScram16(Bit#(16) lfsr);
  Bit#(16) s = lfsr;
  Bit#(16) mask = 0;
  for (Integer i = 0; i < 16; i = i + 1) begin
    mask[i] = s[15];
    Bit#(1) fb = s[15];
    s = {s[14:0], 1'b0} ^ (fb == 1 ? 16'h0039 : 16'h0000);
  end
  return tuple2(s, mask);
endfunction

function Tuple2#(Bit#(23), Bit#(16)) ssScram23(Bit#(23) lfsr);
  Bit#(23) s = lfsr;
  Bit#(16) mask = 0;
  for (Integer i = 0; i < 16; i = i + 1) begin
    mask[i] = s[22];
    Bit#(1) fb = s[22];
    s = {s[21:0], 1'b0} ^ (fb == 1 ? 23'h210125 : 23'h000000);
  end
  return tuple2(s, mask);
endfunction

function Bit#(16) ssCrc16Step(Bit#(16) c, Bit#(16) d);
  Bit#(16) crc = c;
  for (Integer i = 0; i < 16; i = i + 1) begin
    Bit#(1) fb = crc[15] ^ d[i];
    crc = {crc[14:0], 1'b0} ^ (fb == 1 ? 16'h1021 : 16'h0000);
  end
  return crc;
endfunction

function Bit#(16) ssPktCrc16(Bit#(32) hdr, Bit#(32) dat);
  Bit#(16) c = 16'hFFFF;
  c = ssCrc16Step(c, hdr[15:0]);
  c = ssCrc16Step(c, hdr[31:16]);
  c = ssCrc16Step(c, dat[15:0]);
  c = ssCrc16Step(c, dat[31:16]);
  return ~c;
endfunction

typedef enum { SsRxDetect, SsPolling, SsU0, SsRecovery } SsLtssm deriving (Bits, Eq);

typedef enum {
  XhIdle,
  XhFetch0, XhFetch1, XhFetch2, XhFetch3,
  XhDecode,
  XhWrEvt0, XhWrEvt1, XhWrEvt2, XhWrEvt3
} XhState deriving (Bits, Eq);

// xHCI 1.2 TRB Ring pure evaluator: returns {completionCode[31:24], 16'h0, slotId[7:0]}.
function Bit#(32) xhciEvalTrb(Bit#(32) dw3, Bit#(8) nxSlot);
  Bit#(6) ty = dw3[15:10];
  Bit#(8) sl = dw3[31:24];
  if (ty == 6'd11)      return {8'h01, 16'h0000, nxSlot}; // Enable Slot
  else if (ty == 6'd12) return {8'h01, 16'h0000, sl};     // Address Device
  else if (ty == 6'd13) return {8'h01, 16'h0000, sl};     // Configure Endpoint
  else if (ty == 6'd9 || ty == 6'd23) return 32'h0100_0000; // No-Op / Cmd No-Op
  else if (ty == 6'd1 || ty == 6'd2)  return {8'h01, 16'h0000, sl}; // Normal / Setup Stage
  else                  return 32'h0500_0000;             // TRB Error
endfunction

// Device EP0 standard request descriptor bytes (18-byte USB 2.0 Device Descriptor prefix: 8 bytes).
function Bit#(8) usbDevDescByte(Bit#(3) idx);
  case (idx)
    3'd0: return 8'h12; // bLength
    3'd1: return 8'h01; // bDescriptorType (DEVICE)
    3'd2: return 8'h00; // bcdUSB lo (2.00)
    3'd3: return 8'h02; // bcdUSB hi
    3'd4: return 8'h00; // bDeviceClass
    3'd5: return 8'h00; // bDeviceSubClass
    3'd6: return 8'h00; // bDeviceProtocol
    default: return 8'h40; // bMaxPacketSize0 = 64
  endcase
endfunction

endpackage
