# Opus-MT language packs are reached by reflection (HaleyTranslationChannel).
-keep class com.local.haley.agent.HaleyOpusTranslator { public *; }
-keep class com.local.haley.agent.LocalTranslation { *; }
-keep class ai.onnxruntime.** { *; }
-keep class com.local.haley.agent.HaleyOpusTranslator$Failure { public *; }
