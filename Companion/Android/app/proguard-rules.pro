# Keep ZXing / CameraX / org.json classes used via reflection or runtime lookups
-keep class com.google.zxing.** { *; }
-dontwarn com.google.zxing.**
-keepattributes *Annotation*,Signature,InnerClasses,EnclosingMethod
