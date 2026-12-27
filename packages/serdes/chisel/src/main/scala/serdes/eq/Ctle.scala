package serdes.eq

import chisel3._
import serdes.cfg.SerdesParams

/** First-order digital zero-pole high-frequency boost CTLE. */
class Ctle(val p: SerdesParams) extends Module {
  val dw = p.dataWidth
  val io = IO(new Bundle {
    val inValid   = Input(Bool())
    val inData    = Input(SInt(dw.W))
    val boostGain = Input(UInt(8.W)) // Q0.8 high-pass boost coefficient
    val outValid  = Output(Bool())
    val outData   = Output(SInt(dw.W))
  })

  val prev = RegInit(0.S(dw.W))
  val valR = RegInit(false.B)
  val outR = RegInit(0.S(dw.W))

  val diff  = io.inData -& prev
  val boost = (diff * io.boostGain.zext) >> 8
  val yRaw  = io.inData.pad(dw + 10) +& boost.pad(dw + 10)
  val maxV  = ((BigInt(1) << (dw - 1)) - 1).S((dw + 12).W)
  val minV  = (-(BigInt(1) << (dw - 1))).S((dw + 12).W)
  val ySat  = Mux(yRaw > maxV, maxV, Mux(yRaw < minV, minV, yRaw))

  when(io.inValid) {
    prev := io.inData
    outR := ySat(dw - 1, 0).asSInt
  }
  valR := io.inValid

  io.outValid := valR
  io.outData  := outR
}
