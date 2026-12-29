import java.security.MessageDigest

apply(plugin = "com.android.library")

val input = file(providers.gradleProperty("haleyCodeBundle").get())
val approved = mapOf(
    "arm64-v8a" to "D5A2CD57A6E9DE7713B58AFFA9F51373E9FE4D81A96818E25564F25F88CABEE5",
    "armeabi-v7a" to "03ACBAC085EA0B5A9221C46973D18222FD50AF1793A3DDB28A455B8A7079A2C4",
    "x86_64" to "B0E03742AF165FC6E4FFBCB79ACCBE634D33C57119F3272C23D1CB0C2DE9A78C",
)
val nativeRoot = input.resolve("jniLibs")
val staged = nativeRoot.listFiles()?.toList().orEmpty()
require(staged.isNotEmpty()) { "No Haley QuickJS JNI bundle was provided." }
require(staged.all { it.isDirectory && it.name in approved }) { "Unrecognized Haley QuickJS ABI." }
for (abi in staged) {
    val library = abi.resolve("libhaley_code.so")
    require(abi.listFiles()?.contentEquals(arrayOf(library)) == true && library.isFile) {
        "Haley QuickJS staging must contain only its one native library per ABI."
    }
    val digest = MessageDigest.getInstance("SHA-256")
    library.inputStream().use { stream ->
        val bytes = ByteArray(64 * 1024)
        while (true) {
            val n = stream.read(bytes)
            if (n <= 0) break
            digest.update(bytes, 0, n)
        }
    }
    val hex = digest.digest().joinToString("") { "%02X".format(it.toInt() and 0xFF) }
    require(hex == approved[abi.name]) { "Haley QuickJS bundle hash mismatch for ${abi.name}." }
}

extensions.configure<com.android.build.api.dsl.LibraryExtension> {
    namespace = "com.local.haley.code"
    compileSdk = 36
    defaultConfig { minSdk = 26 }
    sourceSets.getByName("main").jniLibs.srcDir(nativeRoot)
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
}
