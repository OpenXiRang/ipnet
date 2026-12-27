ThisBuild / version := "0.3.0"
ThisBuild / scalaVersion := "2.13.18"
ThisBuild / organization := "OpenXiRang"

val chiselVersion = "7.13.0"

lazy val root = (project in file("."))
  .settings(
    name := "serdes-dsp",
    libraryDependencies ++= Seq(
      "org.chipsalliance" %% "chisel" % chiselVersion,
      "org.scalatest" %% "scalatest" % "3.2.19" % Test
    ),
    scalacOptions ++= Seq(
      "-language:reflectiveCalls",
      "-deprecation",
      "-feature",
      "-Xcheckinit",
      "-Ymacro-annotations"
    ),
    addCompilerPlugin("org.chipsalliance" % "chisel-plugin" % chiselVersion cross CrossVersion.full)
  )
