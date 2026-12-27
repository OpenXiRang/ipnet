package serdes.cfg

sealed trait Modulation { def levels: Int }
case object Nrz  extends Modulation { val levels = 2 }
case object Pam4 extends Modulation { val levels = 4 }

sealed trait CdrKind
case object Alexander     extends CdrKind
case object MuellerMuller extends CdrKind

sealed trait FecKind { def n: Int; def k: Int; def t: Int }
case object FecNone  extends FecKind { val n = 0;    val k = 0;    val t = 0  }
case object FireCode extends FecKind { val n = 2112; val k = 2080; val t = 11 }
case object Rs528    extends FecKind { val n = 528;  val k = 514;  val t = 7  }
case object Rs544    extends FecKind { val n = 544;  val k = 514;  val t = 15 }

case class SerdesParams(
  lanes:        Int        = 1,
  adcBits:      Int        = 8,
  piBits:       Int        = 6,
  dataWidth:    Int        = 16,
  modulation:   Modulation = Nrz,
  cdrKind:      CdrKind    = MuellerMuller,
  fecKind:      FecKind    = Rs528,
  ffePre:       Int        = 1,
  ffePost:      Int        = 3,
  dfeTaps:      Int        = 4,
  kUnroll:      Int        = 1,
  maxTapSumQ8:  Int        = 256,
  kpShift:      Int        = 3,
  kiShift:      Int        = 8,
  freqAccBits:  Int        = 18,
  freqMaxPpm:   Int        = 640,
  gearShift:    Int        = 2,
  leakShift:    Int        = 7
) {
  def ffeTaps: Int = ffePre + 1 + ffePost
  def specBranches: Int = math.pow(modulation.levels, kUnroll).toInt

  /** Second barrier: post-configuration algebraic invariant checks. */
  def validate(): SerdesParams = {
    val validLanes = Set(1, 2, 4, 8, 16)
    require(validLanes.contains(lanes), s"lanes=$lanes must be in {1,2,4,8,16}")
    require(Set(1, 2, 6, 8).contains(adcBits), s"adcBits=$adcBits must be in {1,2,6,8}")
    require(piBits >= 6 && piBits <= 7, s"piBits=$piBits must be in [6,7]")
    require(dataWidth >= 8 && dataWidth <= 32, s"dataWidth=$dataWidth must be in [8,32]")
    require(ffePre >= 1 && ffePost >= 1 && ffeTaps <= 16,
      s"invalid FFE shape: pre=$ffePre post=$ffePost total=$ffeTaps")
    require(maxTapSumQ8 > 0 && maxTapSumQ8 <= 256,
      s"maxTapSumQ8=$maxTapSumQ8 must be in (0,256] (sum|c_i|<=1.0)")
    require(dfeTaps >= 1 && dfeTaps <= 8, s"dfeTaps=$dfeTaps must be in [1,8]")
    if (modulation == Pam4) {
      require(adcBits >= 2, s"PAM4 requires adcBits >= 2, got $adcBits")
      require(cdrKind == MuellerMuller, "PAM4 requires MuellerMuller baud-rate CDR")
      require(kUnroll == 1, s"PAM4 speculative DFE requires kUnroll == 1 (4 branches), got $kUnroll")
    } else {
      require(kUnroll == 1 || kUnroll == 2, s"NRZ speculative DFE requires kUnroll in {1,2}, got $kUnroll")
    }
    require(kpShift >= 0 && kpShift <= 10, s"kpShift=$kpShift out of range [0,10]")
    require(kiShift >= 0 && kiShift <= 16, s"kiShift=$kiShift out of range [0,16]")
    require(freqAccBits >= 14 && freqAccBits <= 24, s"freqAccBits=$freqAccBits out of range [14,24]")
    require(freqMaxPpm >= 600, s"PI-CDR freqMaxPpm=$freqMaxPpm must be >= 600 ppm to track +/-500 ppm")
    require(gearShift >= 0 && gearShift <= 8, s"gearShift=$gearShift out of range")
    require(leakShift >= 0 && leakShift <= 16, s"leakShift=$leakShift out of range")
    this
  }
}

object SerdesPresets {
  val PcieGen3: SerdesParams = SerdesParams(lanes = 4, adcBits = 6, modulation = Nrz, cdrKind = MuellerMuller, fecKind = FecNone).validate()
  val PcieGen4: SerdesParams = SerdesParams(lanes = 4, adcBits = 8, modulation = Nrz, cdrKind = MuellerMuller, fecKind = FecNone, ffePost = 4).validate()
  val Usb3:     SerdesParams = SerdesParams(lanes = 1, adcBits = 6, modulation = Nrz, cdrKind = Alexander, fecKind = FecNone, dfeTaps = 2).validate()
  val Eth10G:   SerdesParams = SerdesParams(lanes = 1, adcBits = 6, modulation = Nrz, cdrKind = Alexander, fecKind = FireCode, dfeTaps = 3).validate()
  val Pam4_56G: SerdesParams = SerdesParams(lanes = 2, adcBits = 8, piBits = 7, modulation = Pam4, cdrKind = MuellerMuller, fecKind = Rs544, ffePost = 4, dfeTaps = 5).validate()
  val UcieD2d:  SerdesParams = SerdesParams(lanes = 8, adcBits = 6, modulation = Nrz, cdrKind = MuellerMuller, fecKind = Rs528, ffePost = 2, dfeTaps = 2).validate()
}
