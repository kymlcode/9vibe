# R8 rules of the release build (docs/android-app.md, "A13 release"). The libraries that need rules bring their own consumer rules
# (stream-webrtc: keep org.webrtc.**; termlib: keep org.connectbot.terminal.** and native methods; OkHttp: META-INF/proguard/okhttp3.pro),
# so this file holds only what the app itself needs. Each rule says what breaks without it.

# Stack traces in a crash report stay readable with the mapping file; the original file names are kept for that.
-keepattributes SourceFile,LineNumberTable
-renamesourcefileattribute SourceFile

# WebView: the page calls BodyBridge.put by its name, through reflection of the platform. Without this the method is renamed
# or removed and every POST/PUT/PATCH body of a port page is lost without an error.
-keepattributes *Annotation*
-keepclassmembers class * {
    @android.webkit.JavascriptInterface <methods>;
}

# Native code (termlib's libjni_cb_term.so, libwebrtc's libjingle_peerconnection_so.so) looks Java classes up by name; both
# libraries ship the rules for that. This one covers any native method of our own code too.
-keepclasseswithmembernames,includedescriptorclasses class * {
    native <methods>;
}

# socket.io-client-java 2.x and engine.io-client use no reflection of their own (they are plain Java over OkHttp), BouncyCastle is
# called through its lightweight API only (no JCA provider lookup by name), and org.json is the platform's. Optional TLS providers
# that OkHttp names but the app does not bundle:
-dontwarn org.bouncycastle.jsse.**
-dontwarn org.conscrypt.**
-dontwarn org.openjsse.**
