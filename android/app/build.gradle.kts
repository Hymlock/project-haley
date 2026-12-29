import java.util.zip.ZipFile
import java.security.MessageDigest
import java.util.Properties

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// Haley's permanent identity (owner, Dec 12). Android ties every installed copy to this id and to the
// release key for ever. Test builds sit next to the owner's own Haley as "Haley Dev".
// -PhaleyLegacy=true makes a debug build the last update of the old test install, which hands its
// data over ("Bring my Haley over"); remove it once the owner has moved.
val haleyId = "com.hymlockgroves.haley"
val haleyVersion = Regex("""(?m)^version:\s*([0-9.]+(?:-[A-Za-z0-9.]+)?)\+(\d+)""").find(rootProject.file("../pubspec.yaml").readText())
    ?: throw GradleException("pubspec.yaml has no version like 1.1.0+2")
// The phone type this download is for: -PhaleyAbi=arm64-v8a (the default) or armeabi-v7a, with
// -Ptarget-platform=android-arm64 or android-arm to match. One type per APK. The 32-bit download is
// the lean one for small phones: no chat, picture, sound, song or Office engine (HaleyFit says so there).
val haleyAbi = providers.gradleProperty("haleyAbi").orNull ?: "arm64-v8a"
val haleyLean = haleyAbi == "armeabi-v7a"
require(haleyLean || haleyAbi == "arm64-v8a") { "haleyAbi is arm64-v8a or armeabi-v7a, not $haleyAbi." }
providers.gradleProperty("target-platform").orNull?.let {
    // Flutter's own default passes a list (android-arm,android-arm64,android-x64); the ABI filter keeps one.
    val want = if (haleyLean) "android-arm" else "android-arm64"
    require(it.split(",").map(String::trim).contains(want)) { "target-platform $it does not include $want for haleyAbi $haleyAbi." }
}
val haleyLegacy = providers.gradleProperty("haleyLegacy").orNull == "true"

// Release signing: android/keystore.properties (git ignores it) names the key and holds its password.
// Only the owner types that password. There is no debug-key fallback: without the file, its key or
// a field, a release build stops (below).
// Found the same way by every worktree: android/keystore.properties if a checkout has one, else the
// file named by haleyKeystoreProperties (set once in ~/.gradle/gradle.properties), else
// keystore.properties beside the key in ~/HaleyKeys. Nothing secret lives in the repo.
val haleySigningFile = listOfNotNull(
    rootProject.file("keystore.properties"),
    providers.gradleProperty("haleyKeystoreProperties").orNull?.let { file(it) },
    File(System.getProperty("user.home"), "HaleyKeys/keystore.properties"),
).firstOrNull { it.isFile }
val haleySigning = Properties().apply {
    haleySigningFile?.reader(Charsets.UTF_8)?.use { load(it) }
}
val haleySigningGaps = listOf("storeFile", "keyAlias", "storePassword", "keyPassword").filter { haleySigning.getProperty(it).isNullOrBlank() } +
    listOfNotNull(haleySigning.getProperty("storeFile")?.takeIf { it.isNotBlank() && !file(it).isFile }?.let { "the key at $it" })

android {
    namespace = "com.privateagent.private_agent"
    // No model is packed in the app (owner, Dec 6): model weights (.gguf, .onnx) in the staged
    // bundles are left out of the package. Each model lives in its own folder on the phone
    // (HaleyModelStore) and is picked on the model selection screen.
    androidResources { ignoreAssetsPattern = "!.svn:!.git:!.ds_store:!*.scc:.*:!CVS:!thumbs.db:!picasa.ini:!*~:!*.gguf:!*.onnx" }
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion
    packaging {
        jniLibs.excludes += setOf("lib/x86/**", "lib/x86_64/**", if (haleyLean) "lib/arm64-v8a/**" else "lib/armeabi-v7a/**")
        // The studio's player (media_kit libmpv) and FFmpeg Kit each carry the NDK C++ runtime.
        jniLibs.pickFirsts += setOf("lib/$haleyAbi/libc++_shared.so")
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
        // Required by flutter_local_notifications (java.time APIs on older devices).
        isCoreLibraryDesugaringEnabled = true
    }

    defaultConfig {
        applicationId = haleyId
        ndk { abiFilters.clear(); abiFilters.add(haleyAbi) }
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        // minSdk 26: foreground-service types, gesture APIs and notification channels
        // all behave consistently from Android 8.0 upwards.
        minSdk = 26
        targetSdk = flutter.targetSdkVersion
        // From pubspec.yaml itself: Flutter's own values come from local.properties, which a direct
        // Gradle build leaves at 1 (a first release would have gone out as version 1.0, code 1).
        versionCode = haleyVersion.groupValues[2].toInt()
        versionName = haleyVersion.groupValues[1]
        // Connected accounts: the sign-in page in the system browser comes back to Haley on this
        // scheme (flutter_appauth / AppAuth, PKCE). Same as the app id, as Google asks.
        manifestPlaceholders["appAuthRedirectScheme"] = haleyId
        manifestPlaceholders["haleyLabel"] = "Haley"
        // Haley's public site, for connector sign-ins (client.json and the return address). Until
        // one is given the host is a reserved name that no link can have.
        manifestPlaceholders["haleySite"] = providers.gradleProperty("haleySite").orNull ?: "haley.invalid"
    }

    signingConfigs {
        if (haleySigningGaps.isEmpty()) create("haley") {
            storeFile = file(haleySigning.getProperty("storeFile"))
            storeType = "PKCS12"
            keyAlias = haleySigning.getProperty("keyAlias")
            storePassword = haleySigning.getProperty("storePassword")
            keyPassword = haleySigning.getProperty("keyPassword")
            enableV2Signing = true
            enableV3Signing = true // lets the key be replaced later with proof of the old one
        }
    }

    buildTypes {
        debug {
            if (!haleyLegacy) {
                // A separate package prevents a memory QA install opening an existing profile.
                val memoryQa = providers.gradleProperty("haleyMemoryQa").orNull == "true"
                val suffix = if (memoryQa) ".memoryqa" else ".dev"
                applicationIdSuffix = suffix
                manifestPlaceholders["appAuthRedirectScheme"] = "$haleyId$suffix"
                manifestPlaceholders["haleyLabel"] = if (memoryQa) "Haley Memory QA" else "Haley Dev"
            }
        }
        // The owner's own copy, compiled ahead of time: same identity, key and readable log as the debug
        // one, without its 20 to 30 second start on a 3 GB phone (Motorola, Dec 14).
        getByName("profile") {
            if (!haleyLegacy) {
                applicationIdSuffix = ".dev"
                manifestPlaceholders["appAuthRedirectScheme"] = "$haleyId.dev"
                manifestPlaceholders["haleyLabel"] = "Haley Dev"
            }
            signingConfig = signingConfigs.getByName("debug")
            isDebuggable = true
        }
        release {
            signingConfig = signingConfigs.findByName("haley")
            proguardFile(file("haley-release-rules.pro"))
        }
    }
}

if (haleyLegacy) {
    val old = "com.local.haley.jarvislocalarmqa7"
    android.defaultConfig {
        applicationId = old
        manifestPlaceholders["appAuthRedirectScheme"] = old
        manifestPlaceholders["haleyLabel"] = "Haley Local Test QA7"
    }
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

flutter {
    source = "../.."
}

dependencies {
    // Play services used to settle Guava; keep a verified version now that they are gone.
    constraints {
        implementation("com.google.guava:guava:32.0.1-android")
        // Release resolves older copies than debug; lift them to the verified ones.
        implementation("androidx.lifecycle:lifecycle-runtime:2.7.0")
        implementation("androidx.tracing:tracing:1.2.0")
    }
    implementation("computer.iroh:iroh-android:1.2.0")
    implementation("me.zhanghai.android.libarchive:library:1.1.6") {
        // AndroidX annotations are already provided by the app.
        exclude(group = "androidx.annotation", module = "annotation")
    }
    implementation("dev.rikka.shizuku:api:13.1.0")
    // Required by flutter_local_notifications for java.time support below API 26+.
    coreLibraryDesugaring("com.android.tools:desugar_jdk_libs:2.1.4")
    // Picture tools: QR and barcode read/make, offline (Apache-2.0). In the offline Maven folder.
    implementation("com.google.zxing:core:3.5.3")
    // The sensor record: Health Connect (Apache-2.0; approved by the owner, Dec 12). Ultra-wideband readiness
    // uses Android's own ranging API: androidx.core.uwb brought Google's closed Play services (nearby, base,
    // basement), which a GPL-3 app cannot ship (release sweep, Dec 26).
    implementation("androidx.health.connect:connect-client:1.1.0")
    // Coding workspace version history as real git commits, offline (EDL-1.0; owner yes, Dec 6).
    implementation("org.eclipse.jgit:org.eclipse.jgit:5.13.5.202508271544-r")
    // Haley's own shell: an ADB client in the app, paired once over Wireless debugging, so
    // skills have a strong route with no PC and no companion app (owner yes, Dec 6).
    // libadb-android: GPL-3.0-or-later or Apache-2.0. sun-security-android: GPL-2.0 with the
    // Classpath exception. Conscrypt: Apache-2.0. All in the offline Maven folder.
    implementation("com.github.MuntashirAkon:libadb-android:3.1.1")
    implementation("com.github.MuntashirAkon:sun-security-android:1.1")
    implementation("org.conscrypt:conscrypt-android:2.5.3")
}

// Optional build staging for the pre-verified, licensed Haley local voice bundle.
// No machine-specific path and no asset downloads inside Gradle. A preview
// without the voice bundle must explicitly report that local voice is unavailable.
providers.gradleProperty("haleyVoiceBundle").orNull?.let { path ->
    val bundle = file(path)
    val speechRuntime = bundle.resolve("speech-2.0.3.aar")
    val voiceAssets = bundle.resolve("assets")
    require(speechRuntime.isFile && voiceAssets.resolve("voice/asr/encoder.onnx").isFile) {
        "The configured Haley voice bundle is incomplete."
    }
    // No Amy voice files in a release (the .onnx was never packed; its card and sounds list were): the owner dropped it (Dec 9),
    // because Piper documents no licence for its recordings. Kokoro is the voice; Heart the fallback.
    tasks.matching { it.name == "mergeReleaseAssets" }.configureEach {
        doLast {
            outputs.files.forEach { out ->
                fileTree(out).matching { include("**/voice/tts/en_US-amy-medium.onnx*", "**/voice/tts/MODEL_CARD", "**/voice/tts/tokens.txt") }.forEach { it.delete() }
            }
        }
    }
    android {
        sourceSets.getByName("main") {
            java.srcDir("src/haleyVoice/java")
            assets.srcDir(voiceAssets)
            assets.srcDir("src/haleyVoice/assets")
        }
        androidResources { noCompress += listOf("onnx", "wav") }
    }
    dependencies {
        implementation(files(speechRuntime))
    }
}

// Haley's own voice (Kokoro, the voices the owner picks from) inside the APK, so first run
// speaks in it with no model downloaded (owner, Dec 8). <folder>/assets/kokoro/manifest.txt
// lists the files; the model is staged as model.onnx.pack (raw .onnx stays out of the package).
providers.gradleProperty("haleyKokoroBundle").orNull?.let { path ->
    val assets = file(path).resolve("assets")
    require(assets.resolve("kokoro/manifest.txt").isFile &&
        assets.resolve("kokoro/kokoro-multi-lang-v1_0/model.onnx.pack").isFile) {
        "The configured Haley Kokoro bundle is incomplete."
    }
    android {
        sourceSets.getByName("main") { this.assets.srcDir(assets) }
        androidResources { noCompress += listOf("pack", "bin") }
    }
}

// Wake requirements can be staged independently from the conversation bundle.
providers.gradleProperty("haleyWakeBundle").orNull?.let { path ->
    require(providers.gradleProperty("haleyVoiceBundle").isPresent) {
        "Haley wake testing requires the local voice runtime."
    }
    val wake = file(path)
    val wakeAssets = wake.resolve("assets")
    val wakeJni = wake.resolve("jniLibs")
    require(listOf("bpe.model", "tokens.txt", "encoder.onnx", "decoder.onnx", "joiner.onnx",
        "keywords_custom_base.txt").all { wakeAssets.resolve("voice/kws/$it").isFile } &&
        wakeJni.listFiles()?.any { it.resolve("libhaley_tokenizer.so").isFile } == true) {
        "The configured Haley wake bundle is incomplete."
    }
    android {
        sourceSets.getByName("main") {
            assets.srcDir(wakeAssets)
            jniLibs.srcDir(wakeJni)
        }
    }
}

// Optional, locally staged copy of the existing Haley SDXS model and JNI.
providers.gradleProperty("haleyImageBundle").orNull?.let { path ->
    val bundle = file(path)
    val assets = bundle.resolve("assets")
    val imageJni = bundle.resolve("jniLibs")
    val model = assets.resolve("image/haley-sdxs-q4_0.gguf")
    require(model.isFile && model.length() == 576414176L &&
        imageJni.listFiles()?.any { it.resolve("libhaley_image.so").isFile } == true) {
        "The configured Haley image bundle is incomplete."
    }
    android {
        sourceSets.getByName("main") {
            this.assets.srcDir(assets)
            jniLibs.srcDir(imageJni)
        }
        androidResources { noCompress += "gguf" }
    }
}

// Optional visible document capture and local OCR. Builds that omit this
// feature do not inherit its camera permission or nonexported activity.
if (providers.gradleProperty("haleyDocument").orNull == "true") {
    dependencies {
        implementation(project(":haley-document"))
    }
}

// The document module's text reader (PaddleOCR PP-OCRv5 mobile, Apache-2.0), staged by
// tool/ocr/stage_ppocrv5.py from PaddlePaddle's Hugging Face repos. Every file is pinned.
if (providers.gradleProperty("haleyDocument").orNull == "true") {
    val ocrPath = providers.gradleProperty("haleyOcrBundle").orNull
    require(!ocrPath.isNullOrBlank()) { "A document build needs -PhaleyOcrBundle (tool/ocr/stage_ppocrv5.py)." }
    val ocr = file(ocrPath).resolve("assets")
    val pinned = mapOf(
        "det.onnx" to "a431985659dc921974177a95adcfbb90fd9e51989a5e04d70d0b75f597b6e61d",
        "main.onnx" to "da72dc72ca4dc220df0dfde68c1dedc31c58d3e76a25871122e5056227d50092",
        "main.txt" to "d1979e9f794c464c0d2e0b70a7fe14dd978e9dc644c0e71f14158cdf8342af1b",
        "korean.onnx" to "92f0b7785e64fc9090106a241cf4c1eb97472824558272751b88a2a4476d3a08",
        "korean.txt" to "a88071c68c01707489baa79ebe0405b7beb5cca229f4fc94cc3ef992328802d7",
        "devanagari.onnx" to "cb789212ce96c69d3e74728ae4309d179281d68cb3945d0616b67cafab41c986",
        "devanagari.txt" to "09c7440bfc5477e5c41052304b6b185aff8c4a5e8b2b4c23c1c706f6fe1ee9fc",
    )
    for ((name, sha) in pinned) {
        val f = ocr.resolve("ocr/$name")
        require(f.isFile && MessageDigest.getInstance("SHA-256").digest(f.readBytes())
            .joinToString("") { "%02x".format(it) } == sha) { "The text reader's $name is missing or changed." }
    }
    // Raw .onnx is kept out of every package (ignoreAssetsPattern above), so the verified models
    // are staged as .onnx.pack, as the voice models are; HaleyOcr opens those names.
    val staged = layout.buildDirectory.dir("haley-ocr-assets").get().asFile
    val stagedOcr = staged.resolve("ocr")
    stagedOcr.mkdirs()
    for (name in pinned.keys) {
        val target = stagedOcr.resolve(if (name.endsWith(".onnx")) "$name.pack" else name)
        val source = ocr.resolve("ocr/$name")
        if (!target.isFile || !target.readBytes().contentEquals(source.readBytes())) source.copyTo(target, overwrite = true)
    }
    android {
        sourceSets.getByName("main") { assets.srcDir(staged) }
        androidResources { noCompress += listOf("pack") }
    }
}

// Optional verified local JavaScript interpreter. No path or automation API.
if (providers.gradleProperty("haleyCodeBundle").isPresent) {
    dependencies { implementation(project(":haley-code")) }
}

// Optional offline neural audio (Studio LocalAudio donor, sa3.cpp).
// -PhaleyAudioBundle=<folder with assets/neural-audio/{3 pinned GGUFs} and
// jniLibs/arm64-v8a/libhaley_audio.so>. Without the property the audio
// channel reports unavailable; no other engine or permission is added.
providers.gradleProperty("haleyAudioBundle").orNull?.let { path ->
    val bundle = file(path)
    val audioAssets = bundle.resolve("assets")
    val audioJni = bundle.resolve("jniLibs")
    val dit = audioAssets.resolve("neural-audio/stable-audio-open-small-dit-0.3B-v1.0-Q4_K_M.gguf")
    val ae = audioAssets.resolve("neural-audio/stable-audio-open-small-oobleck-v1.0-Q4_K_M.gguf")
    val t5 = audioAssets.resolve("neural-audio/t5-base-encoder-0.1B-v1.0-Q4_K_M.gguf")
    require(dit.isFile && dit.length() == 232533984L && ae.isFile && ae.length() == 94141888L &&
        t5.isFile && t5.length() == 70578016L &&
        audioJni.resolve("arm64-v8a/libhaley_audio.so").let { it.isFile && it.length() == 1346776L }) {
        "The configured Haley audio bundle is incomplete."
    }
    val audioNotices = listOf("LICENSE.md", "LICENSE_T5.md", "NOTICE", "README.md")
    val missingAudioNotices = audioNotices.filterNot { name ->
        audioAssets.resolve("legal/audio").resolve(name).let { it.isFile && it.length() > 0L }
    }
    require(missingAudioNotices.isEmpty()) {
        "The configured Haley audio bundle is missing notices: " + missingAudioNotices.joinToString()
    }
    android {
        sourceSets.getByName("main") {
            this.assets.srcDir(audioAssets)
            jniLibs.srcDir(audioJni)
        }
        androidResources { noCompress += "gguf" }
    }
}

// Optional offline songs with sung words (ACE-Step 1.5, acestep.cpp, MIT).
// -PhaleySongBundle=<folder with jniLibs/arm64-v8a/libhaley_song.so and
// assets/legal/song/LICENSE>. The four song models stay outside the APK in
// files/models/ace-step-1.5 (LocalSong pins their sizes and SHA-256). The
// engine runs in its own ":song" process. No permission is added.
providers.gradleProperty("haleySongBundle").orNull?.let { path ->
    val bundle = file(path)
    require(bundle.resolve("jniLibs/arm64-v8a/libhaley_song.so").let { it.isFile && it.length() > 1_000_000L } &&
        bundle.resolve("assets/legal/song/LICENSE").let { it.isFile && it.length() > 0L }) {
        "The configured Haley song bundle is incomplete."
    }
    android {
        sourceSets.getByName("main") {
            this.assets.srcDir(bundle.resolve("assets"))
            jniLibs.srcDir(bundle.resolve("jniLibs"))
        }
    }
}

// Optional pinned MiniLM memory search (module checks the asset SHA-256s).
if (providers.gradleProperty("haleySemanticAssets").isPresent) {
    dependencies { implementation(project(":haley-semantic")) }
}

// The sound recognizer's model (k2-fsa zipformer-small audio tagging, Apache-2.0), run by the same
// speech runtime as her hearing. Staged as .pack: raw .onnx stays out of the package.
providers.gradleProperty("haleySoundTagBundle").orNull?.let { path ->
    val tags = file(path).resolve("assets")
    val pinned = mapOf(
        "model.int8.onnx.pack" to "69304b8a1b96bbe6b7d16c24079f0732c65faf3568a14cb82a8238c709afe76c",
        "class_labels_indices.csv" to "cdd1049833c4b86127c2773ac0d14a2754b6a6d0d1798002ed5c66e699708429",
    )
    for ((name, sha) in pinned) {
        val f = tags.resolve("voice/sound-tags/$name")
        require(f.isFile && MessageDigest.getInstance("SHA-256").digest(f.readBytes())
            .joinToString("") { "%02x".format(it) } == sha) { "The sound recognizer's $name is missing or changed." }
    }
    android {
        sourceSets.getByName("main") { assets.srcDir(tags) }
        androidResources { noCompress += listOf("pack") }
    }
}

// Opus-MT language packs (HaleyOpusTranslator): every build that carries ONNX Runtime and the
// tokenizer, the 32-bit one and the 64-bit one with translation. Its files come as packs, not in the APK.
if (haleyLean || providers.gradleProperty("haleyTranslation").orNull == "true") {
    android {
        sourceSets.getByName("main") { java.srcDir("src/haleyOpus/java") }
        buildTypes.all { proguardFile(file("haley-opus-rules.pro")) }
    }
}

// Complete Android packages must include the bundled engines, never optional downloads.
// Office is in both downloads (owner, Dec 27): its engine is built for each phone type from one commit.
val haley64Bundles = listOf("haleyImageBundle", "haleyAudioBundle")
val requiredHaleyBundles = listOf("haleyVoiceBundle", "haleyWakeBundle", "haleyCodeBundle", "haleySoundTagBundle",
    "haleyOfficeBundle") +
    if (haleyLean) emptyList() else haley64Bundles
if (haleyLean) {
    // The same library versions as the 64-bit download, where the Office module settles them.
    dependencies {
        // The trained wake word runs on it; in the 64-bit download it comes with translation.
        implementation("com.microsoft.onnxruntime:onnxruntime-android:1.26.0")
        constraints {
            for (part in listOf("core", "core-jvm", "android")) implementation("org.jetbrains.kotlinx:kotlinx-coroutines-$part:1.11.0")
        }
    }
    val extra = (haley64Bundles + "haleySongBundle").filter { !providers.gradleProperty(it).orNull.isNullOrBlank() }
    require(extra.isEmpty()) { "These bundles are 64-bit only: " + extra.joinToString() }
    require(listOf("apm", "tokenizer").all { file("src/main/jniLibs/armeabi-v7a/libhaley_$it.so").isFile }) {
        "Haley's 32-bit engines are missing from src/main/jniLibs/armeabi-v7a."
    }
}
val missingHaleyBundles = requiredHaleyBundles.filter {
    providers.gradleProperty(it).orNull.isNullOrBlank()
} + (if (providers.gradleProperty("haleyDocument").orNull == "true") emptyList()
    else listOf("haleyDocument=true")) +
    (if (findProject(":haley-office") != null) emptyList() else listOf("bundled :haley-office module"))
// The Office engine needs its own C++ runtime (a newer NDK than the other native libraries), so
// that copy goes in the app's own native folder, which wins the pickFirst above, and the merged
// package is checked to hold exactly it.
providers.gradleProperty("haleyOfficeBundle").orNull?.takeIf { it.isNotBlank() }?.let { officeBundle ->
    val officeCxx = file(officeBundle).resolve("jniLibs/$haleyAbi/libc++_shared.so")
    val officeCxxDir = layout.buildDirectory.dir("haley-office-cxx").get().asFile
    fun sha256(f: File) = MessageDigest.getInstance("SHA-256").digest(f.readBytes())
        .joinToString("") { "%02x".format(it) }
    val stageOfficeCxx by tasks.registering(Copy::class) {
        from(officeCxx)
        into(officeCxxDir.resolve(haleyAbi))
        doFirst { require(officeCxx.isFile) { "The Office bundle has no $haleyAbi libc++_shared.so: $officeCxx" } }
    }
    android.sourceSets.getByName("main").jniLibs.srcDir(officeCxxDir)
    tasks.matching { it.name == "preBuild" }.configureEach { dependsOn(stageOfficeCxx) }
    tasks.matching { it.name.startsWith("merge") && it.name.endsWith("NativeLibs") }.configureEach {
        dependsOn(stageOfficeCxx)
        doLast {
            val merged = outputs.files.asFileTree.matching { include("**/$haleyAbi/libc++_shared.so") }.files
            require(merged.isNotEmpty()) { "No libc++_shared.so was merged for $haleyAbi" }
            val want = sha256(officeCxx)
            for (f in merged) require(sha256(f) == want) { "The merged libc++_shared.so is not the Office engine's copy: $f" }
            logger.lifecycle("Haley: merged libc++_shared.so is the Office engine's copy ($want)")
        }
    }
}
val completeHaleyBuild = providers.gradleProperty("haleyComplete").orNull == "true"
if (completeHaleyBuild) {
    require(missingHaleyBundles.isEmpty()) {
        "Complete Haley APK is missing: " + missingHaleyBundles.joinToString()
    }
}
tasks.matching { it.name == "preReleaseBuild" }.configureEach {
    doFirst {
        check(missingHaleyBundles.isEmpty()) {
            "Cannot build a partial Haley release APK. Missing: " + missingHaleyBundles.joinToString()
        }
        check(!haleyLegacy) { "The old test identity is for a debug build only." }
        check(haleySigningGaps.isEmpty()) {
            "Haley's release key is not set up, and a release is never signed with the debug key. " +
                "android/keystore.properties is missing: " + haleySigningGaps.joinToString()
        }
    }
}

// Optional offline Office (docx/xlsx/pptx and more) and PDF editing: Libreon's engines.
// Office opens only on Android 12+; the bridge source set is added only with the module.
if (!providers.gradleProperty("haleyOfficeBundle").orNull.isNullOrBlank()) {
    android { sourceSets.getByName("main").java.srcDir("src/haleyOffice/kotlin") }
    dependencies { implementation(project(":haley-office")) }
}

// Offline translation (M2M100 418M), bundled in this one APK. Needs the wake
// bundle's libhaley_tokenizer (encode/decode pieces) and
// -PhaleyTranslationAssets=<folder holding exactly translate/m2m100-418m/{4 pinned files}>.
// Sizes are checked at configuration; SHA-256 before packaging. Stored
// uncompressed; the app copies each file once into private storage on first use.
if (providers.gradleProperty("haleyTranslation").orNull == "true") {
    require(providers.gradleProperty("haleyWakeBundle").isPresent) {
        "Haley translation needs the wake bundle's tokenizer library."
    }
    val trRoot = providers.gradleProperty("haleyTranslationAssets").orNull?.let { file(it) }
        ?: throw GradleException("Bundled translation needs -PhaleyTranslationAssets=<folder holding translate/m2m100-418m/>.")
    val trPins = mapOf(
        "encoder_model_quantized.onnx" to (287856370L to "13a94e354a9140764eb81102d77d3ec6952d796e6f113c651eeb3c3443da0386"),
        "decoder_model_merged_quantized.onnx" to (344128178L to "007654bcabb6cea6fd3bde34ce933137b431330b3755781145d7b6906270b45a"),
        "sentencepiece.bpe.model" to (2423393L to "d8f7c76ed2a5e0822be39f0a4f95a55eb19c78f4593ce609e2edbc2aea4d380a"),
        "tokenizer.json" to (7988527L to "03d9e111731c2d71f39a2c2a88499743e4c251385d07f0384b4349a23ba54363"),
    )
    val trFiles = trRoot.walkTopDown().filter { it.isFile }.map { it.relativeTo(trRoot).invariantSeparatorsPath }.toSet()
    val trWanted = trPins.keys.map { "translate/m2m100-418m/$it" }.toSet()
    require(trFiles == trWanted) {
        "haleyTranslationAssets must hold exactly ${trWanted.sorted()} (found ${trFiles.sorted()})."
    }
    trPins.forEach { (name, pin) ->
        require(trRoot.resolve("translate/m2m100-418m/$name").length() == pin.first) { "Translator file $name has the wrong size." }
    }
    val trStaged = layout.buildDirectory.dir("haley-translation-assets").get().asFile.apply { mkdirs() }
    val verifyTranslation = tasks.register("verifyHaleyTranslationAssets") {
        inputs.dir(trRoot)
        val stamp = layout.buildDirectory.file("haley/translation-assets.ok")
        outputs.file(stamp)
        outputs.dir(trStaged)
        doLast {
            trPins.forEach { (name, pin) ->
                val md = MessageDigest.getInstance("SHA-256")
                trRoot.resolve("translate/m2m100-418m/$name").inputStream().use { input ->
                    val buf = ByteArray(1 shl 20)
                    while (true) { val n = input.read(buf); if (n < 0) break; md.update(buf, 0, n) }
                }
                val hex = md.digest().joinToString("") { "%02x".format(it.toInt() and 0xFF) }
                if (hex != pin.second) throw GradleException("Translator file $name does not match its pinned SHA-256.")
            }
            // Raw .onnx is kept out of every package (ignoreAssetsPattern above), so the verified
            // encoder and decoder are staged as .onnx.pack, as OCR and the voice models are;
            // HaleyTranslator opens those names.
            trPins.keys.forEach { name ->
                val source = trRoot.resolve("translate/m2m100-418m/$name")
                val target = trStaged.resolve("translate/m2m100-418m/" + if (name.endsWith(".onnx")) "$name.pack" else name)
                if (!target.isFile || target.length() != source.length() || target.lastModified() < source.lastModified()) {
                    target.parentFile.mkdirs(); source.copyTo(target, overwrite = true)
                }
            }
            stamp.get().asFile.apply { parentFile.mkdirs(); writeText("ok") }
        }
    }
    tasks.matching { it.name == "preBuild" }.configureEach { dependsOn(verifyTranslation) }
    android {
        sourceSets.getByName("main") {
            java.srcDir("src/haleyTranslation/java")
            assets.srcDir(trStaged)
        }
        androidResources { noCompress += listOf("onnx", "pack") }
        // Reached only by reflection from HaleyTranslationChannel: keep it through R8.
        buildTypes.all { proguardFile(file("haley-translation-rules.pro")) }
    }
    dependencies { implementation("com.microsoft.onnxruntime:onnxruntime-android:1.26.0") }
}
// Build-machine folders are compiled into the native libraries as source-file names (asserts and logs).
// Before packaging, overwrite them with neutral paths of the same length, so no code moves and no
// personal folder name ships. Every packaged .so gets this, including the bundles from -P paths.
// The folders come from the build machine itself, never from the source: its home folder, plus any
// roots named in -PhaleyScrubRoots (comma-separated, set by the local build script).
val nativePathScrub = (listOf(System.getProperty("user.home")) +
    (providers.gradleProperty("haleyScrubRoots").orNull ?: "").split(',').map { it.trim() }.filter { it.isNotEmpty() })
    .flatMap { listOf(it.replace('\\', '/'), it.replace('/', '\\')) }.distinct().filter { it.length > 3 }
    .sortedByDescending { it.length }
    .map { it to "/b/" + "_".repeat(it.length - 3) }
tasks.matching { it.name.startsWith("strip") && it.name.endsWith("DebugSymbols") }.configureEach {
    outputs.upToDateWhen { false }
    doLast {
        outputs.files.asFileTree.matching { include("**/*.so") }.forEach { so ->
            val bytes = so.readBytes()
            // Haley's own compiled Dart is never rewritten: its strings include the library URIs the
            // engine looks up (the Dart plugin registrant among them), and rewriting them stopped the
            // plugins registering on 64-bit (Dec 29). Build from a neutral folder instead; a private
            // folder found in it stops the build.
            if (so.name == "libapp.so") {
                val text = String(bytes, Charsets.ISO_8859_1)
                val found = nativePathScrub.indexOfFirst { (from, _) -> text.contains(from) }
                if (found >= 0) throw GradleException("libapp.so holds a private build folder (scrub root " +
                    "${found + 1} of ${nativePathScrub.size}). Build from a neutral folder such as E:/b/haley.")
                return@forEach
            }
            var changed = false
            for ((from, to) in nativePathScrub) {
                val a = from.toByteArray(Charsets.ISO_8859_1); val b = to.toByteArray(Charsets.ISO_8859_1)
                require(a.size == b.size) { "Scrub pair must keep the length: $from" }
                var i = 0
                while (i <= bytes.size - a.size) {
                    var hit = true
                    for (k in a.indices) if (bytes[i + k] != a[k]) { hit = false; break }
                    if (hit) { System.arraycopy(b, 0, bytes, i, b.size); changed = true; i += a.size } else i++
                }
            }
            if (changed) so.writeBytes(bytes)
        }
    }
}
// The finished package carries no private folder name: every entry of each release APK, its name
// and its uncompressed bytes, is searched for the scrub roots (both spellings). A hit, no roots or
// no APK at all stops the build; the staged, signed files are scanned again before publishing.
tasks.withType<com.android.build.gradle.tasks.PackageApplication>()
    .matching { it.name.endsWith("Release") }.configureEach {
    doLast {
        val roots = nativePathScrub.map { it.first }
        if (roots.isEmpty()) throw GradleException("No private folders to check the package against.")
        val keep = roots.maxOf { it.length } - 1
        val apks = outputs.files.asFileTree.matching { include("**/*.apk") }.files
        if (apks.isEmpty()) throw GradleException("$name made no APK to check for private folders.")
        val buf = ByteArray(8 shl 20)
        for (apk in apks) ZipFile(apk).use { zip ->
            fun stop(entry: String, hit: Int): Nothing = throw GradleException("${apk.name}: $entry holds a private " +
                "build folder (scrub root ${hit + 1} of ${roots.size}). Nothing may ship with it.")
            for (entry in zip.entries()) {
                roots.indexOfFirst { entry.name.contains(it) }.let { if (it >= 0) stop(entry.name, it) }
                if (entry.isDirectory) continue
                zip.getInputStream(entry).use { input ->
                    var carry = ""
                    while (true) {
                        val n = input.read(buf)
                        if (n < 0) break
                        val text = carry + String(buf, 0, n, Charsets.ISO_8859_1)
                        roots.indexOfFirst { text.contains(it) }.let { if (it >= 0) stop(entry.name, it) }
                        carry = if (text.length > keep) text.substring(text.length - keep) else text
                    }
                }
            }
        }
    }
}
