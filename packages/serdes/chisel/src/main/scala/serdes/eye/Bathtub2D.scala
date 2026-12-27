package serdes.eye

import chisel3._
import serdes.cfg.SerdesParams

/** Non-destructive 64x64 (deltaPhase in [-32,+31] x deltaVref in [-32,+31])
  * 2D bathtub eye monitor exposing live horizontal width and vertical height.
  */
class Bathtub2D(val p: SerdesParams) extends Module {
  val io = IO(new Bundle {
    val start       = Input(Bool())
    val sampleValid = Input(Bool())
    val refBit      = Input(Bool())
    val shadowBit   = Input(Bool())
    val dwellCycles = Input(UInt(8.W))
    val busy        = Output(Bool())
    val done        = Output(Bool())
    val curPhase    = Output(SInt(7.W)) // [-32, +31]
    val curVref     = Output(SInt(7.W)) // [-32, +31]
    val eyeWidth    = Output(UInt(7.W)) // Open coordinates at vref=0
    val eyeHeight   = Output(UInt(7.W)) // Open coordinates at phase=0
    val totalOpen   = Output(UInt(13.W))
  })

  val active   = RegInit(false.B)
  val doneR    = RegInit(false.B)
  val pIdx     = RegInit(0.U(6.W))
  val vIdx     = RegInit(0.U(6.W))
  val dwellCnt = RegInit(0.U(8.W))
  val errCnt   = RegInit(0.U(8.W))
  val widthR   = RegInit(0.U(7.W))
  val heightR  = RegInit(0.U(7.W))
  val openR    = RegInit(0.U(13.W))

  val curErr = io.sampleValid && (io.refBit =/= io.shadowBit)
  val nextErr = errCnt +& curErr.asUInt
  val dwellLim = Mux(io.dwellCycles === 0.U, 1.U, io.dwellCycles)

  when(io.start && !active) {
    active   := true.B
    doneR    := false.B
    pIdx     := 0.U
    vIdx     := 0.U
    dwellCnt := 0.U
    errCnt   := 0.U
    widthR   := 0.U
    heightR  := 0.U
    openR    := 0.U
  }.elsewhen(active && io.sampleValid) {
    when(dwellCnt + 1.U >= dwellLim) {
      val cellOpen = nextErr === 0.U
      when(cellOpen) {
        openR := openR + 1.U
        when(vIdx === 32.U) { widthR := widthR + 1.U }
        when(pIdx === 32.U) { heightR := heightR + 1.U }
      }
      dwellCnt := 0.U
      errCnt   := 0.U
      when(pIdx === 63.U) {
        pIdx := 0.U
        when(vIdx === 63.U) {
          active := false.B
          doneR  := true.B
        }.otherwise {
          vIdx := vIdx + 1.U
        }
      }.otherwise {
        pIdx := pIdx + 1.U
      }
    }.otherwise {
      dwellCnt := dwellCnt + 1.U
      errCnt   := nextErr(7, 0)
    }
  }

  io.busy      := active
  io.done      := doneR
  io.curPhase  := (pIdx.zext - 32.S).asSInt(6, 0).asSInt
  io.curVref   := (vIdx.zext - 32.S).asSInt(6, 0).asSInt
  io.eyeWidth  := widthR
  io.eyeHeight := heightR
  io.totalOpen := openR
}
