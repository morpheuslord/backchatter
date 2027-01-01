# Loaded by name from native code.
-keep class net.zetetic.database.** { *; }
# Bouncy Castle is used directly, never as a provider, so unused parts may go.
-dontwarn org.bouncycastle.**
-dontwarn javax.naming.**
