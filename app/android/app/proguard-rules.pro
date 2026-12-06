# SC-29 (2026-12-01): no Signal Protocol Java classes are kept — libsignal-client left the
# Android build on 2026-04-21 (messaging E2EE is Pure Dart; zkgroup is a Rust library
# loaded through dart:ffi), so its keep rules named nothing.

# Keep native methods
-keepclasseswithmembernames class * {
    native <methods>;
}

# SC-08 (2026-12-01, design 2026-11-30-audit-1130-fixes §3.8): release builds drop every
# Log.d / Log.v call — the app's, the callkit fork's and third-party ones (app_links logs
# every incoming intent at debug level, a friend link's ?k= account key included).
# Log.w / Log.e stay and are reviewed separately.
-assumenosideeffects class android.util.Log {
    public static int d(...);
    public static int v(...);
}

# LiteRT-LM SDK (Phase 10: on-device AI)
-keep class com.google.ai.edge.litertlm.** { *; }
-keep class com.snowchat.snowchat.LiteRtLmBridge { *; }

# OkHttp (used by various dependencies — suppress R8 missing class warnings)
-dontwarn org.bouncycastle.jsse.**
-dontwarn org.conscrypt.**
-dontwarn org.openjsse.**
-dontwarn javax.lang.model.**
