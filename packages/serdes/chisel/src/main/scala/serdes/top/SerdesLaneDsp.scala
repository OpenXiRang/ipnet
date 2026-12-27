package serdes.top

import chisel3._
import serdes.cfg.SerdesParams
import serdes.eq.{Ctle, Dfe, Ffe, Lms}
import serdes.cdr.{Pd, PiLoop}
import serdes.fec.{FireCode, RsFec}
import serdes.eye.Bathtub2D

/** Complete single-lane parameterized SerDes DSP chain combining CTLE, FFE,
  * speculative loop-unrolled DFE, Sign-Sign LMS, 2nd-order PI-CDR,
  * FireCode/RS-FEC syndrome engine, and 64x64 2D bathtub eye monitor.
  */
class SerdesLaneDsp(val p: SerdesParams = SerdesParams().validate()) extends Module {
  val dw = p.dataWidth
  val io = IO(new Bundle {
    val inValid    = Input(Bool())
    val adcSample  = Input(SInt(dw.W))
    val edgeBit    = Input(Bool())
    val useAlex    = Input(Bool())
    val ctleBoost  = Input(UInt(8.W))
    val ffeTaps    = Input(Vec(p.ffeTaps, SInt(10.W)))
    val adaptEn    = Input(Bool())
    val fineGear   = Input(Bool())
    val fecClear   = Input(Bool())
    val fecValid   = Input(Bool())
    val fecSym     = Input(UInt(10.W))
    val eyeStart   = Input(Bool())
    val eyeDwell   = Input(UInt(8.W))
    val shadowBit  = Input(Bool())
    val outValid   = Output(Bool())
    val outSym     = Output(UInt(2.W))
    val eqSample   = Output(SInt(dw.W))
    val piCode     = Output(UInt(p.piBits.W))
    val piCodeGray = Output(UInt(p.piBits.W))
    val cdrLocked  = Output(Bool())
    val freqAcc    = Output(SInt(p.freqAccBits.W))
    val dfeTap0    = Output(SInt(dw.W))
    val fecErr     = Output(Bool())
    val eyeWidth   = Output(UInt(7.W))
    val eyeHeight  = Output(UInt(7.W))
    val eyeDone    = Output(Bool())
  })

  val ctle = Module(new Ctle(p))
  val ffe  = Module(new Ffe(p))
  val dfe  = Module(new Dfe(p))
  val lms  = Module(new Lms(p))
  val pd   = Module(new Pd(p))
  val pi   = Module(new PiLoop(p))
  val rs   = Module(new RsFec(p.fecKind))
  val fc   = Module(new FireCode())
  val eye  = Module(new Bathtub2D(p))

  ctle.io.inValid   := io.inValid
  ctle.io.inData    := io.adcSample
  ctle.io.boostGain := io.ctleBoost

  ffe.io.inValid := ctle.io.outValid
  ffe.io.inData  := ctle.io.outData
  ffe.io.taps    := io.ffeTaps

  dfe.io.inValid := ffe.io.outValid
  dfe.io.inData  := ffe.io.outData
  dfe.io.taps    := lms.io.tapsOut

  val targetAmp = (1 << (dw - 2)).S(dw.W)
  val targetVal = Mux(dfe.io.prevDec >= 0.S, targetAmp, -targetAmp)
  val dHistVec = RegInit(VecInit(Seq.fill(p.dfeTaps)(1.S(3.W))))
  when(dfe.io.outValid) {
    dHistVec(0) := dfe.io.prevDec
    for (i <- 1 until p.dfeTaps) dHistVec(i) := dHistVec(i - 1)
  }

  lms.io.valid    := dfe.io.outValid
  lms.io.adaptEn  := io.adaptEn
  lms.io.fineGear := io.fineGear
  lms.io.eqSample := dfe.io.eqSample
  lms.io.target   := targetVal
  lms.io.dHist    := dHistVec

  pd.io.valid   := dfe.io.outValid
  pd.io.sample  := dfe.io.eqSample
  pd.io.dec     := dfe.io.prevDec
  pd.io.edgeBit := io.edgeBit
  pd.io.useAlex := io.useAlex

  pi.io.errValid := pd.io.errValid
  pi.io.phaseErr := pd.io.phaseErr

  rs.io.clear   := io.fecClear
  rs.io.inValid := io.fecValid
  rs.io.inSym   := io.fecSym

  fc.io.clear   := io.fecClear
  fc.io.inValid := io.fecValid
  fc.io.inBit   := io.fecSym(0)

  eye.io.start       := io.eyeStart
  eye.io.sampleValid := dfe.io.outValid
  eye.io.refBit      := dfe.io.outSym(0)
  eye.io.shadowBit   := io.shadowBit
  eye.io.dwellCycles := io.eyeDwell

  io.outValid   := dfe.io.outValid
  io.outSym     := dfe.io.outSym
  io.eqSample   := dfe.io.eqSample
  io.piCode     := pi.io.piCode
  io.piCodeGray := pi.io.piCodeGray
  io.cdrLocked  := pi.io.locked
  io.freqAcc    := pi.io.freqAcc
  io.dfeTap0    := lms.io.tapsOut(0)
  io.fecErr     := rs.io.uncorrFlag || fc.io.errDetect
  io.eyeWidth   := eye.io.eyeWidth
  io.eyeHeight  := eye.io.eyeHeight
  io.eyeDone    := eye.io.done
}
