# Loaded by name from native code.
-keep class net.zetetic.database.** { *; }
# Bouncy Castle is used directly, never as a provider, so unused parts may go.
-dontwarn org.bouncycastle.**
-dontwarn javax.naming.**
# The signer of test copies fills these from certificates by their annotations.
-keep class com.android.apksig.internal.asn1.** { *; }
-keep class com.android.apksig.internal.pkcs7.** { *; }
-keep class com.android.apksig.internal.pkcs1.** { *; }
-keep class com.android.apksig.internal.x509.** { *; }
-keepattributes *Annotation*
