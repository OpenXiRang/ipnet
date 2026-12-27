package serdes.fec

import chisel3._
import chisel3.util.Cat

/** IEEE 802.3 Clause 74 FireCode(2112, 2080) LFSR parity generator & syndrome checker.
  * Generator polynomial: g(x) = (x^21 + 1)(x^11 + x^2 + 1) = x^32 + x^23 + x^21 + x^11 + x^2 + 1.
  */
class FireCode extends Module {
  val io = IO(new Bundle {
    val clear     = Input(Bool())
    val inValid   = Input(Bool())
    val inBit     = Input(Bool())
    val parityOut = Output(UInt(32.W))
    val syndZero  = Output(Bool())
    val errDetect = Output(Bool())
  })

  // Low 32 bits of g(x) = x^32 + x^23 + x^21 + x^11 + x^2 + 1
  val polyMask = ((BigInt(1) << 23) | (BigInt(1) << 21) | (BigInt(1) << 11) | (BigInt(1) << 2) | 1).U(32.W)
  val lfsr = RegInit(0.U(32.W))

  val fb = io.inBit ^ lfsr(31)
  val shifted = Cat(lfsr(30, 0), 0.U(1.W))
  val nextLfsr = Mux(fb, shifted ^ polyMask, shifted)

  when(io.clear) {
    lfsr := 0.U
  }.elsewhen(io.inValid) {
    lfsr := nextLfsr
  }

  io.parityOut := lfsr
  io.syndZero  := lfsr === 0.U
  io.errDetect := lfsr =/= 0.U
}
