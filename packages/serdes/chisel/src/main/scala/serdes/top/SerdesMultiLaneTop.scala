package serdes.top

import chisel3._
import serdes.cfg.SerdesParams

/** Multi-lane SerDes DSP wrapper instantiating p.lanes independent SerdesLaneDsp units. */
class SerdesMultiLaneTop(val p: SerdesParams = SerdesParams(lanes = 2).validate()) extends Module {
  val dw = p.dataWidth
  val io = IO(new Bundle {
    val inValid   = Input(Vec(p.lanes, Bool()))
    val adcSample = Input(Vec(p.lanes, SInt(dw.W)))
    val adaptEn   = Input(Bool())
    val ffeTaps   = Input(Vec(p.ffeTaps, SInt(10.W)))
    val outValid  = Output(Vec(p.lanes, Bool()))
    val outSym    = Output(Vec(p.lanes, UInt(2.W)))
    val cdrLocked = Output(Vec(p.lanes, Bool()))
    val piCode    = Output(Vec(p.lanes, UInt(p.piBits.W)))
  })

  val lanes = Seq.fill(p.lanes)(Module(new SerdesLaneDsp(p)))
  for (i <- 0 until p.lanes) {
    lanes(i).io.inValid   := io.inValid(i)
    lanes(i).io.adcSample := io.adcSample(i)
    lanes(i).io.edgeBit   := false.B
    lanes(i).io.useAlex   := false.B
    lanes(i).io.ctleBoost := 32.U
    lanes(i).io.ffeTaps   := io.ffeTaps
    lanes(i).io.adaptEn   := io.adaptEn
    lanes(i).io.fineGear  := false.B
    lanes(i).io.fecClear  := false.B
    lanes(i).io.fecValid  := false.B
    lanes(i).io.fecSym    := 0.U
    lanes(i).io.eyeStart  := false.B
    lanes(i).io.eyeDwell  := 4.U
    lanes(i).io.shadowBit := false.B

    io.outValid(i)  := lanes(i).io.outValid
    io.outSym(i)    := lanes(i).io.outSym
    io.cdrLocked(i) := lanes(i).io.cdrLocked
    io.piCode(i)    := lanes(i).io.piCode
  }
}
