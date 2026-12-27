package serdes.eq

import chisel3._
import serdes.cfg.SerdesParams

/** Sign-Sign LMS adaptive equalizer engine with gear-shift step control
  * and anti-drift tap leakage.
  */
class Lms(val p: SerdesParams) extends Module {
  val dw = p.dataWidth
  val nTaps = p.dfeTaps
  val io = IO(new Bundle {
    val valid     = Input(Bool())
    val adaptEn   = Input(Bool())
    val fineGear  = Input(Bool())
    val eqSample  = Input(SInt(dw.W))
    val target    = Input(SInt(dw.W))
    val dHist     = Input(Vec(nTaps, SInt(3.W)))
    val tapsOut   = Output(Vec(nTaps, SInt(dw.W)))
    val errOut    = Output(SInt(dw.W))
  })

  val accW = dw + 8
  val tapAcc = RegInit(VecInit(Seq.fill(nTaps)(0.S(accW.W))))
  val err = io.eqSample -& io.target
  val errSign = Mux(err > 0.S, 1.S(2.W), Mux(err < 0.S, (-1).S(2.W), 0.S(2.W)))

  val stepCoarse = (1 << math.max(0, 6 - p.gearShift)).S(accW.W)
  val stepFine   = (1 << math.max(0, 3 - p.gearShift)).S(accW.W)
  val mu = Mux(io.fineGear, stepFine, stepCoarse)
  val maxAcc = ((BigInt(1) << (dw - 1)) - 1).S(accW.W) << 6
  val minAcc = (-(BigInt(1) << (dw - 1))).S(accW.W) << 6

  when(io.valid && io.adaptEn) {
    for (i <- 0 until nTaps) {
      val dSign = Mux(io.dHist(i) > 0.S, 1.S(2.W), Mux(io.dHist(i) < 0.S, (-1).S(2.W), 0.S(2.W)))
      val grad  = errSign * dSign * mu
      val leak  = tapAcc(i) >> p.leakShift
      val nextT = tapAcc(i) +& grad -& leak
      tapAcc(i) := Mux(nextT > maxAcc, maxAcc, Mux(nextT < minAcc, minAcc, nextT))
    }
  }

  for (i <- 0 until nTaps) {
    io.tapsOut(i) := (tapAcc(i) >> 6).asSInt(dw - 1, 0).asSInt
  }
  io.errOut := err
}
