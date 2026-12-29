// The root Android application plugin already provides the pinned AGP classpath.
apply(plugin = "com.android.library")
extensions.configure<com.android.build.api.dsl.LibraryExtension> {
    namespace = "com.local.haley.document"
    compileSdk = 36
    defaultConfig {
        minSdk = 26
        consumerProguardFiles("consumer-rules.pro")
    }
    // A manifest class name is not a class definition. Fail before packaging if a
    // staging copy drops the optional native sources while including the module.
    val documentSources = file("../app/src/haleyDocument/java")
    val rootPackage = documentSources.resolve("com/local/haley/agent")
    val required = listOf(
        "capture/CaptureOcrBridge.java",
        "capture/DocumentCaptureActivity.java",
        "capture/DocumentCaptureRegistry.java",
        "capture/DocumentSession.java",
        "capture/PictureTextReader.java",
        "ocr/HaleyOcr.java",
        "ocr/TableTextRecognizer.java",
        "ocr/OcrTableAdapter.java",
    )
    for (source in required) {
        require(rootPackage.resolve(source).isFile) {
            "Haley document source is missing from this build stage: " + source
        }
    }
    sourceSets.getByName("main").java.srcDir(documentSources)
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
}
dependencies {
    add("implementation", "androidx.camera:camera-camera2:1.5.2")
    add("implementation", "androidx.camera:camera-lifecycle:1.5.2")
    add("implementation", "androidx.camera:camera-view:1.5.2")
    // Haley's live camera records video (cached offline at the same version).
    add("implementation", "androidx.camera:camera-video:1.5.2")
    add("implementation", "androidx.lifecycle:lifecycle-livedata:2.6.2")
    // Text reading: PaddleOCR PP-OCRv5 (Apache-2.0) on the ONNX Runtime the app already carries,
    // in place of Google's closed ML Kit (owner decision, Dec 27 2026). Models: -PhaleyOcrBundle.
    add("implementation", "com.microsoft.onnxruntime:onnxruntime-android:1.26.0")
    // ML Kit used to raise these; keep the verified versions the app itself runs.
    add("implementation", "androidx.core:core:1.17.0")
    add("implementation", "androidx.collection:collection:1.4.2")
    add("implementation", "androidx.activity:activity:1.9.0")
    add("implementation", "androidx.fragment:fragment:1.7.1")
}