package serdes.eq

import chisel3._
import chisel3.util.Cat
import serdes.cfg.{Pam4, SerdesParams}

/** Loop-unrolled speculative Decision Feedback Equalizer.
  * Precomputes candidate sums y - h1*d_cand in parallel and selects on the
  * critical path with a single 2:1 (NRZ) or 4:1 (PAM4) mux driven by d_prev.
  * Matches Z3 theorem T8_Serdes_SpecDfe_PiCdr_Closure.
  */
class Dfe(val p: SerdesParams) extends Module {
  val dw = p.dataWidth
  val nTaps = p.dfeTaps
  val isPam4 = p.modulation == Pam4

  val io = IO(new Bundle {
    val inValid   = Input(Bool())
    val inData    = Input(SInt(dw.W))
    val taps      = Input(Vec(nTaps, SInt(dw.W))) // h1..hN in data units
    val prevDec   = Output(SInt(3.W))             // NRZ: {-1,+1}, PAM4: {-3,-1,+1,+3}
    val eqSample  = Output(SInt(dw.W))            // Post-DFE equalized sample
    val outValid  = Output(Bool())
    val outSym    = Output(UInt(2.W))             // NRZ: bit 0, PAM4: 0..3
  })

  // Decision history for taps h2..hN (index 0 holds d[n-2])
  val histLen = math.max(1, nTaps - 1)
  val dHist   = RegInit(VecInit(Seq.fill(histLen)(1.S(3.W))))
  val dPrev   = RegInit(1.S(3.W))
  val dPrevId = RegInit(1.U(2.W))
  val eqR     = RegInit(0.S(dw.W))
  val valR    = RegInit(false.B)

  // Subtract tail taps h2..hN using history shift register
  val tailSum = if (nTaps <= 1) {
    0.S((dw + 4).W)
  } else {
    (1 until nTaps).map { i =>
      val tapScaled = if (isPam4) (io.taps(i) * dHist(i - 1)) >> 1 else io.taps(i) * dHist(i - 1)
      tapScaled.asSInt.pad(dw + 4)
    }.reduce(_ +& _)
  }
  val yBase = io.inData.pad(dw + 4) -& tailSum
  val h1    = io.taps(0).pad(dw + 4)

  // Speculative parallel branch computation (eliminates multiplier from h1 feedback cone)
  val ySelected = if (!isPam4) {
    val yNeg = yBase +& h1 // assuming d[n-1] = -1
    val yPos = yBase -& h1 // assuming d[n-1] = +1
    Mux(dPrevId(0), yPos, yNeg)
  } else {
    val h1x3 = (h1 * 3.S) >> 1
    val h1x1 = h1 >> 1
    val c0 = yBase +& h1x3 // assuming d[n-1] = -3
    val c1 = yBase +& h1x1 // assuming d[n-1] = -1
    val c2 = yBase -& h1x1 // assuming d[n-1] = +1
    val c3 = yBase -& h1x3 // assuming d[n-1] = +3
    Mux(dPrevId === 0.U, c0, Mux(dPrevId === 1.U, c1, Mux(dPrevId === 2.U, c2, c3)))
  }

  val maxV = ((BigInt(1) << (dw - 1)) - 1).S((dw + 4).W)
  val minV = (-(BigInt(1) << (dw - 1))).S((dw + 4).W)
  val ySat = Mux(ySelected > maxV, maxV, Mux(ySelected < minV, minV, ySelected))
  val yCur = ySat(dw - 1, 0).asSInt

  // Slicer decision
  val pamThr = (1 << (dw - 2)).S(dw.W)
  val nextId = Wire(UInt(2.W))
  val nextD  = Wire(SInt(3.W))
  if (!isPam4) {
    val bit = yCur >= 0.S
    nextId := Cat(0.U(1.W), bit)
    nextD  := Mux(bit, 1.S(3.W), (-1).S(3.W))
  } else {
    when(yCur < -pamThr) {
      nextId := 0.U; nextD := (-3).S(3.W)
    }.elsewhen(yCur < 0.S) {
      nextId := 1.U; nextD := (-1).S(3.W)
    }.elsewhen(yCur < pamThr) {
      nextId := 2.U; nextD := 1.S(3.W)
    }.otherwise {
      nextId := 3.U; nextD := 3.S(3.W)
    }
  }

  when(io.inValid) {
    dPrev   := nextD
    dPrevId := nextId
    dHist(0) := dPrev
    for (i <- 1 until histLen) {
      dHist(i) := dHist(i - 1)
    }
    eqR := yCur
  }
  valR := io.inValid

  io.prevDec  := dPrev
  io.eqSample := eqR
  io.outValid := valR
  io.outSym   := dPrevId
}
