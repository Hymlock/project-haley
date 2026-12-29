allprojects {
    repositories {
        // Optional local Maven folder for ONNX Runtime (translation, memory search), e.g.
        // -PhaleyOfflineMaven=/path/to/offline-maven
        // Listed first so an offline build takes a library from this folder even when an
        // online build left only that library's description in the Gradle cache.
        providers.gradleProperty("haleyOfflineMaven").orNull?.let { paths ->
            for (path in paths.split(",")) maven { url = uri(file(path)) } // several folders, with commas between
        }
        google()
        mavenCentral()
    }
}

val newBuildDir: Directory =
    providers.gradleProperty("haleyBuildRoot").orNull?.let { rootProject.layout.projectDirectory.dir(it) } ?:
    rootProject.layout.buildDirectory
        .dir("../../build")
        .get()
rootProject.layout.buildDirectory.value(newBuildDir)

subprojects {
    val newSubprojectBuildDir: Directory = newBuildDir.dir(project.name)
    project.layout.buildDirectory.value(newSubprojectBuildDir)
}
subprojects {
    project.evaluationDependsOn(":app")
}

subprojects {
    if (project != rootProject && project.name != "app") {
        afterEvaluate {
            val android = project.extensions.findByName("android")
            if (android is com.android.build.gradle.BaseExtension) {
                android.compileOptions {
                    sourceCompatibility = JavaVersion.VERSION_17
                    targetCompatibility = JavaVersion.VERSION_17
                }
            }
            tasks.withType<JavaCompile>().configureEach {
                sourceCompatibility = JavaVersion.VERSION_17.toString()
                targetCompatibility = JavaVersion.VERSION_17.toString()
            }
            tasks.withType<org.jetbrains.kotlin.gradle.tasks.KotlinCompile>().configureEach {
                compilerOptions {
                    jvmTarget.set(org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17)
                }
            }
        }
    }
}

tasks.register<Delete>("clean") {
    delete(rootProject.layout.buildDirectory)
}
