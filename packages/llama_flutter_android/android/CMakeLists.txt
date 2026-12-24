cmake_minimum_required(VERSION 3.22.1)

project(llama_jni)

# Set C++17
set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)

# Android 15 16KB page size compliance
set(CMAKE_EXE_LINKER_FLAGS "${CMAKE_EXE_LINKER_FLAGS} -Wl,-z,max-page-size=16384")
set(CMAKE_SHARED_LINKER_FLAGS "${CMAKE_SHARED_LINKER_FLAGS} -Wl,-z,max-page-size=16384")

# Baseline flags only — do NOT override -march here so GGML_CPU_ALL_VARIANTS
# can compile each runtime-dispatched CPU backend with its exact ISA flags
# (armv8.0 baseline, armv8.2+dotprod, armv8.2+dotprod+fp16, armv8.6+dotprod+fp16+i8mm).
if(ANDROID_ABI STREQUAL "arm64-v8a")
    set(CMAKE_C_FLAGS "${CMAKE_C_FLAGS} -O3")
    set(CMAKE_CXX_FLAGS "${CMAKE_CXX_FLAGS} -O3")
endif()

# llama.cpp options — runtime CPU variant dispatch + ggml native threadpool
set(GGML_BACKEND_DL ON CACHE BOOL "Build dynamically loadable CPU variants" FORCE)
set(GGML_CPU_ALL_VARIANTS ON CACHE BOOL "Build ARM64 SIMD variants with runtime dispatch" FORCE)
set(GGML_CPU_AARCH64 ON CACHE BOOL "Enable ARM64 support" FORCE)
set(GGML_CPU_ARM_ARCH "" CACHE STRING "Empty when using GGML_CPU_ALL_VARIANTS" FORCE)
set(GGML_NATIVE OFF CACHE BOOL "Disable host native flags" FORCE)
set(GGML_OPENMP OFF CACHE BOOL "Use ggml native barrier threadpool (better on big.LITTLE)" FORCE)
set(GGML_LLAMAFILE OFF CACHE BOOL "Disable llamafile overhead" FORCE)
set(GGML_VULKAN OFF CACHE BOOL "Enable Vulkan GPU backend" FORCE)
set(GGML_STATIC OFF CACHE BOOL "Build as shared library" FORCE)
set(BUILD_SHARED_LIBS ON CACHE BOOL "Build shared libraries" FORCE)

# Disable unused features
set(LLAMA_BUILD_TESTS OFF CACHE BOOL "Disable tests" FORCE)
set(LLAMA_BUILD_EXAMPLES OFF CACHE BOOL "Disable examples" FORCE)
set(LLAMA_BUILD_SERVER OFF CACHE BOOL "Disable server" FORCE)

# Add llama.cpp
add_subdirectory(src/main/cpp/llama.cpp)

# JNI wrapper library - simplified without common library
add_library(llama_jni SHARED
    src/main/cpp/jni_wrapper.cpp
)

find_library(VULKAN_LIB vulkan)

target_link_libraries(llama_jni
    llama
    ggml
    android
    log
    ${VULKAN_LIB}
)

target_include_directories(llama_jni PRIVATE
    src/main/cpp/llama.cpp/include
    src/main/cpp/llama.cpp/ggml/include
)
