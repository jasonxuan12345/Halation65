cmake_minimum_required(VERSION 3.14)
project(lut_color_engine CXX)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_EXTENSIONS OFF)

if(MSVC)
    # MSVC 默认 CMAKE_CXX_FLAGS 携带 /W3，此处直接替换为 /W4，避免 D9025 重叠告警
    string(REPLACE "/W3" "/W4" CMAKE_CXX_FLAGS "${CMAKE_CXX_FLAGS}")
endif()

# 纯 C++17 确定性色彩科学引擎静态库
add_library(lut_color_engine STATIC
    tetrahedral_ref.cpp
    mobius_align.cpp
    cube_parser.cpp
    cst_transform.cpp
    s9_signal_align.cpp
    s9_panasonic_backend.cpp
    s9_micro_contrast.cpp
    color_science.cpp
    lut_baker.cpp
)

target_include_directories(lut_color_engine PUBLIC
    ${CMAKE_CURRENT_SOURCE_DIR}
)

# 编译选项与严格告警配置 (区分 Debug/ASan 与 Release 优化等级)
if(MSVC)
    target_compile_options(lut_color_engine PRIVATE
        /W4
        /permissive-
        /EHsc
        /utf-8
        # C4324: alignas(16) SIMD 同构化与 alignas(64) 缓存行对齐属设计意图，定向豁免
        /wd4324
        $<$<CONFIG:Release>:/O2>
    )
else()
    target_compile_options(lut_color_engine PRIVATE
        -Wall
        -Wextra
        -Wpedantic
        -Wconversion
        -Wsign-conversion
        -Wshadow
        $<$<CONFIG:Debug>:-O0 -g>
        $<$<CONFIG:Release>:-O3>
        $<$<CONFIG:RelWithDebInfo>:-O2 -g>
    )
endif()

# Release 模式下尝试启用 LTO (跨编译单元内联，加速 Step 5 烘焙热循环)
include(CheckIPOSupported)
check_ipo_supported(RESULT lto_supported OUTPUT lto_error)
if(lto_supported)
    set_property(TARGET lut_color_engine PROPERTY INTERPROCEDURAL_OPTIMIZATION_RELEASE TRUE)
endif()
