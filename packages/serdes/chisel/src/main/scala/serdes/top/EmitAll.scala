package serdes.top

import circt.stage.ChiselStage
import serdes.cfg.{MuellerMuller, Nrz, Pam4, Rs528, Rs544, SerdesParams}

object EmitAll extends App {
  val outDir = if (args.nonEmpty) args(0) else "../rtl"
  val firOpts = Array(
    "-disable-all-randomization",
    "-strip-debug-info",
    "--lowering-options=disallowLocalVariables,disallowPackedArrays,locationInfoStyle=none",
    "--split-verilog"
  )

  val nrzParams = SerdesParams(
    lanes = 1, adcBits = 8, piBits = 6, dataWidth = 16,
    modulation = Nrz, cdrKind = MuellerMuller, fecKind = Rs528,
    ffePre = 1, ffePost = 3, dfeTaps = 4, kUnroll = 1
  ).validate()

  val pam4Params = SerdesParams(
    lanes = 1, adcBits = 8, piBits = 7, dataWidth = 16,
    modulation = Pam4, cdrKind = MuellerMuller, fecKind = Rs544,
    ffePre = 1, ffePost = 3, dfeTaps = 4, kUnroll = 1
  ).validate()

  ChiselStage.emitSystemVerilogFile(new SerdesLaneDsp(nrzParams), Array("--target-dir", outDir), firOpts)
  ChiselStage.emitSystemVerilogFile(new serdes.eq.Dfe(pam4Params), Array("--target-dir", outDir + "/pam4"), firOpts)
  println(s"Emitted split SystemVerilog into $outDir")
}
