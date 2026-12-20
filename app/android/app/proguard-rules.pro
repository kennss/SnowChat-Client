# SC-29 (2026-12-01): no Signal Protocol Java classes are kept — libsignal-client left the
# Android build on 2026-04-21 (messaging E2EE is Pure Dart; zkgroup is a Rust library
# loaded through dart:ffi), so its keep rules named nothing.

# Keep native methods
-keepclasseswithmembernames class * {
    native <methods>;
}

# SC-08 (2026-12-01, design 2026-11-30-audit-1130-fixes §3.8): release builds drop every
# Log.d / Log.v call — the app's and third-party ones (app_links logs
# every incoming intent at debug level, a friend link's ?k= account key included).
# Log.w / Log.e stay and are reviewed separately.
-assumenosideeffects class android.util.Log {
    public static int d(...);
    public static int v(...);
}

# OkHttp (used by various dependencies — suppress R8 missing class warnings)
-dontwarn org.bouncycastle.jsse.**
-dontwarn org.conscrypt.**
-dontwarn org.openjsse.**
-dontwarn javax.lang.model.**

# Gson (2026-12-19). flutter_local_notifications 18.0.1 reads its scheduled-notification
# cache with `new TypeToken<ArrayList<NotificationDetails>>() {}`, which needs the generic
# Signature of that anonymous subclass. The Gson it resolves to (2.10.1) ships no R8 rules
# and the plugin ships no consumer rules (its README asks the app to add Gson's), so R8
# stripped the Signature and every cancel() after the first threw "TypeToken must be
# created with a type argument" — the plugin wrote "[]" on the first cancel, and each later
# one parsed it. The block below is Gson's own rule file, copied unchanged from the
# gson-2.11.0 jar (META-INF/proguard/gson.pro; Gson embeds it from 2.11.0 on), so it is
# harmless duplication once the resolved Gson is 2.11.0 or newer.
# ---- begin gson-2.11.0 META-INF/proguard/gson.pro ----
### Gson ProGuard and R8 rules which are relevant for all users
### This file is automatically recognized by ProGuard and R8, see https://developer.android.com/build/shrink-code#configuration-files
###
### IMPORTANT:
### - These rules are additive; don't include anything here which is not specific to Gson (such as completely
###   disabling obfuscation for all classes); the user would be unable to disable that then
### - These rules are not complete; users will most likely have to add additional rules for their specific
###   classes, for example to disable obfuscation for certain fields or to keep no-args constructors
###

# Keep generic signatures; needed for correct type resolution
-keepattributes Signature

# Keep Gson annotations
# Note: Cannot perform finer selection here to only cover Gson annotations, see also https://stackoverflow.com/q/47515093
-keepattributes RuntimeVisibleAnnotations,AnnotationDefault

### The following rules are needed for R8 in "full mode" which only adheres to `-keepattribtues` if
### the corresponding class or field is matches by a `-keep` rule as well, see
### https://r8.googlesource.com/r8/+/refs/heads/main/compatibility-faq.md#r8-full-mode

# Keep class TypeToken (respectively its generic signature) if present
-if class com.google.gson.reflect.TypeToken
-keep,allowobfuscation class com.google.gson.reflect.TypeToken

# Keep any (anonymous) classes extending TypeToken
-keep,allowobfuscation class * extends com.google.gson.reflect.TypeToken

# Keep classes with @JsonAdapter annotation
-keep,allowobfuscation,allowoptimization @com.google.gson.annotations.JsonAdapter class *

# Keep fields with any other Gson annotation
# Also allow obfuscation, assuming that users will additionally use @SerializedName or
# other means to preserve the field names
-keepclassmembers,allowobfuscation class * {
  @com.google.gson.annotations.Expose <fields>;
  @com.google.gson.annotations.JsonAdapter <fields>;
  @com.google.gson.annotations.Since <fields>;
  @com.google.gson.annotations.Until <fields>;
}

# Keep no-args constructor of classes which can be used with @JsonAdapter
# By default their no-args constructor is invoked to create an adapter instance
-keepclassmembers class * extends com.google.gson.TypeAdapter {
  <init>();
}
-keepclassmembers class * implements com.google.gson.TypeAdapterFactory {
  <init>();
}
-keepclassmembers class * implements com.google.gson.JsonSerializer {
  <init>();
}
-keepclassmembers class * implements com.google.gson.JsonDeserializer {
  <init>();
}

# Keep fields annotated with @SerializedName for classes which are referenced.
# If classes with fields annotated with @SerializedName have a no-args
# constructor keep that as well. Based on
# https://issuetracker.google.com/issues/150189783#comment11.
# See also https://github.com/google/gson/pull/2420#discussion_r1241813541
# for a more detailed explanation.
-if class *
-keepclasseswithmembers,allowobfuscation class <1> {
  @com.google.gson.annotations.SerializedName <fields>;
}
-if class * {
  @com.google.gson.annotations.SerializedName <fields>;
}
-keepclassmembers,allowobfuscation,allowoptimization class <1> {
  <init>();
}
# ---- end gson-2.11.0 META-INF/proguard/gson.pro ----

# The plugin's Gson-serialized models: Gson writes field names, and the plugin's
# RuntimeTypeAdapterFactory labels each StyleInformation subtype with its simple class
# name. Obfuscated names may change from one build to the next, so a cache written by
# one release could not be read by the next. Keep the names (shrinking still applies to
# classes nothing uses).
-keepnames class com.dexterous.flutterlocalnotifications.models.** { <fields>; }
