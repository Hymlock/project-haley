plugins {
    kotlin("jvm") version "2.3.20"
    application
}
repositories { mavenCentral() }
dependencies { implementation("computer.iroh:iroh:1.2.0") }
application { mainClass.set("HaleyIrohKt") }
// Optional: -PhaleyBuildRoot=<folder> puts the build output outside the source tree.
providers.gradleProperty("haleyBuildRoot").orNull?.let { layout.buildDirectory.set(file(it)) }
