package serdes.cdr

import chisel3._
import serdes.cfg.{Alexander, SerdesParams}

/** Dual-mode phase detector: Alexander Bang-Bang 3-sample or Mueller-Muller 1x baud-rate. */
class Pd(val p: SerdesParams) extends Module {
  val dw = p.dataWidth
  val io = IO(new Bundle {
    val valid    = Input(Bool())
    val sample   = Input(SInt(dw.W))
    val dec      = Input(SInt(3.W))
    val edgeBit  = Input(Bool()) // Used by Alexander Bang-Bang mode
    val useAlex  = Input(Bool()) // Runtime override when supported
    val phaseErr = Output(SInt(dw.W))
    val errValid = Output(Bool())
  })

  val prevS = RegInit(0.S(dw.W))
  val prevD = RegInit(1.S(3.W))
  val prevB = RegInit(false.B)
  val eR    = RegInit(0.S(dw.W))
  val vR    = RegInit(false.B)

  val curB = io.sample >= 0.S
  val alexEarly = (prevB =/= io.edgeBit) && (io.edgeBit === curB)
  val alexLate  = (prevB === io.edgeBit) && (io.edgeBit =/= curB)
  val alexErr   = Mux(alexEarly, (-1).S(dw.W), Mux(alexLate, 1.S(dw.W), 0.S(dw.W)))

  // Mueller-Muller: e_MM = x_n * d_{n-1} - x_{n-1} * d_n
  val mmRaw = (io.sample.pad(dw + 4) * prevD.pad(dw + 4)) -& (prevS.pad(dw + 4) * io.dec.pad(dw + 4))
  val maxV  = ((BigInt(1) << (dw - 1)) - 1).S((dw + 4).W)
  val minV  = (-(BigInt(1) << (dw - 1))).S((dw + 4).W)
  val mmSat = Mux(mmRaw > maxV, maxV, Mux(mmRaw < minV, minV, mmRaw))

  val selAlex = io.useAlex && (p.cdrKind == Alexander).B

  when(io.valid) {
    prevS := io.sample
    prevD := io.dec
    prevB := curB
    eR    := Mux(selAlex, alexErr, mmSat(dw - 1, 0).asSInt)
  }
  vR := io.valid

  io.phaseErr := eR
  io.errValid := vR
}
