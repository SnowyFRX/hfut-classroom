# 环信（Easemob / Hyphenate）IM SDK：保留 SDK 自身（内部有反射与 JNI 调用），
# 并忽略它可选引用的 OPPO / vivo / 小米 / 魅族 / 华为 / 荣耀厂商推送 SDK（本应用未集成，也不使用离线推送）。
-keep class com.hyphenate.** { *; }
-dontwarn com.hyphenate.**
-dontwarn com.heytap.msp.push.**
-dontwarn com.meizu.cloud.pushsdk.**
-dontwarn com.vivo.push.**
-dontwarn com.xiaomi.mipush.sdk.**
-dontwarn com.huawei.**
-dontwarn com.hihonor.push.**
