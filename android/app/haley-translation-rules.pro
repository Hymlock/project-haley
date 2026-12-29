# Bundled offline translation is reached by reflection (HaleyTranslationChannel).
-keep class com.local.haley.agent.HaleyTranslator { public *; }
-keep class com.local.haley.agent.TranslatorAssetPrep { *; }
-keep class com.local.haley.agent.LocalTranslation { *; }
-keep class ai.onnxruntime.** { *; }
