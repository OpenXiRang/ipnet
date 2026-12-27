package serdes.eq

import chisel3._
import serdes.cfg.SerdesParams

/** Parameterized (nPre, nPost) signed Q8.8 saturating FIR Feed-Forward Equalizer. */
class Ffe(val p: SerdesParams) extends Module {
  val dw = p.dataWidth
  val nTaps = p.ffeTaps
  val io = IO(new Bundle {
    val inValid  = Input(Bool())
    val inData   = Input(SInt(dw.W))
    val taps     = Input(Vec(nTaps, SInt(10.W))) // Q8.8 signed
    val outValid = Output(Bool())
    val outData  = Output(SInt(dw.W))
  })

  val delay = RegInit(VecInit(Seq.fill(nTaps)(0.S(dw.W))))
  val valR  = RegInit(false.B)

  when(io.inValid) {
    delay(0) := io.inData
    for (i <- 1 until nTaps) {
      delay(i) := delay(i - 1)
    }
  }
  valR := io.inValid

  val accW = dw + 14
  val prods = Seq.tabulate(nTaps) { i =>
    (delay(i).pad(accW) * io.taps(i).pad(accW)).asSInt
  }
  val sum = prods.reduce(_ +& _)
  val shifted = sum >> 8
  val maxVal = ((BigInt(1) << (dw - 1)) - 1).S((accW + 2).W)
  val minVal = (-(BigInt(1) << (dw - 1))).S((accW + 2).W)
  val sat = Mux(shifted > maxVal, maxVal, Mux(shifted < minVal, minVal, shifted))

  io.outValid := valR
  io.outData  := sat(dw - 1, 0).asSInt
}
