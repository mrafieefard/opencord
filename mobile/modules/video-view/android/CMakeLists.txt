# The JNI shim between Kotlin and the core's video bridge (phone P7, Task 3).
# It doesn't link the core: it finds oc_video_* in the already-loaded
# libopencord_mobile.so at run time, so the core is packaged once (by
# core-native) and the shim loads even where there's no core (this module's
# own instrumented tests).
cmake_minimum_required(VERSION 3.13)
project(OpencordVideo CXX)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)

add_library(opencord_video SHARED src/main/cpp/bridge_jni.cpp)
target_include_directories(opencord_video PRIVATE ../cpp)
target_compile_options(opencord_video PRIVATE -Wall -Wextra -Werror -fno-exceptions)
# 16 KB pages (Android 15 and later), as core-native.
target_link_options(opencord_video PRIVATE -Wl,-z,max-page-size=16384)
find_library(LOGCAT log)
target_link_libraries(opencord_video ${LOGCAT} dl)
