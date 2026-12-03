# The JNI shim (src/main/cpp/bridge_jni.cpp) finds Bridge and the methods it
# calls by name; nothing in Kotlin calls them, so R8 would drop or rename
# them in a release build and every tile would stay empty.
-keep class dev.opencord.videoview.Bridge {
  public static *** releaseView(long);
  public static *** obtain(long, boolean, int);
  public static *** submit(long, java.nio.ByteBuffer, boolean, int, int);
  native <methods>;
}
-keep class dev.opencord.videoview.Bridge {
  public static *** startSender(long, int, int[], int[], int[], int[]);
  public static *** encode(long, int, int[], float, float);
  public static *** keyframe(long, int);
  public static *** stopSender(long);
}
