package serdes.cdr

import chisel3._
import serdes.cfg.SerdesParams

/** Second-order proportional-integral CDR loop filter with frequency-offset
  * accumulator clamped to >= +/-600 ppm and Gray-coded PI phase output.
  */
class PiLoop(val p: SerdesParams) extends Module {
  val dw = p.dataWidth
  val faW = p.freqAccBits
  val piW = p.piBits
  val io = IO(new Bundle {
    val errValid   = Input(Bool())
    val phaseErr   = Input(SInt(dw.W))
    val piCode     = Output(UInt(piW.W))
    val piCodeGray = Output(UInt(piW.W))
    val freqAcc    = Output(SInt(faW.W))
    val locked     = Output(Bool())
  })

  // Clamp magnitude represents >= 600 ppm in fixed-point accumulator units
  val clampMag = math.min((1L << (faW - 2)) - 1, p.freqMaxPpm.toLong * 16L)
  val maxFreq = clampMag.S(faW.W)
  val minFreq = (-clampMag).S(faW.W)

  val freqR    = RegInit(0.S(faW.W))
  val phaseAcc = RegInit(0.U((piW + 12).W))
  val lockCnt  = RegInit(0.U(8.W))

  val propRaw = io.phaseErr.pad(faW) >> p.kpShift
  val intRaw  = io.phaseErr.pad(faW) >> p.kiShift
  val nextFreqUnclamped = freqR +& intRaw
  val nextFreq = Mux(nextFreqUnclamped > maxFreq, maxFreq,
                   Mux(nextFreqUnclamped < minFreq, minFreq, nextFreqUnclamped))

  val totalStep = (propRaw +& nextFreq)
  val stepMag   = totalStep(faW - 1, 6).asSInt
  val boundedStep = Mux(stepMag > 1.S, 1.S(8.W), Mux(stepMag < (-1).S, (-1).S(8.W), stepMag(7, 0).asSInt))
  val nextPhase = (phaseAcc.zext +& boundedStep).asUInt(piW + 11, 0)

  val smallErr = (io.phaseErr <= 4.S) && (io.phaseErr >= (-4).S)

  when(io.errValid) {
    freqR    := nextFreq
    phaseAcc := nextPhase
    when(smallErr) {
      when(lockCnt < 255.U) { lockCnt := lockCnt + 1.U }
    }.otherwise {
      lockCnt := 0.U
    }
  }

  val codeBin = phaseAcc(piW + 11, 12)
  io.piCode     := codeBin
  io.piCodeGray := codeBin ^ (codeBin >> 1)
  io.freqAcc    := freqR
  io.locked     := lockCnt >= 32.U
}
