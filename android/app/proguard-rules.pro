# Keep ClipSync model classes used via reflection by JSON (kotlinx none; we use org.json/manual).
-keepattributes *Annotation*, Signature, InnerClasses, EnclosingMethod
-dontwarn org.bouncycastle.**
-dontwarn org.conscrypt.**
-dontwarn org.openjsse.**
