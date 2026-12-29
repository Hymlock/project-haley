// Haley Office: Libreon's engine-office and engine-pdf (GPL-3.0-or-later, see LICENSE and
// README-HALEY.md), with LibreOffice core + the Collabora front-end (MPL-2.0) and PDFium
// (BSD/Apache) as prebuilt native code from the staged bundle.
//   -PhaleyOfficeBundle=<folder with jniLibs/<abi>/*.so, assets/ and MANIFEST.json>
// The engine itself needs Android 12 (API 31); the module keeps Haley's minSdk and Haley
// offers Office only on API 31 and up (HaleyOfficeBridge checks Build.VERSION).
import java.security.MessageDigest

apply(plugin = "com.android.library")
// android.builtInKotlin=false in gradle.properties: without the Kotlin plugin the module's .kt
// sources would not compile and the app would miss dev.offlineoffice.office.*.
apply(plugin = "org.jetbrains.kotlin.android")

val bundle = file(providers.gradleProperty("haleyOfficeBundle").get())
val manifestFile = bundle.resolve("MANIFEST.json")
require(manifestFile.isFile && bundle.resolve("assets/dist/cool.html").isFile &&
    bundle.resolve("assets/unpack").isDirectory) {
    "The configured Haley Office bundle is incomplete: $bundle"
}

// The phone type being built (the app's -PhaleyAbi): its engine must be complete, exact and listed.
val officeAbi = providers.gradleProperty("haleyAbi").orNull ?: "arm64-v8a"
val officeLibs = listOf("androidapp", "c++_shared", "freebl3", "lo-native-code", "nspr4", "nss3", "nssckbi", "nssdbm3",
    "nssutil3", "oopdf", "pdfium", "plc4", "plds4", "smime3", "softokn3", "sqlite3", "ssl3").map { "lib$it.so" }.toSet()

// Every native library is checked against MANIFEST.json (size and SHA-256) before packaging.
val verifyOfficeBundle by tasks.registering {
    inputs.file(manifestFile)
    doLast {
        @Suppress("UNCHECKED_CAST")
        val libs = (groovy.json.JsonSlurper().parse(manifestFile) as Map<String, Any>)["libs"] as Map<String, List<Any>>
        val prefix = "jniLibs/$officeAbi/"
        val listed = libs.keys.filter { it.startsWith(prefix) }.map { it.removePrefix(prefix) }.toSet()
        require(listed == officeLibs) {
            "Office bundle for $officeAbi must list exactly ${officeLibs.sorted()}; missing ${(officeLibs - listed).sorted()}, extra ${(listed - officeLibs).sorted()}"
        }
        val present = bundle.resolve(prefix).listFiles().orEmpty().filter { it.name.endsWith(".so") }.map { it.name }.toSet()
        require(present == officeLibs) { "Office bundle folder $prefix has unlisted or missing libraries: ${(present - officeLibs) + (officeLibs - present)}" }
        for ((path, spec) in libs) {
            if (!path.startsWith(prefix)) continue
            val f = bundle.resolve(path)
            require(f.isFile && f.length() == (spec[0] as Number).toLong()) { "Office library missing or wrong size: $path" }
            val bytes = f.readBytes()
            val digest = MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it) }
            require(digest == spec[1]) { "Office library checksum mismatch: $path" }
            // The ELF header says which phone type the library is for: 32-bit ARM or 64-bit ARM only.
            val (elfClass, machine) = if (officeAbi == "armeabi-v7a") 1 to 40 else 2 to 183
            // \x7fELF, the class, little-endian, version 1, a shared object (ET_DYN), the machine.
            fun u16(at: Int) = (bytes[at].toInt() and 0xff) or ((bytes[at + 1].toInt() and 0xff) shl 8)
            require(bytes.size > 20 && bytes[0] == 0x7f.toByte() && bytes[1] == 'E'.code.toByte() &&
                bytes[2] == 'L'.code.toByte() && bytes[3] == 'F'.code.toByte() && bytes[4].toInt() == elfClass &&
                bytes[5].toInt() == 1 && bytes[6].toInt() == 1 && u16(16) == 3 && u16(18) == machine) {
                "Office library is not an $officeAbi ELF: $path"
            }
        }
    }
}
tasks.matching { it.name == "preBuild" }.configureEach { dependsOn(verifyOfficeBundle) }

extensions.configure<com.android.build.api.dsl.LibraryExtension> {
    namespace = "dev.offlineoffice.office"
    compileSdk = 36
    defaultConfig {
        minSdk = 26
        consumerProguardFiles("consumer-rules.pro")
    }
    sourceSets.getByName("main") {
        jniLibs.srcDir(bundle.resolve("jniLibs"))
        assets.srcDir(bundle.resolve("assets"))
    }
    // The engine reads its resources straight from the APK.
    androidResources { noCompress += listOf("rdb", "res", "dat", "bin") }
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
}
dependencies {
    add("implementation", "androidx.core:core-ktx:1.17.0")
    constraints {
        // Use the offline-cached compatible AndroidX collection artifact.
        add("implementation", "androidx.collection:collection:1.1.0")
    }
    add("api", "org.jetbrains.kotlinx:kotlinx-coroutines-android:1.11.0")
}
