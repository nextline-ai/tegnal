# ONNX Runtime's native code finds its Java classes by name (TensorInfo, MapInfo, OnnxMap and
# others are made only from JNI), so R8 must neither remove nor rename any of them. Without this a
# release build aborts in OrtSession.run with "java_class == null" (comic text models, censor).
-keep class ai.onnxruntime.** { *; }
-keepclassmembers class ai.onnxruntime.** { *; }
