# Release shrinking (R8) for Haley. Haley's own Java and Kotlin, the speech engine and the
# native-library wrappers are reached from JNI, method channels and reflection, so they are kept
# whole; only third-party code is shrunk.
-keep class com.local.haley.** { *; }
-keep class com.privateagent.private_agent.** { *; }
-keep class com.k2fsa.sherpa.onnx.** { *; }
-keep class ai.onnxruntime.** { *; }
-keep class io.github.muntashirakon.** { *; }
-keep class org.conscrypt.** { *; }
-keep class org.bouncycastle.** { *; }
-keep class me.zhanghai.android.libarchive.** { *; }
-keep class org.eclipse.jgit.** { *; }
-keepclasseswithmembernames class * { native <methods>; }

# Classes the libraries reference only on desktop Java (from R8's missing_rules.txt).
-dontwarn com.android.org.conscrypt.SSLParametersImpl
-dontwarn java.lang.management.**
-dontwarn javax.management.**
-dontwarn org.apache.harmony.xnet.provider.jsse.SSLParametersImpl
-dontwarn org.slf4j.impl.StaticLoggerBinder
-dontwarn javax.naming.**
-dontwarn org.ietf.jgss.**
-dontwarn java.beans.**
-dontwarn java.awt.**
-dontwarn javax.swing.**
-keep class * implements com.google.firebase.components.ComponentRegistrar { <init>(); }
