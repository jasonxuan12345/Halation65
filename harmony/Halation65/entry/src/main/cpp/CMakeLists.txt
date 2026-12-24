cmake_minimum_required(VERSION 3.14)
project(halation65_native CXX)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_EXTENSIONS OFF)

include(${CMAKE_CURRENT_LIST_DIR}/color_engine_ohos.cmake)

add_library(halation65_native SHARED
    napi/napi_init.cpp
    napi/color_bake_napi.cpp
    napi/color_h1_regression.cpp
    napi/h1_builtin_reference.cpp
    gradient/gradient_probe.cpp
)

target_include_directories(halation65_native PRIVATE ${CMAKE_CURRENT_SOURCE_DIR})

target_link_libraries(halation65_native PUBLIC
    lut_color_engine
    libace_napi.z.so
    libhilog_ndk.z.so
    libEGL.so
    libGLESv3.so
)