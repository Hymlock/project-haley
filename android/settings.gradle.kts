pluginManagement {
    val flutterSdkPath =
        run {
            val properties = java.util.Properties()
            file("local.properties").inputStream().use { properties.load(it) }
            val flutterSdkPath = properties.getProperty("flutter.sdk")
            require(flutterSdkPath != null) { "flutter.sdk not set in local.properties" }
            flutterSdkPath
        }

    includeBuild("$flutterSdkPath/packages/flutter_tools/gradle")

    repositories {
        google()
        mavenCentral()
        gradlePluginPortal()
    }
}

plugins {
    id("dev.flutter.flutter-plugin-loader") version "1.0.0"
    id("com.android.application") version "9.0.1" apply false
    id("org.jetbrains.kotlin.android") version "2.3.20" apply false
}

include(":app")

if (providers.gradleProperty("haleyDocument").orNull == "true") {
    include(":haley-document")
}
if (providers.gradleProperty("haleyCodeBundle").isPresent) {
    include(":haley-code")
}
// Optional pinned MiniLM encoder for memory search (-PhaleySemanticAssets=<folder holding semantic-minilm-l6-v2/>).
if (providers.gradleProperty("haleySemanticAssets").isPresent) {
    include(":haley-semantic")
}
// Optional offline Office and PDF editing (Libreon engines, GPL-3.0): -PhaleyOfficeBundle=<bundle folder>.
if (!providers.gradleProperty("haleyOfficeBundle").orNull.isNullOrBlank()) {
    include(":haley-office")
}
