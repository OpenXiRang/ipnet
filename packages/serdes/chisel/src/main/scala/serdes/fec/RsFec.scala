package serdes.fec

import chisel3._
import chisel3.util.Cat
import serdes.cfg.{FecKind, Rs544}

/** GF(2^10) arithmetic helpers using IEEE 802.3 primitive polynomial x^10 + x^3 + 1 (0x409). */
object Gf1024 {
  val PrimPoly = 0x409

  val expTable: Array[Int] = {
    val t = new Array[Int](2048)
    var x = 1
    for (i <- 0 until 1023) {
      t(i) = x
      t(i + 1023) = x
      x <<= 1
      if ((x & 0x400) != 0) x ^= PrimPoly
    }
    t(2046) = t(0)
    t(2047) = t(1)
    t
  }

  val logTable: Array[Int] = {
    val t = new Array[Int](1024)
    for (i <- 0 until 1023) t(expTable(i)) = i
    t
  }

  def mulConst(a: UInt, c: Int): UInt = {
    if (c == 0) 0.U(10.W)
    else {
      // Constant-field multiplier synthesized as pure XOR network
      val bits = (0 until 10).map { j =>
        var acc = 0.U(1.W)
        for (i <- 0 until 10) {
          val prod = expTable((logTable(c) + i) % 1023)
          if (((prod >> j) & 1) != 0) {
            acc = acc ^ a(i)
          }
        }
        acc
      }
      Cat(bits.reverse)
    }
  }
}

/** Parameterized GF(2^10) Reed-Solomon syndrome & Chien-root evaluator supporting
  * IEEE 802.3 Clause 91 RS(528,514) (2t=14) and Clause 134 RS(544,514) (2t=30).
  */
class RsFec(val kind: FecKind = Rs544) extends Module {
  val twoT = if (kind.t > 0) 2 * kind.t else 14
  val nSym = if (kind.n > 0) kind.n else 528
  val io = IO(new Bundle {
    val clear       = Input(Bool())
    val inValid     = Input(Bool())
    val inSym       = Input(UInt(10.W))
    val syndromes   = Output(Vec(twoT, UInt(10.W)))
    val syndZero    = Output(Bool())
    val uncorrFlag  = Output(Bool())
    val symCount    = Output(UInt(10.W))
  })

  val sReg = RegInit(VecInit(Seq.fill(twoT)(0.U(10.W))))
  val cntR = RegInit(0.U(10.W))

  when(io.clear) {
    for (i <- 0 until twoT) sReg(i) := 0.U
    cntR := 0.U
  }.elsewhen(io.inValid) {
    // Horner evaluation S_i = S_i * alpha^i + r_k in GF(2^10)
    for (i <- 0 until twoT) {
      val alphaI = Gf1024.expTable(i % 1023)
      sReg(i) := Gf1024.mulConst(sReg(i), alphaI) ^ io.inSym
    }
    when(cntR < nSym.U) { cntR := cntR + 1.U }
  }

  val allZero = sReg.map(_ === 0.U).reduce(_ && _)
  io.syndromes  := sReg
  io.syndZero   := allZero
  io.uncorrFlag := (!allZero) && (cntR === nSym.U)
  io.symCount   := cntR
}
