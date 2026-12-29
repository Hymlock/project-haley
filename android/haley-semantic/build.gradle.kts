import java.security.MessageDigest

apply(plugin = "com.android.library")

// The pinned MiniLM files from the Studio donor (semantic-minilm-l6-v2).
// HaleySemanticEncoder checks the same digests again at load.
val assets = file(providers.gradleProperty("haleySemanticAssets").get())
val pinned = mapOf(
    "semantic-minilm-l6-v2/model_qint8_arm64.onnx" to "4278337fd0ff3c68bfb6291042cad8ab363e1d9fbc43dcb499fe91c871902474",
    "semantic-minilm-l6-v2/vocab.txt" to "07eced375cec144d27c900241f3e339478dec958f92fddbc551f295c992038a3",
)
for ((path, sha) in pinned) {
    val f = assets.resolve(path)
    require(f.isFile) { "Missing Haley semantic asset $path." }
    val hex = MessageDigest.getInstance("SHA-256").digest(f.readBytes()).joinToString("") { "%02x".format(it.toInt() and 0xFF) }
    require(hex == sha) { "Haley semantic asset hash mismatch for $path." }
}

extensions.configure<com.android.build.api.dsl.LibraryExtension> {
    namespace = "com.local.haley.semantic"
    compileSdk = 36
    defaultConfig { minSdk = 26 }
    sourceSets.getByName("main").assets.srcDir(assets)
    // The model file is read from its folder on the phone; only the vocabulary is packed.
    androidResources { ignoreAssetsPattern = "!.svn:!.git:!.ds_store:!*.scc:.*:!CVS:!thumbs.db:!picasa.ini:!*~:!*.gguf:!*.onnx" }
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
}

dependencies {
    "implementation"("com.microsoft.onnxruntime:onnxruntime-android:1.26.0")
}
